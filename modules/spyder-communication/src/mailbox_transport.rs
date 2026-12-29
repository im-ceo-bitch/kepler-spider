//! Client primitives; host drives swarm, private capability provisioning, and
//! retry scheduling. No relay ACK is converted to Messenger::direct_ack.
use crate::{binding::VerifiedBinding,mailbox::{self,Digest32,Packet,Request,Response},messaging::{Incoming,Messenger,TransactionalSession},transport::Behaviour,wire::CipherFrame};
use libp2p::{request_response::{self,OutboundRequestId},PeerId,StreamProtocol,Swarm};
use std::collections::HashMap;
use std::time::{Duration,Instant};
use serde::{Deserialize,Serialize};
use zeroize::Zeroize;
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
/// Private import format. Only trusted local provisioning may supply it; never
/// expose this through a public peer directory or a public configuration file.
#[derive(Serialize,Deserialize)]
#[serde(deny_unknown_fields)]
pub struct RouteRecord {pub owner:String,pub peer:String,pub read:Vec<ReadRecord>,pub write:Vec<WriteRecord>,pub addresses:Vec<AddressRecord>}
#[derive(Serialize,Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ReadRecord {pub relay:String,pub read:String}
#[derive(Serialize,Deserialize)]
#[serde(deny_unknown_fields)]
pub struct WriteRecord {pub relay:String,pub mailbox:String,pub write:String}
#[derive(Serialize,Deserialize)]
#[serde(deny_unknown_fields)]
pub struct AddressRecord {pub relay:String,pub address:String}
impl Drop for ReadRecord {fn drop(&mut self){self.read.zeroize();}}
impl Drop for WriteRecord {fn drop(&mut self){self.write.zeroize();}}
impl RouteRecord {
    pub fn decode_routes(&self,own:PeerId,expected:PeerId,scope:&str)->Result<(Vec<ReadRoute>,Vec<WriteRoute>,Vec<(PeerId,libp2p::Multiaddr)>),String>{
        use std::collections::HashSet;
        fn peer(s:&str)->Result<PeerId,String>{s.parse().map_err(|_|"invalid mailbox peer".into())}
        fn secret(s:&str)->Result<Zeroizing<Digest32>,String>{
            if s.len()!=64{return Err("invalid mailbox token".into())}
            let mut v=Zeroizing::new([0;32]);hex::decode_to_slice(s,&mut v[..]).map_err(|_|"invalid mailbox token")?;
            if v.iter().all(|b|*b==0){return Err("zero mailbox token".into())}Ok(v)
        }
        if peer(&self.owner)?!=own||peer(&self.peer)?!=expected||own==expected||self.read.len()>3||self.write.len()>3||self.addresses.len()>6{return Err("invalid mailbox record scope or limit".into())}
        let mut reads=Vec::new();let mut writes=Vec::new();let mut addresses=Vec::new();let mut read_nodes=HashSet::new();let mut write_nodes=HashSet::new();let mut all=HashSet::new();
        for r in &self.read {let relay=peer(&r.relay)?;if relay==own||relay==expected||!read_nodes.insert(relay){return Err("duplicate or invalid read relay".into())}all.insert(relay);reads.push(ReadRoute{relay,read:secret(&r.read)?,conversation:scope.into()});}
        for r in &self.write {let relay=peer(&r.relay)?;if relay==own||relay==expected||!write_nodes.insert(relay){return Err("duplicate or invalid write relay".into())}all.insert(relay);writes.push(WriteRoute{relay,mailbox:*secret(&r.mailbox)?,write:secret(&r.write)?});}
        let mut seen=HashSet::new();
        for a in &self.addresses {let relay=peer(&a.relay)?;if !all.contains(&relay)||!seen.insert(relay){return Err("unexpected mailbox address".into())}
            let addr:libp2p::Multiaddr=a.address.parse().map_err(|_|"invalid mailbox address")?;
            if !matches!(addr.iter().last(),Some(libp2p::multiaddr::Protocol::P2p(id)) if id==relay){return Err("mailbox address pin missing".into())}
            addresses.push((relay,crate::direct_network::checked_peer_address(addr,relay)?));
        }
        if seen!=all{return Err("missing mailbox address".into())}
        Ok((reads,writes,addresses))
    }
}
const STORED_CACHE_LIMIT:usize=8192;
const STORED_RETRY:Duration=Duration::from_secs(600);
#[derive(Default)]
pub struct Uploads{pending:HashMap<OutboundRequestId,(PeerId,Digest32)>,stored:HashMap<(PeerId,Digest32),Instant>}
impl Uploads{
    /// Host invokes on the SAME durable Dispatch frame used for direct delivery.
    /// Up to three independently configured nodes; no plaintext or re-encryption.
    pub fn fanout(&mut self,swarm:&mut Swarm<Behaviour>,routes:&[WriteRoute],frame:&CipherFrame)->Result<usize,String>{frame.validate()?;if routes.is_empty()||routes.len()>3{return Err("invalid relay route count".into())}let mut n=0;let now=Instant::now();self.stored.retain(|_,until|*until>now);let mut unique=std::collections::HashSet::new();for route in routes{if !unique.insert(route.relay){return Err("duplicate relay".into())}}
        for route in routes{if self.pending.len()>=32{break}let packet=mailbox::packet_id(&route.mailbox,frame);if self.stored.contains_key(&(route.relay,packet))||self.pending.values().any(|(p,id)|*p==route.relay&&*id==packet){continue}let req=swarm.behaviour_mut().mailboxes.send_request(&route.relay,Request::Put{mailbox:route.mailbox,write:*route.write,frame:frame.clone()});self.pending.insert(req,(route.relay,packet));n+=1;}Ok(n)
    }
    /// True means only that the expected relay reported storage. It is not proof
    /// of retention, availability, or recipient delivery. Never clear outbox here.
    pub fn response(&mut self,remote:PeerId,id:OutboundRequestId,response:Response)->bool{let Some((peer,packet))=self.pending.remove(&id)else{return false};let ok=peer==remote&&matches!(response,Response::Stored{packet:p} if p==packet);
        if ok&&self.stored.len()<STORED_CACHE_LIMIT{self.stored.insert((peer,packet),Instant::now()+STORED_RETRY);}ok}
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
pub struct Fetches {
    pending: HashMap<OutboundRequestId,(PeerId,Digest32,String)>,
    schedule: HashMap<(PeerId,Digest32), FetchDelay>,
    retry_after: std::collections::HashSet<OutboundRequestId>,
}
struct FetchDelay {
    until: Instant,
    wakeable: bool,
    // Keep only the first opaque ID from a full page, never the ciphertext.
    page_head: Option<Digest32>,
}
const FETCH_IDLE:Duration=Duration::from_secs(30);
const FETCH_BUSY:Duration=Duration::from_secs(5);
const FETCH_BACKLOG:Duration=Duration::from_secs(1);
const FETCH_FAILURE:Duration=Duration::from_secs(60);
impl Fetches{
    pub(crate) fn context(&self,id:OutboundRequestId)->Option<(PeerId,Digest32,String)>{self.pending.get(&id).cloned()}

