//! A prekey is not an invitation. Persist its verified return route with the
//! one-time allocation, then expose it ONLY when the first inbound text or
//! attachment commits with its ratchet and history. One sealed index per
//! local device + Signal identity. No message bodies, file keys or links here.
use super::*;
use crate::binding::SignedBinding;
use libp2p::PeerId;
use spider_chain::identity::names;

const LIMIT: usize = 128;
const DECISION_CACHE: usize = 256;

#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Route {
    pub(crate) peer: String,
    pub(crate) handle: String,
    pub(crate) signed: SignedBinding,
    pub(crate) name: String,
    first: Option<String>,
}

#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum Decision {
    Accept,
    Decline,
    Block,
}

#[derive(Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Inbox {
    routes: Vec<Route>,
    // Idempotent retries even when an acknowledgement is lost. No accepted
    // or declined contact ever needs a tombstone to suppress re-admission:
    // a nonzero history sequence already prevents it.
    decisions: Vec<(String, String, Decision)>,
}

fn key(local: &str) -> String {
    hash(&[b"incoming-requests-v1", local.as_bytes()])
}

fn read(store: &Store, local: &str) -> R<Inbox> {
    let value: Inbox = load(store, NS, &key(local))?.unwrap_or_default();
    let mut handles = HashSet::new();
    if value.routes.len() > LIMIT
        || value.decisions.len() > DECISION_CACHE
        || value.routes.iter().any(|r| {
            !handles.insert(&r.handle)
                || Scope::from_local_handle(&r.handle).is_err()
                || r.peer.len() > 128
                || r.peer.parse::<PeerId>().is_err()
                || names::validate_name(&r.name).is_err()
                || r.first.as_ref().is_some_and(|id| !valid_id(id))
        })
    {
        return Err("invalid message request index".into());
    }
    Ok(value)
}

pub(super) fn check_previous_route(store: &Store, local: &str, peer: &crate::binding::Binding) -> R<()> {
    for route in read(store, local)?.routes {
        let old = &route.signed.binding;
        if (old.identity_id == peer.identity_id || old.transport_public_key == peer.transport_public_key)
            && (old.identity_id != peer.identity_id || old.device_key != peer.device_key
                || old.transport_public_key != peer.transport_public_key || old.signal_identity != peer.signal_identity)
        {
            return Err("stored request belongs to another device".into());
        }
    }
    Ok(())
}

impl Inbox {
    fn reserve(&mut self, mut route: Route, now: u64, has_history: bool) -> R<bool> {
        self.routes
            .retain(|r| r.first.is_some() || r.signed.binding.expires_ms > now);
        if let Some(old) = self.routes.iter_mut().find(|r| r.handle == route.handle) {
            if old.peer != route.peer
                || old.signed.binding.signal_identity != route.signed.binding.signal_identity
            {
                return Err("request route changed".into());
            }
            route.first.clone_from(&old.first);
            *old = route;
        } else {
            if has_history {
                return Ok(false);
            }
            if self.routes.len() == LIMIT {
                return Err("message request capacity".into());
            }
            self.routes.push(route);
        }
        Ok(true)
    }

    fn first_message(&mut self, handle: &str, id: &str, outgoing: bool) -> bool {
        let Some(i) = self
            .routes
            .iter()
            .position(|r| r.handle == handle && r.first.is_none())
        else {
            return false;
        };
        let mut route = self.routes.remove(i);
        if !outgoing {
            route.first = Some(id.to_owned());
            self.routes.insert(0, route);
        }
        true
    }
}

