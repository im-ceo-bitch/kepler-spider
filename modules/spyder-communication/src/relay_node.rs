//! Relay-only infrastructure: no wallet keys, chat database or mailbox access.
use libp2p::{connection_limits, identify, identity, kad, noise, ping, relay, swarm::NetworkBehaviour, tcp, yamux, StreamProtocol, Swarm, SwarmBuilder};
use std::time::Duration;
#[derive(NetworkBehaviour)]
pub struct Behaviour {
    pub limits: connection_limits::Behaviour,
    pub relay: relay::Behaviour,
    pub identify: identify::Behaviour,
    pub ping: ping::Behaviour,
    pub discovery: kad::Behaviour<kad::store::MemoryStore>,
}
pub fn build(key: identity::Keypair) -> Result<Swarm<Behaviour>, Box<dyn std::error::Error + Send + Sync>> {
    let swarm = SwarmBuilder::with_existing_identity(key).with_tokio()
        .with_tcp(tcp::Config::default().nodelay(true), noise::Config::new, yamux::Config::default)?
        .with_quic()
        .with_behaviour(|key| {
            let local = key.public().to_peer_id();
            let mut config = relay::Config::default();
            config.max_reservations = 256;
            config.max_reservations_per_peer = 1;
            config.max_circuits = 128;
            config.max_circuits_per_peer = 4;
            config.max_circuit_duration = Duration::from_secs(120);
            config.max_circuit_bytes = 4 * 1024 * 1024;
            let limits = connection_limits::ConnectionLimits::default()
                .with_max_pending_incoming(Some(64)).with_max_pending_outgoing(Some(32))
                .with_max_established(Some(512)).with_max_established_per_peer(Some(4));
            let mut dht = kad::Config::new(StreamProtocol::new("/spyder/discovery/1.0.0"));
            dht.set_record_filtering(kad::StoreInserts::FilterBoth);
            let mut discovery = kad::Behaviour::with_config(local, kad::store::MemoryStore::new(local), dht);
            discovery.set_mode(Some(kad::Mode::Server));
            Behaviour { limits: connection_limits::Behaviour::new(limits),
                relay: relay::Behaviour::new(local, config),
                identify: identify::Behaviour::new(identify::Config::new("/spyder/communication/1.0.0".into(), key.public())),
                ping: ping::Behaviour::default(), discovery }
        })?.with_swarm_config(|c| c.with_idle_connection_timeout(Duration::from_secs(120)).with_max_negotiating_inbound_streams(32)).build();
    Ok(swarm)
}
