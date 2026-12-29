//! Pinned, independently operated relay infrastructure. Contacts are resolved
//! by verified device bindings, not untrusted public DHT identity records.
use crate::transport::{self, Behaviour};
use libp2p::{
    core::transport::ListenerId,
    multiaddr::Protocol,
    swarm::{
        dial_opts::{DialOpts, PeerCondition},
        ConnectionId, DialError,
    },
    Multiaddr, PeerId, Swarm,
};
use std::{
    collections::{hash_map::DefaultHasher, HashSet},
    hash::{Hash, Hasher},
    time::{Duration, Instant},
};

// Allow libp2p's 60s reservation timeout to finish before recovering a lost
// event. Confirmed reservations renew inside libp2p and have no local timer.
const ATTEMPT_TIMEOUT: Duration = Duration::from_secs(75);
const DIAL_BUSY: Duration = Duration::from_secs(1);

fn retry_delay(failures: u8, jitter: u64) -> Duration {
    // 250–312 ms on first failure, doubling up to a 24–30 s window. Keep
    // some spread at the cap so clients do not converge after a long outage.
    let base_ms = (250_u64 << failures.saturating_sub(1).min(7)).min(24_000);
    Duration::from_millis(base_ms + jitter % (base_ms / 4 + 1))
}

fn direct_endpoint(parts: &[Protocol<'_>]) -> bool {
    if parts.len() != 2 && parts.len() != 3 {
        return false;
    }
    let host_ok = match &parts[0] {
        Protocol::Ip4(_) | Protocol::Ip6(_) => true,
        Protocol::Dns(s) | Protocol::Dns4(s) | Protocol::Dns6(s) => {
            let host = s.trim_end_matches('.').to_ascii_lowercase();
            !host.is_empty() && host != "workers.dev" && !host.ends_with(".workers.dev")
        }
        _ => false,
    };
    host_ok
        && match &parts[1..] {
            [Protocol::Tcp(port)] => *port != 0,
            [Protocol::Udp(port), Protocol::QuicV1] => *port != 0,
            _ => false,
        }
}
/// Untrusted directory hints may be direct addresses only, optionally ending
/// in the exact expected peer ID. Relay paths are derived from pinned config.
pub fn checked_peer_address(mut addr: Multiaddr, peer: PeerId) -> Result<Multiaddr, String> {
    if addr.to_string().len() > 512 {
        return Err("address too long".into());
    }
    if let Some(Protocol::P2p(id)) = addr.iter().last() {
        if id != peer {
            return Err("address peer mismatch".into());
        }
        addr.pop();
    }
    if !direct_endpoint(&addr.iter().collect::<Vec<_>>()) {
        return Err("invalid direct address".into());
    }
    Ok(addr)
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Phase {
    Waiting,
    Dialing(ConnectionId),
    Reserving(ListenerId),
    Reserved(ListenerId),
}

impl Phase {
    fn listener(self) -> Option<ListenerId> {
        match self {
            Self::Reserving(id) | Self::Reserved(id) => Some(id),
            _ => None,
        }
    }
}

struct Relay {
    peer: PeerId,
    endpoint: Multiaddr,
    phase: Phase,
    direct: HashSet<ConnectionId>,
    failures: u8,
    jitter: u64,
    retry: Instant,
}

impl Relay {
    fn new(peer: PeerId, endpoint: Multiaddr, own: PeerId) -> Self {
        // Stagger independent clients of the same relay, without a global RNG.
        let mut hash = DefaultHasher::new();
        (own, peer).hash(&mut hash);
        Self {
            peer,
            endpoint,
            phase: Phase::Waiting,
            direct: HashSet::new(),
            failures: 0,
            jitter: hash.finish(),
            retry: Instant::now(),
        }
    }

    fn failed(&mut self, now: Instant) {
        self.phase = Phase::Waiting;
        self.failures = self.failures.saturating_add(1);
        self.retry = now + retry_delay(self.failures, self.jitter);
    }

    fn path(&self) -> Multiaddr {
        self.endpoint
            .clone()
            .with(Protocol::P2p(self.peer))
            .with(Protocol::P2pCircuit)
    }
}

#[derive(Default)]
pub struct DirectNetwork {
    relays: Vec<Relay>,
}
impl DirectNetwork {
    pub fn new(addresses: &[String], own: PeerId) -> Result<Self, String> {
        if addresses.len() > 4 {
            return Err("relay limit".into());
        }
        let mut seen = HashSet::new();
        let mut relays = Vec::new();
        for address in addresses {
            if address.len() > 512 {
                return Err("relay address too long".into());
            }
            let mut endpoint: Multiaddr = address.parse().map_err(|_| "invalid relay address")?;
            let Some(Protocol::P2p(peer)) = endpoint.pop() else {
                return Err("relay peer pin missing".into());
            };
            if peer == own
                || !seen.insert(peer)
                || !direct_endpoint(&endpoint.iter().collect::<Vec<_>>())
            {
                return Err("invalid or duplicate relay endpoint".into());
            }
            relays.push(Relay::new(peer, endpoint, own));
        }
        Ok(Self { relays })
    }
    pub(crate) fn next_maintenance(&self) -> Option<Instant> {
        self.relays
            .iter()
            .filter(|relay| !matches!(relay.phase, Phase::Reserved(_)))
            .map(|relay| relay.retry)
            .min()
    }

    pub fn maintain(&mut self, swarm: &mut Swarm<Behaviour>) {
        self.maintain_at(swarm, Instant::now());
    }

    fn maintain_at(&mut self, swarm: &mut Swarm<Behaviour>, now: Instant) {
        for relay in &mut self.relays {
            if now < relay.retry {
                continue;
            }
            match relay.phase {
                Phase::Reserved(_) => continue,
                Phase::Reserving(listener) => {
                    swarm.remove_listener(listener);
                    relay.failed(now);
                    continue;
                }
                Phase::Dialing(_) => {
                    relay.failed(now);
                    continue;
                }
                Phase::Waiting => {}
            }

            relay.retry = now + ATTEMPT_TIMEOUT;
            if relay.direct.is_empty() {
                // Wait for an authenticated connection before requesting a
                // reservation. A discovery dial can race this operation.
                let opts = DialOpts::peer_id(relay.peer)
                    .condition(PeerCondition::NotDialing)
                    .addresses(vec![relay.endpoint.clone()])
                    .build();
                let id = opts.connection_id();
                match swarm.dial(opts) {
                    Ok(()) => relay.phase = Phase::Dialing(id),
                    Err(DialError::DialPeerConditionFalse(_)) => relay.retry = now + DIAL_BUSY,
                    Err(_) => relay.failed(now),
                }
            } else {
                match swarm.listen_on(relay.path()) {
                    Ok(listener) => relay.phase = Phase::Reserving(listener),
                    Err(_) => relay.failed(now),
                }
            }
        }
    }

    /// Only the exact dial we started counts. Other protocols may be dialing
    /// the same pin, or an incoming authenticated connection may have won.
    pub(crate) fn dial_failed(&mut self, id: ConnectionId) {
        if let Some(relay) = self
            .relays
            .iter_mut()
            .find(|r| r.phase == Phase::Dialing(id))
        {
            relay.failed(Instant::now());
        }
    }

    /// Retry idle pins on a host network transition. Keep active or pending
    /// reservations and dials, including the remaining time on their watchdogs.
    pub(crate) fn reconnected(&mut self, swarm: &mut Swarm<Behaviour>) {
        let now = Instant::now();
        for relay in &mut self.relays {
            if relay.phase == Phase::Waiting {
                relay.retry = now;
            }
        }
        self.maintain_at(swarm, now);
    }

    /// Call only for a non-relayed, authenticated Swarm connection.
    pub fn connected(&mut self, swarm: &mut Swarm<Behaviour>, peer: PeerId, id: ConnectionId) {
        if let Some(relay) = self.relays.iter_mut().find(|r| r.peer == peer) {
            let first = relay.direct.is_empty();
            relay.direct.insert(id);
            if first {
                relay.phase = Phase::Waiting;
                relay.retry = Instant::now();
            }
            self.maintain(swarm);
        }
    }

    /// On loss of the last direct connection, do not wait for ListenerClosed.
    /// Its eventual delivery (or arrival before this event) must count once.
    pub fn disconnected(&mut self, swarm: &mut Swarm<Behaviour>, peer: PeerId, id: ConnectionId) {
        if let Some(relay) = self.relays.iter_mut().find(|r| r.peer == peer) {
            if relay.direct.remove(&id) && relay.direct.is_empty() {
                if let Some(listener) = relay.phase.listener() {
                    swarm.remove_listener(listener);
                    relay.failed(Instant::now());
                }
            }
        }
    }

    /// Start discovery only after libp2p confirms the reservation; never
    /// publish user identity/contact addresses into the public DHT.
    pub fn reservation_ready(&mut self, swarm: &mut Swarm<Behaviour>, peer: PeerId) {
        let Some(relay) = self.relays.iter_mut().find(|r| r.peer == peer) else {
            return;
        };
        let Phase::Reserving(listener) = relay.phase else {
            return;
        };
        if relay.direct.is_empty() {
            return;
        }
        relay.phase = Phase::Reserved(listener);
        relay.failures = 0;
        swarm.add_peer_address(relay.peer, relay.endpoint.clone());
        swarm
            .behaviour_mut()
            .discovery
            .add_address(&relay.peer, relay.endpoint.clone());
        let _ = swarm.behaviour_mut().discovery.bootstrap();
    }

    pub fn closed(&mut self, id: ListenerId) {
        if let Some(relay) = self
            .relays
            .iter_mut()
            .find(|r| r.phase.listener() == Some(id))
        {
            relay.failed(Instant::now());
        }
    }

    pub fn checked_contact_route(
        &self,
        addr: Multiaddr,
        peer: PeerId,
    ) -> Result<Multiaddr, String> {
        for relay in &self.relays {
            let path = relay.path();
            if addr == path || addr == path.clone().with(Protocol::P2p(peer)) {
                return Ok(path.with(Protocol::P2p(peer)));
            }
        }
        checked_peer_address(addr, peer)
    }
    /// A local reservation proves connectivity to a relay, not that the
    /// destination has a reservation there. Keep other pins as fallbacks,
    /// preserving configured order when health is equal.
    pub(crate) fn ranked_relay_routes(&self, peer: PeerId) -> Vec<Multiaddr> {
        let mut pins: Vec<_> = self.relays.iter().filter(|r| r.peer != peer).collect();
        pins.sort_by_key(|r| {
            (
                !matches!(r.phase, Phase::Reserved(_)),
                r.direct.is_empty(),
                r.failures,
            )
        });
        pins.into_iter()
            .map(|r| r.path().with(Protocol::P2p(peer)))
            .collect()
    }

    pub fn add_peer_routes(&self, swarm: &mut Swarm<Behaviour>, peer: PeerId) {
        for path in self.ranked_relay_routes(peer) {
            transport::add_address(swarm, peer, path);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use libp2p::identity::Keypair;
    fn id() -> PeerId {
        Keypair::generate_ed25519().public().to_peer_id()
    }
    #[test]
    fn pins_are_required_and_distinct() {
        let own = id();
        let relay = id();
        let address = format!("/ip4/127.0.0.1/tcp/4001/p2p/{relay}");
        assert!(DirectNetwork::new(&[address.clone()], own).is_ok());
        assert!(DirectNetwork::new(&[address.clone(), address], own).is_err());
        assert!(DirectNetwork::new(&[format!("/ip4/127.0.0.1/tcp/4001/p2p/{own}")], own).is_err());
        assert!(DirectNetwork::new(&["/ip4/127.0.0.1/tcp/4001".into()], own).is_err());
        assert!(
            DirectNetwork::new(&[format!("/dns4/a.workers.dev/tcp/4001/p2p/{relay}")], own)
                .is_err()
        );
    }
    #[test]
    fn contact_hints_cannot_override_peer_or_relay() {
        let peer = id();
        let other = id();
        assert!(checked_peer_address(
            format!("/ip4/127.0.0.1/udp/4001/quic-v1/p2p/{peer}")
                .parse()
                .unwrap(),
            peer
        )
        .is_ok());
        assert!(checked_peer_address(
            format!("/ip4/127.0.0.1/tcp/4001/p2p/{other}")
                .parse()
                .unwrap(),
            peer
        )
        .is_err());
        assert!(checked_peer_address(
            format!("/ip4/127.0.0.1/tcp/4001/p2p/{other}/p2p-circuit/p2p/{peer}")
                .parse()
                .unwrap(),
            peer
        )
        .is_err());
    }
    fn fixture(swarm: &Swarm<Behaviour>, pins: &[PeerId]) -> DirectNetwork {
        let addresses = pins
            .iter()
            .map(|peer| format!("/ip4/127.0.0.1/tcp/4001/p2p/{peer}"))
            .collect::<Vec<_>>();
        DirectNetwork::new(&addresses, *swarm.local_peer_id()).unwrap()
    }

    #[test]
    fn retries_are_prompt_staggered_and_bounded() {
        for jitter in [0, 1, 1000, u64::MAX] {
            assert!((250..=312).contains(&retry_delay(1, jitter).as_millis()));
            for failures in 2..=8 {
                assert!(retry_delay(failures, jitter) > retry_delay(failures - 1, jitter));
            }
            for failures in 8..=u8::MAX {
                assert!((24_000..=30_000).contains(&retry_delay(failures, jitter).as_millis()));
            }
        }
        assert_ne!(retry_delay(8, 0), retry_delay(8, 1));
        let own = id();
        let pin = id();
        let make_relay = || Relay::new(pin, "/ip4/127.0.0.1/tcp/4001".parse().unwrap(), own);
        assert_eq!(make_relay().jitter, make_relay().jitter);
    }

    #[tokio::test]
    async fn reconnected_preserves_existing_reservations_and_retries_missing_ones() {
        let mut swarm = crate::transport::build(Keypair::generate_ed25519()).unwrap();
        let pin = id();
        let mut network = fixture(&swarm, &[id(), pin]);
        let late = Instant::now() + Duration::from_secs(900);
        for relay in &mut network.relays {
            relay.retry = late;
        }
        network.connected(&mut swarm, pin, ConnectionId::new_unchecked(1));
        let pending = network.relays[1].phase;
        assert!(matches!(pending, Phase::Reserving(_)));
        network.reconnected(&mut swarm);
        assert_eq!(network.relays[1].phase, pending);
        let dial = network.relays[0].phase;
        assert!(matches!(dial, Phase::Dialing(_)));
        network.reservation_ready(&mut swarm, pin);
        network.reconnected(&mut swarm);
        assert_eq!(network.relays[0].phase, dial);
        assert_eq!(
            network.relays[1].phase,
            Phase::Reserved(pending.listener().unwrap())
        );
        network.maintain_at(&mut swarm, late);
        assert_eq!(
            network.relays[1].phase,
            Phase::Reserved(pending.listener().unwrap())
        );
    }

    #[tokio::test]
    async fn only_our_failed_dial_advances_backoff_and_only_acceptance_resets_it() {
        let mut swarm = crate::transport::build(Keypair::generate_ed25519()).unwrap();
        let pin = id();
        let mut network = fixture(&swarm, &[pin]);
        network.maintain(&mut swarm);
        let Phase::Dialing(dial) = network.relays[0].phase else {
            panic!("missing dial")
        };
        let unrelated = DialOpts::peer_id(pin).build().connection_id();
        network.dial_failed(unrelated);
        assert_eq!(network.relays[0].phase, Phase::Dialing(dial));
        network.dial_failed(dial);
        let deadline = network.next_maintenance().unwrap();
        network.dial_failed(dial);
        network.maintain_at(&mut swarm, deadline - Duration::from_millis(1));
        assert_eq!(network.next_maintenance(), Some(deadline));
        assert_eq!(network.relays[0].failures, 1);
        network.connected(&mut swarm, pin, unrelated);
        assert_eq!(network.relays[0].failures, 1);
        network.reservation_ready(&mut swarm, pin);
        network.dial_failed(dial);
        assert_eq!(network.relays[0].failures, 0);
        assert_eq!(network.next_maintenance(), None);
    }

    #[tokio::test]
    async fn last_disconnect_and_listener_close_count_once_in_either_order() {
        let mut swarm = crate::transport::build(Keypair::generate_ed25519()).unwrap();
        let pin = id();
        let mut network = fixture(&swarm, &[pin]);
        let first = ConnectionId::new_unchecked(1);
        let second = ConnectionId::new_unchecked(2);
        for listener_first in [true, false] {
            network.connected(&mut swarm, pin, first);
            network.connected(&mut swarm, pin, second);
            network.reservation_ready(&mut swarm, pin);
            let listener = network.relays[0].phase.listener().unwrap();
            network.disconnected(&mut swarm, pin, first);
            assert_eq!(network.relays[0].phase, Phase::Reserved(listener));
            if listener_first {
                network.closed(listener);
            }
            network.disconnected(&mut swarm, pin, second);
            network.closed(listener);
            network.reservation_ready(&mut swarm, pin);
            assert_eq!(network.relays[0].phase, Phase::Waiting);
            assert_eq!(network.relays[0].failures, 1);
        }
    }

    #[tokio::test]
    async fn stalled_listener_retries_without_late_close_cancelling_replacement() {
        let mut swarm = crate::transport::build(Keypair::generate_ed25519()).unwrap();
        let pin = id();
        let mut network = fixture(&swarm, &[pin]);
        network.connected(&mut swarm, pin, ConnectionId::new_unchecked(1));
        let old = network.relays[0].phase.listener().unwrap();
        let expires = network.next_maintenance().unwrap();
        network.maintain_at(&mut swarm, expires);
        assert_eq!(network.relays[0].phase, Phase::Waiting);
        let next = network.next_maintenance().unwrap();
        assert!(next > expires);
        network.maintain_at(&mut swarm, next);
        network.closed(old);
        let replacement = network.relays[0].phase.listener().unwrap();
        assert_ne!(old, replacement);
        assert_eq!(network.relays[0].failures, 1);
    }

    #[tokio::test]
    async fn routes_prefer_confirmed_then_connected_then_less_failed_pins() {
        let mut swarm = crate::transport::build(Keypair::generate_ed25519()).unwrap();
        let pins = [id(), id(), id(), id()];
        let mut network = fixture(&swarm, &pins);
        let destination = id();
        let route = |index: usize| {
            format!(
                "/ip4/127.0.0.1/tcp/4001/p2p/{}/p2p-circuit/p2p/{destination}",
                pins[index]
            )
            .parse::<Multiaddr>()
            .unwrap()
        };
        assert_eq!(
            network.ranked_relay_routes(destination),
            vec![route(0), route(1), route(2), route(3)]
        );
        network.maintain(&mut swarm);
        let Phase::Dialing(failed) = network.relays[0].phase else {
            panic!("missing dial")
        };
        network.dial_failed(failed);
        let direct = ConnectionId::new_unchecked(101);
        network.connected(&mut swarm, pins[2], direct);
        network.connected(&mut swarm, pins[3], ConnectionId::new_unchecked(102));
        network.reservation_ready(&mut swarm, pins[3]);
        assert_eq!(
            network.ranked_relay_routes(destination),
            vec![route(3), route(2), route(1), route(0)]
        );
        network.disconnected(&mut swarm, pins[3], ConnectionId::new_unchecked(102));
        assert_eq!(
            network.ranked_relay_routes(destination),
            vec![route(2), route(1), route(0), route(3)]
        );
        assert_eq!(network.ranked_relay_routes(pins[2]).len(), 3);
        assert!(network.ranked_relay_routes(pins[2]).iter().all(|addr| !addr
            .to_string()
            .contains(&format!("/p2p/{}/p2p-circuit", pins[2]))));
    }
}
