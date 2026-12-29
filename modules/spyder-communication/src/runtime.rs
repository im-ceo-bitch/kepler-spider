//! Block 09 composition of the verified identity, journal and direct transport.
//! The host drives one instance on one task. A real TransactionalSession is a
//! prerequisite; no lab adapter, HTTP fallback or plaintext implementation.
#[cfg(feature="signal-lab")]
pub(crate) mod requests;
mod routes;
use std::time::Instant;
use libp2p::{core::ConnectedPoint, swarm::ConnectionId};

pub(crate) enum PrekeyStart {
    Sent(libp2p::request_response::OutboundRequestId),
    Dialing(ConnectionId),
}

use crate::{binding::{self,SignedBinding,VerifiedBinding}, messaging::{Action,Event,Incoming,Message,Messenger,TransactionalSession}, messaging_transport::{self,DirectRequests}, transport::{self,Behaviour,BehaviourEvent}, wire::TransportAck};
use libp2p::{PeerId,Swarm,Multiaddr,request_response::{Event as NetworkEvent,Message as NetworkMessage},swarm::SwarmEvent};
use spider_chain::{identity::{DeviceRole,names::NameMatch},light_node::{Checkpoint,FreshnessPolicy,LightNode}};
use std::collections::{HashMap,HashSet,VecDeque};
use crate::{mailbox,mailbox_transport::{self,ReadRoute,WriteRoute,Uploads,Fetches}};
struct MailboxRoutes {
    read: Vec<ReadRoute>,
    write: Vec<WriteRoute>,
    addresses: Vec<(PeerId, Multiaddr)>,
}
impl MailboxRoutes {
    fn refresh(&self, swarm: &mut Swarm<Behaviour>) {
        for (relay, address) in &self.addresses {
            transport::add_address(swarm, *relay, address.clone());
        }
    }

    fn uses(&self, relay: PeerId) -> bool {
        self.read.iter().any(|r| r.relay==relay) || self.write.iter().any(|r| r.relay==relay)
    }
}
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
    mailboxes:HashMap<PeerId,MailboxRoutes>,uploads:Uploads,fetches:Fetches,
    incoming:VecDeque<(PeerId,Incoming)>,
    restored_mailboxes:HashSet<PeerId>,
    direct_network: crate::direct_network::DirectNetwork,
    contacts: routes::Routes,
    direct_hints: HashMap<PeerId, Vec<Multiaddr>>,
    media_downloads:crate::media_transport::Downloads,
    media_pending:HashMap<libp2p::request_response::OutboundRequestId,(PeerId,String)>,
}
impl<S:TransactionalSession,P:CheckpointStore> Runtime<S,P> {
    pub fn new(node:LightNode,persist:P,swarm:Swarm<Behaviour>,messenger:Messenger,session:S)->Self {
        Self{node,persist,snapshot:None,local:None,local_pin:None,peers:HashMap::new(),swarm,messenger,session,requests:DirectRequests::default(),mailboxes:HashMap::new(),uploads:Uploads::default(),fetches:Fetches::default(),incoming:VecDeque::new(),restored_mailboxes:HashSet::new(),direct_network:Default::default(),direct_hints:HashMap::new(),contacts:Default::default(),media_downloads:Default::default(),media_pending:HashMap::new()}
    }
    pub fn configure_direct_network(&mut self, addresses:&[String])->R<()> {
        self.direct_network = crate::direct_network::DirectNetwork::new(addresses, *self.swarm.local_peer_id())?;
        self.contacts.reset_path();
        self.direct_network.maintain(&mut self.swarm);
        Ok(())
    }
    pub fn maintain_direct_network(&mut self) { self.direct_network.maintain(&mut self.swarm); }
    pub(crate) fn check_network_owner(&self, policy: FreshnessPolicy) -> R<()> {
        self.node.require_recent(policy)?;
        self.local.as_ref()
            .filter(|b| b.height() == self.node.height() && b.usable_at(policy.now_ms))
            .map(|_| ()).ok_or_else(|| "local proof missing".into())
    }

    /// Only authenticated bindings can cause a dispatch. No peer ID, address
    /// or packet is taken from the OS network hint.
    pub(crate) fn network_reconnected(&mut self) {
        self.contacts.reconnected(&mut self.swarm);
        self.direct_network.reconnected(&mut self.swarm);
        self.fetches.reconnected();
    }

    #[cfg(feature="signal-lab")]
    pub(crate) fn wake_mailboxes(&mut self) {
        self.fetches.reconnected();
    }

    pub(crate) fn wake_pending(&mut self, peer: PeerId, now: u64) -> R<()> {
        let (a,b) = self.endpoints(&peer, now)?;
        self.messenger.network_reconnected(&a, &b, now)
    }

    /// Invalidate only transient authority. A retained transport connection,
    /// request ID or mailbox capability must never act as a new proof. Keep
    /// the durable journal and its key pins intact for authorized re-entry.
    pub(crate) fn invalidate_authority(&mut self) {
        self.local = None;
        let mut disconnect: HashSet<_> = self.peers.keys().copied().collect();
        for routes in self.mailboxes.values() {
            disconnect.extend(routes.read.iter().map(|r| r.relay));
            disconnect.extend(routes.write.iter().map(|r| r.relay));
        }
        for id in disconnect { let _ = self.swarm.disconnect_peer_id(id); }
        self.peers.clear();
        self.mailboxes.clear();
        self.restored_mailboxes.clear();
        self.direct_hints.clear();
        self.contacts = Default::default();
        self.requests = DirectRequests::default();
        self.uploads = Uploads::default();
        self.fetches = Fetches::default();
        self.incoming.clear();
        self.media_pending.clear();
        self.media_downloads = Default::default();
    }

