//! Single foreground 1:1 call controller. All inputs from the network must
//! originate in the authenticated messaging runtime; commands are local only.
//! Call deadlines are monotonic; wall clock is used separately for proof expiry.
use crate::calls::{Body,Call,Effect,EndReason,InviteWindow,Kind,Phase,Signal};
use libp2p::PeerId;
use serde::{Deserialize,Serialize};
use std::collections::VecDeque;
type R<T>=Result<T,String>;
const MAX_EVENTS:usize=160;

#[derive(Deserialize)]
#[serde(tag="action",rename_all="snake_case",deny_unknown_fields)]
pub(crate) enum Command {
    Start {peer:String,kind:Kind,sdp:String},
    Accept {id:String,generation:u32},
    Answer {id:String,generation:u32,sdp:String},
    Ice {id:String,generation:u32,candidate:String,mid:String,mline:u16},
    RemoteApplied {id:String,generation:u32},
    Connected {id:String,generation:u32},
    Disconnected {id:String,generation:u32},
    Restart {id:String,generation:u32,sdp:String},
    End {id:String,generation:u32,reason:EndReason},
}
impl Command {
    pub(crate) fn target(&self)->Option<&str>{if let Self::Start{peer,..}=self{Some(peer)}else{None}}
}
#[derive(Serialize)]
pub(crate) struct Notice {
    peer:String, id:String, generation:u32,
    #[serde(flatten)] body:NoticeBody,
}
#[derive(Serialize)]
#[serde(tag="type",rename_all="snake_case")]
enum NoticeBody {
    Invite {kind:Kind,identity:String}, ApplyOffer {sdp:String}, ApplyAnswer {sdp:String},
    Ice {candidate:String,mid:String,mline:u16}, Restart, Connected, Reconnecting, Closed {reason:EndReason},
}
struct Active {peer:PeerId, context:[u8;32], call:Call, caller:bool}
impl Active {
    fn notice(&self,body:NoticeBody)->Notice{Notice{peer:self.peer.to_string(),id:self.call.id().into(),generation:self.call.generation(),body}}
}
#[derive(Default)]
pub(crate) struct HostCalls {active:Option<Active>, events:VecDeque<Notice>, invites:InviteWindow}
impl HostCalls {
    pub(crate) fn peer(&self)->Option<PeerId>{self.active.as_ref().map(|a|a.peer)}
    pub(crate) fn current_context(&self)->Option<[u8;32]>{self.active.as_ref().map(|a|a.context)}
    pub(crate) fn take_events(&mut self)->Vec<Notice>{self.events.drain(..).collect()}
    pub(crate) fn invalidate(&mut self,reason:EndReason){if let Some(a)=self.active.take(){self.events.clear();self.events.push_back(a.notice(NoticeBody::Closed{reason}));}}
    pub(crate) fn tick(&mut self,now:u64){if let Some(reason)=self.active.as_mut().and_then(|a|a.call.tick(now)){self.invalidate(reason)}}
    fn push(&mut self,body:NoticeBody)->R<()>{
        if self.events.len()>=MAX_EVENTS{self.invalidate(EndReason::Failed);return Err("call event overflow".into())}
        if let Some(a)=&self.active{self.events.push_back(a.notice(body));Ok(())}else{Err("no call".into())}
    }
    fn effect(&mut self,effect:Effect)->R<()>{match effect{
        Effect::ApplyOffer(sdp)=>self.push(NoticeBody::ApplyOffer{sdp}),
        Effect::ApplyAnswer(sdp)=>self.push(NoticeBody::ApplyAnswer{sdp}),
        Effect::AddIce{candidate,mid,mline}=>self.push(NoticeBody::Ice{candidate,mid,mline}),
        Effect::MakeRestartOffer=>self.push(NoticeBody::Restart),
        Effect::Close=>{let reason=match self.active.as_ref().map(|a|a.call.phase()){Some(Phase::Ended(r))=>r,_=>EndReason::Failed};self.invalidate(reason);Ok(())},
        Effect::None=>Ok(()),
    }}
    pub(crate) fn incoming(&mut self,peer:PeerId,identity:String,context:[u8;32],signal:Signal,now:u64)->R<()> {
        self.tick(now);
        if let Some(a)=&mut self.active{
            if a.peer!=peer||a.context!=context||a.call.id()!=signal.call_id{return Err("unrelated call".into())}
            let effect=a.call.receive(context,&signal,now)?;return self.effect(effect)
        }
        // A terminal notice must be consumed before opening a new media session.
        if !self.events.is_empty(){return Err("previous call not drained".into())}
        let Body::Offer{kind,..}=&signal.body else{return Err("not initial offer".into())};
        let call=self.invites.accept(context,&signal,now)?;
        self.active=Some(Active{peer,context,call,caller:false});self.push(NoticeBody::Invite{kind:*kind,identity})
    }
    /// Return at most one live Signal to be encrypted by the verified runtime.
    /// SDP/ICE are not persisted or passed to offline mailboxes.
    pub(crate) fn command(&mut self,command:Command,peer:PeerId,context:[u8;32],now:u64)->R<(serde_json::Value,Option<Signal>)>{
        self.tick(now);
        if let Command::Start{kind,ref sdp,..}=command {
            if self.active.is_some()||!self.events.is_empty(){return Err("call busy".into())}
            let (call,signal)=Call::outgoing(context,kind,sdp.clone(),now)?;
            let value=serde_json::json!({"id":call.id(),"generation":call.generation()});
            self.active=Some(Active{peer,context,call,caller:true});return Ok((value,Some(signal)))
        }
        let a=self.active.as_mut().ok_or("no call")?;
        if a.peer!=peer||a.context!=context{return Err("call trust changed".into())}
        // Compare both fields for asynchronous media callbacks. Stale callbacks
        // from the previous call or ICE generation must not change live state.
        let (id,generation)=match &command{
            Command::Accept{id,generation}|Command::Answer{id,generation,..}|Command::Ice{id,generation,..}|Command::RemoteApplied{id,generation}|Command::Connected{id,generation}|Command::Disconnected{id,generation}|Command::Restart{id,generation,..}|Command::End{id,generation,..}=>(id,*generation),
            Command::Start{..}=>return Err("invalid command".into()),
        };
        if id!=a.call.id()||generation!=a.call.generation(){return Err("stale call callback".into())}
        let mut notice=None;let mut effect=None;let mut end=None;
        let signal=match command{
            Command::Accept{..}=>{effect=Some(a.call.accept(context,now)?);None},
            Command::Answer{sdp,..}=>Some(a.call.answer(context,sdp,now)?),
            Command::Ice{candidate,mid,mline,..}=>Some(a.call.ice(context,candidate,mid,mline,now)?),
            Command::RemoteApplied{..}=>{a.call.remote_applied(context,generation,now)?;None},
            Command::Connected{..}=>{a.call.connected(context,generation,now)?;notice=Some(NoticeBody::Connected);None},
            Command::Disconnected{..}=>{
                if a.call.phase()!=Phase::Active{return Err("call not active".into())}
                let s=a.call.disconnected(context,now)?;notice=Some(if a.caller{NoticeBody::Restart}else{NoticeBody::Reconnecting});s
            },
            Command::Restart{sdp,..}=>Some(a.call.restart_offer(context,sdp,now)?),
            Command::End{reason,..}=>{let s=a.call.end(reason)?;end=Some(reason);Some(s)},
            Command::Start{..}=>return Err("invalid command".into()),
        };
        let value=serde_json::json!({"id":a.call.id(),"generation":a.call.generation()});
        if let Some(reason)=end{self.invalidate(reason)}else{if let Some(n)=notice{self.push(n)?}if let Some(e)=effect{self.effect(e)?}}
        Ok((value,signal))
    }
}

