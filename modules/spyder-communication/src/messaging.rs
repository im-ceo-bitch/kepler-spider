//! Block 05: durable one-device messaging state machine. Single writer per local
//! device database. A transactional, audited Signal adapter is REQUIRED; the
//! in-memory Block 04 LabSession intentionally does not implement this trait.
#[cfg(all(feature="transport",feature="signal-lab"))]
pub(crate) mod requests;
#[cfg(feature="transport")]
mod continuity;
use crate::{binding::VerifiedBinding, storage::Store, wire::CipherFrame};
use rand_core::{OsRng,RngCore};
use serde::{Deserialize,Serialize,de::DeserializeOwned};
use sha2::{Digest,Sha256};
use std::collections::{BTreeMap,HashSet};
use zeroize::Zeroizing;
const MAX_TEXT:usize=16*1024;
const MAX_EVENT:usize=24*1024;
pub(crate) const MAX_PENDING:usize=512;
const MAX_RATCHET_WRITES:usize=40;
const NS:&str="im-v1";
const RATCHET:&str="im-ratchet-v1";
type R<T>=Result<T,String>;
fn hash(parts:&[&[u8]])->String { let mut h=Sha256::new(); for p in parts {h.update((p.len() as u64).to_be_bytes());h.update(p);} hex::encode(h.finalize()) }
fn id()->R<String>{let mut b=[0;16];OsRng.try_fill_bytes(&mut b).map_err(|_|"randomness unavailable")?;Ok(hex::encode(b))}
fn valid_id(s:&str)->bool{s.len()==32&&s.bytes().all(|b| b.is_ascii_digit()||(b'a'..=b'f').contains(&b))}
fn valid_client_id(s: &str) -> bool {
    valid_id(s) || (s.len() == 36 && s.bytes().enumerate().all(|(i, b)| {
        if matches!(i, 8 | 13 | 18 | 23) { b == b'-' }
        else { b.is_ascii_digit() || (b'a'..=b'f').contains(&b) }
    }))
}
fn check_id(s:&str)->R<()> {if valid_id(s){Ok(())}else{Err("invalid event id".into())}}
fn encode<T:Serialize>(v:&T)->R<Vec<u8>>{serde_json::to_vec(v).map_err(|_|"serialization failed".into())}
fn load<T:DeserializeOwned>(store:&Store,ns:&str,key:&str)->R<Option<T>>{store.get(ns,key)?.map(|v|serde_json::from_slice(&v).map_err(|_|"invalid stored record".into())).transpose()}

