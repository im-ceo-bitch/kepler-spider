//! Block 06: independent, durable store-and-forward mailboxes. Relays receive
//! only opaque Signal frames. A mailbox is per contact/device/direction/relay;
//! distribute write capabilities exclusively via an authenticated private channel.
use crate::wire::CipherFrame;
use rand_core::{OsRng,RngCore};
use rusqlite::{params,Connection,OptionalExtension};
use serde::{Deserialize,Serialize};
use sha2::{Digest,Sha256};
use std::path::Path;
use zeroize::Zeroizing;

pub const PROTOCOL:&str="/spyder/mailbox/1.0.0";
pub const TTL_MS:u64=7*24*60*60*1000;
const LEASE_MS:u64=30*24*60*60*1000;
const MAX_MAILBOXES:i64=1024;
const MAX_PER_BOX:i64=512;
const MAX_GLOBAL:i64=8192;
const MAX_BOX_BYTES:i64=16*1024*1024;
const MAX_NODE_BYTES:i64=128*1024*1024;
const BYTE_QUOTA:&str=include_str!("../../../docs/messenger/production-security/mailbox-byte-quota.sql");
const MAX_BOX_RECORDS:i64=8192; // includes tombstones
const MAX_GLOBAL_RECORDS:i64=131072;
pub const FETCH_LIMIT:u8=4;
type R<T>=Result<T,String>;
pub type Digest32=[u8;32];
fn digest(domain:&[u8],parts:&[&[u8]])->Digest32{let mut h=Sha256::new();h.update(domain);for p in parts{h.update((p.len() as u64).to_be_bytes());h.update(p);}h.finalize().into()}
pub fn mailbox_id(read:&Digest32)->Digest32{digest(b"SPYDER-MAILBOX-READ-V1",&[read])}
pub fn write_hash(write:&Digest32)->Digest32{digest(b"SPYDER-MAILBOX-WRITE-V1",&[write])}
pub fn packet_id(mailbox:&Digest32,frame:&CipherFrame)->Digest32{digest(b"SPYDER-MAILBOX-PACKET-V1",&[mailbox,&[frame.version,frame.kind],&frame.ciphertext])}
pub struct Capabilities {pub read:Zeroizing<Digest32>,pub write:Zeroizing<Digest32>}
impl Capabilities{pub fn generate()->R<Self>{let mut read=Zeroizing::new([0;32]);let mut write=Zeroizing::new([0;32]);OsRng.try_fill_bytes(&mut read[..]).map_err(|_|"randomness unavailable")?;OsRng.try_fill_bytes(&mut write[..]).map_err(|_|"randomness unavailable")?;Ok(Self{read,write})}pub fn id(&self)->Digest32{mailbox_id(&self.read)}}
// Debug is required by libp2p. Never log capability-bearing fields or payloads.
#[derive(Clone,Serialize,Deserialize)]
#[serde(tag="op",rename_all="snake_case",deny_unknown_fields)]
pub enum Request{
    Register{read:Digest32,write_commitment:Digest32,admission:Digest32},
    Put{mailbox:Digest32,write:Digest32,frame:CipherFrame},
    Fetch{read:Digest32,limit:u8},
    Delete{read:Digest32,packet:Digest32},
}

