//! Block 09 composition of the verified identity, journal and direct transport.
//! The host drives one instance on one task. A real TransactionalSession is a
//! prerequisite; no lab adapter, HTTP fallback or plaintext implementation.
use crate::{binding::{self,SignedBinding,VerifiedBinding}, messaging::{Action,Event,Incoming,Message,Messenger,TransactionalSession}, messaging_transport::{self,DirectRequests}, transport::{self,Behaviour,BehaviourEvent}, wire::TransportAck};
use libp2p::{PeerId,Swarm,Multiaddr,request_response::{Event as NetworkEvent,Message as NetworkMessage},swarm::SwarmEvent};
use spider_chain::{identity::{DeviceRole,names::NameMatch},light_node::{Checkpoint,FreshnessPolicy,LightNode}};
use std::collections::HashMap;
use futures::StreamExt;
const MAX_PEERS:usize=256;
type R<T>=Result<T,String>;

/// Host must atomically save checkpoints to locally trusted storage before
/// publishing them. A failure must leave the previous state intact.
pub trait CheckpointStore { fn persist(&mut self, checkpoint:&Checkpoint)->R<()>; }

pub struct Runtime<S:TransactionalSession,P:CheckpointStore> {
    node:LightNode, persist:P, snapshot:Option<Vec<u8>>, local:Option<VerifiedBinding>, local_pin:Option<(String,String,String)>,
    peers:HashMap<PeerId,VerifiedBinding>, swarm:Swarm<Behaviour>,
    messenger:Messenger, session:S, requests:DirectRequests,
}
impl<S:TransactionalSession,P:CheckpointStore> Runtime<S,P> {
    pub fn new(node:LightNode,persist:P,swarm:Swarm<Behaviour>,messenger:Messenger,session:S)->Self {
        Self{node,persist,snapshot:None,local:None,local_pin:None,peers:HashMap::new(),swarm,messenger,session,requests:DirectRequests::default()}
    }
    /// A new finalised checkpoint invalidates all device proof caches. Existing
    /// history remains local. No traffic resumes until bindings are reverified.
    pub fn update_chain(&mut self,evidence:&[Vec<u8>],snapshot:Vec<u8>,policy:FreshnessPolicy)->R<()> {
        let mut next=self.node.clone(); if !evidence.is_empty(){next.follow_batch(evidence)?;}
        next.require_recent(policy)?; next.verify_identity_snapshot(&snapshot)?;
        let checkpoint=next.checkpoint().ok_or("no checkpoint")?;
        self.persist.persist(checkpoint)?;
        if self.node.checkpoint()!=Some(checkpoint) { self.local=None;self.requests=DirectRequests::default(); }
        self.node=next;self.snapshot=Some(snapshot);Ok(())
    }
    fn snapshot(&self)->R<&[u8]>{self.snapshot.as_deref().ok_or("identity snapshot unavailable".into())}
    pub fn search(&self,prefix:&str,limit:usize,policy:FreshnessPolicy)->R<Vec<NameMatch>> {self.node.search_names(self.snapshot()?,prefix,limit,policy)}
    pub fn resolve(&self,name:&str,policy:FreshnessPolicy)->R<String>{let r=self.node.resolve_name(self.snapshot()?,name,policy)?.ok_or("name unavailable")?;if !r.is_active(){return Err("name retired".into())}Ok(r.identity_id)}
    pub fn install_local(&mut self,signed:&SignedBinding,expected:&str,role:DeviceRole,policy:FreshnessPolicy)->R<()> {
        let v=binding::verify(&self.node,self.snapshot()?,signed,expected,role,policy)?;
        if transport::peer_id(&v)?!=*self.swarm.local_peer_id(){return Err("local transport mismatch".into())}
        let pin=(v.binding().identity_id.clone(),v.binding().device_key.clone(),v.binding().signal_identity.clone());
        if self.local_pin.as_ref().is_some_and(|old|old!=&pin){return Err("local identity changed; recreate runtime".into())}
        self.local_pin=Some(pin);self.local=Some(v);Ok(())
    }
    /// Exact-name resolution is performed again here. An indexer or the UI may
    /// suggest a name, but cannot select a different identity or public key.
    pub fn install_named_peer(&mut self,name:&str,expected:&str,signed:&SignedBinding,role:DeviceRole,policy:FreshnessPolicy)->R<PeerId>{
        let actual=self.resolve(name,policy)?;if actual!=expected{return Err("name owner changed".into())}
        let v=binding::verify(&self.node,self.snapshot()?,signed,&actual,role,policy)?;
        let id=transport::peer_id(&v)?;
        if self.peers.len()>=MAX_PEERS&&!self.peers.contains_key(&id){return Err("peer limit".into())}
        if let Some(old)=self.peers.get(&id){if old.binding().identity_id!=v.binding().identity_id || old.binding().device_key!=v.binding().device_key || old.binding().signal_identity!=v.binding().signal_identity{return Err("peer binding changed; explicit rekey required".into())}}
        self.peers.insert(id,v);Ok(id)
    }
    fn endpoints(&self,peer:&PeerId,now:u64)->R<(VerifiedBinding,VerifiedBinding)>{
        let a=self.local.as_ref().ok_or("local proof missing")?;let b=self.peers.get(peer).ok_or("peer proof missing")?;
        if a.height()!=self.node.height()||b.height()!=self.node.height()||!a.usable_at(now)||!b.usable_at(now){return Err("expired proof".into())}Ok((a.clone(),b.clone()))
    }
    /// Standard/direct mode only. Do not use for a relay-only privacy policy.
    pub fn add_direct_address(&mut self,peer:PeerId,address:Multiaddr,now:u64)->R<()> {self.endpoints(&peer,now)?;transport::add_address(&mut self.swarm,peer,address);Ok(())}
    pub fn listen(&mut self,address:Multiaddr)->R<()> {self.swarm.listen_on(address).map(|_|()).map_err(|_|"listen failed".into())}
    pub async fn send(&mut self,peer:PeerId,action:Action,now:u64)->R<Event>{let (a,b)=self.endpoints(&peer,now)?;self.messenger.send(&self.session,&a,&b,now,action).await}
    pub async fn send_with_client_id(&mut self,peer:PeerId,action:Action,client_id:&str,now:u64)->R<Event>{let (a,b)=self.endpoints(&peer,now)?;self.messenger.send_with_client_id(&self.session,&a,&b,now,action,client_id).await}
    pub fn history(&self,peer:PeerId,now:u64,before:Option<u64>,limit:usize)->R<(Vec<Message>,Option<u64>)>{let(a,b)=self.endpoints(&peer,now)?;self.messenger.history(&a,&b,now,before,limit)}
    pub fn history_local(&self,handle:&str,before:Option<u64>,limit:usize)->R<(Vec<Message>,Option<u64>)>{self.messenger.history_local(handle,before,limit)}
    pub async fn mark_read(&mut self,peer:PeerId,target:&str,now:u64)->R<()> {let(a,b)=self.endpoints(&peer,now)?;self.messenger.mark_read(&self.session,&a,&b,now,target).await}
    pub async fn live_signal(&mut self,peer:PeerId,signal:crate::calls::Signal,now:u64)->R<()> {let(a,b)=self.endpoints(&peer,now)?;let frame=self.messenger.call_signal(&self.session,&a,&b,now,signal).await?;transport::send(&mut self.swarm,&b,now,frame)?;Ok(())}
    pub async fn activity(&mut self,peer:PeerId,action:Action,now:u64)->R<()> {let(a,b)=self.endpoints(&peer,now)?;let frame=self.messenger.activity(&self.session,&a,&b,now,action).await?;transport::send(&mut self.swarm,&b,now,frame)?;Ok(())}
    pub fn dispatch(&mut self,peer:PeerId,now:u64)->R<usize>{let(a,b)=self.endpoints(&peer,now)?;self.requests.dispatch(&mut self.swarm,&mut self.messenger,&a,&b,now)}
    /// Caller polls alongside timers and commands (select!). Obtain the trusted
    /// clock AFTER the event wakes, never reuse a pre-await freshness timestamp.
    pub async fn next_event(&mut self,clock:impl FnOnce()->u64)->R<Option<(PeerId,Incoming)>> {
        let event=self.swarm.select_next_some().await;let now=clock();
        match event {
            SwarmEvent::Behaviour(BehaviourEvent::Messages(NetworkEvent::Message{peer,message,..}))=>match message {
                NetworkMessage::Request{request,channel,..}=>{
                    let result=match self.endpoints(&peer,now){Ok((a,b))=>messaging_transport::incoming(&mut self.messenger,&self.session,&a,&b,now,*self.swarm.local_peer_id(),peer,&request).await,Err(e)=>Err(e)};
                    let accepted=result.is_ok();let _=self.swarm.behaviour_mut().messages.send_response(channel,TransportAck{accepted_for_processing:accepted});
                    result.map(|(incoming,_)|Some((peer,incoming)))
                },
                NetworkMessage::Response{request_id,response}=>{match self.endpoints(&peer,now){Ok((a,b))=>self.requests.response(&mut self.messenger,&a,&b,now,peer,request_id,response)?,Err(_)=>self.requests.failure(request_id)};Ok(None)}
            },
            SwarmEvent::Behaviour(BehaviourEvent::Messages(NetworkEvent::OutboundFailure{request_id,..}))=>{self.requests.failure(request_id);Ok(None)},
            _=>Ok(None)
        }
    }
}
