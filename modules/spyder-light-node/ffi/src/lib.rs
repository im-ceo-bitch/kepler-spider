//! Stateless, platform-neutral JSON boundary. The OS host, NOT any proof provider,
//! supplies pinned anchors, rollback-protected local checkpoint and local clock.
//! No networking, file access, private keys, or wallet transaction authorization.
use serde::Deserialize;
use serde_json::{json, Value};
use spider_chain::{
    consensus::ValidatorSet,
    identity::{DeviceRole, Operation, Payload, VERSION, names},
    light_node::{Checkpoint, FreshnessPolicy, LightNode, TrustAnchor},
};

const MAX_TRUSTED: usize = 128 * 1024;
const MAX_UNTRUSTED: usize = 48 * 1024 * 1024;
const MAX_OUTPUT: usize = 128 * 1024;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct TrustedInput {
    anchor: TrustAnchor,
    validators: ValidatorSet,
    local_checkpoint: Option<Checkpoint>,
    now_ms: u64,
    max_age_ms: u64,
    max_future_ms: u64,
    min_height: u64,
    query: Option<Query>,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ProofInput {
    /// Each element is the exact JSON object received from a proof provider.
    /// The containing JSON encodes it as a string; never parse/reserialize snapshots.
    evidence: Vec<String>,
    snapshot: Option<String>,
}
#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
enum Query {
    Device {
        identity_id: String,
        device_key: String,
        role: DeviceRole,
    },
    ResolveName { name: String },
    SearchNames { prefix: String, limit: usize },
    PrepareNameClaim { name: String, identity_id: String },
    Balance {
        address: String,
        asset: String,
    },
}

fn run(trusted: &[u8], untrusted: &[u8]) -> Result<Value, String> {
    if trusted.is_empty() || trusted.len() > MAX_TRUSTED || untrusted.is_empty() || untrusted.len() > MAX_UNTRUSTED {
        return Err("input size rejected".into());
    }
    let host: TrustedInput = serde_json::from_slice(trusted).map_err(|_| "invalid trusted configuration")?;
    let proof: ProofInput = serde_json::from_slice(untrusted).map_err(|_| "invalid proof envelope")?;
    let policy = FreshnessPolicy {
        now_ms: host.now_ms,
        max_age_ms: host.max_age_ms,
        max_future_ms: host.max_future_ms,
        min_height: host.min_height,
    };
    let mut node = match host.local_checkpoint {
        Some(c) => LightNode::resume_trusted(host.anchor, host.validators, c)?,
        None => LightNode::new(host.anchor, host.validators)?,
    };
    if !proof.evidence.is_empty() {
        let records: Vec<Vec<u8>> = proof.evidence.into_iter().map(String::into_bytes).collect();
        node.follow_batch(&records)?;
    }
    let checkpoint = node.checkpoint().ok_or("no certified checkpoint")?;
    let recent = node.require_recent(policy).is_ok();
    let result = match host.query {
        None if proof.snapshot.is_none() => Value::Null,
        None => return Err("unexpected snapshot without local query".into()),
        Some(Query::Device { identity_id, device_key, role }) => {
            let snapshot = proof.snapshot.ok_or("missing identity snapshot")?;
            let (identity, device) = node.verify_device(snapshot.as_bytes(), &identity_id, &device_key, role, policy)?;
            json!({"kind": "device", "identity_id": identity_id, "device_key": device_key,
                   "controller_key": identity.controller_key, "role": device.role,
                   "enrolled_at": device.enrolled_at, "height": checkpoint.height,
                   "enrollment_verified_at_checkpoint": true})
        }
        Some(Query::ResolveName { name }) => {
            let snapshot = proof.snapshot.ok_or("missing identity snapshot")?;
            let label = names::normalize(&name).map_err(|e| format!("{e:?}"))?;
            let record = node.resolve_name(snapshot.as_bytes(), &label, policy)?;
            json!({"kind":"resolve_name", "name":format!("{label}.spyder"), "record":record, "height":checkpoint.height})
        }
        Some(Query::SearchNames { prefix, limit }) => {
            let snapshot = proof.snapshot.ok_or("missing identity snapshot")?;
            let records = node.search_names(snapshot.as_bytes(), &prefix, limit, policy)?;
            json!({"kind":"search_names", "records":records, "height":checkpoint.height})
        }
        Some(Query::PrepareNameClaim { name, identity_id }) => {
            let snapshot = proof.snapshot.ok_or("missing identity snapshot")?;
            node.require_recent(policy)?;
            let registry = node.verify_identity_snapshot(snapshot.as_bytes())?;
            let label = names::normalize(&name).map_err(|e| format!("{e:?}"))?;
            let identity = registry.identity(&identity_id).ok_or("identity not registered")?;
            let next = checkpoint.height.checked_add(1).ok_or("height overflow")?;
            registry.check_name_claim(&identity_id, &label, next).map_err(|e| e.to_string())?;
            let payload = Payload {version:VERSION, chain_id:registry.chain_id().into(), genesis_hash:registry.genesis_hash().into(), identity_id, sequence:identity.next_sequence, valid_from:next, valid_until:next.checked_add(32).ok_or("height overflow")?, author_key:identity.controller_key.clone(), operation:Operation::NameClaim{name:label}};
            let preimage = payload.signing_bytes().map_err(|e| format!("{e:?}"))?;
            let signing_hex: String = preimage.iter().map(|b| format!("{b:02x}")).collect::<Vec<_>>().join("");
            // This is not an availability or finality guarantee; consensus decides.
            json!({"kind":"prepare_name_claim", "payload":payload, "signing_bytes_hex":signing_hex, "height":checkpoint.height, "requires_controller_signature":true})
        }
        Some(Query::Balance { address, asset }) => {
            let snapshot = proof.snapshot.ok_or("missing balance snapshot")?;
            node.require_recent(policy)?;
            let balances = node.verify_balance_snapshot(snapshot.as_bytes())?;
            let amount = balances.balance(&address, &asset)?;
            // Decimal string prevents accidental truncation by JavaScript/JSON hosts.
            json!({"kind": "balance", "address": address, "asset": asset,
                   "amount_atomic": amount.to_string(), "height": balances.height()})
        }
    };
    Ok(json!({"ok": true, "checkpoint": checkpoint, "within_freshness_policy": recent,
              "live_tip_proven": false, "result": result}))
}

/// Safe Rust entrypoint. A false `ok` response never carries a new checkpoint.
pub fn verify_json(trusted: &[u8], untrusted: &[u8]) -> Vec<u8> {
    let value = match run(trusted, untrusted) {
        Ok(value) => value,
        Err(error) => json!({"ok": false, "error": error}),
    };
    serde_json::to_vec(&value).unwrap_or_else(|_| b"{\"ok\":false,\"error\":\"serialization failed\"}".to_vec())
}

/// C ABI for Swift/C++ adapters. Returns required/output byte count (>0), -1 for
/// invalid boundary parameters, -2 for panic. If capacity is too small, writes
/// nothing. Result is UTF-8 JSON without a terminating NUL; parse `ok` separately.
///
/// # Safety
/// Non-null input pointers must refer to readable buffers of the stated lengths;
/// output (when capacity is nonzero) must be writable for that capacity. Buffers
/// must not overlap. The host must not mutate inputs during the call.
#[no_mangle]
pub unsafe extern "C" fn spyder_light_verify_v1(
    trusted: *const u8,
    trusted_len: usize,
    untrusted: *const u8,
    untrusted_len: usize,
    output: *mut u8,
    output_capacity: usize,
) -> isize {
    if trusted.is_null() || untrusted.is_null() || trusted_len == 0 || trusted_len > MAX_TRUSTED
        || untrusted_len == 0 || untrusted_len > MAX_UNTRUSTED || output_capacity > MAX_OUTPUT
        || (output.is_null() && output_capacity != 0)
    {
        return -1;
    }
    match std::panic::catch_unwind(|| {
        // SAFETY: host contract above, with lengths bounded before slice creation.
        let host = unsafe { std::slice::from_raw_parts(trusted, trusted_len) };
        let proof = unsafe { std::slice::from_raw_parts(untrusted, untrusted_len) };
        let result = verify_json(host, proof);
        if result.len() > MAX_OUTPUT { return -1; }
        if output_capacity >= result.len() && !output.is_null() {
            // SAFETY: caller supplies writable, non-overlapping buffer.
            unsafe { std::ptr::copy_nonoverlapping(result.as_ptr(), output, result.len()); }
        }
        result.len() as isize
    }) {
        Ok(size) => size,
        Err(_) => -2,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn malformed_inputs_do_not_produce_checkpoint() {
        let response: Value = serde_json::from_slice(&verify_json(b"{}", b"{}")).unwrap();
        assert_eq!(response["ok"], false);
        assert!(response.get("checkpoint").is_none());
    }
    #[test]
    fn c_boundary_sizing_and_no_partial_write() {
        let a = b"{}";
        let b = b"{}";
        let n = unsafe { spyder_light_verify_v1(a.as_ptr(), a.len(), b.as_ptr(), b.len(), std::ptr::null_mut(), 0) };
        assert!(n > 0);
        let mut out = vec![0xa5; n as usize];
        let short = unsafe { spyder_light_verify_v1(a.as_ptr(), a.len(), b.as_ptr(), b.len(), out.as_mut_ptr(), 1) };
        assert_eq!(short, n);
        assert!(out.iter().all(|v| *v == 0xa5));
        let size = unsafe { spyder_light_verify_v1(a.as_ptr(), a.len(), b.as_ptr(), b.len(), out.as_mut_ptr(), out.len()) };
        assert_eq!(size, n);
        let parsed: Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(parsed["ok"], false);
        assert_eq!(unsafe { spyder_light_verify_v1(std::ptr::null(), 2, b.as_ptr(), b.len(), std::ptr::null_mut(), 0) }, -1);
    }
}

#[cfg(test)]
mod fixture_tests {
    use super::*;
    #[test]
    fn signed_fixture_advances_checkpoint_and_rejects_network_injected_query() {
        let fixture: Value = serde_json::from_str(include_str!(
            "../../chain/test-vectors/messenger-light-v1.json"
        )).unwrap();
        let host = json!({"anchor": fixture["anchor"], "validators": fixture["validators"],
            "local_checkpoint": null, "now_ms": 12, "max_age_ms": 5,
            "max_future_ms": 1, "min_height": 2, "query": null});
        let proof = json!({"evidence": fixture["evidence"], "snapshot": null});
        let execute = |p: &Value| -> Value { serde_json::from_slice(&verify_json(
            &serde_json::to_vec(&host).unwrap(), &serde_json::to_vec(p).unwrap()
        )).unwrap() };
        let result = execute(&proof);
        assert_eq!(result["ok"], true);
        assert_eq!(result["checkpoint"]["height"], 2);
        assert_eq!(result["live_tip_proven"], false);
        let mut injected = proof.clone();
        injected["query"] = json!({"kind":"balance", "address":"fake", "asset":"SPD"});
        assert_eq!(execute(&injected)["ok"], false);
    }
}
