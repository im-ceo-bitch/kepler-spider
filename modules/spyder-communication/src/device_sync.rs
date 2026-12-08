//! Block 07: explicit trusted-device history transfer. Separate from ratchet
//! state, wallet keys and recovery secrets. Host must provision a dedicated
//! random sync key via an authenticated E2EE enrollment channel; no key derivation
//! from public IDs and no reuse of wallet keys. Imported archive is read-only.
use crate::{binding::VerifiedBinding,messaging::Message,storage::Store};
use chacha20poly1305::{aead::{Aead,KeyInit,Payload},XChaCha20Poly1305,XNonce};
use rand_core::{OsRng,RngCore};
use serde::{Deserialize,Serialize};
use sha2::{Digest,Sha256};
use zeroize::Zeroizing;
type R<T>=Result<T,String>;
const NS:&str="device-sync-v1";
const MAX_PAGE:usize=384*1024;
fn hash(b:&[u8])->String{hex::encode(Sha256::digest(b))}
fn hex32(s:&str)->bool{s.len()==64&&s.bytes().all(|b|b.is_ascii_digit()||(b'a'..=b'f').contains(&b))}
#[derive(Clone,Serialize,Deserialize)]
#[serde(deny_unknown_fields)]
pub struct HistoryPage{pub conversation:String,pub messages:Vec<Message>}
impl HistoryPage{fn validate(&self)->R<()>{if !hex32(&self.conversation)||self.messages.is_empty()||self.messages.len()>24{return Err("invalid history page".into())}let mut seen=std::collections::BTreeSet::new();for m in &self.messages{if m.id.len()!=32||!m.id.bytes().all(|b|b.is_ascii_digit()||(b'a'..=b'f').contains(&b))||!seen.insert(&m.id)||m.text.len()>16*1024||m.hidden{return Err("invalid history entry".into())}if let Some(a)=&m.attachment{a.validate()?;}}Ok(())}}
#[derive(Clone,Serialize,Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Packet{pub version:u8,pub sequence:u64,pub ciphertext:Vec<u8>}
fn context(from:&VerifiedBinding,to:&VerifiedBinding,now:u64)->R<Vec<u8>>{let a=from.binding();let b=to.binding();if !from.usable_at(now)||!to.usable_at(now)||a.identity_id!=b.identity_id||a.chain_id!=b.chain_id||a.genesis_hash!=b.genesis_hash||a.device_key==b.device_key{return Err("not distinct trusted devices of same ID".into())}let mut out=b"SPYDER-DEVICE-SYNC-V1\0".to_vec();for v in [&a.chain_id,&a.genesis_hash,&a.identity_id,&a.device_key,&b.device_key,&a.signal_identity,&b.signal_identity]{out.extend((v.len() as u16).to_be_bytes());out.extend(v.as_bytes());}Ok(out)}
fn counter(store:&Store,id:&str)->R<u64>{match store.get(NS,id)?{None=>Ok(0),Some(b)=>Ok(u64::from_be_bytes(b.as_slice().try_into().map_err(|_|"invalid counter")?))}}
fn aad(ctx:&[u8],seq:u64)->Vec<u8>{let mut a=ctx.to_vec();a.extend(seq.to_be_bytes());a}
fn cipher(key:&[u8;32])->R<XChaCha20Poly1305>{if *key==[0;32]{return Err("invalid sync key".into())}XChaCha20Poly1305::new_from_slice(key).map_err(|_|"invalid sync key".into())}
/// Single writer; commit ciphertext and sequence before releasing to transport.
/// A retry reads `pending` and sends the same ciphertext. One in-flight page per pair.
pub fn prepare(store:&mut Store,from:&VerifiedBinding,to:&VerifiedBinding,now:u64,key:&Zeroizing<[u8;32]>,page:&HistoryPage)->R<Packet>{page.validate()?;let ctx=context(from,to,now)?;let scope=hash(&ctx);let count=format!("out:{scope}");let pending=format!("pending:{scope}");if store.get(NS,&pending)?.is_some_and(|b|!b.is_empty()){return Err("sync page pending".into())}let sequence=counter(store,&count)?.checked_add(1).ok_or("sequence exhausted")?;let plain=Zeroizing::new(serde_json::to_vec(page).map_err(|_|"page encode")?);if plain.len()>MAX_PAGE{return Err("page too large".into())}let mut nonce=[0;24];OsRng.try_fill_bytes(&mut nonce).map_err(|_|"randomness unavailable")?;let mut ciphertext=nonce.to_vec();ciphertext.extend(cipher(key)?.encrypt(XNonce::from_slice(&nonce),Payload{msg:&plain,aad:&aad(&ctx,sequence)}).map_err(|_|"sync seal failed")?);let p=Packet{version:1,sequence,ciphertext};let raw=serde_json::to_vec(&p).map_err(|_|"packet encode")?;if raw.len()>2*1024*1024{return Err("encoded packet too large".into())}store.put_batch(&[(NS,&count,&sequence.to_be_bytes()),(NS,&pending,&raw)])?;Ok(p)}
pub fn pending(store:&Store,from:&VerifiedBinding,to:&VerifiedBinding,now:u64)->R<Option<Packet>>{let scope=hash(&context(from,to,now)?);let v=store.get(NS,&format!("pending:{scope}"))?;v.filter(|b|!b.is_empty()).map(|b|serde_json::from_slice(&b).map_err(|_|"invalid pending packet".into())).transpose()}
/// Call only on a durable authenticated destination acknowledgement over the
/// established device channel. A relay/network ACK cannot call this method.
pub fn acknowledge(store:&mut Store,from:&VerifiedBinding,to:&VerifiedBinding,now:u64,seq:u64)->R<()>{let scope=hash(&context(from,to,now)?);if pending(store,from,to,now)?.is_some_and(|p|p.sequence==seq){store.put_batch(&[(NS,&format!("pending:{scope}"),&[])])?;Ok(())}else{Err("unknown sync acknowledgement".into())}}
#[derive(Debug,PartialEq,Eq)]pub enum Import{Stored,Duplicate}
/// Authenticate before testing replay. Store archive page, digest and counter
/// atomically. No imported entry enters live ratchet/outbox or payment state.
pub fn receive(store:&mut Store,from:&VerifiedBinding,to:&VerifiedBinding,now:u64,key:&Zeroizing<[u8;32]>,p:&Packet)->R<Import>{let ctx=context(from,to,now)?;if p.version!=1||p.sequence==0||p.ciphertext.len()<40||p.ciphertext.len()>MAX_PAGE+40{return Err("invalid sync packet".into())}let plain=Zeroizing::new(cipher(key)?.decrypt(XNonce::from_slice(&p.ciphertext[..24]),Payload{msg:&p.ciphertext[24..],aad:&aad(&ctx,p.sequence)}).map_err(|_|"sync authentication failed")?);let page:HistoryPage=serde_json::from_slice(&plain).map_err(|_|"invalid history page")?;page.validate()?;let scope=hash(&ctx);let count=format!("in:{scope}");let entry=format!("archive:{scope}:{}",p.sequence);let digest=format!("digest:{scope}:{}",p.sequence);let last=counter(store,&count)?;let d=Sha256::digest(&plain[..]);if p.sequence<=last{return if store.get(NS,&digest)?.is_some_and(|v|v.as_slice()==&d[..]){Ok(Import::Duplicate)}else{Err("conflicting replay".into())}}if last.checked_add(1)!=Some(p.sequence){return Err("sync sequence gap".into())}store.put_batch(&[(NS,&count,&p.sequence.to_be_bytes()),(NS,&entry,&plain),(NS,&digest,&d[..])])?;Ok(Import::Stored)}
pub fn archived_page(store:&Store,from:&VerifiedBinding,to:&VerifiedBinding,now:u64,seq:u64)->R<Option<HistoryPage>>{let scope=hash(&context(from,to,now)?);store.get(NS,&format!("archive:{scope}:{seq}"))?.map(|v|serde_json::from_slice(&v).map_err(|_|"invalid archive page".into())).transpose()}