    /// A new finalised checkpoint invalidates all device proof caches. Existing
    /// history remains local. No traffic resumes until bindings are reverified.
    pub fn update_chain(&mut self,evidence:&[Vec<u8>],snapshot:Vec<u8>,policy:FreshnessPolicy)->R<()> {
        let mut next=self.node.clone(); if !evidence.is_empty(){next.follow_batch(evidence)?;}
        next.require_recent(policy)?; next.verify_identity_snapshot(&snapshot)?;
        let checkpoint=next.checkpoint().ok_or("no checkpoint")?;
        self.persist.persist(checkpoint)?;
        if self.node.checkpoint() != Some(checkpoint) { self.invalidate_authority(); }
        self.node=next;self.snapshot=Some(snapshot);Ok(())
    }
    /// Keep a running wallet only when *every* endpoint independently passes
    /// the new checkpoint. An invalid proof never touches the current state.
    /// A valid revocation must advance durable state even if no route survives.
    #[cfg(feature="signal-lab")]
    pub(crate) fn refresh_chain(&mut self, evidence: &[Vec<u8>], snapshot: Vec<u8>,
                                policy: FreshnessPolicy) -> R<bool> {
        let mut next = self.node.clone();
        if !evidence.is_empty() { next.follow_batch(evidence)?; }
        let verify = binding::wallet_batch(&next, &snapshot, policy)?;
        self.persist.persist(next.checkpoint().ok_or("no checkpoint")?)?;
        // No actor suspension or network dispatch during staging/installation.
        let retained = self.reverify_wallet(verify, policy);
        self.node = next;
        self.snapshot = Some(snapshot);
        match retained {
            Ok((local, peers)) => {
                self.local = Some(local);
                self.peers = peers;
                Ok(true)
            }
            Err(_) => {
                self.invalidate_authority();
                Ok(false)
            }
        }
    }

    #[cfg(feature="signal-lab")]
    fn reverify_wallet(&mut self, verify: impl Fn(&str, &SignedBinding) -> R<VerifiedBinding>,
                       policy: FreshnessPolicy) -> R<(VerifiedBinding, HashMap<PeerId, VerifiedBinding>)> {
        self.check_network_owner(policy)?;
        let previous = self.node.verify_identity_snapshot(self.snapshot()?)?;
        let height = self.node.height();
        let renew = |old: &VerifiedBinding, peer: PeerId| -> R<VerifiedBinding> {
            if old.height() != height || !old.usable_at(policy.now_ms) {
                return Err("inactive endpoint".into());
            }
            // Names come from the previously authenticated registry, never a
            // caller or directory. The new registry must resolve that exact
            // active name to the same identity as the signed device binding.
            let name = previous.active_name(&old.binding().identity_id)
                .map_err(|e| e.to_string())?.ok_or("missing active name")?;
            let current = verify(&name, old.signed())?;
            if current.binding() != old.binding() || transport::peer_id(&current)? != peer {
                return Err("endpoint changed".into());
            }
            Ok(current)
        };
        let local = renew(self.local.as_ref().ok_or("local proof missing")?, *self.swarm.local_peer_id())?;
        let b = local.binding();
        if !self.local_pin.as_ref().is_some_and(|(id, device, signal)|
            id == &b.identity_id && device == &b.device_key && signal == &b.signal_identity) {
            return Err("local pin mismatch".into());
        }
        self.messenger.verify_owner(&local)?;
        let mut peers = HashMap::with_capacity(self.peers.len());
        for (&peer, old) in &self.peers {
            let current = renew(old, peer)?;
            self.messenger.verify_contact(&local, &current, policy.now_ms)?;
            peers.insert(peer, current);
        }
        Ok((local, peers))
    }

