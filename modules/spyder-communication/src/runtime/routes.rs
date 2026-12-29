//! Volatile observations about authenticated outbound dials. Only the current
//! checked hints and pinned relay config can supply addresses for a new dial.
use super::Behaviour;
use libp2p::{
    multiaddr::Protocol,
    swarm::{
        dial_opts::{DialOpts, PeerCondition},
        ConnectionId, DialError,
    },
    Multiaddr, PeerId, Swarm,
};
use std::{
    collections::HashMap,
    num::NonZeroU8,
    time::{Duration, Instant},
};

const MAX_DIALS: usize = 32;
const RECENT: Duration = Duration::from_secs(120);
const RETRY_LAST: Duration = Duration::from_secs(12);

#[derive(Default)]
pub(super) struct Routes {
    history: HashMap<PeerId, Observations>,
    dialing: HashMap<PeerId, Dial>,
}

struct Dial {
    id: ConnectionId,
    candidates: Vec<Multiaddr>,
    mailbox_at: Option<Instant>,
    observed: bool,
    started: Instant,
    replacing: bool,
}

#[derive(Default)]
struct Observations {
    last_good: Option<(Multiaddr, Instant)>,
    failed: HashMap<Multiaddr, Instant>,
    misses: u8,
    retry_at: Option<Instant>,
}

fn circuit(address: &Multiaddr) -> bool {
    address.iter().any(|p| p == Protocol::P2pCircuit)
}

fn quic(address: &Multiaddr) -> bool {
    address.iter().any(|p| p == Protocol::QuicV1)
}

impl Dial {
    fn replace(&mut self, swarm: &mut Swarm<Behaviour>, peer: PeerId) {
        if self.replacing || swarm.is_connected(&peer) {
            return;
        }
        self.replacing = true;
        // libp2p also cancels pending dials when no connection exists.
        // Never disconnect a working peer, including an incoming winner.
        let _ = swarm.disconnect_peer_id(peer);
    }
}

impl Observations {
    fn dial_failed(&mut self, now: Instant) {
        // Dials do not increment a packet's attempt counter. Give completely
        // unreachable contacts a separate, bounded retry budget.
        let seconds = (1u64 << self.misses.min(5)).min(30);
        self.misses = self.misses.saturating_add(1);
        self.retry_at = Some(now + Duration::from_secs(seconds));
    }

    fn rank(&self, hints: &[Multiaddr], relays: Vec<Multiaddr>, now: Instant) -> Vec<Multiaddr> {
        // Circuits, including any listed by the directory, are derived again
        // from the current pins. Never promote an obsolete pin from history.
        let mut candidates: Vec<_> = hints.iter().filter(|a| !circuit(a)).cloned().collect();
        candidates.extend(relays);
        let cold = |a: &Multiaddr| self.failed.get(a).is_some_and(|until| now < *until);
        let good = |a: &Multiaddr| {
            self.last_good
                .as_ref()
                .is_some_and(|(winner, until)| winner == a && now < *until)
        };
        candidates.sort_by_key(|a| (cold(a), !good(a), circuit(a), !circuit(a) && !quic(a)));
        // Give one slot to each independent path. A long list of stale
        // sockets must not hold up the first usable circuit, or vice versa.
        if let Some(first) = candidates.first() {
            let other = candidates
                .iter()
                .position(|a| circuit(a) != circuit(first) && !cold(a));
            if let Some(i) = other {
                candidates[1..=i].rotate_right(1);
            }
        }
        candidates
    }

    fn record(
        &mut self,
        dial: Dial,
        peer: PeerId,
        winner: Option<&Multiaddr>,
        errors: impl Iterator<Item = Multiaddr>,
        now: Instant,
    ) {
        self.failed
            .retain(|addr, until| *until > now && dial.candidates.contains(addr));
        // Swarm adds /p2p/<target> to direct addresses. Never strip the relay pin.
        let known = |mut a: Multiaddr| {
            if !circuit(&a) && a.iter().last() == Some(Protocol::P2p(peer)) {
                a.pop();
            }
            dial.candidates.contains(&a).then_some(a)
        };
        for addr in errors.filter_map(&known) {
            self.failed.insert(addr, now + RETRY_LAST);
        }
        if let Some(addr) = winner.cloned().and_then(known) {
            self.failed.remove(&addr);
            self.last_good = Some((addr, now + RECENT));
        }
    }
}

impl Routes {
    pub(super) fn forget(&mut self, peer: PeerId) {
        self.history.remove(&peer);
        if let Some(d) = self.dialing.get_mut(&peer) {
            d.observed = false;
        }
    }
    pub(super) fn reset_path(&mut self) {
        self.history.clear();
        for dial in self.dialing.values_mut() {
            dial.observed = false;
        }
    }

