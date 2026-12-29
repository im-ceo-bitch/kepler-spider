//! Pinned, independently operated relay infrastructure. Contacts are resolved
//! by verified device bindings, not untrusted public DHT identity records.
use libp2p::{core::transport::ListenerId, multiaddr::Protocol, swarm::{ConnectionId, dial_opts::{DialOpts, PeerCondition}}, Multiaddr, PeerId, Swarm};
use std::{collections::HashSet, time::{Duration, Instant}};
use crate::transport::{self, Behaviour};

const RETRY: Duration = Duration::from_secs(30);
fn direct_endpoint(parts: &[Protocol<'_>]) -> bool {
    if parts.len() != 2 && parts.len() != 3 { return false; }
    let host_ok = match &parts[0] {
        Protocol::Ip4(_) | Protocol::Ip6(_) => true,
        Protocol::Dns(s) | Protocol::Dns4(s) | Protocol::Dns6(s) => {
            let host = s.trim_end_matches('.').to_ascii_lowercase();
            !host.is_empty() && host != "workers.dev" && !host.ends_with(".workers.dev")
        }
        _ => false,
    };
    host_ok && match &parts[1..] {
        [Protocol::Tcp(port)] => *port != 0,
        [Protocol::Udp(port), Protocol::QuicV1] => *port != 0,
        _ => false,
    }
}
/// Untrusted directory hints may be direct addresses only, optionally ending
/// in the exact expected peer ID. Relay paths are derived from pinned config.
pub fn checked_peer_address(mut addr: Multiaddr, peer: PeerId) -> Result<Multiaddr,String> {
    if addr.to_string().len() > 512 { return Err("address too long".into()); }
    if let Some(Protocol::P2p(id)) = addr.iter().last() {
        if id != peer { return Err("address peer mismatch".into()); }
        addr.pop();
    }
    if !direct_endpoint(&addr.iter().collect::<Vec<_>>()) { return Err("invalid direct address".into()); }
    Ok(addr)
}
struct Relay { peer: PeerId, endpoint: Multiaddr, listener: Option<ListenerId>, direct: HashSet<ConnectionId>, retry: Instant }
#[derive(Default)]
pub struct DirectNetwork { relays: Vec<Relay> }
impl DirectNetwork {
    pub fn new(addresses: &[String], own: PeerId) -> Result<Self,String> {
        if addresses.len() > 4 { return Err("relay limit".into()); }
        let mut seen = HashSet::new();
        let mut relays = Vec::new();
        for address in addresses {
            if address.len() > 512 { return Err("relay address too long".into()); }
            let mut endpoint: Multiaddr = address.parse().map_err(|_|"invalid relay address")?;
            let Some(Protocol::P2p(peer)) = endpoint.pop() else { return Err("relay peer pin missing".into()); };
            if peer == own || !seen.insert(peer) || !direct_endpoint(&endpoint.iter().collect::<Vec<_>>()) {
                return Err("invalid or duplicate relay endpoint".into());
            }
            relays.push(Relay { peer, endpoint, listener: None, direct: HashSet::new(), retry: Instant::now() });
        }
        Ok(Self { relays })
    }
    /// Reservations are asynchronous. A listener ID is not proof of reachability.
    /// libp2p renews active reservations; closed listeners are retried with backoff.
    pub fn maintain(&mut self, swarm: &mut Swarm<Behaviour>) {
        let now = Instant::now();
        for relay in &mut self.relays {
            if relay.listener.is_some() || now < relay.retry { continue; }
            relay.retry = now + RETRY;
            let base = relay.endpoint.clone().with(Protocol::P2p(relay.peer));
            // Establish the pinned, authenticated direct connection first. A
            // concurrent DHT dial can otherwise reject libp2p's reservation dial.
            if relay.direct.is_empty() {
                let _ = swarm.dial(DialOpts::peer_id(relay.peer)
                    .condition(PeerCondition::NotDialing)
                    .addresses(vec![relay.endpoint.clone()]).build());
                continue;
            }
            relay.listener = swarm.listen_on(base.with(Protocol::P2pCircuit)).ok();
        }
    }
    /// Retry a previously failed reservation on a host network transition.
    /// Never replace an active reservation or create a parallel dial.
    pub(crate) fn reconnected(&mut self, swarm: &mut Swarm<Behaviour>) {
        let now = Instant::now();
        for relay in &mut self.relays {
            if relay.listener.is_none() { relay.retry = now; }
        }
        self.maintain(swarm);
    }
    /// Call only for a non-relayed, authenticated Swarm connection.
    pub fn connected(&mut self, swarm: &mut Swarm<Behaviour>, peer: PeerId, id: ConnectionId) {
        if let Some(relay) = self.relays.iter_mut().find(|r| r.peer == peer) {
            let first = relay.direct.is_empty();
            relay.direct.insert(id);
            if first && relay.listener.is_none() { relay.retry = Instant::now(); }
        }
        self.maintain(swarm);
    }
    /// Remove the stale listener even if the library never emits ListenerClosed.
    pub fn disconnected(&mut self, swarm: &mut Swarm<Behaviour>, peer: PeerId, id: ConnectionId) {
        if let Some(relay) = self.relays.iter_mut().find(|r| r.peer == peer) {
            if relay.direct.remove(&id) && relay.direct.is_empty() {
                if let Some(listener) = relay.listener.take() { swarm.remove_listener(listener); }
                relay.retry = Instant::now() + RETRY;
            }
        }
    }
    /// Start discovery only after libp2p confirms the reservation; never
    /// publish user identity/contact addresses into the public DHT.
    pub fn reservation_ready(&mut self, swarm: &mut Swarm<Behaviour>, peer: PeerId) {
        if let Some(relay) = self.relays.iter().find(|r| r.peer == peer && r.listener.is_some() && !r.direct.is_empty()) {
            swarm.add_peer_address(relay.peer, relay.endpoint.clone());
            swarm.behaviour_mut().discovery.add_address(&relay.peer, relay.endpoint.clone());
            let _ = swarm.behaviour_mut().discovery.bootstrap();
        }
    }
    pub fn closed(&mut self, id: ListenerId) {
        for relay in &mut self.relays {
            if relay.listener == Some(id) { relay.listener = None; relay.retry = Instant::now() + RETRY; }
        }
    }
    pub fn checked_contact_route(&self, addr: Multiaddr, peer: PeerId) -> Result<Multiaddr,String> {
        for relay in &self.relays {
            let path = relay.endpoint.clone().with(Protocol::P2p(relay.peer)).with(Protocol::P2pCircuit);
            if addr == path || addr == path.clone().with(Protocol::P2p(peer)) { return Ok(path.with(Protocol::P2p(peer))); }
        }
        checked_peer_address(addr, peer)
    }
    pub fn add_peer_routes(&self, swarm: &mut Swarm<Behaviour>, peer: PeerId) {
        for relay in &self.relays {
            if peer == relay.peer { continue; }
            let path = relay.endpoint.clone().with(Protocol::P2p(relay.peer)).with(Protocol::P2pCircuit);
            // Swarm associates this route with the verified destination PeerId.
            // The direct path and DCUtR may be preferred by libp2p but this is
            // not a strict guarantee that the first dial will avoid the relay.
            transport::add_address(swarm, peer, path.with(Protocol::P2p(peer)));
        }
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    use libp2p::identity::Keypair;
    fn id()->PeerId { Keypair::generate_ed25519().public().to_peer_id() }
    #[test] fn pins_are_required_and_distinct() {
        let own=id();let relay=id();let address=format!("/ip4/127.0.0.1/tcp/4001/p2p/{relay}");
        assert!(DirectNetwork::new(&[address.clone()],own).is_ok());
        assert!(DirectNetwork::new(&[address.clone(),address],own).is_err());
        assert!(DirectNetwork::new(&[format!("/ip4/127.0.0.1/tcp/4001/p2p/{own}")],own).is_err());
        assert!(DirectNetwork::new(&["/ip4/127.0.0.1/tcp/4001".into()],own).is_err());
        assert!(DirectNetwork::new(&[format!("/dns4/a.workers.dev/tcp/4001/p2p/{relay}")],own).is_err());
    }
    #[test] fn contact_hints_cannot_override_peer_or_relay() {
        let peer=id();let other=id();
        assert!(checked_peer_address(format!("/ip4/127.0.0.1/udp/4001/quic-v1/p2p/{peer}").parse().unwrap(),peer).is_ok());
        assert!(checked_peer_address(format!("/ip4/127.0.0.1/tcp/4001/p2p/{other}").parse().unwrap(),peer).is_err());
        assert!(checked_peer_address(format!("/ip4/127.0.0.1/tcp/4001/p2p/{other}/p2p-circuit/p2p/{peer}").parse().unwrap(),peer).is_err());
    }
    #[tokio::test]
    async fn reconnected_preserves_existing_reservations_and_retries_missing_ones() {
        let mut swarm=crate::transport::build(Keypair::generate_ed25519()).unwrap();
        let addr=|peer:PeerId|format!("/ip4/127.0.0.1/tcp/4001/p2p/{peer}");
        let mut network=DirectNetwork::new(&[addr(id()),addr(id())],*swarm.local_peer_id()).unwrap();
        let late=Instant::now()+Duration::from_secs(900);
        let listener=ListenerId::next();
        for relay in &mut network.relays {relay.retry=late;}
        network.relays[1].listener=Some(listener);
        network.reconnected(&mut swarm);
        assert!(network.relays[0].retry<late);
        assert_eq!(network.relays[1].retry,late);
        assert_eq!(network.relays[1].listener,Some(listener));
    }
}
