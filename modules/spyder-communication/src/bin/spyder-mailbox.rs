//! Standalone, independently operated experimental mailbox daemon.
#![cfg(feature="transport")]
use futures::StreamExt;
use libp2p::{identity,noise,tcp,yamux,SwarmBuilder,request_response::{self,Event,Message},swarm::SwarmEvent};
use spyder_communication::{mailbox::{MailboxStore,Response},mailbox_transport};
use std::{collections::HashMap,error::Error,path::Path,time::{Duration,Instant,SystemTime,UNIX_EPOCH}};
use zeroize::Zeroizing;
// Coarse, bounded application-level admission; network-layer connection limits
// and abuse controls are still required before public deployment.
struct Rate{start:Instant,total:u32,peers:HashMap<libp2p::PeerId,u32>}
impl Rate{fn new()->Self{Self{start:Instant::now(),total:0,peers:HashMap::new()}}fn allow(&mut self,peer:libp2p::PeerId)->bool{if self.start.elapsed()>=Duration::from_secs(10){*self=Self::new()}if self.total>=2000||(!self.peers.contains_key(&peer)&&self.peers.len()>=1024){return false}let n=self.peers.entry(peer).or_default();if *n>=100{return false}*n+=1;self.total+=1;true}}
fn now()->Result<u64,Box<dyn Error>>{Ok(SystemTime::now().duration_since(UNIX_EPOCH)?.as_millis().try_into()?)}
#[tokio::main]
async fn main()->Result<(),Box<dyn Error>>{
    let args:Vec<String>=std::env::args().collect();
    // Local provisioning: never print private key or admission secret.
    if args.len()==4&&args[1]=="init"{
        use rand_core::{OsRng,RngCore};use std::io::Write;
        #[cfg(unix)] use std::os::unix::fs::OpenOptionsExt;
        let mut secret=Zeroizing::new([0u8;32]);OsRng.try_fill_bytes(&mut secret[..]).map_err(|_|"randomness unavailable")?;
        let key=identity::Keypair::generate_ed25519();let encoded=Zeroizing::new(key.to_protobuf_encoding()?);let token=Zeroizing::new(hex::encode(&secret[..]));
        for (path,data) in [(&args[2],encoded.as_slice()),(&args[3],token.as_bytes())]{let mut options=std::fs::OpenOptions::new();options.write(true).create_new(true);#[cfg(unix)]{options.mode(0o600);}let mut file=options.open(path)?;file.write_all(data)?;file.sync_all()?;}
        println!("mailbox peer {}",key.public().to_peer_id());return Ok(())
    }
    if args.len()!=5{return Err("usage: spyder-mailbox DB KEY_PROTOBUF ADMISSION_HEX_FILE LISTEN_MULTIADDR".into())}
    let bytes=Zeroizing::new(std::fs::read(&args[2])?);let key=identity::Keypair::from_protobuf_encoding(&bytes)?;
    let admission_text=Zeroizing::new(std::fs::read_to_string(&args[3])?);let admission=Zeroizing::new(<[u8;32]>::try_from(hex::decode(admission_text.trim())?).map_err(|_|"admission must be 32 bytes")?);
    let mut store=MailboxStore::open(Path::new(&args[1]),&admission)?;
    let mut swarm=SwarmBuilder::with_existing_identity(key).with_tokio().with_tcp(tcp::Config::default().nodelay(true),noise::Config::new,yamux::Config::default)?.with_quic().with_behaviour(|_|mailbox_transport::behaviour(request_response::ProtocolSupport::Inbound))?.with_swarm_config(|c|c.with_idle_connection_timeout(Duration::from_secs(30))).build();
    swarm.listen_on(args[4].parse()?)?;println!("mailbox peer {}",swarm.local_peer_id());let mut timer=tokio::time::interval(Duration::from_secs(60));let mut rate=Rate::new();
    loop{tokio::select!{
        _=timer.tick()=>{if store.purge(now()?).is_err(){eprintln!("mailbox cleanup failed");}},
        event=swarm.select_next_some()=>match event{
            SwarmEvent::NewListenAddr{address,..}=>println!("listening {address}"),
            SwarmEvent::Behaviour(Event::Message{peer,message:Message::Request{request,channel,..},..})=>{let response=if rate.allow(peer){store.handle(request,now()?).unwrap_or(Response::Rejected)}else{Response::Rejected};let _=swarm.behaviour_mut().send_response(channel,response);},_=>{}
        }
    }}
}