    /// A wake can race an outstanding read. Do not issue a parallel fetch.
    /// Bypass an empty result or a transport failure *once* after that read.
    /// Invalid responses and rejected ciphertext keep their full backoff.
    pub(crate) fn reconnected(&mut self) {
        self.schedule.retain(|_, delay| !delay.wakeable);
        self.retry_after.extend(self.pending.keys().copied());
    }

    pub(crate) fn due(&self, route: &ReadRoute) -> bool {
        let key = (route.relay, mailbox::mailbox_id(&route.read));
        self.available(key, Instant::now())
    }

    fn available(&self, key: (PeerId, Digest32), now: Instant) -> bool {
        self.pending.len() < 32
            && !self.schedule.get(&key).is_some_and(|d| d.until > now)
            && !self.pending.values().any(|(p, m, _)| (*p, *m) == key)
    }

    pub fn fetch(&mut self,swarm:&mut Swarm<Behaviour>,route:&ReadRoute)->bool{
        let id = mailbox::mailbox_id(&route.read);
        let key = (route.relay, id);
        let now = Instant::now();
        self.schedule.retain(|_, delay| delay.until > now ||
            (delay.page_head.is_some() && now.saturating_duration_since(delay.until) < FETCH_IDLE));
        if !self.available(key, now) { return false; }
        let request=swarm.behaviour_mut().mailboxes.send_request(&route.relay,Request::Fetch{read:*route.read,limit:mailbox::FETCH_LIMIT});self.pending.insert(request,(route.relay,id,route.conversation.clone()));true
    }
    pub fn response(&mut self,remote:PeerId,request:OutboundRequestId,route:&ReadRoute,response:Response)->Result<Vec<Packet>,String>{
        let Some((peer,id,scope))=self.pending.remove(&request)else{return Err("unexpected fetch response".into())};
        let retry = self.retry_after.remove(&request);
        let previous = self.schedule.insert((peer,id), FetchDelay {
            until: Instant::now()+FETCH_FAILURE, wakeable: false, page_head: None,
        }).and_then(|d| d.page_head);
        if peer!=remote||peer!=route.relay||id!=mailbox::mailbox_id(&route.read)||scope!=route.conversation{return Err("fetch context mismatch".into())}
        let Response::Packets{items}=response else{return Err("fetch rejected".into())};
        if items.len()>mailbox::FETCH_LIMIT as usize{return Err("oversized fetch response".into())}
        for p in &items{p.frame.validate()?;if mailbox::packet_id(&id,&p.frame)!=p.id{return Err("invalid packet id".into())}}
        if retry && items.is_empty() {
            self.schedule.remove(&(peer,id));
        } else {
            // Drain a backlog on the next active scheduler pass. Older
            // relays may replay the same page if Deletes are lost. Do not
            // accelerate repeated pages or bypass slow_down on rejection.
            let page_head = (items.len() == mailbox::FETCH_LIMIT as usize).then(|| items[0].id);
            let delay = if items.is_empty() {
                FETCH_IDLE
            } else if page_head.is_some() && page_head != previous {
                FETCH_BACKLOG
            } else {
                FETCH_BUSY
            };
            self.schedule.insert((peer,id), FetchDelay {
                until: Instant::now()+delay, wakeable: true, page_head,
            });
        }
        Ok(items)
    }
    pub fn failure(&mut self,id:OutboundRequestId){
        if let Some((peer,box_id,_))=self.pending.remove(&id){
            if !self.retry_after.remove(&id) {
                self.schedule.insert((peer,box_id), FetchDelay { until: Instant::now()+FETCH_FAILURE, wakeable: true, page_head: None });
            }
        }
    }
    pub fn slow_down(&mut self,route:&ReadRoute){
        self.schedule.insert((route.relay,mailbox::mailbox_id(&route.read)),
                             FetchDelay { until: Instant::now()+FETCH_FAILURE, wakeable: false, page_head: None });
    }

}

#[cfg(test)]
mod scheduling_tests {
    use super::*;
    use libp2p::identity;
    fn peer()->PeerId {identity::Keypair::generate_ed25519().public().to_peer_id()}
    #[tokio::test]
    async fn empty_fetch_is_throttled_and_failure_backs_off(){
        let mut swarm=crate::transport::build(identity::Keypair::generate_ed25519()).unwrap();
        let relay=peer();let route=ReadRoute{relay,read:Zeroizing::new([7;32]),conversation:"scope".into()};
        let mut fetches=Fetches::default();assert!(fetches.fetch(&mut swarm,&route));assert!(!fetches.fetch(&mut swarm,&route));
        let id=*fetches.pending.keys().next().unwrap();assert!(fetches.response(relay,id,&route,Response::Packets{items:vec![]}).unwrap().is_empty());assert!(!fetches.fetch(&mut swarm,&route));
        fetches.schedule.clear();assert!(fetches.fetch(&mut swarm,&route));let id=*fetches.pending.keys().next().unwrap();fetches.failure(id);assert!(!fetches.fetch(&mut swarm,&route));
    }
    #[tokio::test]
    async fn network_reconnected_never_duplicates_a_fetch_or_bypasses_rejection() {
        let mut swarm=crate::transport::build(identity::Keypair::generate_ed25519()).unwrap();
        let relay=peer();
        let route=ReadRoute{relay,read:Zeroizing::new([9;32]),conversation:"scope".into()};
        let mut reads=Fetches::default();
        let empty = || Response::Packets { items: vec![] };
        for failed in [true,false] {
            // Race a wake against an old in-flight fetch. One follow-up
            // must be eligible even if the old path failed after the wake.
            assert!(reads.fetch(&mut swarm,&route));
            let id=*reads.pending.keys().next().unwrap();
            for _ in 0..12 {
                reads.reconnected();
                assert!(!reads.fetch(&mut swarm,&route));
                assert_eq!(reads.pending.len(),1);
                assert_eq!(reads.retry_after.len(),1);
            }
            if failed { reads.failure(id); }
            else { reads.response(relay,id,&route,empty()).unwrap(); }
            assert!(reads.retry_after.is_empty());
            assert!(reads.fetch(&mut swarm,&route));
            let id=*reads.pending.keys().next().unwrap();
            if failed { reads.failure(id); }
            else { reads.response(relay,id,&route,empty()).unwrap(); }
            assert!(!reads.fetch(&mut swarm,&route));
            reads.reconnected();
        }
        assert!(reads.fetch(&mut swarm,&route));
        let id=*reads.pending.keys().next().unwrap();
        reads.reconnected();
        assert!(reads.response(relay,id,&route,Response::Rejected).is_err());
        reads.reconnected();
        assert!(!reads.fetch(&mut swarm,&route));
        assert!(reads.retry_after.is_empty());
        reads.slow_down(&route);
        reads.reconnected();
        assert!(!reads.fetch(&mut swarm,&route));
    }