    /// Verify and persist a bounded intermediate batch without trusting a snapshot.
    /// Invalidate all active proofs until the exact final snapshot is verified.
    /// This allows first sync from genesis without accepting stale identity data.
    pub fn follow_chain(&mut self,evidence:&[Vec<u8>],policy:FreshnessPolicy)->R<u64> {
        let mut next=self.node.clone();next.follow_batch(evidence)?;
        let checkpoint=next.checkpoint().ok_or("no checkpoint")?;
        if checkpoint.timestamp_ms>policy.now_ms.saturating_add(policy.max_future_ms){return Err("future checkpoint".into())}
        self.persist.persist(checkpoint)?;
        let height=checkpoint.height;
        self.invalidate_authority();
        self.snapshot = None;
        self.node=next;Ok(height)
    }
    pub fn chain_height(&self)->u64{self.node.height()}
    fn snapshot(&self)->R<&[u8]>{self.snapshot.as_deref().ok_or("identity snapshot unavailable".into())}
    pub fn search(&self,prefix:&str,limit:usize,policy:FreshnessPolicy)->R<Vec<NameMatch>> {self.node.search_names(self.snapshot()?,prefix,limit,policy)}
    pub fn active_name(&self,identity:&str,policy:FreshnessPolicy)->R<String>{self.node.active_name(self.snapshot()?,identity,policy)?.ok_or("public name not registered".into())}
    pub fn resolve(&self,name:&str,policy:FreshnessPolicy)->R<String>{let r=self.node.resolve_name(self.snapshot()?,name,policy)?.ok_or("name unavailable")?;if !r.is_active(){return Err("name retired".into())}Ok(r.identity_id)}
    pub fn install_local(&mut self,signed:&SignedBinding,expected:&str,role:DeviceRole,policy:FreshnessPolicy)->R<()> {
        let v=binding::verify(&self.node,self.snapshot()?,signed,expected,role,policy)?;
        if transport::peer_id(&v)?!=*self.swarm.local_peer_id(){return Err("local transport mismatch".into())}
        let pin=(v.binding().identity_id.clone(),v.binding().device_key.clone(),v.binding().signal_identity.clone());
        if self.local_pin.as_ref().is_some_and(|old|old!=&pin){return Err("local identity changed; recreate runtime".into())}
        self.messenger.verify_owner(&v)?;
        self.local_pin=Some(pin);self.local=Some(v);Ok(())
    }
    /// Exact-name resolution is performed again here. An indexer or the UI may
    /// suggest a name, but cannot select a different identity or public key.
    pub fn install_named_peer(&mut self,name:&str,expected:&str,signed:&SignedBinding,role:DeviceRole,policy:FreshnessPolicy)->R<PeerId>{
        let actual=self.resolve(name,policy)?;if actual!=expected{return Err("name owner changed".into())}
        let v=binding::verify(&self.node,self.snapshot()?,signed,&actual,role,policy)?;
        let peer = self.cache_verified_peer(v, policy.now_ms)?;
        // A fresh directory lookup supplies the current set of hints.
        self.direct_hints.remove(&peer);
        self.contacts.forget(peer);
        Ok(peer)
    }
    fn cache_verified_peer(&mut self, v: VerifiedBinding, now: u64) -> R<PeerId> {
        let local = self.local.as_ref().ok_or("local proof missing")?;
        if local.height() != self.node.height() || v.height() != self.node.height() {
            return Err("stale enrollment".into());
        }
        let id=transport::peer_id(&v)?;
        if self.peers.len()>=MAX_PEERS&&!self.peers.contains_key(&id){return Err("peer limit".into())}
        if let Some(old)=self.peers.get(&id){if old.binding().identity_id!=v.binding().identity_id || old.binding().device_key!=v.binding().device_key || old.binding().signal_identity!=v.binding().signal_identity{return Err("peer binding changed; explicit rekey required".into())}}
        // Covers explicit directory lookup, inbound prekeys and recovery of
        // a previously sealed request. Never publish an uncommitted pin.
        self.messenger.verify_contact(local, &v, now)?;
        self.peers.insert(id,v);
        self.direct_network.add_peer_routes(&mut self.swarm,id);
        Ok(id)
    }
    /// Verify the signed directory binding and authenticated network peer BEFORE caching it.
    pub(crate) fn install_prekey_request(&mut self,remote:PeerId,name:&str,signed:&SignedBinding,policy:FreshnessPolicy)->R<()> {
        let actual=self.resolve(name,policy)?;
        let v=binding::verify(&self.node,self.snapshot()?,signed,&actual,DeviceRole::Wallet,policy)?;
        let local=self.local.as_ref().ok_or("local proof missing")?;
        if !local.usable_at(policy.now_ms)||local.height()!=self.node.height()||local.binding().identity_id==actual||transport::peer_id(&v)?!=remote{return Err("prekey requester mismatch".into())}
        self.cache_verified_peer(v, policy.now_ms)?;Ok(())
    }
    pub(crate) fn prekey_cooling(&self, peer: PeerId) -> bool {
        !self.swarm.is_connected(&peer) && self.contacts.cooling(peer, Instant::now())
    }
    pub(crate) fn replacing_dial(&self, id: ConnectionId) -> Option<PeerId> {
        self.contacts.replacing(id)
    }
    pub(crate) fn request_prekey(&mut self,peer:PeerId,request:crate::prekey::Request,now:u64)->R<PrekeyStart>{
        let (a,b) = self.endpoints(&peer,now)?;
        if self.messenger.preferences(&a,&b,now)?.blocked { return Err("blocked contact".into()); }
        if !self.swarm.is_connected(&peer) {
            return self.start_contact(peer, false).map(PrekeyStart::Dialing);
        }
        Ok(PrekeyStart::Sent(self.swarm.behaviour_mut().prekeys.send_request(&peer,request)))
    }
    pub(crate) fn reply_prekey(&mut self,channel:libp2p::request_response::ResponseChannel<crate::prekey::Response>,reply:crate::prekey::Response){let _=self.swarm.behaviour_mut().prekeys.send_response(channel,reply);}
    fn endpoints(&self,peer:&PeerId,now:u64)->R<(VerifiedBinding,VerifiedBinding)>{
        let a=self.local.as_ref().ok_or("local proof missing")?;let b=self.peers.get(peer).ok_or("peer proof missing")?;
        if a.height()!=self.node.height()||b.height()!=self.node.height()||!a.usable_at(now)||!b.usable_at(now){return Err("expired proof".into())}Ok((a.clone(),b.clone()))
    }
    /// Standard/direct mode only. Do not use for a relay-only privacy policy.
    pub fn add_direct_address(&mut self,peer:PeerId,address:Multiaddr,now:u64)->R<()> {self.endpoints(&peer,now)?;
        let address=self.direct_network.checked_contact_route(address,peer)?;
        let hints = self.direct_hints.entry(peer).or_default();
        if !hints.contains(&address) {
            if hints.len() >= 16 { return Err("direct hint limit".into()); }
            hints.push(address.clone());
            self.contacts.hint_added(&mut self.swarm, peer, &address);
        }
        transport::add_address(&mut self.swarm,peer,address);Ok(())}

