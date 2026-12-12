//! Direct authenticated chunk pull. No media keys in requests. The read token
//! is confidential and may only travel inside the secure libp2p connection.
//! Offline blob caching is a separate gate; Block 06 stores small IM frames only.
use crate::{binding::VerifiedBinding,media::{Manifest,CHUNK_SIZE},storage::Store,transport::{self,Behaviour}};
use libp2p::{request_response::{self,OutboundRequestId},PeerId,StreamProtocol,Swarm};
use serde::{Serialize,Deserialize};
use std::{collections::HashMap,time::Duration};
use zeroize::Zeroize;
const PROTOCOL:&str="/spyder/media/1.0.0";
#[derive(Clone,Serialize,Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Request{pub object:[u8;16],pub index:u32,pub capability:[u8;32]}
// libp2p requires Debug for request-response events. Never print tokens,
// object identifiers or chunk metadata, including in alternate formatting.
impl std::fmt::Debug for Request {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("MediaRequest([REDACTED])")
    }
}
impl Drop for Request{fn drop(&mut self){self.capability.zeroize();}}
#[derive(Clone,Debug,Serialize,Deserialize)]
#[serde(tag="status",rename_all="snake_case",deny_unknown_fields)]
pub enum Response{Chunk{object:[u8;16],index:u32,body:Vec<u8>},Unavailable}
pub type BehaviourType=request_response::cbor::Behaviour<Request,Response>;
pub fn behaviour()->BehaviourType{let codec=request_response::cbor::codec::Codec::default().set_request_size_maximum(1024).set_response_size_maximum(128*1024);BehaviourType::with_codec(codec,[(StreamProtocol::new(PROTOCOL),request_response::ProtocolSupport::Full)],request_response::Config::default().with_request_timeout(Duration::from_secs(20)).with_max_concurrent_streams(16))}
/// Caller resolves the manifest from the authorized conversation, verifies
/// current membership/contact policy, quotas and ownership before calling.
pub fn serve(store:&Store,manifest:&Manifest,remote:PeerId,requester:&VerifiedBinding,now:u64,req:&Request)->Response{if !requester.usable_at(now)||transport::peer_id(requester).ok()!=Some(remote)||req.object!=manifest.id{return Response::Unavailable}match manifest.fetch(store,req.index,&req.capability){Ok(Some(body))=>Response::Chunk{object:req.object,index:req.index,body:body.to_vec()},_=>Response::Unavailable}}
#[derive(Default)]pub struct Downloads{pending:HashMap<OutboundRequestId,(PeerId,[u8;16],u32)>}
impl Downloads{
 pub(crate) fn is_pending(&self,peer:PeerId,object:[u8;16],index:u32)->bool{self.pending.values().any(|v|*v==(peer,object,index))}
 pub fn request(&mut self,swarm:&mut Swarm<Behaviour>,source:&VerifiedBinding,now:u64,manifest:&Manifest,index:u32)->Result<OutboundRequestId,String>{manifest.validate()?;if !source.usable_at(now)||index>=manifest.chunks()||self.pending.len()>=16{return Err("media request disallowed".into())}let peer=transport::peer_id(source)?;if self.pending.values().any(|v|*v==(peer,manifest.id,index)){return Err("chunk already requested".into())}let id=swarm.behaviour_mut().media.send_request(&peer,Request{object:manifest.id,index,capability:manifest.read_cap});self.pending.insert(id,(peer,manifest.id,index));Ok(id)}
 pub fn response(&mut self,store:&mut Store,manifest:&Manifest,remote:PeerId,id:OutboundRequestId,response:Response)->Result<u32,String>{let (peer,object,index)=self.pending.remove(&id).ok_or("unexpected chunk response")?;if remote!=peer||object!=manifest.id{return Err("chunk response context mismatch".into())}match response{Response::Chunk{object:o,index:i,body} if o==object&&i==index&&body.len()<=CHUNK_SIZE+40=>{manifest.accept(store,index,&body)?;Ok(index)},_=>Err("chunk unavailable or invalid".into())}}
 pub fn failure(&mut self,id:OutboundRequestId){self.pending.remove(&id);}
}

#[cfg(test)]
mod request_debug_tests {
    use super::*;

    #[test]
    fn debug_redacts_all_media_request_fields() {
        let request = Request { object: [27; 16], index: 31, capability: [29; 32] };
        assert_eq!(format!("{:?}", request), "MediaRequest([REDACTED])");
        assert_eq!(format!("{:#?}", request), "MediaRequest([REDACTED])");
    }
}
