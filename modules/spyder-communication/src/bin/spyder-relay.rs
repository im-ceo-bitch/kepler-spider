//! Standalone candidate relay daemon. DHT write events are deliberately ignored.
use futures::StreamExt;
use libp2p::{identity, Multiaddr, swarm::SwarmEvent};
use spyder_communication::relay_node;
use std::{error::Error, io::Write};
use zeroize::Zeroizing;
#[tokio::main]
async fn main() -> Result<(),Box<dyn Error + Send + Sync>> {
    let args:Vec<String>=std::env::args().collect();
    if args.len()==3 && args[1]=="init" {
        let key=identity::Keypair::generate_ed25519();
        let encoded=Zeroizing::new(key.to_protobuf_encoding()?);
        let mut options=std::fs::OpenOptions::new(); options.write(true).create_new(true);
        #[cfg(unix)] { use std::os::unix::fs::OpenOptionsExt; options.mode(0o600); }
        let mut file=options.open(&args[2])?;file.write_all(&encoded)?;file.sync_all()?;
        println!("relay peer {}",key.public().to_peer_id());return Ok(())
    }
    if args.len()<4 || args.len()>5 { return Err("usage: spyder-relay init KEY | spyder-relay KEY LISTEN_TCP PUBLIC_TCP [LISTEN_QUIC]".into()); }
    #[cfg(unix)] { use std::os::unix::fs::PermissionsExt; let m=std::fs::symlink_metadata(&args[1])?; if !m.is_file() || m.len()>4096 || m.permissions().mode() & 0o077 != 0 { return Err("relay key must be private".into()); } }
    let raw=Zeroizing::new(std::fs::read(&args[1])?);
    let key=identity::Keypair::from_protobuf_encoding(&raw)?;
    let mut swarm=relay_node::build(key)?;
    let public:Multiaddr=args[3].parse()?;
    let own=*swarm.local_peer_id();
    let public=spyder_communication::direct_network::checked_peer_address(public,own)?;
    swarm.add_external_address(public);
    swarm.listen_on(args[2].parse()?)?;
    if let Some(quic)=args.get(4){swarm.listen_on(quic.parse()?)?;}
    println!("relay peer {own}");
    loop { match swarm.select_next_some().await {
        SwarmEvent::NewListenAddr{address,..}=>println!("relay listening {address}"),
        SwarmEvent::ListenerClosed{..}=>return Err("relay listener closed".into()),
        _=>{} // Never log participant addresses, messages or DHT records.
    }}
}