    /// Start at most one bounded race per contact. The actual message or
    /// prekey request is sent only on an authenticated, established stream.
    fn start_contact(&mut self, peer: PeerId, mailbox: bool) -> R<ConnectionId> {
        let hints = self.direct_hints.get(&peer).map(Vec::as_slice).unwrap_or_default();
        let circuits = self.direct_network.ranked_relay_routes(peer);
        self.contacts.start(&mut self.swarm, peer, hints, circuits, mailbox).map_err(String::from)
    }
    pub fn listen(&mut self,address:Multiaddr)->R<()> {self.swarm.listen_on(address).map(|_|()).map_err(|_|"listen failed".into())}
    pub async fn send(&mut self,peer:PeerId,action:Action,now:u64)->R<Event>{let (a,b)=self.endpoints(&peer,now)?;self.messenger.send(&self.session,&a,&b,now,action).await}
    pub(crate) async fn send_independent_text(&mut self, peer: PeerId, action: Action, client_id: &str, now: u64) -> R<Event> {
        let (a, b) = self.endpoints(&peer, now)?;
        self.messenger.send_independent_text(&self.session, &a, &b, now, action, client_id).await
    }
    pub async fn send_with_client_id(&mut self,peer:PeerId,action:Action,client_id:&str,now:u64)->R<Event>{let (a,b)=self.endpoints(&peer,now)?;self.messenger.send_with_client_id(&self.session,&a,&b,now,action,client_id).await}
    pub async fn send_attachment(&mut self,peer:PeerId,client_id:&str,kind:crate::media::MediaKind,filename:String,mime:String,data:&[u8],caption:Option<String>,now:u64)->R<Event>{
        let(a,b)=self.endpoints(&peer,now)?;
        if caption.as_ref().is_some_and(|s|s.trim().is_empty()||s.len()>16*1024){return Err("invalid caption".into())}
        let manifest=self.messenger.stage_attachment(&a,&b,now,client_id,kind,filename,mime,data)?;
        self.messenger.send_with_client_id(&self.session,&a,&b,now,Action::Attachment{manifest,caption,reply_to:None},client_id).await
    }
    /// Explicit bounded pull. The host repeats after progress or timeout; no blind background loop.
    pub fn fetch_attachment(&mut self,peer:PeerId,id:&str,now:u64)->R<(usize,bool)>{
        let(a,b)=self.endpoints(&peer,now)?;let manifest=self.messenger.attachment(&a,&b,now,id,false)?;
        let missing=self.messenger.attachment_missing(&manifest)?;if missing.is_empty(){return Ok((0,false))}
        // Bounded parallel pull: four chunks per file and sixteen globally.
        let active=self.media_pending.values().filter(|(p,m)|*p==peer&&m==id).count();
        let slots=4usize.saturating_sub(active).min(16usize.saturating_sub(self.media_pending.len()));
        let indices:Vec<_>=missing.iter().copied().filter(|i|!self.media_downloads.is_pending(peer,manifest.id,*i)).take(slots).collect();
        for index in indices {
            let request=self.media_downloads.request(&mut self.swarm,&b,now,&manifest,index)?;
            self.media_pending.insert(request,(peer,id.into()));
        }
        Ok((missing.len(),true))
    }
    pub fn export_attachment(&self,peer:PeerId,id:&str,outgoing:bool,now:u64)->R<(crate::media::Manifest,zeroize::Zeroizing<Vec<u8>>)> {
        let(a,b)=self.endpoints(&peer,now)?;let manifest=self.messenger.attachment(&a,&b,now,id,outgoing)?;
        let bytes=self.messenger.export_attachment(&manifest)?;Ok((manifest,bytes))
    }
    pub(crate) fn export_attachment_page(&self, peer: PeerId, id: &str, outgoing: bool, now: u64, offset: usize)
        -> R<(crate::media::Manifest, zeroize::Zeroizing<Vec<u8>>)>
    {
        let (local, remote) = self.endpoints(&peer, now)?;
        let manifest = self.messenger.attachment(&local, &remote, now, id, outgoing)?;
        let page = self.messenger.export_attachment_page(&manifest, offset)?;
        Ok((manifest, page))
    }
    pub fn history(&self,peer:PeerId,now:u64,before:Option<u64>,limit:usize)->R<(Vec<Message>,Option<u64>)>{let(a,b)=self.endpoints(&peer,now)?;self.messenger.history(&a,&b,now,before,limit)}
    pub fn conversation_handle(&self,peer:PeerId,now:u64)->R<String>{let(a,b)=self.endpoints(&peer,now)?;Messenger::conversation_handle(&a,&b,now)}
    #[cfg(all(feature = "transport", feature = "signal-lab"))]
    pub(crate) fn history_sequence(&self) -> u64 {
        self.messenger.history_sequence()
    }
    pub(crate) fn history_version(&self, handle:&str)->u64 {self.messenger.history_version(handle)}
    pub fn history_local(&self,handle:&str,before:Option<u64>,limit:usize)->R<(Vec<Message>,Option<u64>)>{self.messenger.history_local(handle,before,limit)}
    pub fn composer_draft(&mut self, peer: PeerId, now: u64, handle: &str, action: Action,
        client_id: &str, check_only: bool,
    ) -> R<(crate::messaging::LocalChatState, Option<String>)> {
        let (a, b) = self.endpoints(&peer, now)?;
        self.messenger.composer_draft(&a, &b, now, handle, action, client_id, check_only)
    }
    pub fn local_chat_state(&self,handle:&str)->R<crate::messaging::LocalChatState>{self.messenger.local_chat_state(handle)}
    pub fn local_preferences(&self,handle:&str)->R<crate::messaging::Preferences>{self.messenger.local_preferences(handle)}
    pub fn change_local_chat(&mut self,handle:&str,change:crate::messaging::LocalChatChange)->R<crate::messaging::LocalChatState>{self.messenger.change_local_chat(handle,change)}
    pub fn hide_local(&mut self,handle:&str,id:&str)->R<()>{self.messenger.hide_local(handle,id)}
    pub async fn mark_read(&mut self,peer:PeerId,target:&str,now:u64)->R<()> {let(a,b)=self.endpoints(&peer,now)?;self.messenger.mark_read(&self.session,&a,&b,now,target).await}
    /// Only currently verified endpoints can authorize call control or expose caller identity.
    pub(crate) fn call_context(&self,peer:PeerId,now:u64)->R<([u8;32],String)>{let(a,b)=self.endpoints(&peer,now)?;if self.messenger.preferences(&a,&b,now)?.blocked{return Err("blocked contact".into())}Ok((crate::calls::scope(&a,&b,now)?,b.binding().identity_id.clone()))}
    pub async fn live_signal(&mut self,peer:PeerId,signal:crate::calls::Signal,now:u64)->R<()> {let(a,b)=self.endpoints(&peer,now)?;let frame=self.messenger.call_signal(&self.session,&a,&b,now,signal).await?;transport::send(&mut self.swarm,&b,now,frame)?;Ok(())}
    pub async fn activity(&mut self,peer:PeerId,action:Action,now:u64)->R<()> {let(a,b)=self.endpoints(&peer,now)?;let frame=self.messenger.activity(&self.session,&a,&b,now,action).await?;transport::send(&mut self.swarm,&b,now,frame)?;Ok(())}
    /// Standard mode only. Host provisions the independent mailbox leases and
    /// privately exchanges capabilities over an authenticated channel. Never
    /// publish these tokens in the DHT. This API does not claim relay-only privacy.
    pub fn configure_mailboxes(&mut self,peer:PeerId,read:Vec<ReadRoute>,write:Vec<WriteRoute>,now:u64)->R<()> {
        let(a,b)=self.endpoints(&peer,now)?;
        let scope=Messenger::conversation_handle(&a,&b,now)?;
        self.validate_mailboxes(peer,&read,&write,&scope)?;
        self.mailboxes.insert(peer,MailboxRoutes{read,write,addresses:Vec::new()});self.restored_mailboxes.insert(peer);Ok(())
    }
    fn validate_mailboxes(&self,peer:PeerId,read:&[ReadRoute],write:&[WriteRoute],scope:&str)->R<()> {
        if read.len()>3||write.len()>3{return Err("too many mailbox routes".into())}
        let mut distinct=HashSet::new();
        for route in read{if route.conversation!=scope||route.read.iter().all(|v|*v==0)||!distinct.insert(route.relay){return Err("invalid read route".into())}}
        distinct.clear();for route in write{if route.write.iter().all(|v|*v==0)||route.mailbox.iter().all(|v|*v==0)||!distinct.insert(route.relay){return Err("invalid write route".into())}}
        if self.mailboxes.len()>=MAX_PEERS&&!self.mailboxes.contains_key(&peer){return Err("mailbox peer limit".into())}
        // Never allow the same read capability to be associated with two peers.
        for (other,routes) in &self.mailboxes{if other!=&peer&&read.iter().any(|r|routes.read.iter().any(|s|r.relay==s.relay&&mailbox::mailbox_id(&r.read)==mailbox::mailbox_id(&s.read))){return Err("mailbox capability already assigned".into())}}
        Ok(())
    }
    /// Import a complete private plan atomically to encrypted local storage.
    /// A successful import is not evidence of node registration or availability.
    pub fn import_mailbox_plan(&mut self,peer:PeerId,record:mailbox_transport::RouteRecord,now:u64)->R<()> {
        let(a,b)=self.endpoints(&peer,now)?;let scope=Messenger::conversation_handle(&a,&b,now)?;
        let(read,write,addresses)=record.decode_routes(*self.swarm.local_peer_id(),peer,&scope)?;
        if addresses.iter().any(|(id,_)|id==self.swarm.local_peer_id()){return Err("self mailbox relay".into())}
        self.validate_mailboxes(peer,&read,&write,&scope)?;
        let bytes=zeroize::Zeroizing::new(serde_json::to_vec(&record).map_err(|_|"mailbox plan serialization")?);
        self.messenger.save_mailbox_routes(&a,&b,now,&bytes)?;
        let routes = MailboxRoutes{read,write,addresses};
        routes.refresh(&mut self.swarm);
        self.mailboxes.insert(peer,routes);
        self.restored_mailboxes.insert(peer);Ok(())
    }
    fn restore_mailbox_plan(&mut self,peer:PeerId,now:u64)->R<()> {
        if self.restored_mailboxes.contains(&peer){return Ok(())}
        let(a,b)=self.endpoints(&peer,now)?;let scope=Messenger::conversation_handle(&a,&b,now)?;
        if let Some(bytes)=self.messenger.mailbox_routes(&a,&b,now)?{
            let record:mailbox_transport::RouteRecord=serde_json::from_slice(&bytes).map_err(|_|"invalid saved mailbox plan")?;
            let(read,write,addresses)=record.decode_routes(*self.swarm.local_peer_id(),peer,&scope)?;
            if addresses.iter().any(|(id,_)|id==self.swarm.local_peer_id()){return Err("self mailbox relay".into())}
            self.validate_mailboxes(peer,&read,&write,&scope)?;
            let routes = MailboxRoutes{read,write,addresses};
            routes.refresh(&mut self.swarm);
            self.mailboxes.insert(peer,routes);
        }
        self.restored_mailboxes.insert(peer);Ok(())
    }
    /// Relays are authenticated by PeerId; their network addresses are hints.
    pub fn add_mailbox_address(&mut self,relay:PeerId,address:Multiaddr)->R<()> {
        let address=crate::direct_network::checked_peer_address(address,relay)?;
        let mut known=false;
        for routes in self.mailboxes.values_mut().filter(|routes| routes.uses(relay)) {
            known=true;
            routes.addresses.retain(|(id,_)| *id!=relay);
            routes.addresses.push((relay,address.clone()));
        }
        if !known { return Err("unknown mailbox relay".into()); }
        transport::add_address(&mut self.swarm,relay,address);Ok(())
    }
    /// Host drives on wakeup/reconnect/timer, at bounded cadence. No global API.
    pub fn fetch_mailboxes(&mut self,peer:PeerId,now:u64)->R<usize>{
        let (a, b) = self.endpoints(&peer, now)?;
        // No encrypted preference read every two seconds for idle contacts.
        // Check privacy again at dispatch and after any in-flight response.
        if self.restored_mailboxes.contains(&peer) &&
            !self.mailboxes.get(&peer).is_some_and(|r| r.read.iter().any(|route| self.fetches.due(route))) {
            return Ok(0);
        }
        if self.messenger.preferences(&a,&b,now)?.blocked { return Ok(0); }
        self.restore_mailbox_plan(peer,now)?;
        let mut n=0;
        if let Some(routes)=self.mailboxes.get(&peer){
            for route in &routes.read {if self.fetches.fetch(&mut self.swarm,route){n+=1}}
            if n>0 {routes.refresh(&mut self.swarm);}
        }
        Ok(n)
    }
    pub fn dispatch(&mut self, peer: PeerId, now: u64) -> R<usize> {
        let (a, b) = self.endpoints(&peer, now)?;
        self.restore_mailbox_plan(peer, now)?;
        let live = self.swarm.is_connected(&peer);
        if !live {
            // No probing idle contacts. The durable queue stays untouched
            // during a dial so that cancellation and privacy changes win.
            if !self.messenger.needs_connection(&a, &b, now)? { return Ok(0); }
            let mailbox = self.mailboxes.get(&peer).is_some_and(|r| !r.write.is_empty());
            if !self.contacts.cooling(peer, Instant::now()) && self.start_contact(peer, mailbox).is_ok() {
                return Ok(0);
            }
            if !mailbox { return Ok(0); }
            // No approved route or no slot for a new dial. The encrypted
            // mailbox is already configured and need not wait for a retry.
        }
        self.dispatch_ready(peer, &a, &b, now, live)
    }

