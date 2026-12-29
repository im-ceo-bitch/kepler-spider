//! Experimental native host. One OS thread owns the runtime and SQLite writer.
//! Only the trusted application may call this interface. Never feed arbitrary
//! network JSON directly into commands. No payment or recovery keys accepted.
use crate::{binding::SignedBinding, messaging::{Action,Incoming,Messenger}, runtime::{CheckpointStore,PrekeyStart,Runtime}, signal_durable::DurableSignal, storage::Store, transport};
use libp2p::{identity, PeerId, request_response::{Event as NetworkEvent,Message as NetworkMessage,OutboundRequestId},swarm::{ConnectionId,SwarmEvent}};
use crate::{prekey,transport::BehaviourEvent,call_host, calls::EndReason};
use serde::{Deserialize,Serialize};
use libsignal_protocol as sig;
use serde_json::{json,Value};
use spider_chain::{consensus::ValidatorSet,identity::DeviceRole,light_node::{Checkpoint,FreshnessPolicy,LightNode,TrustAnchor}};
use std::{collections::{HashSet,HashMap},ffi::c_void,path::PathBuf,sync::{mpsc,Mutex,OnceLock},thread,time::{Duration,Instant,SystemTime,UNIX_EPOCH}};
use zeroize::Zeroizing;