/// Called only when messages, not receipts/edits/activity, get a new sequence.
/// A known contact may have sent the first text between opening a composer
/// and sending. Only a committed outgoing text/attachment can retire such an
/// invitation. Merely looking up the name or filtering the list never does.
pub(super) fn record_message(
    store: &Store,
    batch: &mut Batch,
    c: &Scope,
    seq: u64,
    id: &str,
    outgoing: bool,
) -> R<()> {
    if seq == 1 {
        let mut index = read(store, &c.local)?;
        if index.first_message(&c.conversation, id, outgoing) {
            batch.put(key(&c.local), &index)?;
            if !outgoing {
                batch.put(c.key("request-open", &c.local), &true)?;
            }
        }
    } else if outgoing {
        // A small scoped marker avoids reopening the entire sealed inbox on
        // every subsequent outbound message in an established conversation.
        let marker = c.key("request-open", &c.local);
        if batch.get::<bool>(store, &marker)? == Some(true) {
            let mut index = read(store, &c.local)?;
            index.routes.retain(|r| r.handle != c.conversation);
            batch.put(key(&c.local), &index)?;
            batch.put(marker, &false)?;
        }
    }
    Ok(())
}

impl Messenger {
    pub(crate) fn allocate_named_prekey(
        &mut self,
        local: &VerifiedBinding,
        remote: &VerifiedBinding,
        request: &crate::prekey::Request,
        now: u64,
        encode_bundle: impl FnOnce(libsignal_protocol::PreKeyBundle) -> R<Vec<u8>>,
    ) -> R<Vec<u8>> {
        let c = Scope::verified(local, remote, now)?;
        if &request.signed.binding != remote.binding() || self.prefs(&c)?.blocked {
            return Err("rejected request".into());
        }
        let route = Route {
            peer: crate::transport::peer_id(remote)?.to_string(),
            handle: c.conversation.clone(),
            name: names::normalize(&request.name).map_err(|_| "invalid request name")?,
            signed: request.signed.clone(),
            first: None,
        };
        let mut batch = Batch::new();
        let mut index = read(&self.store, &c.local)?;
        let seq: u64 = load(&self.store, NS, &c.key("seq", ""))?.unwrap_or(0);
        if index.reserve(route, now, seq != 0)? {
            batch.put(key(&c.local), &index)?;
        }
        let mut tx = RatchetTxn::new(&self.store, c.local);
        let bytes =
            crate::signal_durable::DurableSignal::allocate(&mut tx, local, remote, encode_bundle)?;
        let writes = tx.writes;
        if !writes.is_empty() || !batch.records.is_empty() {
            batch.commit(&mut self.store, writes)?;
        }
        Ok(bytes)
    }

    pub(crate) fn incoming_routes(
        &self,
        local: &VerifiedBinding,
        now: u64,
        include_waiting: bool,
        include: impl Fn(&Route) -> bool,
    ) -> R<Vec<Route>> {
        let owner = Self::signal_local_scope(local, now)?;
        let mut result = Vec::new();
        for row in read(&self.store, &owner)?.routes {
            if (row.first.is_none() && !include_waiting) || !include(&row) {
                continue;
            }
            let c = Scope::from_local_handle(&row.handle)?;
            if self.prefs(&c)?.blocked {
                continue;
            }
            if let Some(first) = &row.first {
                let m = message(&self.store, &Batch::new(), &c, first)?;
                if m.id != *first || m.outgoing || m.hidden {
                    continue;
                }
            }
            result.push(row);
        }
        Ok(result)
    }

    pub(crate) fn resolve_incoming(
        &mut self,
        local: &VerifiedBinding,
        now: u64,
        peer: &str,
        handle: &str,
        decision: Decision,
        verified: bool,
    ) -> R<bool> {
        let owner = Self::signal_local_scope(local, now)?;
        self.commit_resolution(&owner, peer, handle, decision, verified)
    }