    fn dispatch_ready(&mut self, peer: PeerId, a: &VerifiedBinding, b: &VerifiedBinding,
                      now: u64, live: bool) -> R<usize> {
        if let Some(routes) = self.mailboxes.get(&peer).filter(|r| !r.write.is_empty()) {
            let count = self.requests.dispatch_with_relays(&mut self.swarm, &mut self.messenger,
                a, b, now, live, Some((&mut self.uploads, &routes.write)))?;
            if count > 0 { routes.refresh(&mut self.swarm); }
            Ok(count)
        } else if live {
            self.requests.dispatch(&mut self.swarm, &mut self.messenger, a, b, now)
        } else { Ok(0) }
    }

    fn dial_fallback(&mut self, peer: PeerId, now: u64) -> R<()> {
        if self.swarm.is_connected(&peer) { return Ok(()); }
        let (a, b) = self.endpoints(&peer, now)?;
        self.dispatch_ready(peer, &a, &b, now, false).map(|_| ())
    }

    fn live_fallback(&mut self, peer: PeerId, scope: &str, event: &str, now: u64) -> R<()> {
        let (a, b) = self.endpoints(&peer, now)?;
        let Some(routes) = self.mailboxes.get(&peer).filter(|r| !r.write.is_empty()) else { return Ok(()) };
        if let Some(frame) = self.messenger.mailbox_copy(&a, &b, now, scope, event)? {
            if self.uploads.fanout(&mut self.swarm, &routes.write, &frame)? > 0 {
                routes.refresh(&mut self.swarm);
            }
        }
        Ok(())
    }

