//! Native request projection. A sealed hint permits local discovery only.
//! Routing and replies still require this checkpoint's device and name proof,
//! exact transport and conversation scope, and the existing Signal session.
use super::*;
use crate::messaging::requests::{Decision, Route};

#[derive(serde::Serialize)]
pub(crate) struct Request {
    identity: String,
    name: String,
    peer: String,
    handle: String,
    active: bool,
}

impl<P: CheckpointStore> Runtime<crate::signal_durable::DurableSignal, P> {
    fn request_owner(&self, policy: FreshnessPolicy) -> R<&VerifiedBinding> {
        self.node.require_recent(policy)?;
        self.local
            .as_ref()
            .filter(|local| local.height() == self.node.height() && local.usable_at(policy.now_ms))
            .ok_or_else(|| "local proof missing".into())
    }

    /// Re-arm a still-valid inbound route even if we restarted between the
    /// prekey response and the first encrypted payload. Never revive a stale
    /// proof or take an address from a peer-controlled request.
    pub(crate) fn restore_incoming_routes(&mut self, policy: FreshnessPolicy) -> R<Vec<PeerId>> {
        let local = self.request_owner(policy)?;
        let routes = self
            .messenger
            .incoming_routes(local, policy.now_ms, true, |r| {
                r.signed.binding.expires_ms > policy.now_ms
            })?;
        if routes.is_empty() {
            return Ok(Vec::new());
        }
        // No I/O or actor suspension between verification and installation.
        // The verifier pins this exact checkpoint for the whole batch.
        let verified = {
            let verify = binding::wallet_batch(&self.node, self.snapshot()?, policy)?;
            routes
                .into_iter()
                .filter_map(|row| {
                    let remote = verify(&row.name, &row.signed).ok()?;
                    let peer = row.peer.parse::<PeerId>().ok()?;
                    if transport::peer_id(&remote).ok()? != peer
                        || Messenger::conversation_handle(local, &remote, policy.now_ms).ok()?
                            != row.handle
                    {
                        return None;
                    }
                    Some(remote)
                })
                .collect::<Vec<_>>()
        };
        Ok(verified
            .into_iter()
            .filter_map(|v| self.cache_verified_peer(v, policy.now_ms).ok())
            .collect())
    }

    fn request_active(&self, peer: PeerId, row: &Route, now: u64) -> bool {
        let Ok((local, remote)) = self.endpoints(&peer, now) else {
            return false;
        };
        let old = &row.signed.binding;
        let active = remote.binding();
        old.identity_id == active.identity_id
            && old.device_key == active.device_key
            && old.signal_identity == active.signal_identity
            && old.transport_public_key == active.transport_public_key
            && Messenger::conversation_handle(&local, &remote, now).is_ok_and(|h| h == row.handle)
            && self.signal_ready(peer, now).unwrap_or(false)
    }

    pub(crate) fn message_requests(
        &self,
        known: Vec<String>,
        policy: FreshnessPolicy,
    ) -> R<Vec<Request>> {
        if known.len() > MAX_PEERS
            || known.iter().any(|s| {
                s.len() != 64
                    || !s
                        .bytes()
                        .all(|c| c.is_ascii_digit() || (b'a'..=b'f').contains(&c))
            })
        {
            return Err("invalid contact filter".into());
        }
        let local = self.request_owner(policy)?;
        let known: HashSet<_> = known.into_iter().collect();
        let rows = self
            .messenger
            .incoming_routes(local, policy.now_ms, false, |r| {
                !known.contains(&r.signed.binding.identity_id)
            })?;
        if rows.is_empty() {
            return Ok(Vec::new());
        }
        // A single current, authenticated registry for the entire batch.
        let registry = self.node.verify_identity_snapshot(self.snapshot()?)?;
        let mut result = Vec::new();
        for row in rows {
            let b = &row.signed.binding;
            let peer = row
                .peer
                .parse::<PeerId>()
                .map_err(|_| "invalid stored peer")?;
            if b.identity_id == local.binding().identity_id
                || b.genesis_hash != local.binding().genesis_hash
                || b.chain_id != local.binding().chain_id
                || !registry
                    .active_device(&b.identity_id, &b.device_key)
                    .is_some_and(|d| d.role == DeviceRole::Wallet)
            {
                continue;
            }
            let Some(name) = registry
                .active_name(&b.identity_id)
                .map_err(|e| e.to_string())?
            else {
                continue;
            };
            let name = spider_chain::identity::names::normalize(&name)
                .map_err(|_| "invalid registered name")?;
            let active = self.request_active(peer, &row, policy.now_ms);
            result.push(Request {
                identity: b.identity_id.clone(),
                name,
                peer: row.peer,
                handle: row.handle,
                active,
            });
        }
        Ok(result)
    }

    pub(crate) fn resolve_request(
        &mut self,
        peer: PeerId,
        handle: &str,
        decision: Decision,
        policy: FreshnessPolicy,
    ) -> R<bool> {
        let local = self.request_owner(policy)?.clone();
        let p = peer.to_string();
        let verified = if decision == Decision::Accept {
            self.messenger
                .incoming_routes(&local, policy.now_ms, false, |row| {
                    row.handle == handle && row.peer == p
                })?
                .first()
                .is_some_and(|row| self.request_active(peer, row, policy.now_ms))
        } else {
            false
        };
        self.messenger
            .resolve_incoming(&local, policy.now_ms, &p, handle, decision, verified)
    }
}