    /// A fresh directory endpoint may unblock an old TCP handshake. The
    /// swarm must report cancellation before we start its replacement.
    pub(super) fn hint_added(
        &mut self,
        swarm: &mut Swarm<Behaviour>,
        peer: PeerId,
        address: &Multiaddr,
    ) {
        self.forget(peer);
        if let Some(dial) = self.dialing.get_mut(&peer) {
            if !dial.candidates.contains(address) {
                dial.replace(swarm, peer);
            }
        }
    }

    pub(super) fn reconnected(&mut self, swarm: &mut Swarm<Behaviour>) {
        self.reset_path();
        let now = Instant::now();
        for (&peer, dial) in &mut self.dialing {
            // Foreground and push wakes also reach here. Do not interrupt
            // a fresh attempt on a burst of redundant hints.
            if now.saturating_duration_since(dial.started) >= Duration::from_secs(1) {
                dial.replace(swarm, peer);
            }
        }
    }

    pub(super) fn replacing(&self, id: ConnectionId) -> Option<PeerId> {
        self.dialing
            .iter()
            .find_map(|(&p, d)| (d.id == id && d.replacing).then_some(p))
    }

    pub(super) fn take_replacement(
        &mut self,
        id: ConnectionId,
    ) -> Option<(PeerId, Option<Instant>)> {
        let peer = self.replacing(id)?;
        let old = self.dialing.remove(&peer)?;
        Some((peer, old.mailbox_at))
    }

    pub(super) fn cap_mailbox(&mut self, peer: PeerId, prior: Instant) {
        if let Some(until) = self
            .dialing
            .get_mut(&peer)
            .and_then(|d| d.mailbox_at.as_mut())
        {
            *until = prior.min(*until);
        }
    }

    pub(super) fn cooling(&self, peer: PeerId, now: Instant) -> bool {
        !self.dialing.contains_key(&peer)
            && self
                .history
                .get(&peer)
                .and_then(|h| h.retry_at)
                .is_some_and(|until| now < until)
    }