#[cfg(test)] mod tests {
    use super::*;
    fn sdp()->String{format!("v=0\r\na=fingerprint:sha-256 {}\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n",vec!["AB";32].join(":"))}
    #[test] fn round_trip_and_stale_callbacks(){
        let a=libp2p::identity::Keypair::generate_ed25519().public().to_peer_id();let b=libp2p::identity::Keypair::generate_ed25519().public().to_peer_id();
        let mut left=HostCalls::default();let mut right=HostCalls::default();
        let (_,offer)=left.command(Command::Start{peer:b.to_string(),kind:Kind::Voice,sdp:sdp()},b,[1;32],0).unwrap();let offer=offer.unwrap();let id=offer.call_id.clone();
        right.incoming(a,"a".repeat(64),[2;32],offer.clone(),1).unwrap();assert_eq!(right.take_events().len(),1);
        assert!(right.command(Command::Answer{id:id.clone(),generation:0,sdp:sdp()},a,[2;32],2).is_err());
        assert!(right.command(Command::Accept{id:id.clone(),generation:1},a,[2;32],2).is_err());
        right.command(Command::Accept{id:id.clone(),generation:0},a,[2;32],2).unwrap();assert_eq!(right.take_events().len(),1);
        right.command(Command::RemoteApplied{id:id.clone(),generation:0},a,[2;32],3).unwrap();
        let (_,answer)=right.command(Command::Answer{id:id.clone(),generation:0,sdp:sdp()},a,[2;32],3).unwrap();
        left.incoming(b,"b".repeat(64),[1;32],answer.unwrap(),4).unwrap();assert_eq!(left.take_events().len(),1);
        left.command(Command::RemoteApplied{id:id.clone(),generation:0},b,[1;32],4).unwrap();
        left.command(Command::Connected{id:id.clone(),generation:0},b,[1;32],5).unwrap();
        let (_,end)=left.command(Command::End{id:id.clone(),generation:0,reason:EndReason::Hangup},b,[1;32],6).unwrap();
        right.incoming(a,"a".repeat(64),[2;32],end.unwrap(),7).unwrap();assert!(right.peer().is_none());assert_eq!(right.take_events().len(),1);
        assert!(right.incoming(a,"a".repeat(64),[2;32],offer,8).is_err());
    }
    #[test] fn expiry_and_invalidation(){let p=libp2p::identity::Keypair::generate_ed25519().public().to_peer_id();let mut host=HostCalls::default();host.command(Command::Start{peer:p.to_string(),kind:Kind::Voice,sdp:sdp()},p,[1;32],0).unwrap();host.tick(crate::calls::RING_MS);assert!(host.peer().is_none());assert_eq!(host.take_events().len(),1);}
}
