use super::*;
use crate::{
    identity::{DeviceRole, Operation, Payload, SignedOperation, VERSION},
    light_node::{FreshnessPolicy, LightNode},
};
use ed25519_dalek::Signer;
use std::os::unix::fs::{symlink, PermissionsExt};

struct Temp(PathBuf);
impl Temp {
    fn new() -> Self {
        let mut unique = [0; 16];
        File::open("/dev/urandom")
            .unwrap()
            .read_exact(&mut unique)
            .unwrap();
        Self(std::env::temp_dir().join(format!("spider-pilot-{}", hex::encode(unique))))
    }
}
impl Drop for Temp {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn settings() -> Settings {
    Settings {
        private_pilot: MODE.to_owned(),
        genesis_timestamp_ms: now_ms().unwrap() - 1,
        rpc_port: 7820,
        tx_port: 7821,
        interval_ms: DEFAULT_INTERVAL_MS,
    }
}

#[test]
fn new_private_genesis_is_isolated_and_fail_closed() {
    let a = Temp::new();
    let b = Temp::new();
    let mut s = settings();
    let pins = initialize(&a.0, &s).unwrap();
    assert!(initialize(&a.0, &s).is_err());
    let other = initialize(&b.0, &s).unwrap();
    let first: Public = serde_json::from_slice(&pins).unwrap();
    let second: Public = serde_json::from_slice(&other).unwrap();
    assert_ne!(first.anchor.genesis_hash, second.anchor.genesis_hash);
    assert_eq!(first.anchor.chain_id, NAME_CHAIN_ID);
    assert_eq!(first.validators.members.len(), 1);
    let path = a.0.join("validator.json");
    let reactor = reopen(&path, &s).unwrap();
    assert_eq!(
        reactor.certified_journal().ledger.assets[SPD].initial_supply,
        0
    );
    assert!(reopen(&path, &s).is_err());
    drop(reactor);
    s.private_pilot = "mainnet".into();
    assert!(reopen(&path, &s).is_err());
    s.private_pilot = MODE.into();
    s.tx_port = s.rpc_port;
    assert!(reopen(&path, &s).is_err());
    s.tx_port = 7821;
    s.interval_ms = SUBMISSION_INTERVAL_MS - 1;
    assert!(reopen(&path, &s).is_err());
    s.interval_ms = DEFAULT_INTERVAL_MS;
    let key = a.0.join("validator.key");
    fs::set_permissions(&key, fs::Permissions::from_mode(0o644)).unwrap();
    assert!(reopen(&path, &s).is_err());
    fs::set_permissions(&key, fs::Permissions::from_mode(0o600)).unwrap();
    fs::write(a.0.join("public.json"), other).unwrap();
    assert!(reopen(&path, &s).is_err());
    fs::write(a.0.join("public.json"), pins).unwrap();
    fs::remove_file(a.0.join("state/reactor.json")).unwrap();
    assert!(reopen(&path, &s).is_err());
    symlink(
        b.0.join("state/reactor.json"),
        a.0.join("state/reactor.json"),
    )
    .unwrap();
    assert!(reopen(&path, &s).is_err());
}

#[test]
fn paced_idle_blocks_replay_reserved_candidate_after_restart() {
    let temp = Temp::new();
    let mut s = settings();
    s.genesis_timestamp_ms -= s.interval_ms;
    let pins: Public = serde_json::from_slice(&initialize(&temp.0, &s).unwrap()).unwrap();
    let path = temp.0.join("validator.json");
    let mut reactor = reopen(&path, &s).unwrap();
    let t = s.genesis_timestamp_ms + 1;
    assert!(advance(&mut reactor, &s, t).unwrap());
    assert!(!advance(&mut reactor, &s, t - 1).unwrap());
    assert!(!advance(&mut reactor, &s, t + s.interval_ms - 1).unwrap());
    let t2 = t + s.interval_ms;
    reactor.tick(t2).unwrap(); // crash between proposal and commit
    assert_eq!(reactor.height(), 1);
    drop(reactor);
    let mut reactor = reopen(&path, &s).unwrap();
    assert_eq!(reactor.height(), 2);
    assert!(!advance(&mut reactor, &s, t2 + 25).unwrap());
    assert_eq!(reactor.evidence(2).unwrap().proposal.block.timestamp_ms, t2);
    let after_downtime = t2 + 10 * s.interval_ms;
    assert!(advance(&mut reactor, &s, after_downtime).unwrap());
    assert!(!advance(&mut reactor, &s, after_downtime).unwrap());
    assert_eq!(reactor.height(), 3);
    let mut light = LightNode::new(pins.anchor, pins.validators).unwrap();
    for height in 1..=3 {
        light
            .follow_wire(&serde_json::to_vec(&reactor.evidence(height).unwrap()).unwrap())
            .unwrap();
    }
    assert_eq!(light.checkpoint().unwrap().timestamp_ms, after_downtime);
}

fn public(key: &SigningKey) -> String {
    hex::encode(key.verifying_key().to_bytes())
}

fn operation(
    genesis: &str,
    root: &SigningKey,
    controller: &SigningKey,
    device: Option<&SigningKey>,
) -> SignedOperation {
    let (op, author, proof) = match device {
        None => (
            Operation::IdentityRegister {
                controller_key: public(controller),
            },
            root,
            controller,
        ),
        Some(key) => (
            Operation::DeviceEnroll {
                device_key: public(key),
                role: DeviceRole::Os,
            },
            controller,
            key,
        ),
    };
    let payload = Payload {
        version: VERSION,
        chain_id: NAME_CHAIN_ID.into(),
        genesis_hash: genesis.into(),
        identity_id: public(root),
        sequence: u64::from(device.is_some()),
        valid_from: 1,
        valid_until: 8,
        author_key: public(author),
        operation: op,
    };
    SignedOperation {
        signature: hex::encode(author.sign(&payload.signing_bytes().unwrap()).to_bytes()),
        key_proof: Some(hex::encode(
            proof.sign(&payload.key_proof_bytes().unwrap()).to_bytes(),
        )),
        payload,
    }
}

fn http(
    reactor: &mut Reactor,
    now: u64,
    path: &str,
    op: Option<&SignedOperation>,
    status: u16,
) -> serde_json::Value {
    let socket = listener(0).unwrap();
    let addr = socket.local_addr().unwrap();
    assert_eq!(addr.ip(), Ipv4Addr::LOCALHOST);
    let mut client = TcpStream::connect(addr).unwrap();
    client
        .set_read_timeout(Some(Duration::from_secs(5)))
        .unwrap();
    if let Some(op) = op {
        let body = serde_json::to_string(op).unwrap();
        write!(client, "POST {path} HTTP/1.1\r\nHost: {addr}\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{body}",body.len()).unwrap();
        crate::tx_ingress::poll_ingress(&socket, reactor, now).unwrap();
    } else {
        write!(client, "GET {path} HTTP/1.1\r\nHost: {addr}\r\n\r\n").unwrap();
        crate::certified_rpc::poll_validator_wallet_rpc(&socket, reactor).unwrap();
    }
    let mut reply = String::new();
    client.read_to_string(&mut reply).unwrap();
    assert!(reply.starts_with(&format!("HTTP/1.1 {status} ")), "{reply}");
    serde_json::from_str(reply.split_once("\r\n\r\n").unwrap().1).unwrap()
}

#[test]
fn local_ingress_to_verified_device_after_restart() {
    let temp = Temp::new();
    let s = settings();
    let pins: Public = serde_json::from_slice(&initialize(&temp.0, &s).unwrap()).unwrap();
    let path = temp.0.join("validator.json");
    let mut reactor = reopen(&path, &s).unwrap();
    let mut time = s.genesis_timestamp_ms + 1;
    advance(&mut reactor, &s, time).unwrap();
    let root = SigningKey::from_bytes(&[3; 32]);
    let controller = SigningKey::from_bytes(&[4; 32]);
    let device = SigningKey::from_bytes(&[5; 32]);
    let op_path = "/v1/identity/operations";
    for key in [None, Some(&device)] {
        let op = operation(&pins.anchor.genesis_hash, &root, &controller, key);
        let result = http(&mut reactor, time + 1, op_path, Some(&op), 202);
        assert_eq!(result["status"], "queued_locally_not_finalized");
        assert!(!advance(&mut reactor, &s, time + 999).unwrap());
        time += 1_000;
        assert!(advance(&mut reactor, &s, time).unwrap());
        http(&mut reactor, time + 1, op_path, Some(&op), 422);
    }
    drop(reactor);
    let mut reactor = reopen(&path, &s).unwrap();
    let mut light = LightNode::new(pins.anchor, pins.validators).unwrap();
    for height in 1..=3 {
        let response = http(
            &mut reactor,
            time,
            &format!("/v1/identity/evidence/{height}"),
            None,
            200,
        );
        light
            .follow_wire(&serde_json::to_vec(&response).unwrap())
            .unwrap();
    }
    let response = http(&mut reactor, time, "/v1/identity/snapshot", None, 200);
    let snapshot = response["snapshot"].as_str().unwrap().as_bytes();
    let policy = FreshnessPolicy {
        now_ms: time,
        max_age_ms: 300_000,
        max_future_ms: 0,
        min_height: 3,
    };
    light
        .verify_device(
            snapshot,
            &public(&root),
            &public(&device),
            DeviceRole::Os,
            policy,
        )
        .unwrap();
    assert!(light
        .require_recent(FreshnessPolicy {
            now_ms: time + 300_001,
            ..policy
        })
        .is_err());
}