    pub(super) fn start(
        &mut self,
        swarm: &mut Swarm<Behaviour>,
        peer: PeerId,
        hints: &[Multiaddr],
        relays: Vec<Multiaddr>,
        mailbox: bool,
    ) -> Result<ConnectionId, &'static str> {
        let now = Instant::now();
        if let Some(dial) = self.dialing.get_mut(&peer) {
            if mailbox && dial.mailbox_at.is_none() {
                dial.mailbox_at = Some(now + super::messaging_transport::MAILBOX_DELAY);
            }
            return Ok(dial.id);
        }
        if self.dialing.len() >= MAX_DIALS {
            return Err("contact dial limit");
        }
        let candidates = self
            .history
            .entry(peer)
            .or_default()
            .rank(hints, relays, now);
        if candidates.is_empty() {
            return Err("no route");
        }
        // No extension through behaviour caches. Only one authenticated
        // connection is required, with at most two concurrent address trials.
        let opts = DialOpts::peer_id(peer)
            .condition(PeerCondition::DisconnectedAndNotDialing)
            .addresses(candidates.clone())
            .override_dial_concurrency_factor(NonZeroU8::new(2).unwrap())
            .build();
        let id = opts.connection_id();
        swarm.dial(opts).map_err(|_| "contact dial unavailable")?;
        self.dialing.insert(
            peer,
            Dial {
                id,
                candidates,
                observed: true,
                started: now,
                replacing: false,
                mailbox_at: mailbox.then_some(now + super::messaging_transport::MAILBOX_DELAY),
            },
        );
        Ok(id)
    }

    pub(super) fn connected(
        &mut self,
        peer: PeerId,
        id: ConnectionId,
        address: Option<&Multiaddr>,
        errors: impl Iterator<Item = Multiaddr>,
    ) -> Option<Instant> {
        // An inbound connection can also unblock the journal, but its
        // socket is never a source of routable addresses or quality scores.
        if let Some(h) = self.history.get_mut(&peer) {
            h.retry_at = None;
            h.misses = 0;
        }
        let dial = self.dialing.remove(&peer)?;
        let deadline = dial.mailbox_at;
        if dial.id == id && dial.observed {
            self.history.entry(peer).or_default().record(
                dial,
                peer,
                address,
                errors,
                Instant::now(),
            );
        }
        deadline
    }

    pub(super) fn failed(&mut self, id: ConnectionId, error: DialError) -> Option<PeerId> {
        let peer = self
            .dialing
            .iter()
            .find(|(_, d)| d.id == id)
            .map(|(p, _)| *p)?;
        let dial = self.dialing.remove(&peer)?;
        let fallback = dial.mailbox_at.is_some();
        if dial.observed {
            let now = Instant::now();
            let h = self.history.entry(peer).or_default();
            h.dial_failed(now);
            if let DialError::Transport(errors) = error {
                h.record(
                    dial,
                    peer,
                    None,
                    errors.into_iter().map(|(addr, _)| addr),
                    now,
                );
            }
        }
        fallback.then_some(peer)
    }

    pub(super) fn next_mailbox(&self) -> Option<Instant> {
        self.dialing.values().filter_map(|d| d.mailbox_at).min()
    }
    pub(super) fn take_mailbox(&mut self, now: Instant) -> Option<PeerId> {
        let (peer, dial) = self
            .dialing
            .iter_mut()
            .find(|(_, d)| d.mailbox_at.is_some_and(|t| t <= now))?;
        dial.mailbox_at = None;
        Some(*peer)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tcp(port: u16) -> Multiaddr {
        format!("/ip4/127.0.0.1/tcp/{port}").parse().unwrap()
    }
    fn relay(peer: PeerId) -> Multiaddr {
        tcp(9999)
            .with(Protocol::P2p(PeerId::random()))
            .with(Protocol::P2pCircuit)
            .with(Protocol::P2p(peer))
    }
    #[test]
    fn first_pair_diversifies_and_old_pins_never_return() {
        let now = Instant::now();
        let peer = PeerId::random();
        let (old, live) = (relay(peer), relay(peer));
        let q = "/ip6/::1/udp/1234/quic-v1".parse::<Multiaddr>().unwrap();
        let hints = vec![tcp(1), tcp(2), old.clone(), q.clone(), live.clone()];
        let h = Observations {
            last_good: Some((old, now + RECENT)),
            ..Default::default()
        };
        assert_eq!(
            h.rank(&hints, vec![live.clone()], now),
            vec![q, live, tcp(1), tcp(2)]
        );
    }
    #[test]
    fn prefer_authenticated_winner_deprioritize_only_failed_candidates_and_expire() {
        let mut h = Observations::default();
        let peer = PeerId::random();
        let now = Instant::now();
        let hints = vec![tcp(1), tcp(2), tcp(3)];
        let path = relay(peer);
        let dial = Dial {
            id: ConnectionId::new_unchecked(1),
            candidates: hints.clone(),
            observed: true,
            started: now,
            replacing: false,
            mailbox_at: None,
        };
        h.record(
            dial,
            peer,
            Some(&tcp(3).with(Protocol::P2p(peer))),
            [tcp(1).with(Protocol::P2p(peer)), tcp(4)].into_iter(),
            now,
        );
        assert_eq!(h.failed.len(), 1);
        assert_eq!(
            h.rank(&hints, vec![path.clone()], now),
            vec![tcp(3), path, tcp(2), tcp(1)]
        );
        assert_eq!(
            h.rank(&hints, vec![], now + RETRY_LAST),
            vec![tcp(3), tcp(1), tcp(2)]
        );
        assert_eq!(h.rank(&hints, vec![], now + RECENT), hints);
    }
    #[test]
    fn wake_and_directory_changes_ignore_late_results_and_dont_duplicate_mailbox() {
        let mut routes = Routes::default();
        let now = Instant::now();
        let peer = PeerId::random();
        let id = ConnectionId::new_unchecked(9);
        routes.dialing.insert(
            peer,
            Dial {
                id,
                candidates: vec![tcp(2)],
                observed: true,
                started: now,
                replacing: false,
                mailbox_at: Some(now),
            },
        );
        routes.reset_path();
        assert!(routes
            .failed(ConnectionId::new_unchecked(10), DialError::Aborted)
            .is_none());
        assert_eq!(routes.next_mailbox(), Some(now));
        assert_eq!(routes.take_mailbox(now), Some(peer));
        assert_eq!(routes.take_mailbox(now), None);
        routes.connected(peer, id, Some(&tcp(2)), std::iter::empty());
        assert!(routes.history.is_empty() && routes.dialing.is_empty());
    }

    #[test]
    fn failed_peer_budget_resets_on_a_real_wake_or_inbound_connection() {
        let now = Instant::now();
        let mut routes = Routes::default();
        let peer = PeerId::random();
        for seconds in [1, 2, 4, 8, 16, 30, 30] {
            routes.history.entry(peer).or_default().dial_failed(now);
            assert!(routes.cooling(peer, now + Duration::from_millis(1000 * seconds - 1)));
            assert!(!routes.cooling(peer, now + Duration::from_secs(seconds)));
        }
        routes.connected(
            peer,
            ConnectionId::new_unchecked(4),
            None,
            std::iter::empty(),
        );
        assert!(!routes.cooling(peer, now));
        routes.history.entry(peer).or_default().dial_failed(now);
        routes.reset_path();
        assert!(!routes.cooling(peer, now));
    }
}