    #[tokio::test]
    async fn only_progressing_full_pages_get_backlog_cadence() {
        let mut swarm = crate::transport::build(identity::Keypair::generate_ed25519()).unwrap();
        let relay = peer();
        let route = ReadRoute { relay, read: Zeroizing::new([3;32]), conversation: "scope".into() };
        let mut reads = Fetches::default();
        let mailbox = mailbox::mailbox_id(&route.read);
        let key = (relay, mailbox);
        for (start, count, expected) in [
            (1u8, 4u8, FETCH_BACKLOG), (1, 4, FETCH_BUSY), (5, 4, FETCH_BACKLOG),
            (9, 1, FETCH_BUSY), (10, 0, FETCH_IDLE),
        ] {
            assert!(reads.fetch(&mut swarm, &route));
            let request = *reads.pending.keys().next().unwrap();
            let items = (start..start+count).map(|n| {
                let frame = CipherFrame { version: 1, kind: 3, ciphertext: vec![n;32] };
                Packet { id: mailbox::packet_id(&mailbox, &frame), frame }
            }).collect();
            let before = Instant::now();
            reads.response(relay, request, &route, Response::Packets { items }).unwrap();
            let until = reads.schedule[&key].until;
            assert!(until >= before + expected && until <= Instant::now() + expected);
            assert!(!reads.fetch(&mut swarm, &route));
            reads.schedule.get_mut(&key).unwrap().until = Instant::now();
        }
    }

    #[tokio::test]
    async fn stored_ack_suppresses_redundant_upload_but_wrong_ack_does_not(){
        let mut swarm=crate::transport::build(identity::Keypair::generate_ed25519()).unwrap();let relay=peer();
        let routes=[WriteRoute{relay,mailbox:[1;32],write:Zeroizing::new([2;32])}];let frame=CipherFrame{version:1,kind:3,ciphertext:vec![3;32]};
        let mut uploads=Uploads::default();assert_eq!(uploads.fanout(&mut swarm,&routes,&frame).unwrap(),1);let id=*uploads.pending.keys().next().unwrap();
        let packet=mailbox::packet_id(&routes[0].mailbox,&frame);assert!(!uploads.response(peer(),id,Response::Stored{packet}));
        assert_eq!(uploads.fanout(&mut swarm,&routes,&frame).unwrap(),1);let id=*uploads.pending.keys().next().unwrap();assert!(uploads.response(relay,id,Response::Stored{packet}));assert_eq!(uploads.fanout(&mut swarm,&routes,&frame).unwrap(),0);
    }
}
