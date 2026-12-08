//! Block 08: bounded 1:1 call signalling and lifecycle. No media cryptography
//! here: native WebRTC must enforce DTLS-SRTP and validate remote SDP. Signals
//! travel exclusively inside authenticated transactional messenger E2EE.
use crate::binding::VerifiedBinding;
use rand_core::{OsRng, RngCore};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

pub const RING_MS: u64 = 45_000;
pub const CONNECT_MS: u64 = 20_000;
pub const SIGNAL_TTL_MS: u64 = 20_000;
pub const MAX_SDP: usize = 12 * 1024;
const MAX_CANDIDATES: u16 = 128;
const MAX_RESTARTS: u32 = 3;
type R<T> = Result<T, String>;
#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all="snake_case")]
pub enum Kind { Voice, Video }
#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all="snake_case")]
pub enum EndReason { Hangup, Declined, Busy, Missed, Failed }
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(tag="type", rename_all="snake_case", deny_unknown_fields)]
pub enum Body {
    Offer { kind: Kind, sdp: String },
    Answer { sdp: String },
    Ice { candidate: String, mid: String, mline: u16 },
    RestartRequest,
    End { reason: EndReason },
}
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct Signal { pub call_id: String, pub generation: u32, pub body: Body }
fn id_ok(s:&str)->bool {s.len()==32 && s.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))}
fn new_id()->R<String>{let mut b=[0;16];OsRng.try_fill_bytes(&mut b).map_err(|_|"randomness unavailable")?;Ok(hex::encode(b))}
/// Basic input guard only, not an SDP implementation. Require SHA-256 DTLS
/// fingerprints, reject SDES and plain RTP; native WebRTC validates ALL media
/// sections, ICE credentials and the certificate against authenticated SDP.
pub fn validate_sdp(s:&str)->R<()> {
    if s.len()>MAX_SDP || !s.starts_with("v=0") || s.bytes().any(|b| b<32 && !matches!(b,b'\r'|b'\n'|b'\t')) {return Err("invalid SDP".into())}
    let mut fingerprints=0; let mut media=0;
    for l in s.lines().map(|s|s.trim_end_matches('\r')) {
        if l.starts_with("a=crypto:") || l.starts_with("a=key-mgmt:") || l.starts_with("k=") {return Err("insecure SDP keying".into())}
        if let Some(f)=l.strip_prefix("a=fingerprint:") {
            let f=f.strip_prefix("sha-256 ").ok_or("unsupported fingerprint")?;
            if f.split(':').count()!=32 || !f.split(':').all(|x|x.len()==2&&x.bytes().all(|b|b.is_ascii_hexdigit())) {return Err("invalid DTLS fingerprint".into())} fingerprints+=1;
        }
        if let Some(m)=l.strip_prefix("m=") {
            let parts:Vec<_>=m.split_ascii_whitespace().collect();
            if parts.len()<4 || !matches!(parts[0],"audio"|"video") || parts[2]!="UDP/TLS/RTP/SAVPF" {return Err("unsupported media profile".into())} media+=1;
        }
    }
    if fingerprints==0 || media==0 || media>2 {return Err("missing fingerprint or invalid media count".into())} Ok(())
}
fn candidate_ok(s:&str)->bool {s.len()<=2048 && s.starts_with("candidate:") && s.is_ascii() && !s.bytes().any(|b|b.is_ascii_control()) && s.split_ascii_whitespace().count()>=8}
impl Signal {
    pub fn validate(&self)->R<()> {
        if !id_ok(&self.call_id)||self.generation>MAX_RESTARTS{return Err("invalid call context".into())}
        match &self.body {Body::Offer{sdp,..}|Body::Answer{sdp}=>validate_sdp(sdp)?, Body::Ice{candidate,mid,mline}=>{if !candidate_ok(candidate)||mid.is_empty()||mid.len()>64||!mid.bytes().all(|b|b.is_ascii_alphanumeric()||b==b'-'||b==b'_')||*mline>1{return Err("invalid ICE candidate".into())}}, _=>{}} Ok(())
    }
}
/// Hash ordered local+remote endpoint context; include Signal keys to prevent
/// active calls from silently surviving rekey. Never put this in public DHT.
pub fn scope(local:&VerifiedBinding,peer:&VerifiedBinding,now:u64)->R<[u8;32]>{
    let a=local.binding();let b=peer.binding();if !local.usable_at(now)||!peer.usable_at(now)||a.chain_id!=b.chain_id||a.genesis_hash!=b.genesis_hash||a.identity_id==b.identity_id{return Err("invalid call trust".into())}
    let mut h=Sha256::new();h.update(b"SPYDER-CALL-SCOPE-V1\0");for s in [&a.chain_id,&a.genesis_hash,&a.identity_id,&a.device_key,&a.signal_identity,&b.identity_id,&b.device_key,&b.signal_identity]{h.update((s.len() as u64).to_be_bytes());h.update(s.as_bytes());}Ok(h.finalize().into())
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Phase { Ringing, Connecting, Active, Reconnecting, Ended(EndReason) }
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Effect { ApplyOffer(String), ApplyAnswer(String), AddIce{candidate:String,mid:String,mline:u16}, MakeRestartOffer, Close, None }
/// One live call per controller. Caller is the only offerer, including ICE
/// restart, avoiding offer glare. Host rejects concurrent invitations as Busy.
/// Host uses trusted monotonic deadlines, not untrusted signal timestamps.
pub struct Call { context:[u8;32], id:String, kind:Kind, caller:bool, phase:Phase, generation:u32, deadline:u64, remote_sdp:bool, consent:bool, candidates:u16, pending_offer:Option<String> }
impl Call {
    pub fn outgoing(context:[u8;32],kind:Kind,sdp:String,now:u64)->R<(Self,Signal)>{let id=new_id()?;let s=Signal{call_id:id.clone(),generation:0,body:Body::Offer{kind,sdp}};s.validate()?;Ok((Self{context,id,kind,caller:true,phase:Phase::Ringing,generation:0,deadline:now.saturating_add(RING_MS),remote_sdp:false,consent:true,candidates:0,pending_offer:None},s))}
    pub fn incoming(context:[u8;32],signal:&Signal,now:u64)->R<Self>{signal.validate()?;if signal.generation!=0{return Err("not initial offer".into())}let Body::Offer{kind,sdp}=&signal.body else{return Err("not offer".into())};Ok(Self{context,id:signal.call_id.clone(),kind:*kind,caller:false,phase:Phase::Ringing,generation:0,deadline:now.saturating_add(RING_MS),remote_sdp:false,consent:false,candidates:0,pending_offer:Some(sdp.clone())})}
    pub fn remote_description_ready(&self)->bool{self.remote_sdp}
    pub fn phase(&self)->Phase{self.phase} pub fn id(&self)->&str{&self.id} pub fn generation(&self)->u32{self.generation}
    fn check(&self,context:[u8;32],now:u64)->R<()> {if context!=self.context||matches!(self.phase,Phase::Ended(_))||now>=self.deadline{return Err("call expired or context changed".into())}Ok(())}
    fn signal(&self,body:Body)->R<Signal>{let s=Signal{call_id:self.id.clone(),generation:self.generation,body};s.validate()?;Ok(s)}
    pub fn accept(&mut self,context:[u8;32],now:u64)->R<Effect>{self.check(context,now)?;if self.caller||self.phase!=Phase::Ringing{return Err("cannot accept".into())}let s=self.pending_offer.take().ok_or("missing offer")?;self.consent=true;self.phase=Phase::Connecting;self.deadline=now.saturating_add(CONNECT_MS);Ok(Effect::ApplyOffer(s))}
    /// Only call after native setRemoteDescription succeeded. Host buffers ICE
    /// until that callback (bounded, per generation); no media before consent.
    pub fn remote_applied(&mut self,context:[u8;32],generation:u32,now:u64)->R<()> {self.check(context,now)?;if generation!=self.generation||!self.consent||!matches!(self.phase,Phase::Connecting|Phase::Reconnecting){return Err("unexpected SDP callback".into())}self.remote_sdp=true;Ok(())}
    pub fn answer(&self,context:[u8;32],sdp:String,now:u64)->R<Signal>{self.check(context,now)?;if self.caller||!self.remote_sdp||!self.consent||!matches!(self.phase,Phase::Connecting|Phase::Reconnecting){return Err("answer not allowed".into())}self.signal(Body::Answer{sdp})}
    pub fn ice(&self,context:[u8;32],candidate:String,mid:String,mline:u16,now:u64)->R<Signal>{self.check(context,now)?;if !self.consent{return Err("no consent".into())}self.signal(Body::Ice{candidate,mid,mline})}
    pub fn receive(&mut self,context:[u8;32],s:&Signal,now:u64)->R<Effect>{
        self.check(context,now)?;s.validate()?;if s.call_id!=self.id{return Err("wrong call".into())}
        if let Body::End{reason}=&s.body {if s.generation>self.generation{return Ok(Effect::None)}self.phase=Phase::Ended(*reason);self.pending_offer=None;return Ok(Effect::Close)}
        if s.generation<self.generation{return Ok(Effect::None)}
        if s.generation>self.generation {
            if self.caller||!self.consent||s.generation!=self.generation+1||!matches!(self.phase,Phase::Active|Phase::Reconnecting){return Err("unexpected generation".into())}
            let Body::Offer{kind,sdp}=&s.body else{return Err("restart offer required".into())};if *kind!=self.kind{return Err("media kind changed".into())}
            self.generation=s.generation;self.phase=Phase::Reconnecting;self.deadline=now.saturating_add(CONNECT_MS);self.remote_sdp=false;self.candidates=0;return Ok(Effect::ApplyOffer(sdp.clone()))
        }
        match &s.body {
            Body::Answer{sdp} if self.caller && matches!(self.phase,Phase::Ringing|Phase::Reconnecting) && !self.remote_sdp =>{if self.phase==Phase::Ringing{self.phase=Phase::Connecting;self.deadline=now.saturating_add(CONNECT_MS)}Ok(Effect::ApplyAnswer(sdp.clone()))},
            Body::Ice{candidate,mid,mline}=>{if self.candidates>=MAX_CANDIDATES{return Err("ICE limit".into())}self.candidates+=1;Ok(Effect::AddIce{candidate:candidate.clone(),mid:mid.clone(),mline:*mline})},
            Body::RestartRequest if self.caller&&matches!(self.phase,Phase::Active|Phase::Reconnecting)&&self.generation<MAX_RESTARTS=>Ok(Effect::MakeRestartOffer),
            _=>Ok(Effect::None)
        }
    }
    /// Callback only after native peer connection establishes ICE + DTLS/SRTP;
    /// never infer connection from answer receipt alone.
    pub fn connected(&mut self,context:[u8;32],generation:u32,now:u64)->R<()>{self.check(context,now)?;if generation!=self.generation||!self.consent||!self.remote_sdp||!matches!(self.phase,Phase::Connecting|Phase::Reconnecting){return Err("unexpected media connection".into())}self.phase=Phase::Active;self.deadline=u64::MAX;Ok(())}
    pub fn disconnected(&mut self,context:[u8;32],now:u64)->R<Option<Signal>>{self.check(context,now)?;if self.phase!=Phase::Active{return Ok(None)}self.phase=Phase::Reconnecting;self.deadline=now.saturating_add(CONNECT_MS);if self.caller{Ok(None)}else{Ok(Some(self.signal(Body::RestartRequest)?))}}
    pub fn restart_offer(&mut self,context:[u8;32],sdp:String,now:u64)->R<Signal>{self.check(context,now)?;if !self.caller||!matches!(self.phase,Phase::Active|Phase::Reconnecting)||self.generation>=MAX_RESTARTS{return Err("restart disallowed".into())}let s=Signal{call_id:self.id.clone(),generation:self.generation+1,body:Body::Offer{kind:self.kind,sdp}};s.validate()?;self.generation=s.generation;self.remote_sdp=false;self.candidates=0;self.phase=Phase::Reconnecting;self.deadline=now.saturating_add(CONNECT_MS);Ok(s)}
    pub fn end(&mut self,reason:EndReason)->R<Signal>{if matches!(self.phase,Phase::Ended(_)){return Err("already ended".into())}let s=self.signal(Body::End{reason})?;self.phase=Phase::Ended(reason);self.pending_offer=None;Ok(s)}
    pub fn tick(&mut self,now:u64)->Option<EndReason>{if now<self.deadline||matches!(self.phase,Phase::Ended(_)){return None}let reason=if self.phase==Phase::Ringing{EndReason::Missed}else{EndReason::Failed};self.phase=Phase::Ended(reason);self.pending_offer=None;Some(reason)}
}

/// In-process replay window for incoming invitations, including completed calls.
/// Host persists recent invite IDs across relaunch or uses a durable E2EE replay
/// guarantee. Fail closed at capacity; never evict a still-live tombstone.
#[derive(Default)]
pub struct InviteWindow { seen:std::collections::BTreeMap<([u8;32],String),u64> }
impl InviteWindow {
    pub fn accept(&mut self,context:[u8;32],signal:&Signal,now:u64)->R<Call>{
        let call=Call::incoming(context,signal,now)?;
        self.seen.retain(|_,expiry|*expiry>now);
        let k=(context,signal.call_id.clone());
        if self.seen.len()>=1024||self.seen.contains_key(&k){return Err("duplicate invite or invite limit".into())}
        self.seen.insert(k,now.saturating_add(RING_MS+SIGNAL_TTL_MS+2_000));Ok(call)
    }
}
