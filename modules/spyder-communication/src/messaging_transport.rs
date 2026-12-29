//! Direct transport event adapter. Host owns the Swarm poll loop and refreshed
//! verified bindings. No central polling and no reliance on transport ACK for
//! E2EE delivery/read. Relay store-and-forward is a separate Block 06 adapter.
use crate::{binding::VerifiedBinding,messaging::{Incoming,Messenger,TransactionalSession},transport::{self,Behaviour},wire::{CipherFrame,TransportAck}};
use libp2p::{request_response::OutboundRequestId,PeerId,Swarm};
use std::collections::{HashMap,HashSet};
const MAX_INFLIGHT:usize=32;
const MAX_PER_PEER:usize=4;
#[derive(Default)]
pub struct DirectRequests {inflight:HashMap<OutboundRequestId,(PeerId,String,String)>}
impl DirectRequests {
    /// Drive on connect, new local event, retry deadline, or network wakeup.
    /// The host must remove request IDs on OutboundFailure; libp2p has timeouts.
    pub fn dispatch(&mut self,swarm:&mut Swarm<Behaviour>,messenger:&mut Messenger,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64)->Result<usize,String>{
        self.dispatch_with_relays(swarm,messenger,local,peer,now,true,None)
    }
    /// One durable due() pass; direct and optional mailbox routes receive the
    /// same ciphertext. Host chooses routes by reachability and privacy policy.
    pub fn dispatch_with_relays(&mut self,swarm:&mut Swarm<Behaviour>,messenger:&mut Messenger,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64,allow_direct:bool,mut relays:Option<(&mut crate::mailbox_transport::Uploads,&[crate::mailbox_transport::WriteRoute])>)->Result<usize,String>{
        let own=transport::peer_id(local)?;let remote=transport::peer_id(peer)?;
        if own!=*swarm.local_peer_id(){return Err("local transport identity mismatch".into())}
        if !allow_direct&&relays.is_none(){return Err("no allowed transport".into())}
        let scope=Messenger::conversation_handle(local,peer,now)?;
        let outstanding:HashSet<String>=self.inflight.values().filter(|(p,c,_)|p==&remote&&c==&scope).map(|(_,_,id)|id.clone()).collect();
        let per_peer=self.inflight.values().filter(|(p,_,_)|p==&remote).count();
        let capacity=if allow_direct{MAX_INFLIGHT.saturating_sub(self.inflight.len()).min(MAX_PER_PEER.saturating_sub(per_peer))}else{MAX_PER_PEER};
        if capacity==0{return Ok(0)}
        let pending=messenger.due_excluding(local,peer,now,capacity,&outstanding)?;let mut n=0;
        for d in pending {
            // First attempt uses the live route. Only an ended prior attempt
            // (or a restart with uncertain outcome) permits mailbox fallback.
            // A mailbox error must not block an otherwise available live route.
            if now < d.created_ms.saturating_add(crate::mailbox::TTL_MS) && (!allow_direct || (d.attempt>1 && !d.direct_accepted)) {
                if let Some((uploads,routes))=relays.as_mut(){
                    let result=uploads.fanout(swarm,routes,&d.frame);
                    if !allow_direct {n+=result?;continue}
                }
            }
            if !allow_direct{continue}
            let req=transport::send(swarm,peer,now,d.frame)?;
            self.inflight.insert(req,(remote,scope.clone(),d.event_id));n+=1;
        }
        Ok(n)
    }
    /// Only the response authenticated by the expected peer and matched to a
    /// direct request may clear a receipt queue entry. No relay ACK here.
    pub fn response(&mut self,messenger:&mut Messenger,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64,remote:PeerId,request:OutboundRequestId,ack:TransportAck)->Result<(),String>{
        self.accept_response(messenger, local, peer, now, remote, request, ack).map(|_| ())
    }

    /// Only a successful, tracked response can release capacity immediately.
    /// Activity, stale responses and negative ACKs must not trigger a retry loop.
    pub(crate) fn accept_response(
        &mut self, messenger: &mut Messenger, local: &VerifiedBinding, peer: &VerifiedBinding,
        now: u64, remote: PeerId, request: OutboundRequestId, ack: TransportAck,
    ) -> Result<bool, String> {
        let Some((expected, scope, event)) = self.inflight.remove(&request) else {
            return Ok(false);
        };
        if expected != remote || remote != transport::peer_id(peer)?
            || scope != Messenger::conversation_handle(local, peer, now)?
        {
            return Err("response context mismatch".into());
        }
        if !ack.accepted_for_processing { return Ok(false); }
        messenger.direct_ack(local, peer, now, &event)?;
        Ok(true)
    }
    pub fn failure(&mut self,request:OutboundRequestId){self.inflight.remove(&request);}
    pub fn in_flight(&self)->usize{self.inflight.len()}
}
/// Host should send response only AFTER this returns, using the response
/// channel corresponding to the same authenticated peer. On Err it may reject
/// the transport request without revealing the crypto error to the network.
pub async fn incoming<S:TransactionalSession>(messenger:&mut Messenger,engine:&S,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64,own:PeerId,remote:PeerId,frame:&CipherFrame)->Result<(Incoming,TransportAck),String>{
    if own!=transport::peer_id(local)?{return Err("local transport identity mismatch".into())}
    transport::authorize_inbound(remote,peer,now,frame)?;
    let result=messenger.receive(engine,local,peer,now,frame).await?;
    Ok((result,TransportAck{accepted_for_processing:true}))
}
