//! Standalone, independently operated experimental mailbox daemon.
#![cfg(feature="transport")]
use futures::StreamExt;
use libp2p::{connection_limits,identity,noise,tcp,yamux,SwarmBuilder,request_response::{self,Event,Message},swarm::{NetworkBehaviour,SwarmEvent}};
use spyder_communication::{mailbox::{MailboxStore,Request,Response},mailbox_transport};
use serde::Deserialize;
use zeroize::Zeroize;
use std::{collections::HashMap,error::Error,path::Path,time::{Duration,Instant,SystemTime,UNIX_EPOCH}};
use zeroize::Zeroizing;
// Coarse, bounded application-level admission; network-layer connection limits
// and abuse controls are still required before public deployment.
#[derive(NetworkBehaviour)]
struct Behaviour {
    limits: connection_limits::Behaviour,
    mailbox: mailbox_transport::BehaviourType,
}
fn private_db(path:&str)->Result<(),Box<dyn Error>>{
    let p=Path::new(path);let parent=p.parent().filter(|p|!p.as_os_str().is_empty()).ok_or("absolute or explicit private DB directory required")?;
    #[cfg(unix)] {use std::os::unix::fs::{PermissionsExt,OpenOptionsExt};
        let meta=std::fs::symlink_metadata(parent)?;
        if !meta.is_dir()||meta.permissions().mode()&0o077!=0{return Err("database directory must be private".into())}
        if !p.exists(){std::fs::OpenOptions::new().create_new(true).write(true).mode(0o600).open(p)?;}
        private_file(path)?;
        for suffix in ["-wal","-shm"]{let side=format!("{path}{suffix}");if std::fs::symlink_metadata(&side).is_ok(){private_file(&side)?;}}
    }
    Ok(())
}
struct Rate{start:Instant,total:u32,peers:HashMap<libp2p::PeerId,u32>}
impl Rate{fn new()->Self{Self{start:Instant::now(),total:0,peers:HashMap::new()}}fn allow(&mut self,peer:libp2p::PeerId)->bool{if self.start.elapsed()>=Duration::from_secs(10){*self=Self::new()}if self.total>=2000||(!self.peers.contains_key(&peer)&&self.peers.len()>=1024){return false}let n=self.peers.entry(peer).or_default();if *n>=100{return false}*n+=1;self.total+=1;true}}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Registration {read:String,write_commitment:String}
impl Drop for Registration {fn drop(&mut self){self.read.zeroize();}}
struct RegistrationBatch(Vec<([u8;32],[u8;32])>);
impl Drop for RegistrationBatch {fn drop(&mut self){for (read,writer) in &mut self.0 {read.zeroize();writer.zeroize();}}}
fn private_file(path:&str)->Result<(),Box<dyn Error>>{
    #[cfg(unix)] {use std::os::unix::fs::PermissionsExt;let meta=std::fs::symlink_metadata(path)?;if !meta.is_file()||meta.permissions().mode()&0o077!=0{return Err("secret file must be private and regular".into())}}
    Ok(())
}
fn secret_hex(s:&str)->Result<Zeroizing<[u8;32]>,Box<dyn Error>>{
    let mut value=Zeroizing::new([0;32]);hex::decode_to_slice(s.trim(),&mut value[..])?;Ok(value)
}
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
    // Offline administrative registration/renewal. No admission token is sent
    // to clients. Stop the daemon first; repeat with same caps to renew lease.
    // Batch registration is local only and uses a single SQLite transaction.
    if args.len()==5&&args[1]=="register-batch-local"{
        private_file(&args[3])?;private_file(&args[4])?;
        let admission=secret_hex(&Zeroizing::new(std::fs::read_to_string(&args[3])?))?;
        if std::fs::metadata(&args[4])?.len()>128*1024{return Err("registration batch too large".into())}
        let bytes=Zeroizing::new(std::fs::read(&args[4])?);
        let regs:Vec<Registration>=serde_json::from_slice(&bytes).map_err(|_|"invalid registration batch")?;
        if regs.is_empty()||regs.len()>128{return Err("invalid registration count".into())}
        let mut values=RegistrationBatch(Vec::with_capacity(regs.len()));
        for reg in &regs {let read=secret_hex(&reg.read)?;let writer=secret_hex(&reg.write_commitment)?;values.0.push((*read,*writer));}
        private_db(&args[2])?;
        let mut store=MailboxStore::open(Path::new(&args[2]),&admission)?;
        store.register_batch_local(&values.0,&admission,now()?)?;
        println!("registered or renewed {} mailboxes",regs.len());return Ok(())
    }
    if args.len()==5&&args[1]=="register-local"{
        private_file(&args[3])?;private_file(&args[4])?;
        let admission=secret_hex(&Zeroizing::new(std::fs::read_to_string(&args[3])?))?;
        if std::fs::metadata(&args[4])?.len()>4096{return Err("registration file too large".into())}
        let bytes=Zeroizing::new(std::fs::read(&args[4])?);
        let reg:Registration=serde_json::from_slice(&bytes).map_err(|_|"invalid registration file")?;
        let read=secret_hex(&reg.read)?;let commitment=secret_hex(&reg.write_commitment)?;
        private_db(&args[2])?;
        let mut store=MailboxStore::open(Path::new(&args[2]),&admission)?;
        if !matches!(store.handle(Request::Register{read:*read,write_commitment:*commitment,admission:*admission},now()?)?,Response::Registered){return Err("registration rejected".into())}
        println!("mailbox registered or renewed");return Ok(())
    }
    if args.len()==6&&args[1]=="revoke-local"&&args[5]=="--confirm-delete-unread"{
        private_file(&args[3])?;private_file(&args[4])?;
        let admission=secret_hex(&Zeroizing::new(std::fs::read_to_string(&args[3])?))?;
        if std::fs::metadata(&args[4])?.len()>4096{return Err("registration file too large".into())}
        let bytes=Zeroizing::new(std::fs::read(&args[4])?);
        let reg:Registration=serde_json::from_slice(&bytes).map_err(|_|"invalid registration file")?;
        let read=secret_hex(&reg.read)?;private_db(&args[2])?;
        let mut store=MailboxStore::open(Path::new(&args[2]),&admission)?;
        if !store.revoke_local(&read)?{return Err("mailbox not found".into())}
        println!("mailbox revoked");return Ok(())
    }
    if args.len()!=5{return Err("usage: spyder-mailbox DB KEY_PROTOBUF ADMISSION_HEX_FILE LISTEN_MULTIADDR".into())}
    private_file(&args[2])?;private_file(&args[3])?;
    let bytes=Zeroizing::new(std::fs::read(&args[2])?);let key=identity::Keypair::from_protobuf_encoding(&bytes)?;
    let admission_text=Zeroizing::new(std::fs::read_to_string(&args[3])?);let admission=secret_hex(&admission_text)?;
    private_db(&args[1])?;
    let mut store=MailboxStore::open(Path::new(&args[1]),&admission)?;
    let mut swarm=SwarmBuilder::with_existing_identity(key).with_tokio().with_tcp(tcp::Config::default().nodelay(true),noise::Config::new,yamux::Config::default)?.with_quic().with_behaviour(|_|Behaviour{limits:connection_limits::Behaviour::new(connection_limits::ConnectionLimits::default().with_max_pending_incoming(Some(32)).with_max_pending_outgoing(Some(8)).with_max_established(Some(256)).with_max_established_per_peer(Some(4))),mailbox:mailbox_transport::behaviour(request_response::ProtocolSupport::Inbound)})?.with_swarm_config(|c|c.with_idle_connection_timeout(Duration::from_secs(30)).with_max_negotiating_inbound_streams(16)).build();
    swarm.listen_on(args[4].parse()?)?;println!("mailbox peer {}",swarm.local_peer_id());let mut timer=tokio::time::interval(Duration::from_secs(60));let mut rate=Rate::new();
    loop{tokio::select!{
        _=timer.tick()=>{if store.purge(now()?).is_err(){eprintln!("mailbox cleanup failed");}},
        event=swarm.select_next_some()=>match event{
            SwarmEvent::NewListenAddr{address,..}=>println!("listening {address}"),
            SwarmEvent::ListenerClosed{..}=>return Err("mailbox listener closed".into()),
            SwarmEvent::Behaviour(BehaviourEvent::Mailbox(Event::Message{peer,message:Message::Request{request,channel,..},..}))=>{let response=if rate.allow(peer){store.handle_network(request,now()?).unwrap_or(Response::Rejected)}else{Response::Rejected};let _=swarm.behaviour_mut().mailbox.send_response(channel,response);},_=>{}
        }
    }}
}