    pub(crate) fn network_deadline(&self) -> Option<Instant> {
        [self.direct_network.next_maintenance(), self.contacts.next_mailbox(),
         self.requests.next_mailbox()].into_iter().flatten().min()
    }

    pub(crate) fn drive_network_deadlines(&mut self, now: u64) {
        let monotonic = Instant::now();
        if self.direct_network.next_maintenance().is_some_and(|t| t <= monotonic) {
            self.maintain_direct_network();
        }
        // Consume the deadline before I/O. On any error the durable outbox
        // remains authoritative. Yield between small batches on the host.
        for _ in 0..4 {
            if let Some((peer, scope, event)) = self.requests.take_mailbox(monotonic) {
                let _ = self.live_fallback(peer, &scope, &event, now);
            } else if let Some(peer) = self.contacts.take_mailbox(monotonic) {
                let _ = self.dial_fallback(peer, now);
            } else { break; }
        }
    }
    /// Caller polls alongside timers and commands (select!). Obtain the trusted
    /// clock AFTER the event wakes, never reuse a pre-await freshness timestamp.
    pub async fn next_event(&mut self,clock:impl FnOnce()->u64)->R<Option<(PeerId,Incoming)>> {
        if let Some(event)=self.incoming.pop_front(){return Ok(Some(event))}
        let deadline = self.network_deadline();
        tokio::select! {
            _ = async {
                if let Some(when) = deadline { tokio::time::sleep_until(when.into()).await; }
            }, if deadline.is_some() => {
                self.drive_network_deadlines(clock());
                Ok(None)
            },
            event = self.poll_network() => self.process_network(event, clock()).await,
        }
    }
    /// Only polling is cancellable; process a selected event to completion.
    pub(crate) async fn poll_network(&mut self)->SwarmEvent<BehaviourEvent>{self.swarm.select_next_some().await}
    pub(crate) fn take_incoming(&mut self)->Option<(PeerId,Incoming)>{self.incoming.pop_front()}
    pub(crate) async fn process_network(&mut self,event:SwarmEvent<BehaviourEvent>,now:u64)->R<Option<(PeerId,Incoming)>>{
        match event {
            SwarmEvent::ConnectionEstablished{peer_id,num_established,connection_id,endpoint,concurrent_dial_errors,..}=>{
                let winner = match &endpoint {
                    ConnectedPoint::Dialer { address, .. } => Some(address),
                    _ => None,
                };
                let mailbox_at = self.contacts.connected(peer_id, connection_id, winner,
                    concurrent_dial_errors.into_iter().flatten().map(|(addr, _)| addr));
                if !endpoint.is_relayed() { self.direct_network.connected(&mut self.swarm,peer_id,connection_id); }
                // Only first authenticated connection to a known, currently
                // verified peer wakes its journal; extra circuits do not.
                if num_established.get()==1 {
                    if let Ok((a,b))=self.endpoints(&peer_id,now){
                        self.messenger.network_reconnected(&a,&b,now)?;
                        self.dispatch(peer_id,now)?;
                        if let Some(until) = mailbox_at {
                            self.requests.cap_mailbox_deadline(peer_id, until);
                        }
                    }
                }
                Ok(None)
            },
            SwarmEvent::OutgoingConnectionError { connection_id, error, .. } => {
                self.direct_network.dial_failed(connection_id);
                if let Some((peer, prior)) = self.contacts.take_replacement(connection_id) {
                    self.dispatch(peer, now)?;
                    if let Some(until) = prior { self.contacts.cap_mailbox(peer, until); }
                } else if let Some(peer) = self.contacts.failed(connection_id, error) {
                    self.dial_fallback(peer, now)?;
                }
                Ok(None)
            }
            SwarmEvent::ConnectionClosed{peer_id,connection_id,..}=>{
                self.direct_network.disconnected(&mut self.swarm,peer_id,connection_id);Ok(None)
            },
            SwarmEvent::Behaviour(BehaviourEvent::Relay(libp2p::relay::client::Event::ReservationReqAccepted{relay_peer_id,..}))=>{
                self.direct_network.reservation_ready(&mut self.swarm,relay_peer_id);Ok(None)
            },
            SwarmEvent::ListenerClosed{listener_id,..}=>{self.direct_network.closed(listener_id);Ok(None)},
            SwarmEvent::Behaviour(BehaviourEvent::Messages(NetworkEvent::Message{peer,message,..}))=>match message {
                NetworkMessage::Request{request,channel,..}=>{
                    let result=match self.endpoints(&peer,now){Ok((a,b))=>messaging_transport::incoming(&mut self.messenger,&self.session,&a,&b,now,*self.swarm.local_peer_id(),peer,&request).await,Err(e)=>Err(e)};
                    let accepted=result.is_ok();let _=self.swarm.behaviour_mut().messages.send_response(channel,TransportAck{accepted_for_processing:accepted});
                    result.map(|(incoming,_)|Some((peer,incoming)))
                },
                NetworkMessage::Response { request_id, response } => {
                    match self.endpoints(&peer, now) {
                        Ok((a, b)) => {
                            if self.requests.accept_response(&mut self.messenger, &a, &b,
                                now, peer, request_id, response)?
                            {
                                // Free slots can drain queued work without waiting for
                                // the host timer. Normal per-peer caps and backoff apply.
                                self.dispatch(peer, now)?;
                            }
                        }
                        Err(_) => self.requests.failure(request_id),
                    }
                    Ok(None)
                }
            },
            SwarmEvent::Behaviour(BehaviourEvent::Messages(NetworkEvent::OutboundFailure{request_id,peer,..}))=>{
                if let Some((expected, scope, event)) = self.requests.failed_live(request_id) {
                    if peer == expected { self.live_fallback(peer, &scope, &event, now)?; }
                }
                Ok(None)
            },
            SwarmEvent::Behaviour(BehaviourEvent::Media(NetworkEvent::Message{peer,message,..}))=>{
                match message {
                    NetworkMessage::Request{request,channel,..}=>{
                        let response=match self.endpoints(&peer,now){Ok((a,b))=>self.messenger.serve_attachment(&a,&b,now,peer,&request),Err(_)=>crate::media_transport::Response::Unavailable};
                        let _=self.swarm.behaviour_mut().media.send_response(channel,response);
                    },
                    NetworkMessage::Response{request_id,response}=>{
                        if let Some((expected,id))=self.media_pending.remove(&request_id){
                            let manifest=if expected==peer{self.endpoints(&peer,now).and_then(|(a,b)|self.messenger.attachment(&a,&b,now,&id,false))}else{Err("media peer mismatch".into())};
                            if let Ok(manifest)=manifest{let _=self.messenger.accept_attachment(&mut self.media_downloads,&manifest,peer,request_id,response);}else{self.media_downloads.failure(request_id);}
                        }else{self.media_downloads.failure(request_id);}
                    }
                }Ok(None)
            },
            SwarmEvent::Behaviour(BehaviourEvent::Media(NetworkEvent::OutboundFailure{request_id,..}))=>{self.media_pending.remove(&request_id);self.media_downloads.failure(request_id);Ok(None)},
            SwarmEvent::Behaviour(BehaviourEvent::Mailboxes(NetworkEvent::Message{peer,message,..}))=>{
                if let NetworkMessage::Response{request_id,response}=message {
                    if let Some((relay,box_id,scope))=self.fetches.context(request_id){
                        let route=self.mailboxes.iter().find_map(|(owner,routes)|routes.read.iter().find(|r|r.relay==relay&&r.conversation==scope&&mailbox::mailbox_id(&r.read)==box_id).map(|r|(*owner,r.clone())));
                        let Some((owner,route))=route else{self.fetches.failure(request_id);return Ok(None)};
                        let packets=self.fetches.response(peer,request_id,&route,response)?;
                        let (a,b)=self.endpoints(&owner,now)?;
                        if self.messenger.preferences(&a, &b, now)?.blocked { return Ok(None); }
                        // An alert can race a snapshot that was still empty.
                        // Only a previously signalled outstanding read is due.
                        if packets.is_empty() && self.fetches.due(&route) {
                            self.fetches.fetch(&mut self.swarm, &route);
                        }
                        let mut rejected=false;
                        for packet in packets {
                            // Never delete a rejected ciphertext. Independently
                            // handle other packets from the same fetch batch.
                            if let Ok((incoming,delete))=mailbox_transport::accept(&mut self.messenger,&self.session,&a,&b,now,&route,peer,&packet).await {
                                self.swarm.behaviour_mut().mailboxes.send_request(&peer,delete);
                                self.incoming.push_back((owner,incoming));
                            }else{rejected=true;}
                        }
                        if rejected{self.fetches.slow_down(&route);}
                        return Ok(self.incoming.pop_front());
                    }
                    // A relay storage response never becomes a delivery receipt.
                    self.uploads.response(peer,request_id,response);
                }Ok(None)
            },
            SwarmEvent::Behaviour(BehaviourEvent::Mailboxes(NetworkEvent::OutboundFailure{request_id,..}))=>{self.fetches.failure(request_id);self.uploads.failure(request_id);Ok(None)},
            _=>Ok(None)
        }
    }
}

