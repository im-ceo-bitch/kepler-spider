//! libp2p transport candidate. Hosts must drive the Swarm continuously on a
//! background runtime. No hardcoded bootstrap, no public identity/address DHT records.
use crate::{binding::VerifiedBinding, wire::{CipherFrame, TransportAck, PROTOCOL}};
use libp2p::{dcutr, identify, identity, kad, noise, ping, relay, request_response, swarm::NetworkBehaviour, tcp, yamux, Multiaddr, PeerId, StreamProtocol, Swarm, SwarmBuilder};
use std::time::Duration;

#[derive(NetworkBehaviour)]
pub struct Behaviour {
    pub relay: relay::client::Behaviour,
    pub dcutr: dcutr::Behaviour,
    pub identify: identify::Behaviour,
    pub ping: ping::Behaviour,
    pub discovery: kad::Behaviour<kad::store::MemoryStore>,
    pub mailboxes: crate::mailbox_transport::BehaviourType,
    pub media: crate::media_transport::BehaviourType,
    pub prekeys: crate::prekey::BehaviourType,
    pub messages: request_response::cbor::Behaviour<CipherFrame, TransportAck>,
}
pub fn build(key: identity::Keypair) -> Result<Swarm<Behaviour>, Box<dyn std::error::Error + Send + Sync>> {
    // QUIC preferred; TCP/Noise/Yamux enables the circuit relay fallback.
    let swarm = SwarmBuilder::with_existing_identity(key)
        .with_tokio()
        .with_tcp(tcp::Config::default().nodelay(true), noise::Config::new, yamux::Config::default)?
        .with_quic()
        .with_dns()?
        .with_relay_client(noise::Config::new, yamux::Config::default)?
        .with_behaviour(|key, relay| {
            let local = key.public().to_peer_id();
            let mut discovery = kad::Behaviour::with_config(local, kad::store::MemoryStore::new(local), kad::Config::new(StreamProtocol::new("/spyder/discovery/1.0.0")));
            discovery.set_mode(Some(kad::Mode::Client));
            Behaviour {
                relay,
                dcutr: dcutr::Behaviour::new(local),
                identify: identify::Behaviour::new(identify::Config::new("/spyder/communication/1.0.0".into(), key.public())),
                ping: ping::Behaviour::default(),
                discovery,
                mailboxes: crate::mailbox_transport::behaviour(request_response::ProtocolSupport::Outbound),
                media: crate::media_transport::behaviour(),
                prekeys: crate::prekey::behaviour(),
                messages: request_response::cbor::Behaviour::new([(StreamProtocol::new(PROTOCOL),request_response::ProtocolSupport::Full)],request_response::Config::default().with_request_timeout(Duration::from_secs(15)).with_max_concurrent_streams(32)),
            }
        })?
        .with_swarm_config(|c| c.with_idle_connection_timeout(Duration::from_secs(120)))
        .build();
    Ok(swarm)
}
pub fn peer_id(binding: &VerifiedBinding) -> Result<PeerId,String> {
    let raw = hex::decode(&binding.binding().transport_public_key).map_err(|_| "invalid transport key")?;
    let pk = identity::ed25519::PublicKey::try_from_bytes(&raw).map_err(|_| "invalid transport key")?;
    Ok(identity::PublicKey::from(pk).to_peer_id())
}
/// Addresses are untrusted hints; libp2p authenticates the expected PeerId.
/// Caller must not invoke direct dialing in a metadata-protection policy.
pub fn add_address(swarm:&mut Swarm<Behaviour>, peer:PeerId, address:Multiaddr) {
    // Contact routes stay local; never publish identity/device address records.
    swarm.add_peer_address(peer, address);
}
pub fn send(swarm:&mut Swarm<Behaviour>, target:&VerifiedBinding, now_ms:u64, frame:CipherFrame) -> Result<request_response::OutboundRequestId,String> {
    if !target.usable_at(now_ms) { return Err("expired peer proof".into()); }
    frame.validate()?;
    Ok(swarm.behaviour_mut().messages.send_request(&peer_id(target)?,frame))
}
/// Required before handing any inbound frame to the crypto engine.
pub fn authorize_inbound(remote:PeerId, sender:&VerifiedBinding, now_ms:u64, frame:&CipherFrame)->Result<(),String>{
    if !sender.usable_at(now_ms) || remote!=peer_id(sender)? { return Err("unverified peer".into()); }
    frame.validate()?; Ok(())
}
