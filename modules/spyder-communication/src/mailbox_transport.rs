//! Client primitives; host drives swarm, private capability provisioning, and
//! retry scheduling. No relay ACK is converted to Messenger::direct_ack.
use crate::{binding::VerifiedBinding,mailbox::{self,Digest32,Packet,Request,Response},messaging::{Incoming,Messenger,TransactionalSession},transport::Behaviour,wire::CipherFrame};
use libp2p::{request_response::{self,OutboundRequestId},PeerId,StreamProtocol,Swarm};
use std::collections::HashMap;
use std::time::Duration;
use zeroize::Zeroizing;
pub type BehaviourType=request_response::cbor::Behaviour<Request,Response>;
pub fn behaviour(support:request_response::ProtocolSupport)->BehaviourType{
    let codec=request_response::cbor::codec::Codec::default().set_request_size_maximum(512*1024).set_response_size_maximum(2*1024*1024);
    BehaviourType::with_codec(codec,[(StreamProtocol::new(mailbox::PROTOCOL),support)],request_response::Config::default().with_request_timeout(Duration::from_secs(15)).with_max_concurrent_streams(16))
}
/// One independent node per route. Capabilities never enter the public DHT.
pub struct WriteRoute{pub relay:PeerId,pub mailbox:Digest32,pub write:Zeroizing<Digest32>}
#[derive(Clone)]
pub struct ReadRoute{pub relay:PeerId,pub read:Zeroizing<Digest32>,pub conversation:String}
#[derive(Default)]
pub struct Uploads{pending:HashMap<OutboundRequestId,(PeerId,Digest32)>}
impl Uploads{
    /// Host invokes on the SAME durable Dispatch frame used for direct delivery.
    /// Up to three independently configured nodes; no plaintext or re-encryption.
    pub fn fanout(&mut self,swarm:&mut Swarm<Behaviour>,routes:&[WriteRoute],frame:&CipherFrame)->Result<usize,String>{frame.validate()?;if routes.is_empty()||routes.len()>3{return Err("invalid relay route count".into())}let mut n=0;let mut unique=std::collections::HashSet::new();for route in routes{if !unique.insert(route.relay){return Err("duplicate relay".into())}}
        for route in routes{if self.pending.len()>=32{break}let packet=mailbox::packet_id(&route.mailbox,frame);if self.pending.values().any(|(p,id)|*p==route.relay&&*id==packet){continue}let req=swarm.behaviour_mut().mailboxes.send_request(&route.relay,Request::Put{mailbox:route.mailbox,write:*route.write,frame:frame.clone()});self.pending.insert(req,(route.relay,packet));n+=1;}Ok(n)
    }
    /// True means only that the expected relay reported storage. It is not proof
    /// of retention, availability, or recipient delivery. Never clear outbox here.
    pub fn response(&mut self,remote:PeerId,id:OutboundRequestId,response:Response)->bool{let Some((peer,packet))=self.pending.remove(&id)else{return false};peer==remote&&matches!(response,Response::Stored{packet:p} if p==packet)}
    pub fn failure(&mut self,id:OutboundRequestId){self.pending.remove(&id);}
}
/// Call only on the authenticated, expected relay response corresponding to a
/// tracked Fetch request. Each read route is bound locally to one verified peer.
/// Signal authenticates ciphertext; relay is not an authority for sender identity.
/// Returns a Delete request ONLY after the local durable receive transaction.
pub async fn accept<S:TransactionalSession>(messenger:&mut Messenger,engine:&S,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64,route:&ReadRoute,remote:PeerId,packet:&Packet)->Result<(Incoming,Request),String>{
    if route.conversation!=Messenger::conversation_handle(local,peer,now)?||remote!=route.relay||mailbox::packet_id(&mailbox::mailbox_id(&route.read),&packet.frame)!=packet.id{return Err("relay packet context mismatch".into())}
    let incoming=messenger.receive(engine,local,peer,now,&packet.frame).await?;
    // Live call signals must not ring a device from a delayed mailbox.
    let incoming=if matches!(&incoming,Incoming::CallSignal{..}){Incoming::Ignored}else{incoming};
    Ok((incoming,Request::Delete{read:*route.read,packet:packet.id}))
}

/// At most one in-flight fetch per relay/mailbox. The scheduler calls on
/// reconnect and while foreground/active; no permanent global API dependency.
#[derive(Default)]
pub struct Fetches{pending:HashMap<OutboundRequestId,(PeerId,Digest32,String)>}
impl Fetches{
    pub(crate) fn context(&self,id:OutboundRequestId)->Option<(PeerId,Digest32,String)>{self.pending.get(&id).cloned()}

    pub fn fetch(&mut self,swarm:&mut Swarm<Behaviour>,route:&ReadRoute)->bool{
        let id=mailbox::mailbox_id(&route.read);if self.pending.len()>=32||self.pending.values().any(|(p,m,_)|*p==route.relay&&*m==id){return false}
        let request=swarm.behaviour_mut().mailboxes.send_request(&route.relay,Request::Fetch{read:*route.read,limit:mailbox::FETCH_LIMIT});self.pending.insert(request,(route.relay,id,route.conversation.clone()));true
    }
    pub fn response(&mut self,remote:PeerId,request:OutboundRequestId,route:&ReadRoute,response:Response)->Result<Vec<Packet>,String>{
        let Some((peer,id,scope))=self.pending.remove(&request)else{return Err("unexpected fetch response".into())};if peer!=remote||peer!=route.relay||id!=mailbox::mailbox_id(&route.read)||scope!=route.conversation{return Err("fetch context mismatch".into())}
        let Response::Packets{items}=response else{return Err("fetch rejected".into())};if items.len()>mailbox::FETCH_LIMIT as usize{return Err("oversized fetch response".into())}for p in &items{p.frame.validate()?;if mailbox::packet_id(&id,&p.frame)!=p.id{return Err("invalid packet id".into())}}Ok(items)
    }
    pub fn failure(&mut self,id:OutboundRequestId){self.pending.remove(&id);}
}
