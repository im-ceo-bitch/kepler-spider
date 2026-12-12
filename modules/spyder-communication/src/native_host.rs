//! Experimental native host. One OS thread owns the runtime and SQLite writer.
//! Only the trusted application may call this interface. Never feed arbitrary
//! network JSON directly into commands. No payment or recovery keys accepted.
use crate::{binding::SignedBinding, messaging::{Action,Incoming,Messenger}, runtime::{CheckpointStore,Runtime}, signal_durable::DurableSignal, storage::Store, transport};
use libp2p::{identity, PeerId, request_response::{Event as NetworkEvent,Message as NetworkMessage,OutboundRequestId},swarm::SwarmEvent};
use crate::{prekey,transport::BehaviourEvent,call_host, calls::EndReason};
use serde::{Deserialize,Serialize};
use libsignal_protocol as sig;
use serde_json::{json,Value};
use spider_chain::{consensus::ValidatorSet,identity::DeviceRole,light_node::{Checkpoint,FreshnessPolicy,LightNode,TrustAnchor}};
use std::{collections::{HashSet,HashMap},ffi::c_void,path::PathBuf,sync::{mpsc,Mutex,OnceLock},thread,time::{Duration,Instant,SystemTime,UNIX_EPOCH}};
use zeroize::Zeroizing;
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
#[serde(tag="op",rename_all="snake_case",deny_unknown_fields)]
enum Command {
    UpdateChain { evidence:Vec<String>, snapshot:String },
    FollowChain { evidence:Vec<String> },
    ChainHeight {},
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
    HistoryLocal { handle:String, before:Option<u64>, limit:usize },
    Listen { address:String },
    Send { peer:String, text:String, client_id:String, #[serde(default)] reply_to:Option<String> },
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
struct Host { activity:HashMap<PeerId,((u64,u64),(u64,u64))>, engine:Engine, peers:HashSet<PeerId>, max_age_ms:u64,max_future_ms:u64,min_height:u64, revision:u64, local_signed:Option<SignedBinding>, pending_prekeys:HashMap<OutboundRequestId,PeerId>, failed_prekeys:HashSet<PeerId>, calls:call_host::HostCalls, call_clock:Instant, dispatch_cursor:usize }
impl Host {
    fn policy(&self)->FreshnessPolicy{FreshnessPolicy{now_ms:now(),max_age_ms:self.max_age_ms,max_future_ms:self.max_future_ms,min_height:self.min_height}}
    fn changed(&mut self){self.revision=self.revision.saturating_add(1);}
    fn call_now(&self)->u64{self.call_clock.elapsed().as_millis().min(u64::MAX as u128) as u64}
    fn check_calls(&mut self,t:u64){
        let monotonic=self.call_now();self.calls.tick(monotonic);
        if let Some(p)=self.calls.peer(){if self.engine.call_context(p,t).ok().map(|(scope,_)|scope)!=self.calls.current_context(){self.calls.invalidate(EndReason::Failed);}}
    }
    fn incoming(&mut self,p:PeerId,event:Incoming,t:u64){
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
        let policy=self.policy();let t=policy.now_ms;self.check_calls(t);
        let v=match c {
            Command::UpdateChain{evidence,snapshot}=>{self.engine.update_chain(&evidence.into_iter().map(String::into_bytes).collect::<Vec<_>>(),snapshot.into_bytes(),policy)?;json!(null)},
            Command::FollowChain{evidence}=>json!(self.engine.follow_chain(&evidence.into_iter().map(String::into_bytes).collect::<Vec<_>>(),policy)?),
            Command::ChainHeight {}=>json!(self.engine.chain_height()),
            Command::InstallLocal{signed,identity}=>{self.engine.install_local(&signed,&identity,DeviceRole::Wallet,policy)?;self.local_signed=Some(signed);json!(null)},
            Command::PrepareSignal{identity_key}=>{let secret=Zeroizing::new(identity_key);let raw=Zeroizing::new(unhex(&secret,512)?);let key=sig::IdentityKeyPair::try_from(raw.as_slice()).map_err(signal_err)?;self.engine.prepare_signal(t,&key)?;json!(null)},
            Command::EnsureSession{peer:p,local_name}=>{
                let p=peer(&p)?;
                if self.engine.signal_ready(p,t)?{self.failed_prekeys.remove(&p);json!("ready")}
                else if self.pending_prekeys.values().any(|id|*id==p){json!("pending")}
                else if self.failed_prekeys.remove(&p){json!("rejected")}
                else {
                    if self.pending_prekeys.len()>=16{return Err("prekey request limit".into())}
                    let signed=self.local_signed.clone().ok_or("local binding missing")?;
                    if self.engine.resolve(&local_name,policy)?!=signed.binding.identity_id{return Err("local name mismatch".into())}
                    let id=self.engine.request_prekey(p,prekey::Request{name:local_name,signed},t)?;
                    self.pending_prekeys.insert(id,p);json!("pending")
                }
            },
            Command::Search{prefix,limit}=>json!(self.engine.search(&prefix,limit,policy)?),
            Command::Resolve{name}=>json!(self.engine.resolve(&name,policy)?),
            Command::OwnName{identity}=>json!(self.engine.active_name(&identity,policy)?),
            Command::InstallPeer{name,identity,signed}=>{let p=self.engine.install_named_peer(&name,&identity,&signed,DeviceRole::Wallet,policy)?;self.peers.insert(p);json!(p.to_string())},
            Command::Address{peer:p,address}=>{self.engine.add_direct_address(peer(&p)?,address.parse().map_err(|_|"invalid address")?,t)?;json!(null)},
            Command::ConfigureMailboxes{peer:p,read,write}=>{let p=peer(&p)?;let conversation=self.engine.conversation_handle(p,t)?;if read.len()>3||write.len()>3{return Err("too many mailbox routes".into())}let reads=read.into_iter().map(|r|Ok(crate::mailbox_transport::ReadRoute{relay:peer(&r.relay)?,read:capability(r.read)?,conversation:conversation.clone()})).collect::<R<Vec<_>>>()?;let writes=write.into_iter().map(|r|Ok(crate::mailbox_transport::WriteRoute{relay:peer(&r.relay)?,mailbox:unhex(&r.mailbox,32)?.try_into().map_err(|_|"invalid mailbox")?,write:capability(r.write)?})).collect::<R<Vec<_>>>()?;self.engine.configure_mailboxes(p,reads,writes,t)?;json!(null)},
            Command::ImportMailboxPlan{plan}=>{let p=peer(&plan.peer)?;self.engine.import_mailbox_plan(p,plan,t)?;json!(null)},
            Command::MailboxAddress{relay,address}=>{self.engine.add_mailbox_address(peer(&relay)?,address.parse().map_err(|_|"invalid address")?)?;json!(null)},
            Command::Conversation{peer:p}=>json!(self.engine.conversation_handle(peer(&p)?,t)?),
            Command::HistoryLocal{handle,before,limit}=>{let(items,next)=self.engine.history_local(&handle,before,limit.min(32))?;history_json(items,next)},
            Command::Listen{address}=>{self.engine.listen(address.parse().map_err(|_|"invalid address")?)?;json!(null)},
            Command::Send{peer:p,text,client_id,reply_to}=>{let p=peer(&p)?;let event=self.engine.send_with_client_id(p,Action::Text{text,reply_to},&client_id,t).await?;let _=self.engine.dispatch(p,now());self.changed();json!({"id":event.id,"committed":true})},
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
                let(manifest,bytes)=self.engine.export_attachment(peer(&p)?,&id,outgoing,t)?;
                let page=crate::media::EXPORT_PAGE_BYTES;
                if offset%page!=0 || offset>=bytes.len(){return Err("invalid export offset".into())}
                let end=offset.saturating_add(page).min(bytes.len());
                json!({"filename":manifest.filename,"mime":manifest.mime,"kind":manifest.kind,"offset":offset,"total":bytes.len(),"next":if end<bytes.len(){Some(end)}else{None},"data_hex":hex::encode(&bytes[offset..end])})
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
            Command::Changes {}=>json!(self.revision),
        };self.check_calls(now());Ok(v)
    }
    async fn network(&mut self,event:SwarmEvent<BehaviourEvent>){
        let policy=self.policy();let t=policy.now_ms;
        match event {
            SwarmEvent::Behaviour(BehaviourEvent::Prekeys(NetworkEvent::Message{peer,message,..}))=>match message{
                NetworkMessage::Request{request,channel,..}=>{
                    let result=(||->R<Vec<u8>>{
                        self.engine.install_prekey_request(peer,&request.name,&request.signed,policy)?;
                        self.peers.insert(peer);
                        let data=self.engine.allocate_prekey(peer,t,|bundle|serde_json::to_vec(&Bundle::from_signal(bundle)?).map_err(signal_err))?;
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
            other=>{if let Ok(Some((p,incoming)))=self.engine.process_network(other,t).await{self.incoming(p,incoming,now());}}
        }
        self.changed();
    }
    async fn run(mut self,mut rx:tokio::sync::mpsc::Receiver<Job>){
        let mut tick=tokio::time::interval(Duration::from_secs(2));tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        loop { while let Some((p,incoming))=self.engine.take_incoming(){self.incoming(p,incoming,now());} tokio::select! {
            job=rx.recv()=>{let Some(job)=job else {break};let out=match serde_json::from_slice::<Command>(&job.input){Ok(cmd)=>match self.command(cmd).await {Ok(v)=>json!({"ok":true,"value":v}),Err(_)=>json!({"ok":false,"error":"command rejected"})},Err(_)=>json!({"ok":false,"error":"invalid command"})};let _=job.reply.send(serde_json::to_vec(&out).unwrap_or_else(|_|b"{\"ok\":false}".to_vec()));},
            _=tick.tick()=>{let t=now();self.check_calls(t);let mut expired=false;self.activity.retain(|_,entry|{if entry.0.1!=0&&entry.0.1<=t{entry.0.1=0;expired=true;}if entry.1.1!=0&&entry.1.1<=t{entry.1.1=0;expired=true;}entry.0.0.saturating_add(30_000)>t||entry.1.0.saturating_add(30_000)>t});if expired{self.changed();}self.engine.maintain_direct_network();let mut peers:Vec<_>=self.peers.iter().copied().collect();peers.sort_by_key(|p|p.to_string());if !peers.is_empty(){let offset=self.dispatch_cursor%peers.len();peers.rotate_left(offset);self.dispatch_cursor=(offset+1)%peers.len();}for p in peers{let _=self.engine.dispatch(p,t);let _=self.engine.fetch_mailboxes(p,t);}},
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
    fn start(config:Config, key:Zeroizing<[u8;32]>, transport_key:Zeroizing<Vec<u8>>, callback:Persist, context:usize)->R<Self>{
        if config.max_age_ms==0||config.max_age_ms>24*60*60*1000||config.max_future_ms>60_000||config.checkpoint.as_ref().map_or(0,|c|c.height)<config.min_height{return Err("invalid trust policy".into())}
        let lease=Lease::take(&config.database)?;
        let (tx,rx)=tokio::sync::mpsc::channel(8);let (ready,started)=mpsc::sync_channel(1);
        let worker=thread::Builder::new().name("spyder-messenger".into()).spawn(move||{
            let _lease=lease;
            let result=(||->R<_>{let rt=tokio::runtime::Builder::new_current_thread().enable_all().build().map_err(|_|"runtime unavailable")?;
                let host=rt.block_on(async {let node=match config.checkpoint{Some(c)=>LightNode::resume_trusted(config.anchor,config.validators,c)?,None=>LightNode::new(config.anchor,config.validators)?};
                    let transport_key=identity::Keypair::from_protobuf_encoding(&transport_key).map_err(|_|"transport key rejected")?;
                    let swarm=transport::build(transport_key).map_err(|_|"transport unavailable")?;
                    let store=Store::open(&_lease.0,key)?;
                    let mut engine=Runtime::new(node,Saver{callback,context},swarm,Messenger::new(store),DurableSignal);
                    engine.configure_direct_network(&config.relay_addresses)?;
                    Ok::<_,String>(Host{activity:HashMap::new(),engine,peers:HashSet::new(),max_age_ms:config.max_age_ms,max_future_ms:config.max_future_ms,min_height:config.min_height,revision:0,local_signed:None,pending_prekeys:HashMap::new(),failed_prekeys:HashSet::new(),calls:call_host::HostCalls::default(),call_clock:Instant::now(),dispatch_cursor:0})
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
    if config.is_null()||len==0||len>MAX_CONFIG||key.is_null()||transport.is_null()||transport_len==0||transport_len>512{return std::ptr::null_mut()}
    std::panic::catch_unwind(||{let Some(callback)=persist else{return std::ptr::null_mut()};let Ok(c)=serde_json::from_slice(unsafe{std::slice::from_raw_parts(config,len)})else{return std::ptr::null_mut()};let mut k=Zeroizing::new([0u8;32]);k.copy_from_slice(unsafe{std::slice::from_raw_parts(key,32)});let tk=Zeroizing::new(unsafe{std::slice::from_raw_parts(transport,transport_len)}.to_vec());NativeHost::start(c,k,tk,callback,context as usize).map(|h|Box::into_raw(Box::new(h))).unwrap_or(std::ptr::null_mut())}).unwrap_or(std::ptr::null_mut())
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
    #[test] fn command_schema_rejects_unknown_and_missing_fields(){assert!(serde_json::from_str::<Command>(r#"{"op":"send","peer":"x","text":"hello"}"#).is_err());for op in ["changes", "chain_height", "call_events"] { assert!(serde_json::from_str::<Command>(&format!(r#"{{"op":"{op}","secret":"x"}}"#)).is_err()); assert!(serde_json::from_str::<Command>(&format!(r#"{{"op":"{op}"}}"#)).is_ok()); assert!(serde_json::from_str::<Command>(&format!(r#"{{"op":"{op}","op":"{op}"}}"#)).is_err()); }}
    #[test] fn invalid_ffi_does_not_dereference(){unsafe{assert_eq!(spyder_comm_host_command_v1(std::ptr::null_mut(),std::ptr::null(),0,std::ptr::null_mut(),0),-1);spyder_comm_host_close_v1(std::ptr::null_mut());}}
    #[test] fn lease_prevents_second_writer(){let p=std::env::temp_dir().join(format!("spyder-native-lease-{}",std::process::id()));let first=Lease::take(&p).unwrap();assert!(Lease::take(&p).is_err());drop(first);assert!(Lease::take(&p).is_ok());}
}