#[derive(Clone,Debug,Serialize,Deserialize,PartialEq,Eq)]
#[serde(tag="type",rename_all="snake_case",deny_unknown_fields)]
pub enum Action {
    Text { text:String, reply_to:Option<String> },
    Attachment { manifest:crate::media::Manifest, caption:Option<String>, reply_to:Option<String> },
    Edit { target:String, text:String, revision:u64 },
    Reaction { target:String, emoji:Option<String>, revision:u64 },
    Receipt { target:String, level:ReceiptLevel },
    Typing { active:bool },
    Presence { online:bool },
    CallSignal { signal:crate::calls::Signal },
}
#[derive(Clone,Copy,Debug,Serialize,Deserialize,PartialEq,Eq,PartialOrd,Ord)]
#[serde(rename_all="snake_case")]
pub enum ReceiptLevel { Delivered, Read }
#[derive(Clone,Copy,Debug,Serialize,Deserialize,PartialEq,Eq,PartialOrd,Ord)]
#[serde(rename_all="snake_case")]
pub enum Status { Queued, Sent, Delivered, Read }
impl Action {
    fn validate(&self)->R<()> {
        let text_ok=|s:&str| !s.trim().is_empty()&&s.len()<=MAX_TEXT;
        match self {
            Self::Text{text,reply_to}=>{if !text_ok(text){return Err("invalid text".into())} if let Some(t)=reply_to{check_id(t)?;}},
            Self::Attachment{manifest,caption,reply_to}=>{manifest.validate()?;if caption.as_ref().is_some_and(|s|!text_ok(s)){return Err("invalid caption".into())}if let Some(t)=reply_to{check_id(t)?;}},
            Self::Edit{target,text,revision}=>{check_id(target)?;if !text_ok(text)||*revision==0{return Err("invalid edit".into())}},
            Self::Reaction{target,emoji,revision}=>{check_id(target)?;if *revision==0||emoji.as_ref().is_some_and(|s|s.trim().is_empty()||s.len()>64||s.chars().any(char::is_control)){return Err("invalid reaction".into())}},
            Self::Receipt{target,..}=>check_id(target)?, Self::CallSignal{signal}=>signal.validate()?, _=>{}
        } Ok(())
    }
    fn ephemeral(&self)->bool{matches!(self,Self::Typing{..}|Self::Presence{..})}
    fn content(&self)->bool{matches!(self,Self::Text{..}|Self::Attachment{..}|Self::Edit{..}|Self::Reaction{..})}
}
#[derive(Clone,Debug,Serialize,Deserialize,PartialEq,Eq)]
#[serde(deny_unknown_fields)]
pub struct Event { pub version:u8,pub id:String,pub created_ms:u64,pub action:Action }
impl Event {fn new(action:Action,now:u64)->R<Self>{action.validate()?;Ok(Self{version:1,id:id()?,created_ms:now,action})}
    fn validate(&self)->R<()>{if self.version!=1{return Err("unknown event version".into())}check_id(&self.id)?;self.action.validate()}
    fn wire_bytes(&self)->R<Zeroizing<Vec<u8>>>{let b=Zeroizing::new(encode(self)?);if b.len()>MAX_EVENT{return Err("event too large".into())}Ok(b)}
    fn decode(bytes:&[u8])->R<Self>{if bytes.is_empty()||bytes.len()>MAX_EVENT{return Err("invalid event size".into())}let e:Self=serde_json::from_slice(bytes).map_err(|_|"invalid event")?;e.validate()?;Ok(e)}
}
#[derive(Clone,Debug,Serialize,Deserialize)]
pub struct Message {pub id:String,pub outgoing:bool,pub text:String,#[serde(default)] pub attachment:Option<crate::media::Manifest>,pub reply_to:Option<String>,pub created_ms:u64,pub edit_revision:u64,pub local_reaction:Option<String>,pub remote_reaction:Option<String>,pub local_reaction_revision:u64,pub remote_reaction_revision:u64,pub status:Status,pub local_read:bool,pub read_receipt_due:bool,pub hidden:bool}
#[derive(Clone,Debug,Serialize,Deserialize)]
struct Pending {event:Event,frame:CipherFrame,crypto_context:String}
#[derive(Clone,Debug,Serialize,Deserialize)]
struct QueueEntry {id:String,attempts:u32,next_ms:u64,last_attempt_ms:Option<u64>,receipt:bool,read_receipt:bool,#[serde(default)] direct_accepted:bool}
impl QueueEntry {
    fn due(&self, now: u64, wake: u64, share_read: bool) -> bool {
        if self.read_receipt && !share_read { return false; }
        // A backwards clock adjustment must not postpone a committed message.
        match self.last_attempt_ms {
            None => true,
            Some(last) => last > now || self.next_ms <= now || (last < wake && wake <= now),
        }
    }
}
#[derive(Clone,Debug)]
pub struct Dispatch {pub event_id:String,pub frame:CipherFrame,pub attempt:u32,pub direct_accepted:bool,pub created_ms:u64}
#[derive(Clone,Debug,Serialize,Deserialize)]
pub struct Preferences {pub blocked:bool,pub muted:bool,pub share_read:bool,pub share_activity:bool}
impl Default for Preferences {fn default()->Self{Self::normal()}}
impl Preferences { pub fn normal()->Self{Self{blocked:false,muted:false,share_read:true,share_activity:true}} }
#[derive(Clone,Debug,Default,Serialize,Deserialize)]
pub struct LocalChatState {#[serde(default)] pub favorite_contact:bool, #[serde(default)] pub hidden_contact:bool, pub pinned:bool,pub archived:bool,pub pinned_message:Option<String>,pub draft:String,pub draft_reply:Option<String>,
    // The protected local journal owns this identifier. It never enters
    // the peer protocol. Older drafts have no outstanding attempt.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub draft_client_id: Option<String>,
}
#[derive(Clone,Debug,Deserialize)]
#[serde(tag="kind",rename_all="snake_case",deny_unknown_fields)]
pub enum LocalChatChange {BlockContact{value:bool},ShareRead{value:bool},ShareActivity{value:bool},FavoriteContact{value:bool},HideContact{value:bool},Pin{value:bool},Archive{value:bool},PinMessage{id:Option<String>},Draft{text:String,reply:Option<String>}}
#[derive(Clone,Debug)]
pub enum Incoming { Duplicate, Content {event:Event, muted:bool}, Receipt {target:String,level:ReceiptLevel}, Activity {event:Event,expires_ms:u64}, CallSignal {signal:crate::calls::Signal,expires_ms:u64}, Ignored }

/// A scoped overlay for protocol records. All writes remain staged until the
/// message journal and ciphertext queue can commit in the same SQLite tx.
/// Local/prekey state can be shared by sessions of the same local device.
/// Never write keys to a second store, mutate an external in-memory ratchet,
/// publish a prekey consumption, or emit a packet before commit succeeds.
pub struct RatchetTxn<'a>{store:&'a Store,local:String,writes:BTreeMap<String,Zeroizing<Vec<u8>>>}
impl<'a> RatchetTxn<'a>{
    fn new(store:&'a Store,local:String)->Self{Self{store,local,writes:BTreeMap::new()}}
    fn key(&self,key:&str)->R<String>{if key.is_empty()||key.len()>160||!key.is_ascii(){return Err("invalid protocol record key".into())}Ok(hash(&[self.local.as_bytes(),key.as_bytes()]))}
    pub fn get(&self,key:&str)->R<Option<Zeroizing<Vec<u8>>>>{let k=self.key(key)?;let raw=if let Some(v)=self.writes.get(&k){Some(Zeroizing::new(v.to_vec()))}else{self.store.get(RATCHET,&k)?};match raw {None=>Ok(None),Some(v) if v.as_slice()==[0]=>Ok(None),Some(v) if v.first()==Some(&1)=>Ok(Some(Zeroizing::new(v[1..].to_vec()))),_=>Err("invalid protocol record".into())}}
    fn stage(&mut self,key:&str,value:Zeroizing<Vec<u8>>)->R<()>{let k=self.key(key)?;if value.len()>1024*1024+1||(!self.writes.contains_key(&k)&&self.writes.len()>=MAX_RATCHET_WRITES){return Err("protocol record limit".into())}self.writes.insert(k,value);Ok(())}
    pub fn put(&mut self,key:&str,value:Zeroizing<Vec<u8>>)->R<()>{if value.len()>1024*1024{return Err("protocol record limit".into())}let mut tagged=Zeroizing::new(Vec::with_capacity(value.len()+1));tagged.push(1);tagged.extend_from_slice(&value);self.stage(key,tagged)}
    /// Logical deletion of consumed prekeys/skipped keys in the same commit.
    /// Does not promise physical erasure of previous SQLite pages/backups.
    pub fn delete(&mut self,key:&str)->R<()>{self.stage(key,Zeroizing::new(vec![0]))}
}
/// Production implementor MUST authenticate both endpoint identities, enforce
/// the negotiated E2EE suite and persist all ratchet/prekey/identity changes via
/// the overlay. No implementation is supplied by Block 05. No plaintext fallback.
#[allow(async_fn_in_trait)]
pub trait TransactionalSession {
    async fn seal(&self,tx:&mut RatchetTxn<'_>,local:&VerifiedBinding,peer:&VerifiedBinding,plain:&[u8])->R<CipherFrame>;
    async fn open(&self,tx:&mut RatchetTxn<'_>,local:&VerifiedBinding,peer:&VerifiedBinding,frame:&CipherFrame)->R<Zeroizing<Vec<u8>>>;
}
#[derive(Clone)]
struct Scope{local:String,conversation:String,crypto_context:String}
impl Scope {
    fn verified(local:&VerifiedBinding,peer:&VerifiedBinding,now:u64)->R<Self>{let a=local.binding();let b=peer.binding();if !local.usable_at(now)||!peer.usable_at(now)||a.chain_id!=b.chain_id||a.genesis_hash!=b.genesis_hash||a.identity_id==b.identity_id{return Err("invalid or stale endpoint proof".into())}Ok(Self{local:hash(&[a.genesis_hash.as_bytes(),a.identity_id.as_bytes(),a.device_key.as_bytes(),a.signal_identity.as_bytes()]),conversation:hash(&[a.genesis_hash.as_bytes(),a.identity_id.as_bytes(),a.device_key.as_bytes(),b.identity_id.as_bytes(),b.device_key.as_bytes()]),crypto_context:hash(&[a.signal_identity.as_bytes(),b.signal_identity.as_bytes()])})}
    fn from_local_handle(handle:&str)->R<Self>{if handle.len()!=64||!handle.bytes().all(|b|b.is_ascii_digit()||(b'a'..=b'f').contains(&b)){return Err("invalid local conversation handle".into())}Ok(Self{local:String::new(),conversation:handle.into(),crypto_context:String::new()})}
    fn key(&self,kind:&str,id:&str)->String{hash(&[self.conversation.as_bytes(),kind.as_bytes(),id.as_bytes()])}
}
struct Batch{records:BTreeMap<String,Zeroizing<Vec<u8>>>}
impl Batch{
    fn new()->Self{Self{records:BTreeMap::new()}}
    fn commit_preferences(self, store: &mut Store) -> R<()> {
        let rows: Vec<_> = self.records.iter()
            .map(|(key, value)| (NS, key.as_str(), value.as_slice()))
            .collect();
        store.put_privacy_batch(&rows)
    }
    fn put<T:Serialize>(&mut self,k:String,v:&T)->R<()>{self.records.insert(k,Zeroizing::new(encode(v)?));Ok(())}
    fn get<T:DeserializeOwned>(&self,s:&Store,k:&str)->R<Option<T>>{if let Some(v)=self.records.get(k){return serde_json::from_slice(v).map(Some).map_err(|_|"invalid staged record".into())}load(s,NS,k)}
    fn commit(self,s:&mut Store,ratchet:BTreeMap<String,Zeroizing<Vec<u8>>>)->R<()>{let mut rows:Vec<(&str,&str,&[u8])>=self.records.iter().map(|(k,v)|(NS,k.as_str(),v.as_slice())).collect();rows.extend(ratchet.iter().map(|(k,v)|(RATCHET,k.as_str(),v.as_slice())));s.put_batch(&rows)}
}
fn message(s:&Store,b:&Batch,c:&Scope,id:&str)->R<Message>{b.get(s,&c.key("message",id))?.ok_or("unknown message".into())}
fn queue(s:&Store,b:&Batch,c:&Scope)->R<Vec<QueueEntry>>{Ok(b.get(s,&c.key("pending",""))?.unwrap_or_default())}
fn enqueue(s:&Store,b:&mut Batch,c:&Scope,e:Event,frame:CipherFrame,now:u64)->R<()>{frame.validate()?;let mut entries=queue(s,b,c)?;if entries.len()>=MAX_PENDING|| (e.action.content()&&entries.len()>=MAX_PENDING-32)||entries.iter().any(|i|i.id==e.id){return Err("outbox capacity or duplicate event".into())}
    entries.push(QueueEntry{id:e.id.clone(),attempts:0,next_ms:now,last_attempt_ms:None,direct_accepted:false,receipt:matches!(e.action,Action::Receipt{..}),read_receipt:matches!(e.action,Action::Receipt{level:ReceiptLevel::Read,..})});b.put(c.key("pending",""),&entries)?;b.put(c.key("packet",&e.id),&Pending{event:e,frame,crypto_context:c.crypto_context.clone()})}
fn remove_pending(s:&Store,b:&mut Batch,c:&Scope,target:&str)->R<()>{let mut entries=queue(s,b,c)?;entries.retain(|i|i.id!=target);b.put(c.key("pending",""),&entries)?; // overwrite old encrypted frame, no unbounded inactive ciphertext retention
    b.put(c.key("packet",target),&Option::<Pending>::None)}
fn append(s:&Store,b:&mut Batch,c:&Scope,e:&Event,outgoing:bool)->R<()> {
    // Every durable content event is unique. Incoming ID collision with a local
    // event is rejected, preventing a peer from replacing a local message.
    let event_key=c.key("event",&e.id);if b.get::<(Event,bool)>(s,&event_key)?.is_some(){return Err("event id collision".into())}
    match &e.action {
        Action::Text{text,reply_to}=>{
            let seq:u64=b.get(s,&c.key("seq",""))?.unwrap_or(0);let seq=seq.checked_add(1).ok_or("history limit")?;
            let m=Message{id:e.id.clone(),outgoing,text:text.clone(),attachment:None,reply_to:reply_to.clone(),created_ms:e.created_ms,edit_revision:0,local_reaction:None,remote_reaction:None,local_reaction_revision:0,remote_reaction_revision:0,status:if outgoing{Status::Queued}else{Status::Delivered},local_read:false,read_receipt_due:false,hidden:false};
            b.put(c.key("message",&e.id),&m)?;b.put(c.key("seq",""),&seq)?;b.put(c.key("history",&seq.to_string()),&e.id)?;
            #[cfg(all(feature="transport",feature="signal-lab"))]
            requests::record_message(s,b,c,seq,&e.id,outgoing)?;
        },
        Action::Attachment{manifest,caption,reply_to}=>{
            let seq:u64=b.get(s,&c.key("seq",""))?.unwrap_or(0);let seq=seq.checked_add(1).ok_or("history limit")?;
            let m=Message{id:e.id.clone(),outgoing,text:caption.clone().unwrap_or_default(),attachment:Some(manifest.clone()),reply_to:reply_to.clone(),created_ms:e.created_ms,edit_revision:0,local_reaction:None,remote_reaction:None,local_reaction_revision:0,remote_reaction_revision:0,status:if outgoing{Status::Queued}else{Status::Delivered},local_read:false,read_receipt_due:false,hidden:false};
            b.put(c.key("message",&e.id),&m)?;b.put(c.key("seq",""),&seq)?;b.put(c.key("history",&seq.to_string()),&e.id)?;
            #[cfg(all(feature="transport",feature="signal-lab"))]
            requests::record_message(s,b,c,seq,&e.id,outgoing)?;
            if outgoing {b.put(c.key("media-object",&hex::encode(manifest.id)),&e.id)?;}
        },
        Action::Edit{target,text,revision}=>{let mut m=message(s,b,c,target)?;if m.outgoing!=outgoing{return Err("edit author mismatch".into())}if *revision>m.edit_revision {m.edit_revision=*revision;m.text=text.clone();b.put(c.key("message",target),&m)?;}},
        Action::Reaction{target,emoji,revision}=>{let mut m=message(s,b,c,target)?;let (r,v)=if outgoing{(&mut m.local_reaction_revision,&mut m.local_reaction)}else{(&mut m.remote_reaction_revision,&mut m.remote_reaction)};if *revision>*r{*r=*revision;*v=emoji.clone();b.put(c.key("message",target),&m)?;}},
        _=>return Err("not durable content".into()),
    }
    b.put(event_key,&(e,outgoing))
}
fn apply_receipt(s:&Store,b:&mut Batch,c:&Scope,target:&str,level:ReceiptLevel)->R<()> {
    let (e,outgoing):(Event,bool)=b.get(s,&c.key("event",target))?.ok_or("receipt target unknown")?;
    let packet:Option<Pending>=b.get::<Option<Pending>>(s,&c.key("packet",target))?.flatten();if packet.is_some_and(|p|p.crypto_context!=c.crypto_context){return Err("receipt session changed; explicit rekey required".into())}
    if !outgoing||!e.action.content(){return Err("receipt author mismatch".into())}
    if level==ReceiptLevel::Read&&!matches!(e.action,Action::Text{..}|Action::Attachment{..}){return Err("read receipt must target message".into())}
    if matches!(e.action,Action::Text{..}|Action::Attachment{..}) {let mut m=message(s,b,c,target)?;m.status=m.status.max(if level==ReceiptLevel::Read{Status::Read}else{Status::Delivered});b.put(c.key("message",target),&m)?;}
    remove_pending(s,b,c,target)
}
fn e_is_ephemeral_result(r:&Incoming)->bool{matches!(r,Incoming::Activity{..}|Incoming::CallSignal{..}|Incoming::Ignored)}
fn wire_key(c:&Scope,f:&CipherFrame)->String{c.key("wire",&hash(&[c.crypto_context.as_bytes(),&[f.version,f.kind],&f.ciphertext]))}

/// One instance per local device DB; drive from one actor/task. All public
/// mutating operations serialize through &mut self. Never open a second writer.
/// Per-host hints for skipping unchanged history reads. No plaintext,
/// persistent metadata or wall-clock ordering. Only durable row mutations
/// advance this counter. Eviction invalidates the entire older generation.
#[derive(Default)]
struct HistoryRevisions {
    sequence: u64,
    floor: u64,
    handles: BTreeMap<String, u64>,
}
impl HistoryRevisions {
    fn committed(&mut self, handle: &str) {
        self.sequence = self.sequence.saturating_add(1);
        if self.handles.len() >= 256 && !self.handles.contains_key(handle) {
            self.handles.clear();
            self.floor = self.sequence;
        }
        self.handles.insert(handle.to_owned(), self.sequence);
    }
    fn version(&self, handle: &str) -> u64 {
        self.handles.get(handle).copied().unwrap_or(self.floor)
    }
}

pub struct Messenger {store:Store, history_revisions:HistoryRevisions}
impl Messenger {
    pub fn new(store:Store)->Self{Self{store,history_revisions:HistoryRevisions::default()}}
    #[cfg(all(feature = "transport", feature = "signal-lab"))]
    pub(crate) fn history_sequence(&self) -> u64 {
        self.history_revisions.sequence
    }
    pub(crate) fn history_version(&self, handle:&str)->u64 {
        self.history_revisions.version(handle)
    }
    #[cfg(feature="transport")]
    pub(crate) fn mailbox_routes(&self,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64)->R<Option<Zeroizing<Vec<u8>>>>{
        let c=Scope::verified(local,peer,now)?;
        self.store.get("mailbox-routes-v1",&c.key("routes",&c.crypto_context))
    }
    #[cfg(feature="transport")]
    pub(crate) fn save_mailbox_routes(&mut self,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64,bytes:&[u8])->R<()> {
        let c=Scope::verified(local,peer,now)?;
        self.store.put_batch(&[("mailbox-routes-v1",&c.key("routes",&c.crypto_context),bytes)])
    }
    #[cfg(feature="signal-lab")]
    fn signal_local_scope(local:&VerifiedBinding,now:u64)->R<String>{
        if !local.usable_at(now){return Err("stale local proof".into())}
        let a=local.binding();Ok(hash(&[a.genesis_hash.as_bytes(),a.identity_id.as_bytes(),a.device_key.as_bytes(),a.signal_identity.as_bytes()]))
    }
    /// Prepare local identity without issuing unused one-time prekeys on startup.
    #[cfg(feature="signal-lab")]
    pub fn prepare_signal(&mut self,local:&VerifiedBinding,now:u64,key:&libsignal_protocol::IdentityKeyPair)->R<()>{
        let scope=Self::signal_local_scope(local,now)?;let mut tx=RatchetTxn::new(&self.store,scope);
        crate::signal_durable::DurableSignal::prepare(&mut tx,local,key)?;let writes=tx.writes;if writes.is_empty(){return Ok(())}Batch::new().commit(&mut self.store,writes)
    }
    /// Returns the public bundle only AFTER a durable commit. The host must
    /// have verified the local binding for this independent Signal key pair.
    #[cfg(feature="signal-lab")]
    pub fn provision_signal(&mut self,local:&VerifiedBinding,now:u64,key:&libsignal_protocol::IdentityKeyPair)->R<libsignal_protocol::PreKeyBundle>{
        let scope=Self::signal_local_scope(local,now)?;let mut tx=RatchetTxn::new(&self.store,scope);
        let bundle=crate::signal_durable::DurableSignal::provision(&mut tx,local,key)?;let writes=tx.writes;Batch::new().commit(&mut self.store,writes)?;Ok(bundle)
    }
    #[cfg(feature="signal-lab")]
    pub fn replenish_signal(&mut self,local:&VerifiedBinding,now:u64)->R<libsignal_protocol::PreKeyBundle>{
        let scope=Self::signal_local_scope(local,now)?;let mut tx=RatchetTxn::new(&self.store,scope);
        let bundle=crate::signal_durable::DurableSignal::replenish(&mut tx,local)?;let writes=tx.writes;Batch::new().commit(&mut self.store,writes)?;Ok(bundle)
    }
    #[cfg(feature="signal-lab")]
    pub fn signal_ready(&self,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64)->R<bool>{let c=Scope::verified(local,peer,now)?;let tx=RatchetTxn::new(&self.store,c.local);crate::signal_durable::DurableSignal::ready(&tx,peer)}
    #[cfg(feature="signal-lab")]
    pub fn allocate_prekey(&mut self,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64,encode:impl FnOnce(libsignal_protocol::PreKeyBundle)->R<Vec<u8>>)->R<Vec<u8>>{
        let c=Scope::verified(local,peer,now)?;let mut tx=RatchetTxn::new(&self.store,c.local);
        let result=crate::signal_durable::DurableSignal::allocate(&mut tx,local,peer,encode)?;let writes=tx.writes;
        if !writes.is_empty(){Batch::new().commit(&mut self.store,writes)?;}Ok(result)
    }
    #[cfg(feature="signal-lab")]
    pub async fn establish_signal(&mut self,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64,bundle:&libsignal_protocol::PreKeyBundle)->R<()> {
        let c=Scope::verified(local,peer,now)?;let mut tx=RatchetTxn::new(&self.store,c.local);
        crate::signal_durable::DurableSignal::establish(&mut tx,local,peer,bundle).await?;let writes=tx.writes;Batch::new().commit(&mut self.store,writes)
    }
    fn prefs(&self,c:&Scope)->R<Preferences>{Ok(load(&self.store,NS,&c.key("prefs",""))?.unwrap_or_else(Preferences::normal))}
    /// Host persists this opaque handle with local contact state. It is NOT a
    /// remote identity proof. Offline access requires an unlocked local DB.
    pub fn conversation_handle(local:&VerifiedBinding,peer:&VerifiedBinding,now:u64)->R<String>{Ok(Scope::verified(local,peer,now)?.conversation)}
    pub fn local_preferences(&self,handle:&str)->R<Preferences>{self.prefs(&Scope::from_local_handle(handle)?)}
    fn stage_preferences(&self,c:&Scope,b:&mut Batch,p:&Preferences)->R<()> {
        // Cancel unsent read receipts in the same transaction, including when
        // sharing is immediately re-enabled. Already transmitted frames cannot be recalled.
        if !p.share_read || p.blocked {
            let mut entries=queue(&self.store,b,c)?;
            let cancelled:Vec<_>=entries.iter().filter(|e|e.read_receipt).map(|e|e.id.clone()).collect();
            if !cancelled.is_empty(){entries.retain(|e|!e.read_receipt);for id in cancelled{b.put(c.key("packet",&id),&Option::<Pending>::None)?;}b.put(c.key("pending",""),&entries)?;}
        }
        b.put(c.key("prefs",""),p)
    }
    pub fn set_preferences_local(&mut self,handle:&str,p:Preferences)->R<()>{let c=Scope::from_local_handle(handle)?;let mut b=Batch::new();self.stage_preferences(&c,&mut b,&p)?;b.commit_preferences(&mut self.store)}
    pub fn set_preferences(&mut self,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64,p:Preferences)->R<()>{let c=Scope::verified(local,peer,now)?;self.set_preferences_local(&c.conversation,p)}
    pub fn preferences(&self,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64)->R<Preferences>{self.prefs(&Scope::verified(local,peer,now)?)}
    pub(crate) fn stage_attachment(&mut self,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64,client_id:&str,kind:crate::media::MediaKind,filename:String,mime:String,data:&[u8])->R<crate::media::Manifest>{
        use crate::media::{Manifest,PILOT_BYTES};
        let c=Scope::verified(local,peer,now)?;
        if self.prefs(&c)?.blocked||!valid_id(client_id)||data.is_empty()||data.len()>PILOT_BYTES{return Err("attachment disallowed".into())}
        let stage=c.key("media-stage",client_id);
        if let Some(old)=load::<Manifest>(&self.store,"media-stage-v1",&stage)?{
            let digest:[u8;32]=Sha256::digest(data).into();
            if old.sha256!=digest||old.kind!=kind||old.filename!=filename||old.mime!=mime||old.bytes!=data.len() as u64{return Err("attachment retry conflict".into())}return Ok(old)
        }
        // Never replace the action of an already committed client ID.
        if load::<(String,String)>(&self.store,NS,&c.key("client-id",client_id))?.is_some(){return Err("client id already committed".into())}
        let manifest=Manifest::from_reader(&mut std::io::Cursor::new(data),kind,filename,mime)?;
        manifest.stage_pilot(&mut self.store,&stage,data)?;Ok(manifest)
    }
    pub(crate) fn attachment(&self,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64,id:&str,outgoing:bool)->R<crate::media::Manifest>{
        let c=Scope::verified(local,peer,now)?;check_id(id)?;if self.prefs(&c)?.blocked{return Err("attachment disallowed".into())}
        let msg=message(&self.store,&Batch::new(),&c,id)?;
        if msg.hidden||msg.outgoing!=outgoing{return Err("attachment unavailable".into())}
        let manifest=msg.attachment.ok_or("attachment unavailable")?;manifest.validate()?;
        if manifest.bytes>crate::media::PILOT_BYTES as u64{return Err("attachment exceeds pilot limit".into())}Ok(manifest)
    }
    #[cfg(feature="transport")]
    pub(crate) fn serve_attachment(&self,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64,remote:libp2p::PeerId,req:&crate::media_transport::Request)->crate::media_transport::Response{
        use crate::media_transport::Response;
        let result=(||->R<_>{let c=Scope::verified(local,peer,now)?;let id:String=load(&self.store,NS,&c.key("media-object",&hex::encode(req.object)))?.ok_or("attachment unavailable")?;
            let manifest=self.attachment(local,peer,now,&id,true)?;Ok(crate::media_transport::serve(&self.store,&manifest,remote,peer,now,req))})();result.unwrap_or(Response::Unavailable)
    }
    pub(crate) fn attachment_missing(&self,manifest:&crate::media::Manifest)->R<Vec<u32>>{
        if manifest.bytes>crate::media::PILOT_BYTES as u64{return Err("attachment exceeds pilot limit".into())}
        let mut missing=Vec::new();let mut cursor=Some(0);
        while let Some(start)=cursor{let (page,next)=manifest.missing(&self.store,start,256)?;missing.extend(page);cursor=next;}
        Ok(missing)
    }
    #[cfg(feature="transport")]
    pub(crate) fn accept_attachment(&mut self,downloads:&mut crate::media_transport::Downloads,manifest:&crate::media::Manifest,remote:libp2p::PeerId,id:libp2p::request_response::OutboundRequestId,response:crate::media_transport::Response)->R<u32>{downloads.response(&mut self.store,manifest,remote,id,response)}
    pub(crate) fn export_attachment(&self,manifest:&crate::media::Manifest)->R<Zeroizing<Vec<u8>>>{
        if manifest.bytes <= crate::media::EXPORT_PAGE_BYTES as u64 {
            return self.export_attachment_page(manifest, 0);
        }
        let mut bytes=Zeroizing::new(Vec::new());manifest.assemble(&self.store,&mut *bytes)?;Ok(bytes)
    }
    pub(crate) fn export_attachment_page(&self, manifest: &crate::media::Manifest, offset: usize) -> R<Zeroizing<Vec<u8>>> {
        manifest.verified_export_page(&self.store, offset)
    }
    /// A durable send is successful only after encrypted queue + history + ratchet commit.
    pub async fn send<S:TransactionalSession>(&mut self,engine:&S,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64,action:Action)->R<Event>{
        self.send_internal(engine,local,peer,now,action,None,true).await
    }
    /// UI retries MUST reuse a stable client ID. A retry after a lost response
    /// or process restart returns the already committed event, without advancing
    /// the ratchet or creating another message. IDs are scoped to a conversation.
    pub async fn send_with_client_id<S:TransactionalSession>(&mut self,engine:&S,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64,action:Action,client_id:&str)->R<Event>{
        if !valid_client_id(client_id){return Err("invalid client id".into())}
        self.send_internal(engine,local,peer,now,action,Some(client_id),true).await
    }
    fn prior_event(&self, c: &Scope, action: &Action, client_id: &str) -> R<Option<Event>> {
        let key = c.key("client-id", client_id);
        let Some((id, context)) = load::<(String, String)>(&self.store, NS, &key)? else {
            return Ok(None);
        };
        if context != c.crypto_context { return Err("client id session changed".into()); }
        let (old, local): (Event, bool) = load(&self.store, NS, &c.key("event", &id))?
            .ok_or("client id journal missing")?;
        if !local || old.id != id || &old.action != action {
            return Err("client id conflicts with committed action".into());
        }
        Ok(Some(old))
    }

    /// An explicit press first reserves a retry ID in the existing encrypted
    /// draft. A check after an interrupted command is strictly read-only, even
    /// if the ID is unknown. Neither mode enqueues network traffic.
    pub fn composer_draft(&mut self, local: &VerifiedBinding, peer: &VerifiedBinding,
        now: u64, handle: &str, action: Action, client_id: &str, check_only: bool,
    ) -> R<(LocalChatState, Option<String>)> {
        let c = Scope::verified(local, peer, now)?;
        if c.conversation != handle || !valid_client_id(client_id) || self.prefs(&c)?.blocked {
            return Err("composer unavailable".into());
        }
        action.validate()?;
        let Action::Text { text, reply_to } = &action else { return Err("composer expects text".into()); };
        let mut state = self.local_chat_state(handle)?;
        let committed = self.prior_event(&c, &action, client_id)?.map(|e| e.id);
        if check_only || committed.is_some() { return Ok((state, committed)); }
        let mut batch = Batch::new();
        if let Some(reply) = reply_to {
            if message(&self.store, &batch, &c, reply)?.hidden { return Err("hidden reply".into()); }
        }
        if let Some(previous) = state.draft_client_id.as_deref() {
            if &state.draft == text && &state.draft_reply == reply_to {
                // A newly constructed composer may have suggested a fresh ID.
                // Keep the one already reserved for this exact attempt.
                return Ok((state, None));
            }
            if previous == client_id { return Err("draft attempt changed".into()); }
        }
        state.draft_client_id = Some(client_id.to_owned());
        state.draft = text.clone();
        state.draft_reply = reply_to.clone();
        batch.put(c.key("local-chat-state", ""), &state)?;
        batch.commit(&mut self.store, BTreeMap::new())?;
        Ok((state, None))
    }

    /// A forward or report does not own the conversation's composer, even
    /// when the user has typed the very same text in that conversation.
    #[cfg(feature = "transport")]
    pub(crate) async fn send_independent_text<S: TransactionalSession>(&mut self, engine: &S,
        local: &VerifiedBinding, peer: &VerifiedBinding, now: u64, action: Action, client_id: &str,
    ) -> R<Event> {
        if !valid_client_id(client_id) || !matches!(action, Action::Text { .. }) {
            return Err("invalid text request".into());
        }
        self.send_internal(engine, local, peer, now, action, Some(client_id), false).await
    }

    async fn send_internal<S:TransactionalSession>(&mut self,engine:&S,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64,action:Action,client_id:Option<&str>,clear_draft:bool)->R<Event>{
        let c=Scope::verified(local,peer,now)?;if !action.content(){return Err("send disallowed".into())}action.validate()?;
        let mut b=Batch::new();
        let client_key=client_id.map(|id|c.key("client-id",id));
        if let Some(client_id) = client_id {
            if let Some(old) = self.prior_event(&c, &action, client_id)? { return Ok(old); }
        }
        if self.prefs(&c)?.blocked{return Err("send disallowed".into())}
        // A committed retry has already returned above. Never acknowledge a
        // fresh UI command that lost a revision race as a successful edit.
        // Low-level replay and incoming out-of-order events remain compatible.
        match &action {
            Action::Text{reply_to:Some(target),..}=>{if message(&self.store,&b,&c,target)?.hidden{return Err("hidden reply".into())}},
            Action::Edit { target, revision, .. } => {
                let m = message(&self.store, &b, &c, target)?;
                if m.hidden || !m.outgoing || m.attachment.is_some()
                    || (client_id.is_some() && *revision <= m.edit_revision)
                {
                    return Err("invalid edit target or revision".into());
                }
            },
            Action::Reaction { target, revision, .. } => {
                let m = message(&self.store, &b, &c, target)?;
                if m.hidden || (client_id.is_some() && *revision <= m.local_reaction_revision) {
                    return Err("invalid reaction target or revision".into());
                }
            },
            _=>{}
        }
        let e=Event::new(action,now)?;
        append(&self.store,&mut b,&c,&e,true)?;
        if let (true, Action::Text { text, reply_to }) = (clear_draft, &e.action) {
            let mut draft=self.local_chat_state(&c.conversation)?;
            let matching = if let Some(id) = draft.draft_client_id.as_deref() {
                // Forwarding the same text is a different action.
                Some(id) == client_id && &draft.draft == text
            } else {
                !draft.draft.is_empty() && draft.draft.trim() == text.as_str()
            };
            if matching && &draft.draft_reply == reply_to {
                draft.draft.clear();
                draft.draft_reply = None;
                draft.draft_client_id = None;
                b.put(c.key("local-chat-state", ""), &draft)?;
            }
        }
        let mut tx=RatchetTxn::new(&self.store,c.local.clone());let bytes=e.wire_bytes()?;let frame=engine.seal(&mut tx,local,peer,&bytes).await?;
        enqueue(&self.store,&mut b,&c,e.clone(),frame,now)?;
        if let Some(k)=client_key{b.put(k,&(e.id.clone(),c.crypto_context.clone()))?;}
        let writes=tx.writes;if writes.is_empty(){return Err("missing ratchet update".into())}b.commit(&mut self.store,writes)?;
        self.history_revisions.committed(&c.conversation);
        Ok(e)
    }
    /// Call only after transport peer binding authorization (or authenticated
    /// relay envelope routing). ACK the transport only after this returns Ok.
    /// A replay of identical ciphertext does not advance ratchet or duplicate UI.
    pub async fn receive<S:TransactionalSession>(&mut self,engine:&S,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64,frame:&CipherFrame)->R<Incoming>{
        let c=Scope::verified(local,peer,now)?;frame.validate()?;let prefs=self.prefs(&c)?;if prefs.blocked{return Err("blocked contact".into())}
        let wk=wire_key(&c,frame);if load::<bool>(&self.store,NS,&wk)?.unwrap_or(false){return Ok(Incoming::Duplicate)}
        let mut tx=RatchetTxn::new(&self.store,c.local.clone());let plain=engine.open(&mut tx,local,peer,frame).await?;let e=Event::decode(&plain)?;
        let mut b=Batch::new();let result=if e.action.content(){
            if let Some((old,local_author))=b.get::<(Event,bool)>(&self.store,&c.key("event",&e.id))?{if local_author||old!=e{return Err("conflicting event id".into())}Incoming::Duplicate}
            else{append(&self.store,&mut b,&c,&e,false)?;let receipt=Event::new(Action::Receipt{target:e.id.clone(),level:ReceiptLevel::Delivered},now)?;
                let bytes=receipt.wire_bytes()?;let encrypted=engine.seal(&mut tx,local,peer,&bytes).await?;
                enqueue(&self.store,&mut b,&c,receipt,encrypted,now)?;Incoming::Content{event:e,muted:prefs.muted}}
        }else if let Action::Receipt{target,level}=&e.action {apply_receipt(&self.store,&mut b,&c,target,*level)?;Incoming::Receipt{target:target.clone(),level:*level}}
        else if let Action::CallSignal{signal}=&e.action {
            let expires=e.created_ms.saturating_add(crate::calls::SIGNAL_TTL_MS);
            // Signal only after authenticated E2EE open, never add to history or
            // offline queue. Activity privacy does not disable calls.
            if e.created_ms>now.saturating_add(2_000)||expires<=now {Incoming::Ignored}
            else {Incoming::CallSignal{signal:signal.clone(),expires_ms:expires}}
        }
        else { // Activity is ephemeral: ignore expired/future events; never create a history row.
            let ttl=if matches!(e.action,Action::Typing{..}){5_000}else{30_000};let expires=e.created_ms.saturating_add(ttl);
            if !prefs.share_activity||e.created_ms>now.saturating_add(2_000)||expires<=now {Incoming::Ignored}else{Incoming::Activity{event:e,expires_ms:expires}}
        };
        if !e_is_ephemeral_result(&result){b.put(wk,&true)?;}let writes=tx.writes;if writes.is_empty(){return Err("missing ratchet update".into())}b.commit(&mut self.store,writes)?;
        if matches!(result, Incoming::Content{..} | Incoming::Receipt{..}) {
            self.history_revisions.committed(&c.conversation);
        }
        Ok(result)
    }
    /// Read receipt is an authenticated control event, queued durably. User can
    /// disable it; a local read flag still persists. Never read-mark on receive.
    pub fn mark_read_local(&mut self,handle:&str,target:&str)->R<()> {check_id(target)?;let c=Scope::from_local_handle(handle)?;let p=self.prefs(&c)?;let mut b=Batch::new();let mut m=message(&self.store,&b,&c,target)?;if m.outgoing||m.local_read{return Ok(())}m.local_read=true;m.read_receipt_due=p.share_read&&!p.blocked;b.put(c.key("message",target),&m)?;b.commit(&mut self.store,BTreeMap::new())?;
        self.history_revisions.committed(&c.conversation);
        Ok(())}
    /// In the native app an unread row is the retry signal. Never make it
    /// disappear from that set before the receipt and session writes commit.
    /// Also finish a previously staged, explicit offline mark_read_local.
    pub async fn mark_read<S: TransactionalSession>(
        &mut self, engine: &S, local: &VerifiedBinding, peer: &VerifiedBinding,
        now: u64, target: &str,
    ) -> R<()> {
        check_id(target)?;
        let c = Scope::verified(local, peer, now)?;
        let mut b = Batch::new();
        let mut row = message(&self.store, &b, &c, target)?;
        if row.outgoing || (row.local_read && !row.read_receipt_due) {
            return Ok(());
        }
        let prefs = self.prefs(&c)?;
        let mut tx = RatchetTxn::new(&self.store, c.local.clone());
        if prefs.share_read && !prefs.blocked {
            let receipt = Event::new(Action::Receipt {
                target: target.into(), level: ReceiptLevel::Read,
            }, now)?;
            let bytes = receipt.wire_bytes()?;
            let frame = engine.seal(&mut tx, local, peer, &bytes).await?;
            if tx.writes.is_empty() { return Err("missing ratchet update".into()); }
            enqueue(&self.store, &mut b, &c, receipt, frame, now)?;
        }
        let visible_change = !row.local_read;
        row.local_read = true;
        row.read_receipt_due = false;
        b.put(c.key("message", target), &row)?;
        let writes = tx.writes;
        b.commit(&mut self.store, writes)?;
        if visible_change { self.history_revisions.committed(&c.conversation); }
        Ok(())
    }
    /// Ephemeral events are never queued. Persist crypto advance before emitting
    /// frame; host sends once only, coalesces activity and enforces rate limits.
    pub async fn activity<S:TransactionalSession>(&mut self,engine:&S,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64,action:Action)->R<CipherFrame>{let c=Scope::verified(local,peer,now)?;let p=self.prefs(&c)?;if !action.ephemeral()||p.blocked||!p.share_activity{return Err("activity disallowed".into())}let e=Event::new(action,now)?;let bytes=e.wire_bytes()?;let mut tx=RatchetTxn::new(&self.store,c.local);let f=engine.seal(&mut tx,local,peer,&bytes).await?;f.validate()?;let writes=tx.writes;if writes.is_empty(){return Err("missing ratchet update".into())}Batch::new().commit(&mut self.store,writes)?;Ok(f)}
    /// Seal a live call signal using the SAME transactional ratchet as messages.
    /// Host sends via authenticated live transport, never mailbox, never logs
    /// SDP. Retry only the same ciphertext within SIGNAL_TTL_MS.
    pub async fn call_signal<S:TransactionalSession>(&mut self,engine:&S,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64,signal:crate::calls::Signal)->R<CipherFrame>{
        let c=Scope::verified(local,peer,now)?;if self.prefs(&c)?.blocked{return Err("blocked contact".into())}
        let e=Event::new(Action::CallSignal{signal},now)?;let bytes=e.wire_bytes()?;let mut tx=RatchetTxn::new(&self.store,c.local);let f=engine.seal(&mut tx,local,peer,&bytes).await?;f.validate()?;let writes=tx.writes;if writes.is_empty(){return Err("missing ratchet update".into())}Batch::new().commit(&mut self.store,writes)?;Ok(f)
    }
    /// Persist backoff before handoff. Never re-encrypt on retry. Host drives
    /// this on connection/timer/wakeup events, not via central HTTP polling.
    /// Persist a network wakeup epoch. Each pending item may bypass its old
    /// backoff once; the host should call only on a real offline->online transition.
    pub fn network_reconnected(&mut self,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64)->R<()> {
        let c=Scope::verified(local,peer,now)?;
        let mut b=Batch::new();
        // An idle inbox must not create a durable write per contact per wake.
        // New rows and entries already due need no backoff override.
        let pending=queue(&self.store,&b,&c)?;
        if !pending.iter().any(|e| e.next_ms>now && e.last_attempt_ms.is_some_and(|last|last<now))
            || self.prefs(&c)?.blocked {return Ok(())}
        let prev:u64=load(&self.store,NS,&c.key("wake",""))?.unwrap_or(0);
        // A wall-clock correction must not pin future wakeups to the
        // pre-correction epoch. Endpoint freshness was checked above.
        if now == prev { return Ok(()); }
        b.put(c.key("wake",""),&now)?;
        b.commit(&mut self.store,BTreeMap::new())
    }
    pub fn due(&mut self,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64,limit:usize)->R<Vec<Dispatch>>{
        self.due_excluding(local,peer,now,limit,&HashSet::new())
    }
    /// A dial is not a send. Inspect the eligible work without changing the
    /// journal, advancing retry counters or exposing an encrypted frame to a task.
    #[cfg(feature="transport")]
    pub(crate) fn needs_connection(&self, local: &VerifiedBinding, peer: &VerifiedBinding, now: u64) -> R<bool> {
        let c = Scope::verified(local, peer, now)?;
        let prefs = self.prefs(&c)?;
        if prefs.blocked { return Ok(false); }
        let entries = queue(&self.store, &Batch::new(), &c)?;
        if entries.is_empty() { return Ok(false); }
        let wake = load(&self.store, NS, &c.key("wake", ""))?.unwrap_or(0);
        Ok(entries.iter().any(|e| e.due(now, wake, prefs.share_read)))
    }

    /// A slow live request may race a cancellation, block, read preference
    /// change or authenticated receipt. Re-read the committed journal at the
    /// deadline and never seal the same logical event twice.
    #[cfg(feature="transport")]
    pub(crate) fn mailbox_copy(&self, local: &VerifiedBinding, peer: &VerifiedBinding,
                               now: u64, scope: &str, id: &str) -> R<Option<CipherFrame>> {
        let c = Scope::verified(local, peer, now)?;
        if c.conversation != scope { return Err("fallback scope changed".into()); }
        let prefs = self.prefs(&c)?;
        if prefs.blocked { return Ok(None); }
        let b = Batch::new();
        let entries = queue(&self.store, &b, &c)?;
        if !entries.iter().any(|e| e.id == id && e.attempts > 0 && !e.direct_accepted
            && (!e.read_receipt || prefs.share_read)) { return Ok(None); }
        let p: Pending = b.get(&self.store, &c.key("packet", id))?.ok_or("missing queued packet")?;
        if p.crypto_context != c.crypto_context || p.event.id != id {
            return Err("invalid fallback context".into());
        }
        if now >= p.event.created_ms.saturating_add(crate::mailbox::TTL_MS) { return Ok(None); }
        p.frame.validate()?;
        Ok(Some(p.frame))
    }

    /// Exclude outstanding network requests BEFORE mutating the durable queue.
    /// A timer tick is not a new attempt; only selected frames advance backoff.
    pub fn due_excluding(
        &mut self, local: &VerifiedBinding, peer: &VerifiedBinding, now: u64,
        limit: usize, inflight: &HashSet<String>,
    ) -> R<Vec<Dispatch>> {
        self.due_for_transport(local, peer, now, limit, inflight, true)
    }
    pub(crate) fn due_for_transport(
        &mut self, local: &VerifiedBinding, peer: &VerifiedBinding, now: u64,
        limit: usize, inflight: &HashSet<String>, allow_direct: bool,
    ) -> R<Vec<Dispatch>> {
        let c = Scope::verified(local, peer, now)?;
        if limit == 0 || limit > 16 { return Err("invalid dispatch limit".into()); }
        let prefs = self.prefs(&c)?;
        if prefs.blocked{return Ok(vec![])}
        let mut b = Batch::new();
        let mut entries = queue(&self.store, &b, &c)?;
        if entries.is_empty() { return Ok(vec![]); }
        let wake: u64 = load(&self.store, NS, &c.key("wake", ""))?.unwrap_or(0);

        // Privacy cancellations are independent of scheduling. Bound the
        // transaction and skip every disallowed row, including the remainder.
        let mut cancelled = 0;
        if !prefs.share_read {
            for entry in entries.iter().filter(|e| e.read_receipt).take(32) {
                b.put(c.key("packet", &entry.id), &Option::<Pending>::None)?;
                cancelled += 1;
            }
        }
        let mut order: Vec<_> = entries.iter().enumerate().filter_map(|(i, e)| {
            (e.due(now, wake, prefs.share_read) && !inflight.contains(&e.id)
                && (allow_direct || !e.direct_accepted)).then_some(i)
        }).collect();
        // Never let a reconnect keep selecting the same oldest four packets.
        // First attempts lead. Among retries the least recently tried goes
        // first. A mixed window always reserves space for both traffic classes.
        order.sort_by_key(|&i| {
            let entry = &entries[i];
            (entry.last_attempt_ms, !entry.receipt, entry.attempts)
        });
        if limit > 1 && order.len() > limit {
            let class = entries[order[0]].receipt;
            if let Some(index) = order.iter().position(|&i| entries[i].receipt != class) {
                if index >= limit { order.swap(limit - 1, index); }
            }
        }

        let mut result = Vec::with_capacity(limit);
        for i in order.into_iter().take(limit) {
            let entry = &mut entries[i];
            let packet: Pending = b.get(&self.store, &c.key("packet", &entry.id))?
                .ok_or("missing queued packet")?;
            packet.frame.validate()?;
            if packet.crypto_context != c.crypto_context {
                return Err("queued session changed; explicit rekey required".into());
            }
            entry.attempts = entry.attempts.saturating_add(1);
            let delay = 500u64.saturating_mul(1u64 << entry.attempts.min(7)).min(60_000);
            entry.next_ms = now.saturating_add(delay);
            entry.last_attempt_ms = Some(now);
            result.push(Dispatch {
                event_id: entry.id.clone(), frame: packet.frame, attempt: entry.attempts,
                direct_accepted: entry.direct_accepted, created_ms: packet.event.created_ms,
            });
        }
        if !result.is_empty() || cancelled != 0 {
            entries.retain(|e| {
                if e.read_receipt && cancelled > 0 {
                    cancelled -= 1;
                    return false;
                }
                true
            });
            b.put(c.key("pending", ""), &entries)?;
            b.commit(&mut self.store, BTreeMap::new())?;
        }
        Ok(result)
    }
    /// Called after an authenticated direct peer transport ACK for the matching
    /// request. Relay acceptance must NOT call this API. ACK != delivered.
    /// Only authenticated E2EE Receipt events advance Delivered/Read.
    pub fn direct_ack(&mut self,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64,event_id:&str)->R<()> {
        check_id(event_id)?;
        let c=Scope::verified(local,peer,now)?;
        let mut b=Batch::new();
        let mut entries=queue(&self.store,&b,&c)?;
        let Some(entry)=entries.iter_mut().find(|i|i.id==event_id)else{return Ok(())};
        let p:Pending=b.get(&self.store,&c.key("packet",event_id))?.ok_or("missing queued packet")?;
        if entry.attempts==0||p.crypto_context!=c.crypto_context{return Err("invalid ack context".into())}
        let mut changed=false;
        match p.event.action {
            Action::Receipt{..} => remove_pending(&self.store,&mut b,&c,event_id)?,
            Action::Text{..}|Action::Attachment{..} => {
                if entry.direct_accepted {return Ok(())}
                let mut m=message(&self.store,&b,&c,event_id)?;
                if m.status<Status::Sent {
                    m.status=Status::Sent;
                    b.put(c.key("message",event_id),&m)?;
                    changed=true;
                }
                entry.direct_accepted=true;
                b.put(c.key("pending",""),&entries)?;
            }
            _ => return Ok(()),
        }
        b.commit(&mut self.store,BTreeMap::new())?;
        // ACKs of our own receipts retire a control frame only. They must
        // not invalidate the visible inbox, even when the ACK races a read.
        if changed {self.history_revisions.committed(&c.conversation);}
        Ok(())
    }
    pub fn local_chat_state(&self,handle:&str)->R<LocalChatState>{let c=Scope::from_local_handle(handle)?;Ok(load(&self.store,NS,&c.key("local-chat-state",""))?.unwrap_or_default())}
    pub fn change_local_chat(&mut self,handle:&str,change:LocalChatChange)->R<LocalChatState>{
        let c=Scope::from_local_handle(handle)?;let mut state=self.local_chat_state(handle)?;let mut b=Batch::new();
        let privacy = matches!(&change,
            LocalChatChange::BlockContact { .. } | LocalChatChange::ShareRead { .. }
            | LocalChatChange::ShareActivity { .. });
        match change{
            LocalChatChange::BlockContact{value}=>{let mut p=self.prefs(&c)?;p.blocked=value;self.stage_preferences(&c,&mut b,&p)?;},
            LocalChatChange::ShareRead{value}=>{let mut p=self.prefs(&c)?;p.share_read=value;self.stage_preferences(&c,&mut b,&p)?;},
            LocalChatChange::ShareActivity{value}=>{let mut p=self.prefs(&c)?;p.share_activity=value;self.stage_preferences(&c,&mut b,&p)?;},
            LocalChatChange::FavoriteContact{value}=>state.favorite_contact=value,
            LocalChatChange::HideContact{value}=>state.hidden_contact=value,
            LocalChatChange::Pin{value}=>state.pinned=value,
            LocalChatChange::Archive{value}=>state.archived=value,
            LocalChatChange::PinMessage{id}=>{if let Some(ref id)=id{check_id(id)?;if message(&self.store,&b,&c,id)?.hidden{return Err("hidden message".into())}}state.pinned_message=id;},
            LocalChatChange::Draft{text,reply}=>{if text.len()>MAX_TEXT{return Err("draft too long".into())}if let Some(ref id)=reply{check_id(id)?;if message(&self.store,&b,&c,id)?.hidden{return Err("hidden reply".into())}}
                if state.draft != text || state.draft_reply != reply {
                    state.draft_client_id = None;
                }
                state.draft = text;
                state.draft_reply = reply;
            }
        }
        b.put(c.key("local-chat-state",""),&state)?;
        if privacy { b.commit_preferences(&mut self.store)?; }
        else { b.commit(&mut self.store, BTreeMap::new())?; }
        Ok(state)
    }
    /// Local-only hide. Does not pretend to delete a remote copy or erase backups.
    pub fn hide(&mut self,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64,target:&str)->R<()> {let c=Scope::verified(local,peer,now)?;self.hide_local(&c.conversation,target)}
    pub fn hide_local(&mut self,handle:&str,target:&str)->R<()> {check_id(target)?;let c=Scope::from_local_handle(handle)?;let mut b=Batch::new();let mut m=message(&self.store,&b,&c,target)?;m.hidden=true;b.put(c.key("message",target),&m)?;let mut state=self.local_chat_state(handle)?;if state.pinned_message.as_deref()==Some(target){state.pinned_message=None;}if state.draft_reply.as_deref()==Some(target){state.draft_reply=None;state.draft_client_id=None;}b.put(c.key("local-chat-state",""),&state)?;b.commit(&mut self.store,BTreeMap::new())?;
        self.history_revisions.committed(&c.conversation);
        Ok(())}
    /// Newest-first history, bounded scanning even when all records are hidden.
    /// Cursor is the last inspected local sequence; pass it as `before` next time.
    pub fn history(&self,local:&VerifiedBinding,peer:&VerifiedBinding,now:u64,before:Option<u64>,limit:usize)->R<(Vec<Message>,Option<u64>)>{let c=Scope::verified(local,peer,now)?;self.history_local(&c.conversation,before,limit)}
    pub fn history_local(&self,handle:&str,before:Option<u64>,limit:usize)->R<(Vec<Message>,Option<u64>)>{let c=Scope::from_local_handle(handle)?;if limit==0||limit>100{return Err("invalid history limit".into())}let b=Batch::new();let end:u64=load(&self.store,NS,&c.key("seq",""))?.unwrap_or(0);let mut seq=before.map(|n|n.saturating_sub(1).min(end)).unwrap_or(end);let mut items=vec![];let mut scanned=0;while seq>0&&items.len()<limit&&scanned<500{let id:String=load(&self.store,NS,&c.key("history",&seq.to_string()))?.ok_or("history gap")?;let m=message(&self.store,&b,&c,&id)?;if !m.hidden{items.push(m)}seq-=1;scanned+=1;}Ok((items,if seq>0{Some(seq+1)}else{None}))}
}

#[cfg(test)]
mod privacy_batch_tests {
    use super::*;

    fn seeded(count: usize, preserve_first: bool) -> (Messenger, Scope) {
        let mut store = Store::open(std::path::Path::new(":memory:"), Zeroizing::new([3; 32])).unwrap();
        let scope = Scope::from_local_handle(&"a".repeat(64)).unwrap();
        let entries: Vec<_> = (0..count).map(|index| QueueEntry {
            id: format!("{index:032x}"), attempts: 1, next_ms: 1000,
            last_attempt_ms: Some(18), receipt: true,
            read_receipt: !preserve_first || index != 0, direct_accepted: false,
        }).collect();
        let mut batch = Batch::new();
        batch.put(scope.key("pending", ""), &entries).unwrap();
        batch.put(scope.key("packet", &entries[0].id), &"kept").unwrap();
        batch.put(scope.key("packet", &entries[count - 1].id), &"last").unwrap();
        batch.commit(&mut store, BTreeMap::new()).unwrap();
        (Messenger::new(store), scope)
    }

    #[test]
    fn blocking_full_queue_is_atomic_and_retains_delivery_receipts() {
        let (mut app, scope) = seeded(MAX_PENDING, true);
        app.change_local_chat(&scope.conversation, LocalChatChange::BlockContact { value: true }).unwrap();
        assert!(app.local_preferences(&scope.conversation).unwrap().blocked);
        let entries = queue(&app.store, &Batch::new(), &scope).unwrap();
        assert_eq!(entries.len(), 1);
        assert!(!entries[0].read_receipt);
        let first = app.store.get(NS, &scope.key("packet", &entries[0].id)).unwrap().unwrap();
        assert_eq!(first.as_slice(), br#""kept""#);
        let last = scope.key("packet", &format!("{:032x}", MAX_PENDING - 1));
        assert_eq!(app.store.get(NS, &last).unwrap().unwrap().as_slice(), b"null");
        app.change_local_chat(&scope.conversation, LocalChatChange::BlockContact { value: false }).unwrap();
        assert_eq!(queue(&app.store, &Batch::new(), &scope).unwrap().len(), 1);
    }

    #[test]
    fn sharing_off_cancels_every_read_without_relaxing_normal_batch_cap() {
        for count in [62, MAX_PENDING] {
            let (mut app, scope) = seeded(count, false);
            app.change_local_chat(&scope.conversation, LocalChatChange::ShareRead { value: false }).unwrap();
            assert!(!app.local_preferences(&scope.conversation).unwrap().share_read);
            app.set_preferences_local(&scope.conversation, Preferences::normal()).unwrap();
            assert!(queue(&app.store, &Batch::new(), &scope).unwrap().is_empty());
            assert!(app.store.put_batch(&[(NS, "example", b"null".as_slice()); 65]).is_err());
        }
    }

    #[test]
    fn oversized_cancellation_is_rejected_and_failed_write_rolls_back() {
        let (mut app, scope) = seeded(MAX_PENDING + 1, false);
        assert!(app.change_local_chat(&scope.conversation, LocalChatChange::BlockContact { value: true }).is_err());
        assert!(!app.local_preferences(&scope.conversation).unwrap().blocked);
        assert_eq!(queue(&app.store, &Batch::new(), &scope).unwrap().len(), MAX_PENDING + 1);
        let key = scope.key("packet", &format!("{:032x}", 0));
        let before = app.store.get(NS, &key).unwrap().unwrap();
        assert!(app.store.put_privacy_batch(&[(NS, &key, b"null"), (NS, "", b"{}")]).is_err());
        assert_eq!(app.store.get(NS, &key).unwrap().unwrap().as_slice(), before.as_slice());
    }
}

#[cfg(test)]
mod history_revision_tests {
    #[test]
    fn revisions_isolate_conversations_and_never_reuse_evicted_versions() {
        let mut state = super::HistoryRevisions::default();
        assert_eq!(state.version("a"), 0);
        state.committed("a");
        let first = state.version("a");
        state.committed("b");
        assert_eq!(state.version("a"), first);
        for i in 0..1024 {
            state.committed(&i.to_string());
            assert!(state.handles.len() <= 256);
        }
        assert!(state.version("a") > first);
        assert!(state.version("new") > 0);
    }
}