#[cfg(feature="signal-lab")]
impl<P:CheckpointStore> Runtime<crate::signal_durable::DurableSignal,P>{
    pub fn prepare_signal(&mut self,now:u64,key:&libsignal_protocol::IdentityKeyPair)->R<()>{
        let local=self.local.as_ref().ok_or("local proof missing")?;
        if local.height()!=self.node.height(){return Err("stale local proof".into())}
        self.messenger.prepare_signal(local,now,key)
    }
    pub fn provision_signal(&mut self,now:u64,key:&libsignal_protocol::IdentityKeyPair)->R<libsignal_protocol::PreKeyBundle>{
        let local=self.local.as_ref().ok_or("local proof missing")?;
        if local.height()!=self.node.height(){return Err("stale local proof".into())}
        self.messenger.provision_signal(local,now,key)
    }
    pub fn replenish_signal(&mut self,now:u64)->R<libsignal_protocol::PreKeyBundle>{
        let local=self.local.as_ref().ok_or("local proof missing")?;
        if local.height()!=self.node.height(){return Err("stale local proof".into())}
        self.messenger.replenish_signal(local,now)
    }
    pub(crate) fn signal_ready(&self,peer:PeerId,now:u64)->R<bool>{let(a,b)=self.endpoints(&peer,now)?;self.messenger.signal_ready(&a,&b,now)}
    pub(crate) fn allocate_prekey(&mut self,peer:PeerId,request:&crate::prekey::Request,now:u64,encode:impl FnOnce(libsignal_protocol::PreKeyBundle)->R<Vec<u8>>)->R<Vec<u8>>{let(a,b)=self.endpoints(&peer,now)?;self.messenger.allocate_named_prekey(&a,&b,request,now,encode)}
    pub async fn establish_signal(&mut self,peer:PeerId,now:u64,bundle:&libsignal_protocol::PreKeyBundle)->R<()>{
        let(a,b)=self.endpoints(&peer,now)?;self.messenger.establish_signal(&a,&b,now,bundle).await
    }
}
