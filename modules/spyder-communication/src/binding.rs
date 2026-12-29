//! Bind a transport identity and separate Signal identity to an enrolled device.
//! No wallet key or recovery seed enters this module.
use ed25519_dalek::{Signature, VerifyingKey};
use serde::{Deserialize, Serialize};
use spider_chain::{identity::DeviceRole, light_node::{FreshnessPolicy, LightNode}};

pub const MAX_BINDING_AGE_MS: u64 = 24 * 60 * 60 * 1000;
pub const SUITE: &str = "signal-pqxdh-ratchet-v1";
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct Binding {
    pub chain_id: String,
    pub genesis_hash: String,
    pub identity_id: String,
    pub device_key: String,
    pub transport_public_key: String, // raw Ed25519, not a peer-controlled address
    pub signal_identity: String, // serialized Signal identity public key
    pub issued_ms: u64,
    pub expires_ms: u64,
    pub suite: String,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct SignedBinding { pub binding: Binding, pub signature: String }

fn fixed<const N: usize>(s: &str) -> Result<[u8; N], String> {
    if s.len() != N * 2 || !s.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b)) {
        return Err("noncanonical hex".into());
    }
    hex::decode(s).map_err(|_| "invalid hex".to_string())?.try_into().map_err(|_| "invalid key length".into())
}
fn ed_key(s: &str) -> Result<VerifyingKey, String> {
    let raw = fixed::<32>(s)?;
    let k = VerifyingKey::from_bytes(&raw).map_err(|_| "invalid Ed25519 key")?;
    if k.is_weak() || k.to_bytes() != raw { return Err("weak or noncanonical key".into()); }
    Ok(k)
}
impl Binding {
    /// Canonical v1 bytes, length-prefix strings and big-endian timestamps.
    pub fn signing_bytes(&self) -> Result<Vec<u8>, String> {
        if self.chain_id.is_empty() || self.chain_id.len() > 128 || !self.chain_id.is_ascii()
            || self.suite != SUITE || self.expires_ms <= self.issued_ms
            || self.expires_ms - self.issued_ms > MAX_BINDING_AGE_MS { return Err("unsupported binding".into()); }
        fixed::<32>(&self.genesis_hash)?;
        ed_key(&self.identity_id)?;
        ed_key(&self.device_key)?;
        ed_key(&self.transport_public_key)?;
        if self.device_key == self.transport_public_key || self.identity_id == self.transport_public_key {
            return Err("transport key must be separate".into());
        }
        let signal = fixed::<33>(&self.signal_identity)?;
        if signal[0] != 5 || signal[1..].iter().all(|x| *x == 0) { return Err("invalid Signal public key encoding".into()); }
        let mut out = b"SPYDER-COMM-BINDING-V1\0".to_vec();
        for s in [&self.chain_id, &self.genesis_hash, &self.identity_id, &self.device_key, &self.transport_public_key, &self.signal_identity, &self.suite] {
            out.extend_from_slice(&(s.len() as u16).to_be_bytes());
            out.extend_from_slice(s.as_bytes());
        }
        out.extend_from_slice(&self.issued_ms.to_be_bytes());
        out.extend_from_slice(&self.expires_ms.to_be_bytes());
        Ok(out)
    }
}
/// Not deserializable: minted only by verification against a trusted Light Node.
#[derive(Clone, Debug)]
pub struct VerifiedBinding { signed: std::sync::Arc<SignedBinding>, height: u64, usable_until_ms: u64 }
impl VerifiedBinding {
    pub fn binding(&self) -> &Binding { &self.signed.binding }
    // Recheck the original device signature on a new checkpoint. Never copy
    // the height or extend the lease from an earlier verification result.
    #[cfg(all(feature = "signal-lab", feature = "transport"))]
    pub(crate) fn signed(&self) -> &SignedBinding { &self.signed }
    pub fn height(&self) -> u64 { self.height }
    pub fn usable_until_ms(&self) -> u64 { self.usable_until_ms }
    pub fn usable_at(&self, now_ms: u64) -> bool { now_ms >= self.binding().issued_ms && now_ms < self.usable_until_ms }
}
pub fn verify(node: &LightNode, snapshot: &[u8], signed: &SignedBinding, expected_identity: &str, role: DeviceRole, policy: FreshnessPolicy) -> Result<VerifiedBinding, String> {
    verify_enrolled(node, Enrollment::Snapshot(snapshot), signed, expected_identity, role, policy)
}

// Private so a caller cannot supply a self-selected registry or independently
// pair an earlier authenticated registry with a newer node/checkpoint.
enum Enrollment<'a> {
    Snapshot(&'a [u8]),
    #[cfg(all(feature = "signal-lab", feature = "transport"))]
    Current(&'a spider_chain::identity::registry::IdentityRegistry),
}

/// One immutable, root-verified registry for a synchronous batch of returning
/// wallet peers. The verifier cannot outlive the borrow of this Light Node.
#[cfg(all(feature = "signal-lab", feature = "transport"))]
pub(crate) fn wallet_batch<'a>(
    node: &'a LightNode,
    snapshot: &[u8],
    policy: FreshnessPolicy,
) -> Result<impl Fn(&str, &SignedBinding) -> Result<VerifiedBinding, String> + 'a, String> {
    node.require_recent(policy)?;
    let registry = node.verify_identity_snapshot(snapshot)?;
    Ok(move |name: &str, signed: &SignedBinding| {
        let owner = registry.resolve_name(name).map_err(|e| e.to_string())?
            .filter(|r| r.is_active()).ok_or("name unavailable")?;
        verify_enrolled(node, Enrollment::Current(&registry), signed, &owner.identity_id, DeviceRole::Wallet, policy)
    })
}

fn verify_enrolled(node: &LightNode, enrollment: Enrollment<'_>, signed: &SignedBinding, expected_identity: &str, role: DeviceRole, policy: FreshnessPolicy) -> Result<VerifiedBinding, String> {
    let b = &signed.binding;
    let bytes = b.signing_bytes()?;
    let c = node.checkpoint().ok_or("missing verified checkpoint")?;
    if b.chain_id != c.anchor.chain_id || b.genesis_hash != c.anchor.genesis_hash || b.identity_id != expected_identity || b.issued_ms > policy.now_ms || b.expires_ms <= policy.now_ms { return Err("binding context or time mismatch".into()); }
    let sig = Signature::from_bytes(&fixed::<64>(&signed.signature)?);
    ed_key(&b.device_key)?.verify_strict(&bytes, &sig).map_err(|_| "invalid device binding signature")?;
    match enrollment {
        Enrollment::Snapshot(snapshot) => { node.verify_device(snapshot, expected_identity, &b.device_key, role, policy)?; }
        #[cfg(all(feature = "signal-lab", feature = "transport"))]
        Enrollment::Current(registry) => {
            // Same enrollment checks as LightNode::verify_device. The snapshot
            // and freshness check above cover the entire immutable batch.
            registry.identity(expected_identity).ok_or("identity not registered")?;
            let device = registry.active_device(expected_identity, &b.device_key).ok_or("device absent or revoked")?;
            if device.role != role { return Err("wrong device role".into()); }
        }
    }
    // Expire at the earlier of signed binding expiry and proof freshness expiry.
    // No claim that the proof is the live tip. Refresh after reconnect/revocation.
    let usable_until_ms = b.expires_ms.min(c.timestamp_ms.saturating_add(policy.max_age_ms));
    if usable_until_ms <= policy.now_ms { return Err("proof expired".into()); }
    Ok(VerifiedBinding { signed: std::sync::Arc::new(signed.clone()), height: c.height, usable_until_ms })
}
