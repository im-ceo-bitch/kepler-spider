//! Block 07: independently authenticated, bounded attachment chunks. Manifest is
//! secret and MUST travel inside an authenticated E2EE message, never a relay index.
use crate::storage::Store;
use chacha20poly1305::{aead::{Aead,KeyInit,Payload},XChaCha20Poly1305,XNonce};
use rand_core::{OsRng,RngCore};
use serde::{Deserialize,Serialize};
use sha2::{Digest,Sha256};
use std::{fmt,io::{Read,Seek,SeekFrom,Write}};
use zeroize::{Zeroize,Zeroizing};
type R<T>=Result<T,String>;
pub const CHUNK_SIZE:usize=32*1024;
pub const MAX_BYTES:u64=256*1024*1024;
/// Pilot ABI limit; keep history and bridge memory bounded.
pub const PILOT_BYTES:usize=8*1024*1024;
/// A single export response stays below the fixed 4 MiB native ABI.
pub const EXPORT_PAGE_BYTES:usize=1024*1024;
const NS:&str="media-chunk-v1";
#[derive(Clone,Copy,Debug,Serialize,Deserialize,PartialEq,Eq)]
#[serde(rename_all="snake_case")]
pub enum MediaKind{Photo,Video,Document,Voice}
#[derive(Clone,Serialize,Deserialize,PartialEq,Eq)]
#[serde(deny_unknown_fields)]
pub struct Manifest{pub version:u8,pub id:[u8;16],pub kind:MediaKind,pub filename:String,pub mime:String,pub bytes:u64,pub sha256:[u8;32],key:[u8;32],pub read_cap:[u8;32]}
impl Drop for Manifest{fn drop(&mut self){self.key.zeroize();self.read_cap.zeroize();}}
impl fmt::Debug for Manifest{fn fmt(&self,f:&mut fmt::Formatter<'_>)->fmt::Result{f.debug_struct("Manifest").field("id",&hex::encode(self.id)).field("kind",&self.kind).field("bytes",&self.bytes).finish_non_exhaustive()}}
fn random<const N:usize>()->R<[u8;N]>{let mut b=[0;N];OsRng.try_fill_bytes(&mut b).map_err(|_|"randomness unavailable")?;Ok(b)}
impl Manifest{
 pub fn validate(&self)->R<()>{if self.version!=1||self.id==[0;16]||self.key==[0;32]||self.read_cap==[0;32]||self.bytes==0||self.bytes>MAX_BYTES||self.filename.is_empty()||self.filename.len()>255||self.filename=="."||self.filename==".."||self.filename.chars().any(|c|c.is_control()||matches!(c,'/'|'\\'|':'|'\u{202e}'))||self.mime.is_empty()||self.mime.len()>127||!self.mime.is_ascii()||!self.mime.contains('/')||self.mime.bytes().any(|b|b.is_ascii_control()||b.is_ascii_whitespace()){return Err("invalid attachment manifest".into())}Ok(())}
 pub fn from_reader(r:&mut (impl Read+Seek),kind:MediaKind,filename:String,mime:String)->R<Self>{r.seek(SeekFrom::Start(0)).map_err(|_|"seek failed")?;let mut buf=Zeroizing::new(vec![0;CHUNK_SIZE]);let mut h=Sha256::new();let mut bytes=0u64;loop{let n=r.read(&mut buf[..]).map_err(|_|"read failed")?;if n==0{break}bytes+=n as u64;if bytes>MAX_BYTES{return Err("attachment too large".into())}h.update(&buf[..n]);}r.seek(SeekFrom::Start(0)).map_err(|_|"seek failed")?;let m=Self{version:1,id:random()?,kind,filename,mime,bytes,sha256:h.finalize().into(),key:random()?,read_cap:random()?};m.validate()?;Ok(m)}
 pub fn chunks(&self)->u32{self.bytes.div_ceil(CHUNK_SIZE as u64) as u32}
 fn expected(&self,index:u32)->R<usize>{self.validate()?;if index>=self.chunks(){return Err("invalid chunk index".into())}Ok((self.bytes-index as u64*CHUNK_SIZE as u64).min(CHUNK_SIZE as u64) as usize)}
 fn aad(&self,index:u32)->R<Vec<u8>>{let n=self.expected(index)?;let mut a=b"SPYDER-MEDIA-CHUNK-V1\0".to_vec();a.extend(self.id);a.extend(self.bytes.to_be_bytes());a.extend(self.sha256);a.extend(index.to_be_bytes());a.extend((n as u32).to_be_bytes());Ok(a)}
 fn address(&self,index:u32)->String{format!("{}:{index}",hex::encode(self.id))}
 pub fn seal(&self,index:u32,plain:&[u8])->R<Vec<u8>>{let a=self.aad(index)?;if plain.len()!=self.expected(index)?{return Err("chunk length mismatch".into())}let n=random::<24>()?;let c=XChaCha20Poly1305::new_from_slice(&self.key).map_err(|_|"invalid key")?;let mut out=n.to_vec();out.extend(c.encrypt(XNonce::from_slice(&n),Payload{msg:plain,aad:&a}).map_err(|_|"seal failed")?);Ok(out)}
 pub fn open(&self,index:u32,wire:&[u8])->R<Zeroizing<Vec<u8>>>{let a=self.aad(index)?;if wire.len()!=self.expected(index)?+40{return Err("invalid chunk length".into())}let c=XChaCha20Poly1305::new_from_slice(&self.key).map_err(|_|"invalid key")?;Ok(Zeroizing::new(c.decrypt(XNonce::from_slice(&wire[..24]),Payload{msg:&wire[24..],aad:&a}).map_err(|_|"chunk authentication failed")?))}
 /// Source must be stable between manifest hashing and chunk encryption.
 pub fn seal_from(&self,r:&mut (impl Read+Seek),index:u32)->R<Vec<u8>>{let mut buf=Zeroizing::new(vec![0;self.expected(index)?]);r.seek(SeekFrom::Start(index as u64*CHUNK_SIZE as u64)).map_err(|_|"seek failed")?;r.read_exact(&mut buf[..]).map_err(|_|"source changed or read failed")?;self.seal(index,&buf)}
 /// Authenticate before durable write; identical/re-encrypted same plaintext is idempotent.
 pub fn accept(&self,store:&mut Store,index:u32,wire:&[u8])->R<()> {let plain=self.open(index,wire)?;let addr=self.address(index);if let Some(old)=store.get(NS,&addr)?{if self.open(index,&old)?.as_slice()!=plain.as_slice(){return Err("conflicting chunk".into())}return Ok(())}store.put_batch(&[(NS,&addr,wire)])}
 pub fn missing(&self,store:&Store,start:u32,limit:usize)->R<(Vec<u32>,Option<u32>)>{self.validate()?;if limit==0||limit>256||start>self.chunks(){return Err("invalid cursor".into())}let mut out=vec![];let mut i=start;let end=start.saturating_add(256).min(self.chunks());while i<end&&out.len()<limit{if store.get(NS,&self.address(i))?.is_none(){out.push(i);}i+=1;}Ok((out,if i<self.chunks(){Some(i)}else{None}))}

 /// Stage all pilot chunks and the retry manifest in one transaction. No partial
 /// media can become visible on successful staging. Caller supplies a scoped key.
 pub(crate) fn stage_pilot(&self,store:&mut Store,stage:&str,data:&[u8])->R<()> {
    let digest:[u8;32]=Sha256::digest(data).into();
    if data.is_empty()||data.len()>PILOT_BYTES||self.bytes!=data.len() as u64||self.sha256!=digest{return Err("invalid pilot attachment".into())}
    let mut chunks=Vec::new();for(index,plain)in data.chunks(CHUNK_SIZE).enumerate(){chunks.push((self.address(index as u32),self.seal(index as u32,plain)?));}
    let manifest=Zeroizing::new(serde_json::to_vec(self).map_err(|_|"manifest encoding")?);
    let mut rows:Vec<(&str,&str,&[u8])>=chunks.iter().map(|(id,wire)|(NS,id.as_str(),wire.as_slice())).collect();
    rows.push(("media-stage-v1",stage,manifest.as_slice()));store.put_media_batch(&rows)
 }
 /// Only ciphertext is served; caller must not log the capability. Authenticated
 /// transport and request quotas are required at the network boundary.
 pub fn fetch(&self,store:&Store,index:u32,cap:&[u8;32])->R<Option<Zeroizing<Vec<u8>>>>{self.expected(index)?;use subtle::ConstantTimeEq;if !bool::from(self.read_cap.ct_eq(cap)){return Err("access denied".into())}store.get(NS,&self.address(index))}
 /// Verify the full digest on every request. Keep only the requested page in a
 /// private buffer until verification succeeds, including chunks outside it.
 pub(crate) fn verified_export_page(&self, store: &Store, offset: usize) -> R<Zeroizing<Vec<u8>>> {
     self.validate()?;
     if self.bytes > PILOT_BYTES as u64 || offset >= self.bytes as usize
         || offset % EXPORT_PAGE_BYTES != 0
     {
         return Err("invalid export offset".into());
     }
     let end = (offset + EXPORT_PAGE_BYTES).min(self.bytes as usize);
     let mut page = Zeroizing::new(Vec::with_capacity(end - offset));
     self.verify_digest(store, Some((offset, end, &mut *page)))?;
     if page.len() != end - offset { return Err("incomplete export page".into()); }
     Ok(page)
 }

 fn verify_digest(&self, store: &Store, mut capture: Option<(usize, usize, &mut Vec<u8>)>) -> R<()> {
     let mut hash = Sha256::new();
     for index in 0..self.chunks() {
         let wire = store.get(NS, &self.address(index))?.ok_or("missing chunk")?;
         let plain = self.open(index, &wire)?;
         hash.update(plain.as_slice());
         if let Some((start, end, buffer)) = capture.as_mut() {
             let position = index as usize * CHUNK_SIZE;
             let lo = (*start).saturating_sub(position);
             let hi = (*end).saturating_sub(position).min(plain.len());
             if lo < hi { buffer.extend_from_slice(&plain[lo..hi]); }
         }
     }
     let actual: [u8; 32] = hash.finalize().into();
     if actual != self.sha256 { return Err("file digest mismatch".into()); }
     Ok(())
 }

 /// Larger streaming callers get no bytes before full verification.
 pub fn assemble(&self, store: &Store, out: &mut impl Write) -> R<()> {
     self.validate()?;
     self.verify_digest(store, None)?;
     for index in 0..self.chunks() {
         let wire = store.get(NS, &self.address(index))?.ok_or("missing chunk")?;
         out.write_all(&self.open(index, &wire)?[..]).map_err(|_| "output write failed")?;
     }
     Ok(())
 }
}

#[cfg(test)]
mod pilot_tests {
    use super::*;
    #[test]
    fn pages_match_source_and_recheck_data_outside_the_requested_page() {
        let mut data = vec![42; EXPORT_PAGE_BYTES + 17];
        data[EXPORT_PAGE_BYTES..].fill(11);
        let mut store = Store::open(std::path::Path::new(":memory:"), Zeroizing::new([3; 32])).unwrap();
        let manifest = Manifest::from_reader(
            &mut std::io::Cursor::new(&data), MediaKind::Document,
            "two-pages.bin".into(), "application/octet-stream".into(),
        ).unwrap();
        manifest.stage_pilot(&mut store, "two-pages", &data).unwrap();
        assert_eq!(manifest.verified_export_page(&store, 0).unwrap().as_slice(), &data[..EXPORT_PAGE_BYTES]);
        assert_eq!(manifest.verified_export_page(&store, EXPORT_PAGE_BYTES).unwrap().as_slice(), &data[EXPORT_PAGE_BYTES..]);
        for invalid in [1, EXPORT_PAGE_BYTES * 2, usize::MAX] {
            assert!(manifest.verified_export_page(&store, invalid).is_err());
        }
        // A valid individual chunk does not establish the complete file digest.
        let index = manifest.chunks() - 1;
        let different = manifest.seal(index, &[7; 17]).unwrap();
        store.put_batch(&[(NS, &manifest.address(index), &different)]).unwrap();
        assert!(manifest.verified_export_page(&store, 0).is_err());
    }
    #[test] fn stage_eight_mib_atomically_and_verify(){
        let data=vec![0xA5;PILOT_BYTES];
        let mut store=Store::open(std::path::Path::new(":memory:"),Zeroizing::new([3;32])).unwrap();
        let m=Manifest::from_reader(&mut std::io::Cursor::new(&data),MediaKind::Document,"large.bin".into(),"application/octet-stream".into()).unwrap();
        assert_eq!(m.chunks(),256);
        m.stage_pilot(&mut store,"large",&data).unwrap();
        assert_eq!(m.missing(&store,0,256).unwrap(),(vec![],None));
        let mut out=Vec::new();m.assemble(&store,&mut out).unwrap();assert_eq!(out,data);
        let mut failed=Store::open(std::path::Path::new(":memory:"),Zeroizing::new([3;32])).unwrap();
        assert!(m.stage_pilot(&mut failed,"",&data).is_err());
        assert_eq!(m.missing(&failed,0,256).unwrap().0.len(),256);
        let too_large=vec![0xA5;PILOT_BYTES+1];
        let larger=Manifest::from_reader(&mut std::io::Cursor::new(&too_large),MediaKind::Document,"oversized.bin".into(),"application/octet-stream".into()).unwrap();
        assert!(larger.stage_pilot(&mut failed,"oversized",&too_large).is_err());
    }
    #[test] fn stage_is_complete_and_sealed(){
        let data=vec![7u8;CHUNK_SIZE+1];let mut store=Store::open(std::path::Path::new(":memory:"),Zeroizing::new([3;32])).unwrap();
        let m=Manifest::from_reader(&mut std::io::Cursor::new(&data),MediaKind::Voice,"voice.m4a".into(),"audio/mp4".into()).unwrap();
        assert!(m.stage_pilot(&mut store,"scope",&data[..1]).is_err());assert!(store.get("media-stage-v1","scope").unwrap().is_none());
        m.stage_pilot(&mut store,"scope",&data).unwrap();assert!(m.missing(&store,0,32).unwrap().0.is_empty());
        let record=store.get("media-stage-v1","scope").unwrap().unwrap();let restored:Manifest=serde_json::from_slice(&record).unwrap();assert_eq!(m,restored);
        let mut out=Vec::new();restored.assemble(&store,&mut out).unwrap();assert_eq!(out,data);
    }
}
