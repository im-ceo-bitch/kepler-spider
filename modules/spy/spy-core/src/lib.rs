//! SPY experimental v1 container. No networking, wallet or filesystem dependency.
use argon2::{Algorithm, Argon2, Params, Version};
use chacha20poly1305::{aead::{Aead, Payload}, KeyInit, XChaCha20Poly1305};
use hpke::{aead::ChaCha20Poly1305 as HpkeAead, kdf::HkdfSha256, kem::X25519HkdfSha256, Deserializable, Serializable, Kem, OpModeR, OpModeS};
use rand_core::{OsRng, RngCore};
use std::collections::HashSet;
use zeroize::Zeroizing;

pub mod ffi;
pub const MAX_PLAIN: usize = 64 * 1024 * 1024;
pub const MAX_FILE: usize = MAX_PLAIN + 148;
const MAGIC: &[u8; 8] = b"SPY\0\r\n\x1a\n";
const WRAP: &[u8] = b"SPY1/key-wrap\0";
const PAYLOAD: &[u8] = b"SPY1/payload\0";
const HPKE_INFO: &[u8] = b"SPY1/identity-hpke\0";
type K = X25519HkdfSha256;
#[derive(Debug, PartialEq, Eq, Clone, Copy)]
#[repr(i32)]
pub enum Error { Format = 1, Authentication = 2, Random = 3, Internal = 4, Unsupported = 5, Busy = 6 }
pub type Result<T> = std::result::Result<T, Error>;
fn random<const N: usize>() -> Result<[u8;N]> { let mut b = [0;N]; OsRng.try_fill_bytes(&mut b).map_err(|_|Error::Random)?; Ok(b) }
fn aad(domain: &[u8], header: &[u8]) -> Vec<u8> { [domain, header].concat() }
fn seal_aead(key: &[u8], nonce: &[u8], clear: &[u8], ad: &[u8]) -> Result<Vec<u8>> {
    let cipher = XChaCha20Poly1305::new_from_slice(key).map_err(|_| Error::Internal)?;
    cipher.encrypt(chacha20poly1305::XNonce::from_slice(nonce), Payload { msg: clear, aad: ad }).map_err(|_| Error::Internal)
}
fn open_aead(key: &[u8], nonce: &[u8], enc: &[u8], ad: &[u8]) -> Result<Zeroizing<Vec<u8>>> {
    let cipher = XChaCha20Poly1305::new_from_slice(key).map_err(|_| Error::Internal)?;
    cipher.decrypt(chacha20poly1305::XNonce::from_slice(nonce), Payload { msg: enc, aad: ad }).map(Zeroizing::new).map_err(|_| Error::Authentication)
}
fn derive(password: &[u8], salt: &[u8]) -> Result<Zeroizing<[u8;32]>> {
    if password.is_empty() || password.len()>1024 || std::str::from_utf8(password).is_err() { return Err(Error::Format); }
    let p = Params::new(65536, 3, 4, Some(32)).map_err(|_|Error::Internal)?;
    let mut key = Zeroizing::new([0u8;32]);
    Argon2::new(Algorithm::Argon2id, Version::V0x13, p).hash_password_into(password,salt,&mut *key).map_err(|_| Error::Internal)?;
    Ok(key)
}
#[derive(Debug, PartialEq, Eq)]
pub struct Entry<'a> { pub name: &'a str, pub media_type: &'a str, pub data: &'a [u8] }
fn metadata(name: &str, mime: &str) -> bool {
    if name.is_empty() || name.len()>255 || matches!(name,"."|"..") || name.chars().any(|c| c.is_control() || matches!(c,'/'|'\\'|':')) { return false; }
    if !(3..=127).contains(&mime.len()) { return false; }
    let Some((a,b)) = mime.split_once('/') else { return false; };
    let valid = |s: &str| !s.is_empty() && s.bytes().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || b"!#$&^_.+-".contains(&c));
    valid(a) && valid(b)
}
fn take<'a>(bytes: &'a [u8], pos: &mut usize, n: usize) -> Result<&'a [u8]> {
    let end = pos.checked_add(n).ok_or(Error::Format)?;
    let s = bytes.get(*pos..end).ok_or(Error::Format)?; *pos=end; Ok(s)
}
fn u16_at(b: &[u8]) -> u16 { u16::from_be_bytes([b[0],b[1]]) }
fn u64_at(b: &[u8]) -> u64 { let mut a=[0;8]; a.copy_from_slice(b); u64::from_be_bytes(a) }
pub fn decode_entries(clear: &[u8]) -> Result<Vec<Entry<'_>>> {
    if !(18..=MAX_PLAIN).contains(&clear.len()) { return Err(Error::Format); }
    let count=u16_at(&clear[..2]) as usize;
    if !(1..=128).contains(&count) { return Err(Error::Format); }
    let mut pos=2; let mut entries=Vec::with_capacity(count); let mut names=HashSet::new();
    for _ in 0..count {
        let h=take(clear,&mut pos,12)?;
        let n=u16_at(&h[..2]) as usize; let m=u16_at(&h[2..4]) as usize;
        let d=usize::try_from(u64_at(&h[4..])).map_err(|_|Error::Format)?;
        let name=std::str::from_utf8(take(clear,&mut pos,n)?).map_err(|_|Error::Format)?;
        let media_type=std::str::from_utf8(take(clear,&mut pos,m)?).map_err(|_|Error::Format)?;
        if !metadata(name,media_type) || !names.insert(name) { return Err(Error::Format); }
        entries.push(Entry { name, media_type, data:take(clear,&mut pos,d)? });
    }
    if pos!=clear.len() { return Err(Error::Format); } Ok(entries)
}
pub fn encode_entries(entries: &[Entry<'_>]) -> Result<Zeroizing<Vec<u8>>> {
    if !(1..=128).contains(&entries.len()) { return Err(Error::Format); }
    let mut total=2usize; let mut names=HashSet::new();
    for e in entries {
        if !metadata(e.name,e.media_type) || !names.insert(e.name) { return Err(Error::Format); }
        total=total.checked_add(12+e.name.len()+e.media_type.len()).and_then(|n|n.checked_add(e.data.len())).ok_or(Error::Format)?;
        if total>MAX_PLAIN { return Err(Error::Format); }
    }
    let mut out=Zeroizing::new(Vec::with_capacity(total)); out.extend_from_slice(&(entries.len() as u16).to_be_bytes());
    for e in entries { out.extend_from_slice(&(e.name.len() as u16).to_be_bytes()); out.extend_from_slice(&(e.media_type.len() as u16).to_be_bytes()); out.extend_from_slice(&(e.data.len() as u64).to_be_bytes()); out.extend_from_slice(e.name.as_bytes()); out.extend_from_slice(e.media_type.as_bytes()); out.extend_from_slice(e.data); } Ok(out)
}
fn prefix(clear: &[u8], profile: u8, nonce: &[u8;24]) -> Result<Vec<u8>> {
    decode_entries(clear)?;
    let mut h=Vec::with_capacity(132); h.extend_from_slice(MAGIC); h.extend_from_slice(&1u16.to_be_bytes()); h.extend_from_slice(&[profile,1]); h.extend_from_slice(&((clear.len()+16) as u64).to_be_bytes()); h.extend_from_slice(nonce); Ok(h)
}
/// Profile 1: 132-byte header. Profile 2: 124-byte header. Both bounded before KDF.
pub fn inspect(blob: &[u8]) -> Result<u8> {
    if blob.len()<44 || blob.len()>MAX_FILE || &blob[..8]!=MAGIC { return Err(Error::Format); }
    if u16_at(&blob[8..10])!=1 || blob[11]!=1 { return Err(Error::Unsupported); }
    let profile=blob[10]; let h=match profile {1=>132,2=>124,_=>return Err(Error::Unsupported)};
    if blob.len()<h+34 || u64_at(&blob[12..20])!=(blob.len()-h) as u64 || blob.len()-h-16>MAX_PLAIN { return Err(Error::Format); } Ok(profile)
}
fn finish(mut header: Vec<u8>, key: &[u8], clear: &[u8]) -> Result<Vec<u8>> {
    let enc=seal_aead(key,&header[20..44],clear,&aad(PAYLOAD,&header))?; header.extend_from_slice(&enc); Ok(header)
}
pub fn seal_password(clear: &[u8], password: &[u8]) -> Result<Vec<u8>> {
    let cek=Zeroizing::new(random::<32>()?); let salt=random::<16>()?; let wn=random::<24>()?; let pn=random::<24>()?;
    seal_password_with(clear,password,&cek,&salt,&wn,&pn)
}
fn seal_password_with(clear: &[u8], password: &[u8], cek: &[u8;32], salt: &[u8;16], wn: &[u8;24], pn: &[u8;24]) -> Result<Vec<u8>> {
    let mut h=prefix(clear,1,pn)?; h.extend_from_slice(salt); h.extend_from_slice(wn);
    let kek=derive(password,salt)?; let wrapped=seal_aead(&*kek,wn,cek,&aad(WRAP,&h))?; h.extend_from_slice(&wrapped); finish(h,cek,clear)
}
pub fn open_password(blob: &[u8], password: &[u8]) -> Result<Zeroizing<Vec<u8>>> {
    if inspect(blob)?!=1 { return Err(Error::Unsupported); }
    let kek=derive(password,&blob[44..60])?;
    let cek=open_aead(&*kek,&blob[60..84],&blob[84..132],&aad(WRAP,&blob[..84]))?;
    let clear=open_aead(&cek,&blob[20..44],&blob[132..],&aad(PAYLOAD,&blob[..132]))?; decode_entries(&clear)?; Ok(clear)
}
/// Recipient key is externally verified/pinned. Base mode does not authenticate sender.
pub fn seal_identity(clear: &[u8], public: &[u8]) -> Result<Vec<u8>> {
    let pk=<K as Kem>::PublicKey::from_bytes(public).map_err(|_|Error::Format)?;
    let cek=Zeroizing::new(random::<32>()?); let mut h=prefix(clear,2,&random::<24>()?)?;
    let (enc,mut ctx)=hpke::setup_sender::<HpkeAead,HkdfSha256,K,_>(&OpModeS::Base,&pk,HPKE_INFO,&mut OsRng).map_err(|_|Error::Authentication)?;
    h.extend_from_slice(&enc.to_bytes());
    let wrapped=ctx.seal(&*cek,&aad(WRAP,&h)).map_err(|_|Error::Internal)?; h.extend_from_slice(&wrapped); finish(h,&*cek,clear)
}
pub fn open_identity(blob: &[u8], private: &[u8]) -> Result<Zeroizing<Vec<u8>>> {
    if inspect(blob)?!=2 { return Err(Error::Unsupported); }
    let sk=<K as Kem>::PrivateKey::from_bytes(private).map_err(|_|Error::Format)?;
    let enc=<K as Kem>::EncappedKey::from_bytes(&blob[44..76]).map_err(|_|Error::Format)?;
    let mut ctx=hpke::setup_receiver::<HpkeAead,HkdfSha256,K>(&OpModeR::Base,&sk,&enc,HPKE_INFO).map_err(|_|Error::Authentication)?;
    let cek=Zeroizing::new(ctx.open(&blob[76..124],&aad(WRAP,&blob[..76])).map_err(|_|Error::Authentication)?);
    let clear=open_aead(&cek,&blob[20..44],&blob[124..],&aad(PAYLOAD,&blob[..124]))?; decode_entries(&clear)?; Ok(clear)
}
pub fn generate_identity() -> (Zeroizing<Vec<u8>>, Vec<u8>) {
    let (sk,pk)=K::gen_keypair(&mut OsRng); (Zeroizing::new(sk.to_bytes().to_vec()),pk.to_bytes().to_vec())
}
#[cfg(test)]
mod deterministic_test {
    use super::*;
    #[test] fn exact_foundation_bytes() {
        let file=include_bytes!("../../fixtures/password-v1.spy");
        let pw="SPY fixture only — not a secret 🔐".as_bytes();
        let clear=open_password(file,pw).unwrap();
        let cek=std::array::from_fn(|i|i as u8);
        let salt=std::array::from_fn(|i|32+i as u8);
        let wn=std::array::from_fn(|i|48+i as u8);
        let pn=std::array::from_fn(|i|72+i as u8);
        assert_eq!(seal_password_with(&clear,pw,&cek,&salt,&wn,&pn).unwrap().as_slice(),file);
    }
}
