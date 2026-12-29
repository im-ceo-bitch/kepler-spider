//! Encrypted SQLite records. Host supplies a random 256-bit key from secure storage.
//! This is not the persistent Signal store yet. Row IDs/lengths are visible; payloads are AEAD sealed.
use chacha20poly1305::{aead::{Aead, KeyInit, Payload}, XChaCha20Poly1305, XNonce};
use rand_core::{OsRng, RngCore};
use rusqlite::{params, Connection, OptionalExtension, Transaction};
use zeroize::Zeroizing;
use std::path::Path;
const MAX_RECORD: usize = 2 * 1024 * 1024;
pub struct Store { conn: Connection, key: Zeroizing<[u8;32]> }
fn aad(namespace: &str, id: &str) -> Result<Vec<u8>, String> {
    if namespace.is_empty() || namespace.len() > 64 || id.is_empty() || id.len() > 256 || !namespace.is_ascii() || !id.is_ascii() { return Err("invalid record address".into()); }
    let mut a = b"SPYDER-COMM-STORE-V1\0".to_vec();
    a.extend_from_slice(&(namespace.len() as u16).to_be_bytes()); a.extend_from_slice(namespace.as_bytes());
    a.extend_from_slice(&(id.len() as u16).to_be_bytes()); a.extend_from_slice(id.as_bytes()); Ok(a)
}
impl Store {
    pub fn open(path: &Path, key: Zeroizing<[u8;32]>) -> Result<Self, String> {
        if key.iter().all(|b| *b == 0) { return Err("invalid storage key".into()); }
        let conn = Connection::open(path).map_err(err)?;
        conn.execute_batch("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA secure_delete=ON; CREATE TABLE IF NOT EXISTS sealed_records (namespace TEXT NOT NULL, id TEXT NOT NULL, ciphertext BLOB NOT NULL, PRIMARY KEY(namespace,id));").map_err(err)?;
        Ok(Self{conn,key})
    }
    /// Before the first owner record is created, authenticate an existing
    /// row. A wrong key must never write a new trust root into an old store.
    #[cfg(feature="transport")]
    pub(crate) fn check_legacy_journal(&self, trust: &str) -> Result<(), String> {
        let existing: bool = self.conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM sealed_records WHERE namespace=?1)",
            [trust], |row| row.get(0),
        ).map_err(err)?;
        if existing { return Err("missing journal owner".into()); }
        let row: Option<(String, String)> = self.conn.query_row(
            "SELECT namespace, id FROM sealed_records LIMIT 1", [],
            |row| Ok((row.get(0)?, row.get(1)?)),
        ).optional().map_err(err)?;
        if let Some((namespace, id)) = row {
            self.get(&namespace, &id)?.ok_or("journal changed during open")?;
        }
        Ok(())
    }

    /// Atomic multi-record commit. Future ratchet state and outbox records must share a transaction.
    pub fn put_batch(&mut self, records: &[(&str,&str,&[u8])]) -> Result<(), String> {
        if records.is_empty() || records.len() > 64 { return Err("invalid batch size".into()); }
        self.commit_records(records)
    }
    /// Local privacy changes may replace every queued read receipt with a
    /// tombstone. Keep queue, preferences and optional local state atomic.
    /// No session, media or ordinary outbox writes use this exception.
    pub(crate) fn put_privacy_batch(&mut self, records: &[(&str, &str, &[u8])]) -> Result<(), String> {
        if records.len() > crate::messaging::MAX_PENDING + 3
            || records.iter().any(|r| r.0 != "im-v1")
        {
            return Err("invalid privacy batch".into());
        }
        let cancellations = records.iter().filter(|r| r.2 == b"null").count();
        if cancellations > crate::messaging::MAX_PENDING
            || !(1..=3).contains(&(records.len() - cancellations))
        {
            return Err("invalid privacy batch".into());
        }
        self.commit_records(records)
    }
    /// Media-only transaction: at most 256 sealed chunks and one retry manifest.
    /// Other journal/ratchet transactions retain their original 64-record bound.
    pub(crate) fn put_media_batch(&mut self, records: &[(&str,&str,&[u8])]) -> Result<(), String> {
        if !(2..=257).contains(&records.len()) || records.last().map(|r|r.0)!=Some("media-stage-v1") ||
            records[..records.len()-1].iter().any(|r|r.0!="media-chunk-v1" || r.2.len()>32*1024+40) ||
            records.last().is_some_and(|r|r.2.len()>16*1024) { return Err("invalid media batch".into()); }
        self.commit_records(records)
    }
    fn commit_records(&mut self, records: &[(&str,&str,&[u8])]) -> Result<(), String> {
        let tx = self.conn.transaction().map_err(err)?;
        for (ns,id,value) in records { write(&tx,&self.key,ns,id,value)?; }
        tx.commit().map_err(err)
    }
    pub fn get(&self, ns:&str, id:&str) -> Result<Option<Zeroizing<Vec<u8>>>,String> {
        let a = aad(ns,id)?;
        let row: Option<Option<Vec<u8>>> = self.conn.query_row("SELECT CASE WHEN length(ciphertext)<=?3 THEN ciphertext ELSE NULL END FROM sealed_records WHERE namespace=?1 AND id=?2",params![ns,id,(MAX_RECORD+40) as i64],|r|r.get(0)).optional().map_err(err)?;
        let Some(row)=row else { return Ok(None); };
        let row=row.ok_or("oversized or invalid stored record")?;
        if row.len()<40 { return Err("corrupt record".into()); }
        let cipher = XChaCha20Poly1305::new_from_slice(&self.key[..]).map_err(|_| "invalid key")?;
        let plain = cipher.decrypt(XNonce::from_slice(&row[..24]),Payload{msg:&row[24..],aad:&a}).map_err(|_| "record authentication failed")?;
        Ok(Some(Zeroizing::new(plain)))
    }
}
fn err(_:rusqlite::Error)->String { "local storage failure".into() }
fn write(tx:&Transaction<'_>,key:&[u8;32],ns:&str,id:&str,value:&[u8])->Result<(),String>{
    if value.len()>MAX_RECORD { return Err("oversized record".into()); }
    let a=aad(ns,id)?; let mut nonce=[0;24]; OsRng.try_fill_bytes(&mut nonce).map_err(|_| "randomness unavailable")?;
    let c=XChaCha20Poly1305::new_from_slice(key).map_err(|_| "invalid key")?;
    let mut row=nonce.to_vec(); row.extend(c.encrypt(XNonce::from_slice(&nonce),Payload{msg:value,aad:&a}).map_err(|_| "seal failure")?);
    tx.execute("INSERT INTO sealed_records VALUES(?1,?2,?3) ON CONFLICT(namespace,id) DO UPDATE SET ciphertext=excluded.ciphertext",params![ns,id,row]).map_err(err)?; Ok(())
}