    fn commit_resolution(
        &mut self,
        owner: &str,
        peer: &str,
        handle: &str,
        decision: Decision,
        verified: bool,
    ) -> R<bool> {
        let c = Scope::from_local_handle(handle)?;
        let mut index = read(&self.store, owner)?;
        if let Some((p, _, d)) = index.decisions.iter().find(|(_, h, _)| h == handle) {
            return if p == peer && *d == decision {
                Ok(false)
            } else {
                Err("request already resolved".into())
            };
        }
        let i = index
            .routes
            .iter()
            .position(|r| r.handle == handle && r.peer == peer && r.first.is_some())
            .ok_or("no matching incoming request")?;
        if decision == Decision::Accept && (!verified || self.prefs(&c)?.blocked) {
            return Err("request must be verified".into());
        }
        index.routes.remove(i);
        if index.decisions.len() == DECISION_CACHE {
            index.decisions.remove(0);
        }
        index.decisions.push((peer.into(), handle.into(), decision));
        let mut batch = Batch::new();
        batch.put(key(owner), &index)?;
        if decision == Decision::Block {
            // The privacy transaction reserves its three non-tombstone slots
            // for the inbox, preferences and cancelled-read queue. A leftover
            // marker only triggers a single recheck if the user later unblocks
            // and sends a message. It cannot expose or reinstate a request.
            let mut prefs = self.prefs(&c)?;
            prefs.blocked = true;
            self.stage_preferences(&c, &mut batch, &prefs)?;
            batch.commit_preferences(&mut self.store)?;
        } else {
            batch.put(c.key("request-open", owner), &false)?;
            batch.commit(&mut self.store, BTreeMap::new())?;
        }
        Ok(true)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::binding::Binding;
    use std::path::Path;

    fn store() -> Store {
        Store::open(Path::new(":memory:"), Zeroizing::new([7; 32])).unwrap()
    }

    fn candidate(i: usize) -> Route {
        let peer = libp2p::identity::Keypair::generate_ed25519()
            .public()
            .to_peer_id();
        Route {
            peer: peer.to_string(),
            handle: format!("{i:064x}"),
            name: format!("person-{i}"),
            signed: SignedBinding {
                binding: Binding {
                    chain_id: "test".into(),
                    genesis_hash: "a".repeat(64),
                    identity_id: format!("{i:064x}"),
                    device_key: "a".repeat(64),
                    transport_public_key: "b".repeat(64),
                    signal_identity: "c".repeat(66),
                    issued_ms: 1,
                    expires_ms: 1000,
                    suite: crate::binding::SUITE.into(),
                },
                signature: "f".repeat(128),
            },
            first: None,
        }
    }

    fn seed(db: &mut Store, c: &Scope, route: &Route) {
        let mut index = Inbox::default();
        assert!(index.reserve(route.clone(), 1, false).unwrap());
        db.put_batch(&[(NS, &key(&c.local), &encode(&index).unwrap())])
            .unwrap();
    }

    fn scope(route: &Route) -> Scope {
        Scope {
            local: "owner".into(),
            conversation: route.handle.clone(),
            crypto_context: "session".into(),
        }
    }

    #[test]
    fn first_delivery_and_request_are_atomic_and_never_mark_read() {
        let mut db = store();
        let route = candidate(1);
        let c = scope(&route);
        seed(&mut db, &c, &route);
        let event = Event::new(
            Action::Text {
                text: "test".into(),
                reply_to: None,
            },
            100,
        )
        .unwrap();
        let mut batch = Batch::new();
        append(&db, &mut batch, &c, &event, false).unwrap();
        // Interrupted before the ratchet and journal transaction commits.
        assert!(read(&db, &c.local).unwrap().routes[0].first.is_none());
        assert!(message(&db, &Batch::new(), &c, &event.id).is_err());
        drop(batch);
        let mut batch = Batch::new();
        append(&db, &mut batch, &c, &event, false).unwrap();
        batch.commit(&mut db, BTreeMap::new()).unwrap();
        let index = read(&db, &c.local).unwrap();
        assert_eq!(index.routes[0].first.as_ref(), Some(&event.id));
        assert!(read(&db, "another-device").unwrap().routes.is_empty());
        let m = message(&db, &Batch::new(), &c, &event.id).unwrap();
        assert!(!m.outgoing && !m.local_read && !m.read_receipt_due);
        let mut replay = Batch::new();
        assert!(append(&db, &mut replay, &c, &event, false).is_err());
        let second = Event::new(
            Action::Text {
                text: "next".into(),
                reply_to: None,
            },
            101,
        )
        .unwrap();
        append(&db, &mut replay, &c, &second, false).unwrap();
        replay.commit(&mut db, BTreeMap::new()).unwrap();
        let index = read(&db, &c.local).unwrap();
        assert_eq!(index.routes.len(), 1);
        assert_eq!(index.routes[0].first.as_ref(), Some(&event.id));
    }

    #[test]
    fn only_a_committed_outgoing_message_retires_a_known_contacts_pending_route() {
        let mut db = store();
        let first = candidate(1);
        let c = scope(&first);
        let other = candidate(2);
        let mut inbox = Inbox::default();
        assert!(inbox.reserve(first, 10, false).unwrap());
        assert!(inbox.reserve(other.clone(), 10, false).unwrap());
        db.put_batch(&[(NS, &key(&c.local), &encode(&inbox).unwrap())])
            .unwrap();
        for incoming in [&c, &scope(&other)] {
            let mut batch = Batch::new();
            let text = Event::new(
                Action::Text {
                    text: "hello".into(),
                    reply_to: None,
                },
                12,
            )
            .unwrap();
            append(&db, &mut batch, incoming, &text, false).unwrap();
            batch.commit(&mut db, BTreeMap::new()).unwrap();
        }
        let index = read(&db, &c.local).unwrap();
        let first_id = index
            .routes
            .iter()
            .find(|r| r.handle == c.conversation)
            .unwrap()
            .first
            .clone()
            .unwrap();
        let reply = Event::new(
            Action::Text {
                text: "hello again".into(),
                reply_to: Some(first_id.clone()),
            },
            15,
        )
        .unwrap();
        let mut batch = Batch::new();
        append(&db, &mut batch, &c, &reply, true).unwrap();
        drop(batch);
        assert_eq!(read(&db, &c.local).unwrap().routes.len(), 2);
        let mut batch = Batch::new();
        append(&db, &mut batch, &c, &reply, true).unwrap();
        batch.commit(&mut db, BTreeMap::new()).unwrap();
        let index = read(&db, &c.local).unwrap();
        assert_eq!(index.routes.len(), 1);
        assert_eq!(index.routes[0].handle, other.handle);
        assert!(index.decisions.is_empty());
        assert!(
            !message(&db, &Batch::new(), &c, &first_id)
                .unwrap()
                .local_read
        );
    }

    #[test]
    fn block_cancels_a_full_read_queue_within_the_existing_privacy_batch() {
        let mut app = Messenger::new(store());
        let route = candidate(3);
        let c = scope(&route);
        seed(&mut app.store, &c, &route);
        let text = Event::new(
            Action::Text {
                text: "hello".into(),
                reply_to: None,
            },
            13,
        )
        .unwrap();
        let mut batch = Batch::new();
        append(&app.store, &mut batch, &c, &text, false).unwrap();
        let pending: Vec<_> = (0..MAX_PENDING)
            .map(|i| QueueEntry {
                id: format!("{i:032x}"),
                attempts: 0,
                next_ms: 12,
                last_attempt_ms: None,
                receipt: true,
                read_receipt: true,
                direct_accepted: false,
            })
            .collect();
        batch.put(c.key("pending", ""), &pending).unwrap();
        batch.commit(&mut app.store, BTreeMap::new()).unwrap();
        assert!(app
            .commit_resolution(&c.local, &route.peer, &route.handle, Decision::Block, false)
            .unwrap());
        assert!(app.local_preferences(&route.handle).unwrap().blocked);
        assert!(queue(&app.store, &Batch::new(), &c).unwrap().is_empty());
        assert!(read(&app.store, &c.local).unwrap().routes.is_empty());
    }

    #[test]
    fn known_conversation_and_outbound_first_do_not_create_requests() {
        let mut db = store();
        let route = candidate(2);
        let c = scope(&route);
        let mut index = Inbox::default();
        assert!(!index.reserve(route.clone(), 2, true).unwrap());
        seed(&mut db, &c, &route);
        let event = Event::new(
            Action::Text {
                text: "outbound".into(),
                reply_to: None,
            },
            100,
        )
        .unwrap();
        let mut batch = Batch::new();
        append(&db, &mut batch, &c, &event, true).unwrap();
        batch.commit(&mut db, BTreeMap::new()).unwrap();
        assert!(read(&db, &c.local).unwrap().routes.is_empty());
    }

    #[test]
    fn replies_require_live_route_and_decisions_are_scoped_idempotent() {
        for decision in [Decision::Accept, Decision::Decline, Decision::Block] {
            let mut app = Messenger::new(store());
            let route = candidate(3);
            let c = scope(&route);
            seed(&mut app.store, &c, &route);
            let (p, h) = (route.peer.as_str(), route.handle.as_str());
            assert!(app
                .commit_resolution(&c.local, p, h, decision, true)
                .is_err());
            let event = Event::new(
                Action::Text {
                    text: "hello".into(),
                    reply_to: None,
                },
                10,
            )
            .unwrap();
            let mut batch = Batch::new();
            append(&app.store, &mut batch, &c, &event, false).unwrap();
            batch.commit(&mut app.store, BTreeMap::new()).unwrap();
            assert!(app
                .commit_resolution("other", p, h, decision, true)
                .is_err());
            assert!(app
                .commit_resolution(&c.local, "other", h, decision, true)
                .is_err());
            assert!(app
                .commit_resolution(&c.local, p, &"0".repeat(64), decision, true)
                .is_err());
            assert!(app
                .commit_resolution(&c.local, p, h, Decision::Accept, false)
                .is_err());
            assert!(app
                .commit_resolution(&c.local, p, h, decision, decision == Decision::Accept)
                .unwrap());
            assert!(!app
                .commit_resolution(&c.local, p, h, decision, false)
                .unwrap());
            let different = if decision == Decision::Block {
                Decision::Decline
            } else {
                Decision::Block
            };
            assert!(app
                .commit_resolution(&c.local, p, h, different, true)
                .is_err());
            assert!(read(&app.store, &c.local).unwrap().routes.is_empty());
            assert_eq!(
                app.local_preferences(h).unwrap().blocked,
                decision == Decision::Block
            );
            assert_eq!(app.history_local(h, None, 1).unwrap().0[0].id, event.id);
        }
    }

    #[test]
    fn capacity_and_refresh_preserve_real_requests_and_reject_silent_rebinding() {
        let mut inbox = Inbox::default();
        let first = candidate(1);
        assert!(inbox.reserve(first.clone(), 2, false).unwrap());
        let id = "a".repeat(32);
        assert!(inbox.first_message(&first.handle, &id, false));
        assert!(inbox.reserve(first.clone(), 3, true).unwrap());
        assert_eq!(inbox.routes[0].first.as_ref(), Some(&id));
        let mut different = first.clone();
        different.signed.binding.signal_identity = "9".repeat(66);
        assert!(inbox.reserve(different, 3, true).is_err());
        for i in 2..=LIMIT {
            assert!(inbox.reserve(candidate(i), 3, false).unwrap());
        }
        assert!(inbox.reserve(candidate(LIMIT + 1), 3, false).is_err());
        let mut db = store();
        db.put_batch(&[(NS, &key("owner"), &encode(&inbox).unwrap())])
            .unwrap();
        assert_eq!(read(&db, "owner").unwrap().routes.len(), 128);
        inbox.routes.push(candidate(LIMIT + 1));
        db.put_batch(&[(NS, &key("owner"), &encode(&inbox).unwrap())])
            .unwrap();
        assert!(read(&db, "owner").is_err());
        inbox.routes.pop();
        let mut replacement = candidate(LIMIT + 2);
        replacement.signed.binding.expires_ms = 2500;
        assert!(inbox.reserve(replacement, 1000, false).unwrap());
        assert_eq!(inbox.routes.len(), 2);
        assert_eq!(inbox.routes[0].first.as_ref(), Some(&id));
    }
}