// Deliberately do not format any fields, even with alternate Debug formatting.
impl std::fmt::Debug for Request {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Self::Register { .. } => "MailboxRequest::Register([REDACTED])",
            Self::Put { .. } => "MailboxRequest::Put([REDACTED])",
            Self::Fetch { .. } => "MailboxRequest::Fetch([REDACTED])",
            Self::Delete { .. } => "MailboxRequest::Delete([REDACTED])",
        })
    }
}
#[derive(Clone,Debug,Serialize,Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Packet{pub id:Digest32,pub frame:CipherFrame}
#[derive(Clone,Debug,Serialize,Deserialize)]
#[serde(tag="status",rename_all="snake_case",deny_unknown_fields)]
pub enum Response{Registered,Stored{packet:Digest32},Packets{items:Vec<Packet>},Deleted,Rejected}
fn db_err(_:rusqlite::Error)->String{"mailbox storage failure".into()}
fn valid(a:&Digest32)->bool{a.iter().any(|b|*b!=0)}
fn time(now:u64)->R<i64>{i64::try_from(now).ok().filter(|n|*n<=i64::MAX-LEASE_MS as i64).ok_or("invalid time".into())}
const SCHEMA:&str=r#"
PRAGMA foreign_keys=ON;
PRAGMA journal_mode=WAL;
PRAGMA synchronous=FULL;
PRAGMA secure_delete=ON;
CREATE TABLE IF NOT EXISTS mailboxes(id BLOB PRIMARY KEY NOT NULL, writer BLOB NOT NULL, lease INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS packets(mailbox BLOB NOT NULL REFERENCES mailboxes(id) ON DELETE CASCADE, id BLOB NOT NULL, kind INTEGER NOT NULL, body BLOB, expires INTEGER NOT NULL, PRIMARY KEY(mailbox,id));
CREATE TABLE IF NOT EXISTS mailbox_scans(
    mailbox BLOB PRIMARY KEY NOT NULL REFERENCES mailboxes(id) ON DELETE CASCADE,
    after_row INTEGER NOT NULL, through_row INTEGER NOT NULL
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS active_packets ON packets(mailbox) WHERE body IS NOT NULL;
CREATE INDEX IF NOT EXISTS expiry ON packets(expires);
CREATE INDEX IF NOT EXISTS lease_expiry ON mailboxes(lease);
"#;
// Fetch is non-destructive. A lost response or a rejected ciphertext can
// leave the entire first page undeleted. Walk each mailbox in insertion order
// up to a fixed tail, then revisit outstanding packets from the beginning.
// The cursor contains no read capability and never counts as a receipt.
fn fetch_page(tx: &rusqlite::Transaction<'_>, mailbox: &Digest32, limit: u8) -> R<Vec<Packet>> {
    let scan: Option<(i64, i64)> = tx.query_row(
        "SELECT after_row,through_row FROM mailbox_scans WHERE mailbox=?1",
        [&mailbox[..]], |row| Ok((row.get(0)?, row.get(1)?)),
    ).optional().map_err(db_err)?;

    let read_page = |cursor: Option<(i64, i64)>| -> R<Vec<Packet>> {
        let sql = if cursor.is_some() {
            "SELECT p.id,p.kind,p.body FROM packets p WHERE p.mailbox=?1 AND p.body IS NOT NULL AND p.rowid>?3 AND p.rowid<=?4 ORDER BY p.rowid LIMIT ?2"
        } else {
            "SELECT id,kind,body FROM packets WHERE mailbox=?1 AND body IS NOT NULL ORDER BY rowid LIMIT ?2"
        };
        let mut statement = tx.prepare(sql).map_err(db_err)?;
        let mut rows = match cursor {
            Some((after, through)) => statement.query(params![&mailbox[..], limit, after, through]),
            None => statement.query(params![&mailbox[..], limit]),
        }.map_err(db_err)?;
        let mut packets = Vec::with_capacity(limit as usize);
        while let Some(row) = rows.next().map_err(db_err)? {
            let id: Digest32 = row.get::<_, Vec<u8>>(0).map_err(db_err)?
                .try_into().map_err(|_| "invalid stored packet id")?;
            let frame = CipherFrame {
                version: 1,
                kind: row.get(1).map_err(db_err)?,
                ciphertext: row.get(2).map_err(db_err)?,
            };
            frame.validate()?;
            if packet_id(mailbox, &frame) != id { return Err("invalid stored packet".into()); }
            packets.push(Packet { id, frame });
        }
        Ok(packets)
    };

    let mut items = read_page(scan)?;
    let mut through = scan.map(|(_, end)| end);
    if scan.is_some() && items.is_empty() {
        // The unread tail may have expired or been deleted since the last
        // fetch. Wrap in this transaction rather than returning a false idle.
        items = read_page(None)?;
        through = None;
    }
    if items.len() == limit as usize {
        let last = &items[items.len() - 1].id; // limit was validated as nonzero
        let after: i64 = tx.query_row(
            "SELECT rowid FROM packets WHERE mailbox=?1 AND id=?2",
            params![&mailbox[..], &last[..]], |row| row.get(0),
        ).map_err(db_err)?;
        let end: i64 = match through {
            Some(end) => end,
            None => tx.query_row(
                "SELECT MAX(rowid) FROM packets WHERE mailbox=?1 AND body IS NOT NULL",
                [&mailbox[..]], |row| row.get(0),
            ).map_err(db_err)?,
        };
        if after < end {
            tx.execute(
                "INSERT INTO mailbox_scans VALUES(?1,?2,?3) ON CONFLICT(mailbox) DO UPDATE SET after_row=excluded.after_row, through_row=excluded.through_row",
                params![&mailbox[..], after, end],
            ).map_err(db_err)?;
            return Ok(items);
        }
    }
    if scan.is_some() {
        tx.execute("DELETE FROM mailbox_scans WHERE mailbox=?1", [&mailbox[..]]).map_err(db_err)?;
    }
    Ok(items)
}

pub struct MailboxStore{conn:Connection,admission_hash:Digest32}
impl MailboxStore{
    /// Operator-specific admission token limits unsolicited mailbox creation.
    /// Not a central authority: each independently operated node chooses its token.
    pub fn open(path:&Path,admission:&Digest32)->R<Self>{if !valid(admission){return Err("invalid admission token".into())}let conn=Connection::open(path).map_err(db_err)?;conn.execute_batch(SCHEMA).map_err(db_err)?;Ok(Self{conn,admission_hash:digest(b"SPYDER-MAILBOX-ADMISSION-V1",&[admission])})}
    pub fn purge(&mut self,now:u64)->R<()>{let now=time(now)?;let tx=self.conn.transaction().map_err(db_err)?;tx.execute("DELETE FROM packets WHERE expires<=?1",[now]).map_err(db_err)?;tx.execute("DELETE FROM mailboxes WHERE lease<=?1",[now]).map_err(db_err)?;tx.commit().map_err(db_err)}
    /// Remote clients must never use the operator admission capability.
    pub fn handle_network(&mut self,req:Request,now:u64)->R<Response>{
        if matches!(&req,Request::Register{..}){return Ok(Response::Rejected)}
        self.handle(req,now)
    }
    /// Trusted local operator batch. The entire set commits or rolls back.
    /// Existing capabilities can be renewed but not silently reassigned.
    /// Never expose this entry point over the network.
    pub fn register_batch_local(&mut self, registrations:&[(Digest32,Digest32)], admission:&Digest32, now:u64)->R<()> {
        if registrations.is_empty() || registrations.len()>128 || !valid(admission) || digest(b"SPYDER-MAILBOX-ADMISSION-V1",&[admission])!=self.admission_hash {return Err("registration rejected".into())}
        let mut ids=std::collections::HashSet::new();
        for (read,writer) in registrations {if !valid(read)||!valid(writer)||!ids.insert(mailbox_id(read)){return Err("invalid or duplicate registration".into())}}
        let now=time(now)?;
        let tx=self.conn.transaction().map_err(db_err)?;
        tx.execute("DELETE FROM packets WHERE expires<=?1",[now]).map_err(db_err)?;
        tx.execute("DELETE FROM mailboxes WHERE lease<=?1",[now]).map_err(db_err)?;
        let mut count:i64=tx.query_row("SELECT COUNT(*) FROM mailboxes",[],|r|r.get(0)).map_err(db_err)?;
        for (read,writer) in registrations {
            let id=mailbox_id(read);
            let existing:Option<Vec<u8>>=tx.query_row("SELECT writer FROM mailboxes WHERE id=?1",[&id[..]],|r|r.get(0)).optional().map_err(db_err)?;
            if let Some(existing)=existing {
                if existing.as_slice()!=&writer[..]{return Err("registration conflict".into())}
                tx.execute("UPDATE mailboxes SET lease=?2 WHERE id=?1",params![&id[..],now+LEASE_MS as i64]).map_err(db_err)?;
            }else{
                if count>=MAX_MAILBOXES{return Err("mailbox quota reached".into())}
                tx.execute("INSERT INTO mailboxes VALUES(?1,?2,?3)",params![&id[..],&writer[..],now+LEASE_MS as i64]).map_err(db_err)?;
                count+=1;
            }
        }
        tx.commit().map_err(db_err)
    }
    /// Operator-only destructive revocation. Stop the daemon before calling.
    pub fn revoke_local(&mut self,read:&Digest32)->R<bool>{
        if !valid(read){return Err("invalid capability".into())}
        let id=mailbox_id(read);
        Ok(self.conn.execute("DELETE FROM mailboxes WHERE id=?1",[&id[..]]).map_err(db_err)?==1)
    }
    /// Single writer daemon. Commit before returning Stored/Deleted. A Stored
    /// response is NOT a delivery receipt and must never remove the local outbox.
    pub fn handle(&mut self,req:Request,now:u64)->R<Response>{self.purge(now)?;let now=time(now)?;let tx=self.conn.transaction().map_err(db_err)?;
        let response=match req{
            Request::Register{read,write_commitment,admission}=>{
                if !valid(&read)||!valid(&write_commitment)||digest(b"SPYDER-MAILBOX-ADMISSION-V1",&[&admission])!=self.admission_hash{return Ok(Response::Rejected)}
                let id=mailbox_id(&read);let existing:Option<Vec<u8>>=tx.query_row("SELECT writer FROM mailboxes WHERE id=?1",[&id[..]],|r|r.get(0)).optional().map_err(db_err)?;
                if let Some(existing)=existing{if existing.as_slice()!=&write_commitment[..]{return Ok(Response::Rejected)}tx.execute("UPDATE mailboxes SET lease=?2 WHERE id=?1",params![&id[..],now+LEASE_MS as i64]).map_err(db_err)?;}
                else{let count:i64=tx.query_row("SELECT COUNT(*) FROM mailboxes",[],|r|r.get(0)).map_err(db_err)?;if count>=MAX_MAILBOXES{return Ok(Response::Rejected)}tx.execute("INSERT INTO mailboxes VALUES(?1,?2,?3)",params![&id[..],&write_commitment[..],now+LEASE_MS as i64]).map_err(db_err)?;}Response::Registered
            },
            Request::Put{mailbox,write,frame}=>{
                if !valid(&write)||frame.validate().is_err(){return Ok(Response::Rejected)}
                let owner:Option<(Vec<u8>,i64)>=tx.query_row("SELECT writer,lease FROM mailboxes WHERE id=?1",[&mailbox[..]],|r|Ok((r.get(0)?,r.get(1)?))).optional().map_err(db_err)?;
                let Some((writer,lease))=owner else{return Ok(Response::Rejected)};if writer.as_slice()!=&write_hash(&write)[..]{return Ok(Response::Rejected)}
                let packet=packet_id(&mailbox,&frame);let exists:bool=tx.query_row("SELECT EXISTS(SELECT 1 FROM packets WHERE mailbox=?1 AND id=?2)",params![&mailbox[..],&packet[..]],|r|r.get(0)).map_err(db_err)?;
                if !exists{let local:i64=tx.query_row("SELECT COUNT(*) FROM packets WHERE mailbox=?1 AND body IS NOT NULL",[&mailbox[..]],|r|r.get(0)).map_err(db_err)?;let total:i64=tx.query_row("SELECT COUNT(*) FROM packets WHERE body IS NOT NULL",[],|r|r.get(0)).map_err(db_err)?;let records:i64=tx.query_row("SELECT COUNT(*) FROM packets WHERE mailbox=?1",[&mailbox[..]],|r|r.get(0)).map_err(db_err)?;let all:i64=tx.query_row("SELECT COUNT(*) FROM packets",[],|r|r.get(0)).map_err(db_err)?;if local>=MAX_PER_BOX||total>=MAX_GLOBAL||records>=MAX_BOX_RECORDS||all>=MAX_GLOBAL_RECORDS{return Ok(Response::Rejected)}
                    let (local_bytes,node_bytes):(i64,i64)=tx.query_row(BYTE_QUOTA,[&mailbox[..]],|r|Ok((r.get(0)?,r.get(1)?))).map_err(db_err)?;
                    let incoming=frame.ciphertext.len() as i64;
                    if local_bytes+incoming>MAX_BOX_BYTES||node_bytes+incoming>MAX_NODE_BYTES{return Ok(Response::Rejected)}
                    tx.execute("INSERT INTO packets VALUES(?1,?2,?3,?4,?5)",params![&mailbox[..],&packet[..],frame.kind,&frame.ciphertext,(now+TTL_MS as i64).min(lease)]).map_err(db_err)?;}
                Response::Stored{packet}
            },
            Request::Fetch{read,limit}=>{
                if !valid(&read)||limit==0||limit>FETCH_LIMIT{return Ok(Response::Rejected)}let mailbox=mailbox_id(&read);
                let exists:bool=tx.query_row("SELECT EXISTS(SELECT 1 FROM mailboxes WHERE id=?1)",[&mailbox[..]],|r|r.get(0)).map_err(db_err)?;if !exists{return Ok(Response::Rejected)}
                Response::Packets { items: fetch_page(&tx, &mailbox, limit)? }
            },
            Request::Delete{read,packet}=>{
                if !valid(&read){return Ok(Response::Rejected)}let mailbox=mailbox_id(&read);let exists:bool=tx.query_row("SELECT EXISTS(SELECT 1 FROM mailboxes WHERE id=?1)",[&mailbox[..]],|r|r.get(0)).map_err(db_err)?;if !exists{return Ok(Response::Rejected)}
                // Retain bounded tombstone until original expiry; retry cannot
                // resurrect a fetched packet or extend its TTL.
                tx.execute("UPDATE packets SET body=NULL WHERE mailbox=?1 AND id=?2",params![&mailbox[..],&packet[..]]).map_err(db_err)?;Response::Deleted
            }
        };tx.commit().map_err(db_err)?;Ok(response)
    }
}

#[cfg(test)]
mod request_debug_tests {
    use super::*;

    #[test]
    fn debug_redacts_all_mailbox_request_fields() {
        let cases = [
            (Request::Register { read: [17; 32], write_commitment: [18; 32], admission: [19; 32] }, "MailboxRequest::Register([REDACTED])"),
            (Request::Put { mailbox: [20; 32], write: [21; 32], frame: CipherFrame { version: 1, kind: 3, ciphertext: vec![22; 32] } }, "MailboxRequest::Put([REDACTED])"),
            (Request::Fetch { read: [23; 32], limit: 4 }, "MailboxRequest::Fetch([REDACTED])"),
            (Request::Delete { read: [24; 32], packet: [25; 32] }, "MailboxRequest::Delete([REDACTED])"),
        ];
        for (request, expected) in cases {
            assert_eq!(format!("{:?}", request), expected);
            assert_eq!(format!("{:#?}", request), expected);
        }
    }
}

#[cfg(test)]
mod batch_registration_tests {
    use super::*;
    #[test]
    fn atomic_registration_and_renewal() {
        let mut s=MailboxStore::open(Path::new(":memory:"),&[9;32]).unwrap();
        assert!(s.register_batch_local(&[([1;32],[2;32]),([3;32],[4;32])],&[9;32],1).is_ok());
        assert!(s.register_batch_local(&[([5;32],[6;32]),([1;32],[8;32])],&[9;32],2).is_err());
        let count:i64=s.conn.query_row("SELECT COUNT(*) FROM mailboxes",[],|r|r.get(0)).unwrap();assert_eq!(count,2);
        assert!(s.register_batch_local(&[([1;32],[2;32])],&[8;32],2).is_err());
        assert!(s.register_batch_local(&[([1;32],[2;32]),([1;32],[2;32])],&[9;32],2).is_err());
        assert!(s.register_batch_local(&[([1;32],[2;32])],&[9;32],2).is_ok());
        let lease:i64=s.conn.query_row("SELECT lease FROM mailboxes WHERE id=?1",[&mailbox_id(&[1;32])[..]],|r|r.get(0)).unwrap();assert_eq!(lease,2+LEASE_MS as i64);
        assert!(matches!(s.handle_network(Request::Register{read:[7;32],write_commitment:[6;32],admission:[9;32]},3).unwrap(),Response::Rejected));
    }
}