mod keys;
mod revisions;
pub use revisions::Changed;
use revisions::Revisions;
type R<T> = Result<T,String>;
const MAX_IN:usize=48*1024*1024;
const MAX_OUT:usize=4*1024*1024;
const MAX_CONFIG:usize=128*1024;
fn now()->u64 { SystemTime::now().duration_since(UNIX_EPOCH).map(|d|d.as_millis().min(u64::MAX as u128) as u64).unwrap_or(0) }
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Config { anchor:TrustAnchor, validators:ValidatorSet, checkpoint:Option<Checkpoint>, database:PathBuf, max_age_ms:u64, max_future_ms:u64, min_height:u64, #[serde(default)] relay_addresses:Vec<String> }
// Synchronous host callback. Success means the verified checkpoint has been
// committed to trusted storage; never call back into the runtime from here.
pub type Persist = unsafe extern "C" fn(*mut c_void,*const u8,usize)->i32;
struct Saver { callback:Persist, context:usize }
impl CheckpointStore for Saver { fn persist(&mut self,c:&Checkpoint)->R<()> { let b=serde_json::to_vec(c).map_err(|_|"checkpoint encoding")?; if unsafe{(self.callback)(self.context as *mut c_void,b.as_ptr(),b.len())}==1{Ok(())}else{Err("checkpoint persistence rejected".into())} } }
type Engine=Runtime<DurableSignal,Saver>;
// Public-only one-time bundle. Allocated transactionally for the authenticated
// remote device; no host command exports an unbound prekey.
#[derive(Deserialize,Serialize)]
#[serde(deny_unknown_fields)]
struct Bundle { registration:u32, id:u32, one:String, signed:String, signed_signature:String, kyber:String, kyber_signature:String, identity:String }
fn signal_err<E>(_:E)->String{"Signal bundle rejected".into()}
fn unhex(s:&str,max:usize)->R<Vec<u8>>{if s.is_empty()||s.len()>max*2{return Err("invalid bundle length".into())}hex::decode(s).map_err(signal_err)}
impl Bundle {
    fn from_signal(b:sig::PreKeyBundle)->R<Self>{Ok(Self{registration:b.registration_id().map_err(signal_err)?,id:b.pre_key_id().map_err(signal_err)?.ok_or("missing one-time prekey")?.into(),one:hex::encode(b.pre_key_public().map_err(signal_err)?.ok_or("missing one-time public key")?.serialize()),signed:hex::encode(b.signed_pre_key_public().map_err(signal_err)?.serialize()),signed_signature:hex::encode(b.signed_pre_key_signature().map_err(signal_err)?),kyber:hex::encode(b.kyber_pre_key_public().map_err(signal_err)?.serialize()),kyber_signature:hex::encode(b.kyber_pre_key_signature().map_err(signal_err)?),identity:hex::encode(b.identity_key().map_err(signal_err)?.serialize())})}
    fn decode(&self)->R<sig::PreKeyBundle>{if self.id==0||self.registration==0||self.registration>16383{return Err("invalid bundle IDs".into())}sig::PreKeyBundle::new(self.registration,sig::DeviceId::new(1).map_err(signal_err)?,Some((self.id.into(),sig::PublicKey::deserialize(&unhex(&self.one,33)?).map_err(signal_err)?)),self.id.into(),sig::PublicKey::deserialize(&unhex(&self.signed,33)?).map_err(signal_err)?,unhex(&self.signed_signature,64)?,self.id.into(),sig::kem::PublicKey::deserialize(&unhex(&self.kyber,2048)?).map_err(signal_err)?,unhex(&self.kyber_signature,64)?,sig::IdentityKey::decode(&unhex(&self.identity,33)?).map_err(signal_err)?).map_err(signal_err)}
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct InboxTarget { peer: String, handle: String }
#[derive(Deserialize)]
#[serde(tag="op",rename_all="snake_case",deny_unknown_fields)]
enum Command {
    UpdateChain { evidence:Vec<String>, snapshot:String },
    RefreshChain { evidence:Vec<String>, snapshot:String },
    FollowChain { evidence:Vec<String> },
    ChainHeight {},
    NetworkReconnected {},
    // A local, authenticated hint only. The APNs payload never reaches Rust.
    MailboxWake {},
    InstallLocal { signed:SignedBinding, identity:String },
    PrepareSignal { identity_key:String },
    EnsureSession { peer:String, local_name:String },
    Search { prefix:String, limit:usize },
    Resolve { name:String },
    OwnName { identity:String },
    InstallPeer { name:String, identity:String, signed:SignedBinding },
    Address { peer:String, address:String },
    ConfigureMailboxes { peer:String, read:Vec<ReadMailbox>, write:Vec<WriteMailbox> },
    MailboxAddress { relay:String, address:String },
    ImportMailboxPlan { plan:crate::mailbox_transport::RouteRecord },
    Conversation { peer:String },
    MessageRequests { #[serde(default)] known:Vec<String> },
    ResolveRequest { peer:String, handle:String, decision:crate::messaging::requests::Decision },
    InboxStamps { targets: Vec<InboxTarget> },
    HistoryLocal { handle:String, before:Option<u64>, limit:usize },
    Listen { address:String },
    ComposerDraft { peer:String, handle:String, text:String, client_id:String, reply_to:Option<String>, check_only:bool },
    Send { peer:String, text:String, client_id:String, #[serde(default)] reply_to:Option<String>,
           #[serde(default)] composer_handle:Option<String>, #[serde(default)] keep_draft:bool },
    EditMessage { peer:String,target:String,text:String,revision:u64,client_id:String },
    ReactMessage { peer:String,target:String,emoji:Option<String>,revision:u64,client_id:String },
    LocalChatState { handle:String },
    PeerActivity { peer:String },
    ChangeLocalChat { handle:String,change:crate::messaging::LocalChatChange },
    HideMessage { handle:String,id:String },
    SendAttachment { peer:String, client_id:String, kind:crate::media::MediaKind, filename:String, mime:String, data_hex:String, caption:Option<String> },
    FetchAttachment { peer:String, id:String },
    ExportAttachment { peer:String, id:String, outgoing:bool },
    ExportAttachmentPage { peer:String, id:String, outgoing:bool, offset:usize },
    History { peer:String, before:Option<u64>, limit:usize },
    MarkRead { peer:String, id:String },
    Typing { peer:String, active:bool },
    Presence { peer:String, online:bool },
    CallControl { control:call_host::Command },
    CallEvents {},
    Changes {},
}
#[derive(Deserialize)] #[serde(deny_unknown_fields)]
struct ReadMailbox { relay:String, read:String }
#[derive(Deserialize)] #[serde(deny_unknown_fields)]
struct WriteMailbox { relay:String, mailbox:String, write:String }
fn capability(s:String)->R<Zeroizing<[u8;32]>>{let s=Zeroizing::new(s);let bytes=Zeroizing::new(unhex(&s,32)?);let mut result=Zeroizing::new([0;32]);if bytes.len()!=32{return Err("invalid capability".into())}result.copy_from_slice(&bytes);Ok(result)}
fn history_json(items:Vec<crate::messaging::Message>,next:Option<u64>)->Value{
    // The UI does not receive file keys or ratchet state.
    let items:Vec<_>=items.into_iter().map(|m|json!({"id":m.id,"outgoing":m.outgoing,"text":m.text,"created_ms":m.created_ms,"status":m.status,"local_read":m.local_read,"has_attachment":m.attachment.is_some(),"attachment_info":m.attachment.as_ref().map(|a|json!({"kind":a.kind,"filename":a.filename,"mime":a.mime,"bytes":a.bytes})),"reply_to":m.reply_to,"edit_revision":m.edit_revision,"local_reaction":m.local_reaction,"remote_reaction":m.remote_reaction,"local_reaction_revision":m.local_reaction_revision})).collect();json!({"items":items,"next":next})
}
fn peer(s:&str)->R<PeerId>{s.parse().map_err(|_|"invalid peer id".into())}
/// Coalesce each class of wake signals independently. A burst gets one
/// trailing pass at an absolute deadline, even if new hints keep arriving.
#[derive(Default)]
struct NetworkWake {
    last: Option<Instant>,
    pending: bool,
}
impl NetworkWake {
    const COOLDOWN: Duration = Duration::from_millis(500);

    fn signal(&mut self, now: Instant) -> bool {
        self.pending = true;
        self.take(now)
    }

    fn deadline(&self) -> Option<Instant> {
        self.last.filter(|_| self.pending).map(|last| last + Self::COOLDOWN)
    }

    fn take(&mut self, now: Instant) -> bool {
        if !self.pending || self.deadline().is_some_and(|deadline| now < deadline) {
            return false;
        }
        self.pending = false;
        self.last = Some(now);
        true
    }
}

// During a dial, retain only the requested name. Resolve it and use the
// currently installed, authorized binding at the time of transmission.
type Opening = HashMap<PeerId, (ConnectionId, String)>;

fn take_failed_opening(opening: &mut Opening, id: ConnectionId) -> Option<PeerId> {
    // Peer ID may be absent on dial failure. The exact connection ID is
    // unique, including when multiple protocols are dialing the same peer.
    let peer = opening.iter().find_map(|(p, (dial, _))| (*dial == id).then_some(*p))?;
    opening.remove(&peer);
    Some(peer)
}

/// A notification has no authority to reset direct connection backoff, replay
/// the outbox, install routes, or mark a chat read. A restored contact can
/// join an existing sweep without waiting for another network transition.
#[derive(Default)]
struct InboxSweep {
    wake: NetworkWake,
    queue: std::collections::VecDeque<PeerId>,
    queued: HashSet<PeerId>,
    cursor: usize,
}

impl InboxSweep {
    fn enqueue(&mut self, peer: PeerId) {
        if self.queued.insert(peer) { self.queue.push_back(peer); }
    }

    fn schedule(&mut self, mut peers: Vec<PeerId>) {
        if peers.is_empty() { return; }
        peers.sort_unstable();
        let offset = self.cursor % peers.len();
        peers.rotate_left(offset);
        self.cursor = (offset + 1) % peers.len();
        for peer in peers { self.enqueue(peer); }
    }

    fn pop(&mut self) -> Option<PeerId> {
        let peer = self.queue.pop_front()?;
        self.queued.remove(&peer);
        Some(peer)
    }
}

struct Host { activity:HashMap<PeerId,((u64,u64),(u64,u64))>, engine:Engine, peers:HashSet<PeerId>, max_age_ms:u64,max_future_ms:u64,min_height:u64, revisions:Revisions, local_signed:Option<SignedBinding>, pending_prekeys:HashMap<OutboundRequestId,PeerId>, failed_prekeys:HashSet<PeerId>, calls:call_host::HostCalls, call_clock:Instant, dispatch_cursor:usize,
    inbox: InboxSweep,
    opening: Opening, wake: NetworkWake, work: std::collections::VecDeque<(PeerId, bool)>,
}
impl Host {
    fn policy(&self)->FreshnessPolicy{FreshnessPolicy{now_ms:now(),max_age_ms:self.max_age_ms,max_future_ms:self.max_future_ms,min_height:self.min_height}}
    fn changed(&mut self) { self.revisions.mark(); }
    fn call_now(&self)->u64{self.call_clock.elapsed().as_millis().min(u64::MAX as u128) as u64}
    fn clear_verified_state(&mut self) {
        let visible = self.local_signed.is_some() || !self.peers.is_empty();
        self.local_signed = None;
        self.peers.clear();
        self.activity.clear();
        self.pending_prekeys.clear();
        self.failed_prekeys.clear();
        self.opening.clear();
        self.work.clear();
        self.inbox = InboxSweep::default();
        self.dispatch_cursor = 0;
        self.wake = NetworkWake::default();
        self.calls.take_events();
        self.calls.invalidate(EndReason::Failed);
        if visible { self.changed(); }
    }

    fn expire_owner(&mut self, policy: FreshnessPolicy) {
        if self.local_signed.is_some() && self.engine.check_network_owner(policy).is_err() {
            self.engine.invalidate_authority();
            self.clear_verified_state();
        }
    }

    fn recovered_peer(&mut self, peer: PeerId, now_ms: u64) {
        if self.peers.insert(peer) {
            // A startup wake can precede an authenticated directory result.
            self.inbox.enqueue(peer);
            let _ = self.engine.wake_pending(peer, now_ms);
        }
    }

    fn start_prekey(&mut self, peer: PeerId, local_name: String, policy: FreshnessPolicy) -> R<()> {
        if self.opening.len() + self.pending_prekeys.len() >= 16 {
            return Err("prekey request limit".into());
        }
        self.engine.check_network_owner(policy)?;
        let signed = self.local_signed.clone().ok_or("local binding missing")?;
        if self.engine.resolve(&local_name, policy)? != signed.binding.identity_id {
            return Err("local name mismatch".into());
        }
        let request = prekey::Request { name: local_name.clone(), signed };
        match self.engine.request_prekey(peer, request, policy.now_ms)? {
            PrekeyStart::Sent(id) => { self.pending_prekeys.insert(id, peer); }
            PrekeyStart::Dialing(id) => { self.opening.insert(peer, (id, local_name)); }
        }
        Ok(())
    }

    fn connected_prekey(&mut self, peer: PeerId, policy: FreshnessPolicy) {
        // A competing authenticated connection (including an incoming one)
        // may win. Consume this slot once and ignore a later failed dial.
        let Some((_, name)) = self.opening.remove(&peer) else { return; };
        let result = match self.engine.signal_ready(peer, policy.now_ms) {
            Ok(true) => Ok(()),
            Ok(false) => self.start_prekey(peer, name, policy),
            Err(error) => Err(error),
        };
        if result.is_err() { self.failed_prekeys.insert(peer); }
    }

    fn schedule_inbox(&mut self) {
        self.engine.wake_mailboxes();
        self.inbox.schedule(self.peers.iter().copied().collect());
    }

    fn drive_inbox(&mut self) {
        let policy = self.policy();
        if self.engine.check_network_owner(policy).is_err() {
            self.expire_owner(policy);
            self.inbox = InboxSweep::default();
            return;
        }
        for _ in 0..8 {
            let Some(peer) = self.inbox.pop() else { break };
            let _ = self.engine.fetch_mailboxes(peer, now());
        }
    }

    fn schedule_delivery(&mut self, wake: bool) {
        if wake {
            self.engine.network_reconnected();
            self.work.clear();
        } else {
            self.engine.maintain_direct_network();
            if !self.work.is_empty() { return; }
        }
        let mut peers: Vec<_> = self.peers.iter().copied().collect();
        if peers.is_empty() { return; }
        peers.sort_unstable();
        let offset = self.dispatch_cursor % peers.len();
        peers.rotate_left(offset);
        self.dispatch_cursor = (offset + 1) % peers.len();
        self.work.extend(peers.into_iter().map(|peer| (peer, wake)));
    }

    fn drive_delivery(&mut self) {
        // Yield to commands and network between small batches. Existing
        // direct/relay limits and the in-flight filters remain authoritative.
        for _ in 0..8 {
            let Some((peer, wake)) = self.work.pop_front() else { break };
            let t = now();
            if wake { let _ = self.engine.wake_pending(peer, t); }
            let _ = self.engine.dispatch(peer, t);
            let _ = self.engine.fetch_mailboxes(peer, t);
        }
    }

    fn check_calls(&mut self,t:u64){
        let monotonic=self.call_now();self.calls.tick(monotonic);
        if let Some(p)=self.calls.peer(){if self.engine.call_context(p,t).ok().map(|(scope,_)|scope)!=self.calls.current_context(){self.calls.invalidate(EndReason::Failed);}}
    }
    fn incoming(&mut self,p:PeerId,event:Incoming,t:u64){
        if matches!(&event, Incoming::Duplicate | Incoming::Ignored) { return; }
        // Durable receive already enqueued the authenticated delivery receipt.
        // Try it while the live route is hot, without awaiting the next tick.
        if matches!(&event, Incoming::Content { .. }) { let _ = self.engine.dispatch(p,t); }
        if let Incoming::Activity{ref event,expires_ms}=event {
            if self.peers.contains(&p) && expires_ms>t {
                let entry=self.activity.entry(p).or_default();
                match &event.action {
                    Action::Typing{active} if event.created_ms>=entry.0.0=>entry.0=(event.created_ms,if *active{expires_ms}else{0}),
                    Action::Presence{online} if event.created_ms>=entry.1.0=>entry.1=(event.created_ms,if *online{expires_ms}else{0}),_=>{}
                }
            }
        }
        if let Incoming::CallSignal{signal,expires_ms}=event{if expires_ms>t{if let Ok((context,identity))=self.engine.call_context(p,t){let monotonic=self.call_now();let _=self.calls.incoming(p,identity,context,signal,monotonic);}}}
        self.changed();
    }
    async fn command(&mut self,c:Command)->R<Value>{
        let policy = self.policy();
        let t = policy.now_ms;
        // An invalid refresh must leave all host state untouched. A valid one
        // checks expiry as part of the atomic re-verification below.
        if !matches!(&c, Command::RefreshChain { .. }) {
            self.expire_owner(policy);
            self.check_calls(t);
        }
        let v=match c {
            Command::UpdateChain { evidence, snapshot } => {
                let height = self.engine.chain_height();
                self.engine.update_chain(&evidence.into_iter().map(String::into_bytes).collect::<Vec<_>>(),
                                         snapshot.into_bytes(), policy)?;
                // A failed update leaves the last verified state untouched.
                if self.engine.chain_height() != height { self.clear_verified_state(); }
                json!(null)
            }
            Command::RefreshChain { evidence, snapshot } => {
                let retained = self.engine.refresh_chain(
                    &evidence.into_iter().map(String::into_bytes).collect::<Vec<_>>(),
                    snapshot.into_bytes(), policy,
                )?;
                if !retained { self.clear_verified_state(); }
                json!(retained)
            }
            Command::FollowChain { evidence } => {
                let height = self.engine.follow_chain(&evidence.into_iter().map(String::into_bytes).collect::<Vec<_>>(), policy)?;
                self.clear_verified_state();
                json!(height)
            }
            Command::ChainHeight {}=>json!(self.engine.chain_height()),
            Command::MailboxWake {} => {
                self.engine.check_network_owner(policy)?;
                if self.inbox.wake.signal(Instant::now()) { self.schedule_inbox(); }
                json!(null)
            }
            Command::NetworkReconnected {} => {
                self.engine.check_network_owner(policy)?;
                if self.wake.signal(Instant::now()) { self.schedule_delivery(true); }
                json!(null)
            },
            Command::InstallLocal{signed,identity}=>{self.engine.install_local(&signed,&identity,DeviceRole::Wallet,policy)?;self.local_signed=Some(signed);
                for p in self.engine.restore_incoming_routes(policy)? { self.recovered_peer(p,t); }
                json!(null)},
            Command::PrepareSignal{identity_key}=>{let secret=Zeroizing::new(identity_key);let raw=Zeroizing::new(unhex(&secret,512)?);let key=sig::IdentityKeyPair::try_from(raw.as_slice()).map_err(signal_err)?;self.engine.prepare_signal(t,&key)?;json!(null)},
            Command::EnsureSession{peer:p,local_name}=>{
                let p=peer(&p)?;
                if self.engine.signal_ready(p,t)? {
                    self.opening.remove(&p);
                    self.failed_prekeys.remove(&p);
                    json!("ready")
                } else if self.opening.contains_key(&p) || self.pending_prekeys.values().any(|id| *id == p) {
                    json!("pending")
                } else if self.failed_prekeys.remove(&p) {
                    json!("rejected")
                } else if self.engine.prekey_cooling(p) {
                    json!("pending")
                } else {
                    self.start_prekey(p, local_name, policy)?;
                    json!("pending")
                }
            },
            Command::Search{prefix,limit}=>json!(self.engine.search(&prefix,limit,policy)?),
            Command::Resolve{name}=>json!(self.engine.resolve(&name,policy)?),
            Command::OwnName{identity}=>json!(self.engine.active_name(&identity,policy)?),
            Command::InstallPeer{name,identity,signed}=>{let p=self.engine.install_named_peer(&name,&identity,&signed,DeviceRole::Wallet,policy)?;self.recovered_peer(p,t);json!(p.to_string())},
            Command::Address{peer:p,address}=>{self.engine.add_direct_address(peer(&p)?,address.parse().map_err(|_|"invalid address")?,t)?;json!(null)},
            Command::ConfigureMailboxes{peer:p,read,write}=>{let p=peer(&p)?;let conversation=self.engine.conversation_handle(p,t)?;if read.len()>3||write.len()>3{return Err("too many mailbox routes".into())}let reads=read.into_iter().map(|r|Ok(crate::mailbox_transport::ReadRoute{relay:peer(&r.relay)?,read:capability(r.read)?,conversation:conversation.clone()})).collect::<R<Vec<_>>>()?;let writes=write.into_iter().map(|r|Ok(crate::mailbox_transport::WriteRoute{relay:peer(&r.relay)?,mailbox:unhex(&r.mailbox,32)?.try_into().map_err(|_|"invalid mailbox")?,write:capability(r.write)?})).collect::<R<Vec<_>>>()?;self.engine.configure_mailboxes(p,reads,writes,t)?;json!(null)},
            Command::ImportMailboxPlan{plan}=>{let p=peer(&plan.peer)?;self.engine.import_mailbox_plan(p,plan,t)?;self.inbox.enqueue(p);json!(null)},
            Command::MailboxAddress{relay,address}=>{self.engine.add_mailbox_address(peer(&relay)?,address.parse().map_err(|_|"invalid address")?)?;json!(null)},
            Command::MessageRequests{known}=>json!(self.engine.message_requests(known,policy)?),
            Command::ResolveRequest{peer:p,handle,decision}=>{
                if self.engine.resolve_request(peer(&p)?,&handle,decision,policy)? { self.changed(); }
                json!(null)
            },
            Command::Conversation{peer:p}=>json!(self.engine.conversation_handle(peer(&p)?,t)?),
            // Local-only projection. A temporarily unavailable route may
            // retain history, but cannot advertise presence or typing.
            Command::InboxStamps { targets } => {
                if targets.len() > 128 { return Err("too many inbox targets".into()); }
                let mut seen = HashSet::new();
                let mut result = Vec::with_capacity(targets.len());
                for target in &targets {
                    let p = peer(&target.peer)?;
                    if !seen.insert(&target.handle) { return Err("duplicate inbox handle".into()); }
                    let active = match self.engine.conversation_handle(p,t) {
                        Ok(h) if h != target.handle => return Err("inbox binding changed".into()),
                        Ok(_) => true,
                        Err(_) => false,
                    };
                    let prefs = self.engine.local_preferences(&target.handle)?;
                    let visible = active && !prefs.blocked && prefs.share_activity;
                    let (typing,online) = self.activity.get(&p).copied().unwrap_or_default();
                    result.push(json!({
                        "handle":target.handle, "version":self.engine.history_version(&target.handle),
                        "muted":prefs.muted, "typing":visible && typing.1>t, "online":visible && online.1>t
                    }));
                }
                json!(result)
            },
            Command::HistoryLocal{handle,before,limit}=>{let(items,next)=self.engine.history_local(&handle,before,limit.min(32))?;history_json(items,next)},
            Command::Listen{address}=>{self.engine.listen(address.parse().map_err(|_|"invalid address")?)?;json!(null)},
            Command::ComposerDraft { peer:p, handle, text, client_id, reply_to, check_only } => {
                let (state, id) = self.engine.composer_draft(peer(&p)?, t, &handle,
                    Action::Text { text, reply_to }, &client_id, check_only)?;
                let mut state = json!(state);
                state["privacy"] = json!(self.engine.local_preferences(&handle)?);
                json!({"handle":handle, "id":id, "state":state})
            },
            Command::Send { peer:p, text, client_id, reply_to, composer_handle, keep_draft } => {
                let p = peer(&p)?;
                if let Some(handle) = composer_handle {
                    if keep_draft { return Err("conflicting composer options".into()); }
                    if self.engine.conversation_handle(p, t)? != handle { return Err("composer route changed".into()); }
                    let draft = self.engine.local_chat_state(&handle)?;
                    if draft.draft_client_id.as_ref() != Some(&client_id)
                        || draft.draft != text || draft.draft_reply != reply_to {
                        // Only an exact, durable match can acknowledge a late
                        // duplicate. Never consume or modify the newer draft.
                        let (_, id) = self.engine.composer_draft(p, t, &handle,
                            Action::Text { text, reply_to }, &client_id, true)?;
                        let id = id.ok_or("composer draft changed")?;
                        return Ok(json!({"id":id, "committed":true}));
                    }
                }
                let action = Action::Text { text, reply_to };
                let event = if keep_draft {
                    self.engine.send_independent_text(p, action, &client_id, t).await?
                } else {
                    self.engine.send_with_client_id(p, action, &client_id, t).await?
                };
                let _ = self.engine.dispatch(p, now());
                self.changed();
                json!({"id":event.id,"committed":true})
            },
            Command::EditMessage{peer:p,target,text,revision,client_id}=>{let p=peer(&p)?;let event=self.engine.send_with_client_id(p,Action::Edit{target,text,revision},&client_id,t).await?;let _=self.engine.dispatch(p,now());self.changed();json!({"id":event.id,"committed":true})},
            Command::ReactMessage{peer:p,target,emoji,revision,client_id}=>{let p=peer(&p)?;let event=self.engine.send_with_client_id(p,Action::Reaction{target,emoji,revision},&client_id,t).await?;let _=self.engine.dispatch(p,now());self.changed();json!({"id":event.id,"committed":true})},
            Command::PeerActivity{peer:p}=>{let p=peer(&p)?;let handle=self.engine.conversation_handle(p,t)?;let privacy=self.engine.local_preferences(&handle)?;let (typing,online)=self.activity.get(&p).copied().unwrap_or_default();json!({"typing":!privacy.blocked&&privacy.share_activity&&typing.1>t,"online":!privacy.blocked&&privacy.share_activity&&online.1>t})},
            Command::LocalChatState{handle}=>{let mut value=json!(self.engine.local_chat_state(&handle)?);value["privacy"]=json!(self.engine.local_preferences(&handle)?);value},
            Command::ChangeLocalChat{handle,change}=>{let notify=!matches!(&change,crate::messaging::LocalChatChange::Draft{..});let clear_activity=matches!(&change,crate::messaging::LocalChatChange::BlockContact{..}|crate::messaging::LocalChatChange::ShareActivity{..});let state=self.engine.change_local_chat(&handle,change)?;if clear_activity{self.activity.clear();}let mut value=json!(state);value["privacy"]=json!(self.engine.local_preferences(&handle)?);if notify{self.changed();}value},
            Command::HideMessage{handle,id}=>{self.engine.hide_local(&handle,&id)?;self.changed();json!(null)},
            Command::SendAttachment{peer:p,client_id,kind,filename,mime,data_hex,caption}=>{
                let p=peer(&p)?;let secret=Zeroizing::new(data_hex);let bytes=Zeroizing::new(unhex(&secret,crate::media::PILOT_BYTES)?);
                let event=self.engine.send_attachment(p,&client_id,kind,filename,mime,&bytes,caption,t).await?;
                let _=self.engine.dispatch(p,now());self.changed();json!({"id":event.id,"committed":true})
            },
            Command::FetchAttachment{peer:p,id}=>{let(missing,pending)=self.engine.fetch_attachment(peer(&p)?,&id,t)?;json!({"missing":missing,"pending":pending})},
            Command::ExportAttachment{peer:p,id,outgoing}=>{
                let(manifest,bytes)=self.engine.export_attachment(peer(&p)?,&id,outgoing,t)?;
                if bytes.len()>crate::media::EXPORT_PAGE_BYTES{return Err("use paged attachment export".into())}
                json!({"filename":manifest.filename,"mime":manifest.mime,"kind":manifest.kind,"data_hex":hex::encode(&bytes[..])})
            },
            Command::ExportAttachmentPage{peer:p,id,outgoing,offset}=>{
                // Each page rechecks the scoped message, current trust and complete file digest.
                let (manifest, page) = self.engine.export_attachment_page(peer(&p)?, &id, outgoing, t, offset)?;
                let total = manifest.bytes as usize;
                let end = offset + page.len();
                json!({"filename":manifest.filename,"mime":manifest.mime,"kind":manifest.kind,"offset":offset,"total":total,"next":if end<total{Some(end)}else{None},"data_hex":hex::encode(&page[..])})
            },
            Command::History{peer:p,before,limit}=>{let (items,next)=self.engine.history(peer(&p)?,t,before,limit.min(32))?;history_json(items,next)},
            Command::MarkRead{peer:p,id}=>{let p=peer(&p)?;self.engine.mark_read(p,&id,t).await?;let _=self.engine.dispatch(p,now());self.changed();json!(null)},
            Command::Typing{peer:p,active}=>{self.engine.activity(peer(&p)?,Action::Typing{active},t).await?;json!(null)},
            Command::Presence{peer:p,online}=>{self.engine.activity(peer(&p)?,Action::Presence{online},t).await?;json!(null)},
            Command::CallControl{control}=>{
                let p=match control.target(){Some(s)=>peer(s)?,None=>self.calls.peer().ok_or("no call")?};
                let (context,_)=self.engine.call_context(p,t)?;
                let monotonic=self.call_now();let (value,signal)=self.calls.command(control,p,context,monotonic)?;
                if let Some(signal)=signal{if let Err(e)=self.engine.live_signal(p,signal,now()).await{self.calls.invalidate(EndReason::Failed);return Err(e)}}
                self.changed();value
            },
            Command::CallEvents {}=>json!(self.calls.take_events()),
            Command::Changes {}=>json!(self.revisions.current()),
        };self.check_calls(now());Ok(v)
    }
    async fn network(&mut self,event:SwarmEvent<BehaviourEvent>){
        self.revisions.transport_progress();
        let policy=self.policy();let t=policy.now_ms;
        self.expire_owner(policy);
        match event {
            SwarmEvent::Behaviour(BehaviourEvent::Prekeys(NetworkEvent::Message{peer,message,..}))=>match message{
                NetworkMessage::Request{request,channel,..}=>{
                    let result=(||->R<Vec<u8>>{
                        self.engine.install_prekey_request(peer,&request.name,&request.signed,policy)?;
                        // A verified first contact may change message requests.
                        self.peers.insert(peer);
                        self.changed();
                        let data=self.engine.allocate_prekey(peer,&request,t,|bundle|serde_json::to_vec(&Bundle::from_signal(bundle)?).map_err(signal_err))?;
                        Ok(data)
                    })();
                    self.engine.reply_prekey(channel,match result{Ok(bytes)=>prekey::Response::Bundle{bytes},Err(_)=>prekey::Response::Rejected});
                },
                NetworkMessage::Response{request_id,response}=>{
                    if let Some(expected)=self.pending_prekeys.remove(&request_id){
                        let result=async{
                            if expected!=peer{return Err("unexpected prekey response".into())}
                            if self.engine.signal_ready(peer,t)?{return Ok(())}
                            let prekey::Response::Bundle{bytes}=response else{return Err("prekey rejected".into())};
                            if bytes.is_empty()||bytes.len()>8192{return Err("prekey response size".into())}
                            let bundle:Bundle=serde_json::from_slice(&bytes).map_err(signal_err)?;
                            self.engine.establish_signal(peer,t,&bundle.decode()?).await
                        }.await;
                        if result.is_err(){self.failed_prekeys.insert(expected);}
                    }
                }
            },
            SwarmEvent::Behaviour(BehaviourEvent::Prekeys(NetworkEvent::OutboundFailure{request_id,..}))=>{
                if let Some(p)=self.pending_prekeys.remove(&request_id){self.failed_prekeys.insert(p);}
            },
            other => {
                // Observe these events by reference so the runtime still sees
                // every connection, relay reservation and delivery failure.
                let mut restart = None;
                match &other {
                    SwarmEvent::ConnectionEstablished { peer_id, .. } => {
                        self.connected_prekey(*peer_id, policy);
                    }
                    SwarmEvent::OutgoingConnectionError { connection_id, .. } => {
                        if let Some(peer) = self.engine.replacing_dial(*connection_id) {
                            if self.opening.get(&peer).is_some_and(|(id, _)| id == connection_id) {
                                restart = Some(peer);
                            }
                        } else if let Some(peer) = take_failed_opening(&mut self.opening, *connection_id) {
                            self.failed_prekeys.insert(peer);
                        }
                    }
                    _ => {}
                }
                // A direct ACK may advance Sent without yielding Incoming.
                // Empty mailbox polls, keepalives and ACKs of control frames
                // do not change history and must not wake every open chat.
                let before = self.engine.history_sequence();
                let result = self.engine.process_network(other, t).await;
                if let Some(peer) = restart {
                    // The cancelled dial is gone. Re-check current ownership,
                    // privacy and name before rejoining a replacement dial.
                    self.connected_prekey(peer, self.policy());
                }
                if let Ok(Some((p, incoming))) = result {
                    self.incoming(p, incoming, now());
                } else if self.engine.history_sequence() != before {
                    self.changed();
                }
            }
        }
    }
    async fn run(mut self,mut rx:tokio::sync::mpsc::Receiver<Job>){
        let mut tick=tokio::time::interval(Duration::from_secs(2));tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        loop {
            while let Some((p, incoming)) = self.engine.take_incoming() {
                self.incoming(p, incoming, now());
            }
            self.revisions.flush();
            // Cancel and recompute this single sleep after an event. When
            // idle there is no short polling interval or redundant timer.
            let deadline = self.engine.network_deadline().into_iter().chain(self.wake.deadline()).chain(self.inbox.wake.deadline()).min();
            tokio::select! {
            _ = async {
                if let Some(when) = deadline {
                    tokio::time::sleep_until(when.into()).await;
                }
            }, if deadline.is_some() => {
                let policy = self.policy();
                self.expire_owner(policy);
                self.engine.drive_network_deadlines(policy.now_ms);
                if self.inbox.wake.take(Instant::now()) && self.engine.check_network_owner(self.policy()).is_ok() {
                    self.schedule_inbox();
                }
                if self.wake.take(Instant::now()) && self.engine.check_network_owner(self.policy()).is_ok() {
                    self.schedule_delivery(true);
                }
            },
            job=rx.recv()=>{let Some(job)=job else {break};let out=match serde_json::from_slice::<Command>(&job.input){Ok(cmd)=>match self.command(cmd).await {Ok(v)=>json!({"ok":true,"value":v}),Err(_)=>json!({"ok":false,"error":"command rejected"})},Err(_)=>json!({"ok":false,"error":"invalid command"})};let _=job.reply.send(serde_json::to_vec(&out).unwrap_or_else(|_|b"{\"ok\":false}".to_vec()));},
            _=tick.tick()=>{let policy=self.policy();self.expire_owner(policy);let t=policy.now_ms;self.check_calls(t);let mut expired=false;self.activity.retain(|_,entry|{if entry.0.1!=0&&entry.0.1<=t{entry.0.1=0;expired=true;}if entry.1.1!=0&&entry.1.1<=t{entry.1.1=0;expired=true;}entry.0.0.saturating_add(30_000)>t||entry.1.0.saturating_add(30_000)>t});if expired{self.changed();}
                let wake = self.wake.take(Instant::now()) && self.engine.check_network_owner(self.policy()).is_ok();
                self.schedule_delivery(wake);
            },
            _=std::future::ready(()), if !self.inbox.queue.is_empty()=>{self.drive_inbox();},
            _=std::future::ready(()), if !self.work.is_empty()=>{self.drive_delivery();},
            event=self.engine.poll_network()=>{self.network(event).await;}
        }}
    }
}
struct Job{input:Zeroizing<Vec<u8>>,reply:mpsc::SyncSender<Vec<u8>>}
struct Lease(PathBuf);
fn leases()->&'static Mutex<HashSet<PathBuf>>{static L:OnceLock<Mutex<HashSet<PathBuf>>>=OnceLock::new();L.get_or_init(||Mutex::new(HashSet::new()))}
impl Lease {fn take(path:&std::path::Path)->R<Self>{let parent=path.parent().ok_or("database directory required")?.canonicalize().map_err(|_|"database directory unavailable")?;let name=path.file_name().ok_or("database name required")?;let p=parent.join(name);if p.exists()&&p.canonicalize().map_err(|_|"database path unavailable")?!=p{return Err("database symlink rejected".into())}let mut g=leases().lock().map_err(|_|"lease unavailable")?;if !g.insert(p.clone()){return Err("database already open".into())}Ok(Self(p))}}
impl Drop for Lease{fn drop(&mut self){if let Ok(mut g)=leases().lock(){g.remove(&self.0);}}}
pub struct NativeHost{tx:Option<tokio::sync::mpsc::Sender<Job>>,worker:Option<thread::JoinHandle<()>>}
impl Drop for NativeHost {fn drop(&mut self){self.tx.take();if let Some(w)=self.worker.take(){let _=w.join();}}}
impl NativeHost {
    fn start(config:Config, key:Zeroizing<[u8;32]>, transport_key:Zeroizing<Vec<u8>>, callback:Persist, context:usize, revisions:Revisions)->R<Self>{
        if config.max_age_ms==0||config.max_age_ms>24*60*60*1000||config.max_future_ms>60_000||config.checkpoint.as_ref().map_or(0,|c|c.height)<config.min_height{return Err("invalid trust policy".into())}
        let lease=Lease::take(&config.database)?;
        let (tx,rx)=tokio::sync::mpsc::channel(8);let (ready,started)=mpsc::sync_channel(1);
        let worker=thread::Builder::new().name("spyder-messenger".into()).spawn(move||{
            let _lease=lease;
            let result=(||->R<_>{let rt=tokio::runtime::Builder::new_current_thread().enable_all().build().map_err(|_|"runtime unavailable")?;
                let host=rt.block_on(async {let node=match config.checkpoint{Some(c)=>LightNode::resume_trusted(config.anchor,config.validators,c)?,None=>LightNode::new(config.anchor,config.validators)?};
                    let transport_key=identity::Keypair::from_protobuf_encoding(&transport_key).map_err(|_|"transport key rejected")?;
                    let public = transport_key.public().try_into_ed25519().map_err(|_| "transport type")?;
                    let messenger = Messenger::new(Store::open(&_lease.0, key)?);
                    messenger.check_journal(&hex::encode(public.to_bytes()))?;
                    let swarm=transport::build(transport_key).map_err(|_|"transport unavailable")?;
                    let mut engine=Runtime::new(node,Saver{callback,context},swarm,messenger,DurableSignal);
                    engine.configure_direct_network(&config.relay_addresses)?;
                    Ok::<_,String>(Host{activity:HashMap::new(),engine,peers:HashSet::new(),max_age_ms:config.max_age_ms,max_future_ms:config.max_future_ms,min_height:config.min_height,revisions,local_signed:None,opening:Opening::new(),pending_prekeys:HashMap::new(),failed_prekeys:HashSet::new(),calls:call_host::HostCalls::default(),call_clock:Instant::now(),dispatch_cursor:0,inbox:InboxSweep::default(),wake:NetworkWake::default(),work:Default::default()})
                })?;Ok((rt,host))})();
            match result {Ok((rt,host))=>{if ready.send(Ok(())).is_ok(){rt.block_on(host.run(rx));}},Err(e)=>{let _=ready.send(Err(e));}}
        }).map_err(|_|"worker unavailable")?;
        match started.recv(){Ok(Ok(()))=>Ok(Self{tx:Some(tx),worker:Some(worker)}),_=>{drop(tx);let _=worker.join();Err("native host startup failed".into())}}
    }
    fn request(&self,input:Zeroizing<Vec<u8>>)->R<Vec<u8>>{let (reply,rx)=mpsc::sync_channel(1);self.tx.as_ref().ok_or("host closed")?.try_send(Job{input,reply}).map_err(|_|"host busy")?;rx.recv().map_err(|_|"host stopped".into())}
}
/// Generate independent, local-only messenger keys. Output is secret, must be
/// stored in device-protected storage BEFORE publishing the corresponding keys.
/// Never send this document to a directory, peer or logs.
#[no_mangle]
pub unsafe extern "C" fn spyder_comm_generate_keys_v1(out:*mut u8,cap:usize)->isize{
    if out.is_null()||cap!=4096{return -1}
    std::panic::catch_unwind(||{
        use rand_core::{OsRng,RngCore};
        use rand09::TryRngCore as _;
        let mut storage=Zeroizing::new([0u8;32]);if RngCore::try_fill_bytes(&mut OsRng,&mut storage[..]).is_err(){return -2}
        let transport=identity::Keypair::generate_ed25519();
        let Ok(transport_secret)=transport.to_protobuf_encoding() else{return -2};let transport_secret=Zeroizing::new(transport_secret);
        let Ok(transport_public)=transport.public().try_into_ed25519() else{return -2};
        let mut rng=rand09::rngs::OsRng.unwrap_err();let signal=sig::IdentityKeyPair::generate(&mut rng);
        let signal_secret=Zeroizing::new(signal.serialize().into_vec());
        // Avoid an intermediate serde_json::Value holding private key strings.
        #[derive(Serialize)] struct Keys<'a>{storage_key:&'a str,transport_key:&'a str,signal_key:&'a str,transport_public_key:String,signal_identity:String}
        let a=Zeroizing::new(hex::encode(&storage[..]));let b=Zeroizing::new(hex::encode(&transport_secret[..]));let c=Zeroizing::new(hex::encode(&signal_secret[..]));
        let Ok(encoded)=serde_json::to_vec(&Keys{storage_key:a.as_str(),transport_key:b.as_str(),signal_key:c.as_str(),transport_public_key:hex::encode(transport_public.to_bytes()),signal_identity:hex::encode(signal.identity_key().serialize())}) else{return -2};
        let encoded=Zeroizing::new(encoded);if encoded.len()>cap{return -3}unsafe{std::ptr::copy_nonoverlapping(encoded.as_ptr(),out,encoded.len())};encoded.len() as isize
    }).unwrap_or(-2)
}
/// All ABI calls must be serialized by the host; close exactly once. The
/// checkpoint context must remain live through close. Input/output disjoint.
#[no_mangle]
pub unsafe extern "C" fn spyder_comm_host_open_v1(config:*const u8,len:usize,key:*const u8,transport:*const u8,transport_len:usize,persist:Option<Persist>,context:*mut c_void)->*mut NativeHost{
    unsafe { open_host(config, len, key, transport, transport_len, persist, context, Revisions::default()) }
}

/// Open one host with its own non-reentrant, revision-only observer.
///
/// # Safety
/// Same input and checkpoint lifetime requirements as spyder_comm_host_open_v1.
/// The event callback and context must be thread-safe and valid until close
/// returns. The callback must not unwind, block or call back into the host.
#[no_mangle]
pub unsafe extern "C" fn spyder_comm_host_open_with_events_v1(
    config: *const u8, len: usize, key: *const u8, transport: *const u8,
    transport_len: usize, persist: Option<Persist>, context: *mut c_void,
    changed: Option<Changed>, event_context: *mut c_void,
) -> *mut NativeHost {
    let Some(callback) = changed else { return std::ptr::null_mut() };
    if event_context.is_null() { return std::ptr::null_mut(); }
    let revisions = unsafe { Revisions::observed(callback, event_context) };
    unsafe { open_host(config, len, key, transport, transport_len, persist, context, revisions) }
}

unsafe fn open_host(
    config: *const u8, len: usize, key: *const u8, transport: *const u8,
    transport_len: usize, persist: Option<Persist>, context: *mut c_void, revisions: Revisions,
) -> *mut NativeHost {
    if config.is_null() || len == 0 || len > MAX_CONFIG || key.is_null()
        || transport.is_null() || transport_len == 0 || transport_len > 512
    {
        return std::ptr::null_mut();
    }
    std::panic::catch_unwind(|| {
        let Some(callback) = persist else { return std::ptr::null_mut() };
        let Ok(c) = serde_json::from_slice(unsafe { std::slice::from_raw_parts(config, len) }) else {
            return std::ptr::null_mut();
        };
        let mut k = Zeroizing::new([0u8; 32]);
        k.copy_from_slice(unsafe { std::slice::from_raw_parts(key, 32) });
        let tk = Zeroizing::new(unsafe { std::slice::from_raw_parts(transport, transport_len) }.to_vec());
        NativeHost::start(c, k, tk, callback, context as usize, revisions)
            .map(|h| Box::into_raw(Box::new(h)))
            .unwrap_or(std::ptr::null_mut())
    }).unwrap_or(std::ptr::null_mut())
}
/// Fixed output capacity required BEFORE executing a potentially mutating
/// command. Never re-run a mutation merely to obtain a larger response.
#[no_mangle]
pub unsafe extern "C" fn spyder_comm_host_command_v1(h:*mut NativeHost,input:*const u8,len:usize,out:*mut u8,cap:usize)->isize{
    if h.is_null()||input.is_null()||len==0||len>MAX_IN||out.is_null()||cap!=MAX_OUT{return -1}
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(||{let bytes=Zeroizing::new(unsafe{std::slice::from_raw_parts(input,len)}.to_vec());let Ok(v)=(unsafe{&*h}).request(bytes)else{return -3};let v=Zeroizing::new(v);if v.len()>cap{return -4}unsafe{std::ptr::copy_nonoverlapping(v.as_ptr(),out,v.len())};v.len() as isize})).unwrap_or(-2)
}
#[no_mangle]
pub unsafe extern "C" fn spyder_comm_host_close_v1(h:*mut NativeHost){if !h.is_null(){let _=std::panic::catch_unwind(std::panic::AssertUnwindSafe(||drop(unsafe{Box::from_raw(h)})));}}

#[cfg(test)] mod tests {
    use super::*;
    #[test] fn history_attachment_metadata_excludes_capabilities(){
        let manifest=crate::media::Manifest::from_reader(&mut std::io::Cursor::new(b"file"),crate::media::MediaKind::Document,"test.bin".into(),"application/octet-stream".into()).unwrap();
        let row=crate::messaging::Message{id:"a".repeat(32),outgoing:false,text:String::new(),attachment:Some(manifest),reply_to:None,created_ms:1,edit_revision:0,local_reaction:None,remote_reaction:None,local_reaction_revision:0,remote_reaction_revision:0,status:crate::messaging::Status::Delivered,local_read:false,read_receipt_due:false,hidden:false};
        let result=history_json(vec![row],None);
        let item=&result["items"][0];
        assert_eq!(item["has_attachment"],json!(true));
        assert_eq!(item["attachment_info"],json!({"kind":"document","filename":"test.bin","mime":"application/octet-stream","bytes":4}));
        assert!(item.get("attachment").is_none());
    }
    #[test] fn command_schema_rejects_unknown_and_missing_fields(){assert!(serde_json::from_str::<Command>(r#"{"op":"send","peer":"x","text":"hello"}"#).is_err());for op in ["changes", "chain_height", "call_events", "network_reconnected"] { assert!(serde_json::from_str::<Command>(&format!(r#"{{"op":"{op}","secret":"x"}}"#)).is_err()); assert!(serde_json::from_str::<Command>(&format!(r#"{{"op":"{op}"}}"#)).is_ok()); assert!(serde_json::from_str::<Command>(&format!(r#"{{"op":"{op}","op":"{op}"}}"#)).is_err()); }}
    #[test]
    fn request_commands_reject_untrusted_extra_fields_and_unknown_actions() {
        for valid in [
            r#"{"op":"message_requests"}"#,
            r#"{"op":"message_requests","known":[]}"#,
            r#"{"op":"resolve_request","peer":"p","handle":"h","decision":"accept"}"#,
        ] { assert!(serde_json::from_str::<Command>(valid).is_ok()); }
        for invalid in [
            r#"{"op":"message_requests","approved":true}"#,
            r#"{"op":"resolve_request","peer":"p","decision":"block"}"#,
            r#"{"op":"resolve_request","peer":"p","handle":"h","decision":"send"}"#,
            r#"{"op":"resolve_request","peer":"p","handle":"h","decision":"accept","verified":true}"#,
        ] { assert!(serde_json::from_str::<Command>(invalid).is_err()); }
    }
    #[test]
    fn notification_pass_is_bounded_fair_and_has_no_recipient_input() {
        let mut inbox = InboxSweep::default();
        let mut peers: Vec<_> = (0..128).map(|_| PeerId::random()).collect();
        peers.sort_unstable();
        for _ in 0..50 { inbox.schedule(peers.clone()); }
        assert_eq!(inbox.queue.len(), 128);
        for peer in &peers { assert_eq!(inbox.pop(), Some(*peer)); }
        assert!(inbox.queued.is_empty());
        inbox.schedule(peers.clone());
        assert_eq!(inbox.pop(), Some(peers[50]));
        for bad in ["peer", "token", "read", "name", "address", "aps"] {
            assert!(serde_json::from_value::<Command>(json!({"op":"mailbox_wake", (bad):"a"})).is_err());
        }
    }
    #[test]
    fn foreground_wakes_have_a_single_trailing_pass() {
        let start = Instant::now();
        let mut wake = NetworkWake::default();
        assert_eq!(wake.deadline(), None);
        assert!(!wake.take(start));
        assert!(wake.signal(start));
        assert_eq!(wake.deadline(), None);
        let end = start + Duration::from_millis(500);
        for ms in 0..500 {
            let at = start + Duration::from_millis(ms);
            assert!(!wake.signal(at));
            assert!(!wake.take(at));
            assert_eq!(wake.deadline(), Some(end));
        }
        assert!(wake.take(end));
        assert_eq!(wake.deadline(), None);
        assert!(!wake.take(end));
        assert!(!wake.take(start + Duration::from_secs(10)));
        assert!(wake.signal(start + Duration::from_secs(300)));
    }

    #[test]
    fn overdue_wake_coalesces_missed_deadlines_without_catch_up() {
        let start = Instant::now();
        let mut wake = NetworkWake::default();
        assert!(wake.signal(start));
        assert!(!wake.signal(start + Duration::from_millis(250)));
        let resumed = start + Duration::from_secs(120);
        assert!(wake.signal(resumed));
        assert!(!wake.take(resumed));
        assert_eq!(wake.deadline(), None);
        assert!(!wake.signal(resumed));
        assert_eq!(wake.deadline(), Some(resumed + Duration::from_millis(500)));
    }

    #[test]
    fn failed_prekey_dials_only_consume_the_matching_slot_once() {
        let peer = identity::Keypair::generate_ed25519().public().to_peer_id();
        let other = identity::Keypair::generate_ed25519().public().to_peer_id();
        let first = ConnectionId::new_unchecked(1);
        let second = ConnectionId::new_unchecked(2);
        let mut opening = Opening::from([
            (peer, (first, "local".to_owned())),
            (other, (second, "local".to_owned())),
        ]);
        assert_eq!(take_failed_opening(&mut opening, ConnectionId::new_unchecked(3)), None);
        assert_eq!(take_failed_opening(&mut opening, second), Some(other));
        assert_eq!(take_failed_opening(&mut opening, second), None);
        assert_eq!(opening.len(), 1);
        // An incoming connection already opened the session.
        assert!(opening.remove(&peer).is_some());
        assert_eq!(take_failed_opening(&mut opening, first), None);
    }

    #[test] fn invalid_ffi_does_not_dereference(){unsafe{assert_eq!(spyder_comm_host_command_v1(std::ptr::null_mut(),std::ptr::null(),0,std::ptr::null_mut(),0),-1);spyder_comm_host_close_v1(std::ptr::null_mut());}}
    #[test] fn lease_prevents_second_writer(){let p=std::env::temp_dir().join(format!("spyder-native-lease-{}",std::process::id()));let first=Lease::take(&p).unwrap();assert!(Lease::take(&p).is_err());drop(first);assert!(Lease::take(&p).is_ok());}
}
