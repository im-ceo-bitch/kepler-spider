//! Local helper for the closed pilot. Only the separately provisioned public
//! validator set and this service's private SQLite checkpoint are trusted.
//! No private signing material, user-supplied endpoints or Signal runtime.
#![forbid(unsafe_code)]

#[path = "spyder-directory/rpc.rs"]
mod rpc;
#[cfg(test)]
#[path = "spyder-directory/tests.rs"]
mod tests;

use rusqlite::{params, Connection, OpenFlags, OptionalExtension, TransactionBehavior};
use serde::Deserialize;
use serde_json::{json, Value};
use spider_chain::{
    consensus::ValidatorSet,
    identity::{
        commitment::NAME_CHAIN_ID,
        registry::{MAX_IDENTITIES, MAX_SNAPSHOT_BYTES},
        DeviceRole,
    },
    light_node::{Checkpoint, FreshnessPolicy, LightNode, TrustAnchor, MAX_EVIDENCE_BYTES},
};
use spyder_communication::binding::{self, SignedBinding};
use std::{
    fs::{self, File, OpenOptions},
    io::{self, Read},
    path::Path,
    process::ExitCode,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

const MAX_PUBLIC_BYTES: usize = 128 * 1024;
const MAX_BINDING_BYTES: usize = 4096;
const MAX_AGE_MS: u64 = 300_000;
const MAX_FUTURE_MS: u64 = 30_000;
const MAX_STEPS: u64 = 512;
const SYNC_BUDGET: Duration = Duration::from_secs(4);

#[derive(Debug, PartialEq)]
enum Failure {
    Unavailable,
    Rejected,
    Absent,
}
use Failure::*;
type Result<T> = std::result::Result<T, Failure>;
impl From<io::Error> for Failure {
    fn from(_: io::Error) -> Self {
        Unavailable
    }
}
impl From<rusqlite::Error> for Failure {
    fn from(_: rusqlite::Error) -> Self {
        Unavailable
    }
}
impl From<serde_json::Error> for Failure {
    fn from(_: serde_json::Error) -> Self {
        Unavailable
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Public {
    anchor: TrustAnchor,
    validators: ValidatorSet,
}

#[derive(Deserialize)]
struct Snapshot {
    height: u64,
    snapshot: String, // preserve the exact inner bytes committed by the chain
    proof_required: bool,
}

enum Action {
    Refresh,
    Publish(SignedBinding),
    Lookup(String),
}

fn read_limited(src: impl Read, limit: usize) -> Result<Vec<u8>> {
    let mut data = Vec::new();
    src.take(limit as u64 + 1).read_to_end(&mut data)?;
    if data.is_empty() || data.len() > limit {
        return Err(Unavailable);
    }
    Ok(data)
}

fn parse_action(args: &[String], input: impl Read) -> Result<Action> {
    match args {
        [cmd] if cmd == "refresh" => Ok(Action::Refresh),
        [cmd] if cmd == "publish" => {
            let bytes = read_limited(input, MAX_BINDING_BYTES).map_err(|_| Rejected)?;
            // Deserialize directly into deny_unknown_fields structs. Parsing via
            // Value would discard duplicate fields before they could be rejected.
            let signed = serde_json::from_slice(&bytes).map_err(|_| Rejected)?;
            Ok(Action::Publish(signed))
        }
        [cmd, id]
            if cmd == "lookup"
                && id.len() == 64
                && id
                    .bytes()
                    .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b)) =>
        {
            Ok(Action::Lookup(id.clone()))
        }
        _ => Err(Rejected),
    }
}

fn now_ms() -> Result<u64> {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_err(|_| Unavailable)?
        .as_millis()
        .try_into()
        .map_err(|_| Unavailable)
}

fn database(path: &Path) -> Result<Connection> {
    // Require an operator-controlled, private state directory. Never follow a
    // symlink or silently reuse another application's SQLite database.
    let parent = fs::symlink_metadata(path.parent().ok_or(Unavailable)?)?;
    if !parent.is_dir() {
        return Err(Unavailable);
    }
    let mut options = OpenOptions::new();
    options.create_new(true).write(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
        if parent.permissions().mode() & 0o077 != 0 {
            return Err(Unavailable);
        }
        options.mode(0o600);
    }
    match options.open(path) {
        Ok(_) => (),
        Err(e) if e.kind() == io::ErrorKind::AlreadyExists => (),
        Err(_) => return Err(Unavailable),
    }
    let meta = fs::symlink_metadata(path)?;
    if !meta.is_file() {
        return Err(Unavailable);
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if meta.mode() & 0o077 != 0 || meta.nlink() != 1 {
            return Err(Unavailable);
        }
    }
    let mut conn = Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NOFOLLOW,
    )?;
    conn.busy_timeout(Duration::from_millis(1500))?;
    conn.execute_batch("PRAGMA trusted_schema=OFF; PRAGMA synchronous=FULL;")?;
    let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let app: i64 = tx.query_row("PRAGMA application_id", [], |r| r.get(0))?;
    match app {
        0x53504431 => (),
        0 if tx.query_row("SELECT count(*) FROM sqlite_schema", [], |r| {
            r.get::<_, i64>(0)
        })? == 0 =>
        {
            tx.execute_batch(
                "PRAGMA application_id=0x53504431;
                 CREATE TABLE state(id INTEGER PRIMARY KEY CHECK(id=1), checkpoint BLOB NOT NULL) STRICT;
                 CREATE TABLE directory(identity TEXT PRIMARY KEY CHECK(length(identity)=64),
                     signed BLOB NOT NULL CHECK(length(signed) BETWEEN 1 AND 4096)) STRICT;"
            )?;
        }
        _ => return Err(Unavailable),
    }
    tx.commit()?;
    Ok(conn)
}

fn resume(db: &Connection, public: Public) -> Result<LightNode> {
    if public.anchor.chain_id != NAME_CHAIN_ID {
        return Err(Unavailable);
    }
    let saved: Option<Vec<u8>> = db
        .query_row("SELECT checkpoint FROM state WHERE id=1", [], |r| r.get(0))
        .optional()?;
    match saved {
        Some(bytes) => {
            let checkpoint: Checkpoint = serde_json::from_slice(&bytes)?;
            LightNode::resume_trusted(public.anchor, public.validators, checkpoint)
        }
        None => LightNode::new(public.anchor, public.validators),
    }
    .map_err(|_| Unavailable)
}

fn persist(db: &Connection, node: &LightNode) -> Result<()> {
    let bytes = serde_json::to_vec(node.checkpoint().ok_or(Unavailable)?)?;
    db.execute("INSERT INTO state VALUES(1, ?1) ON CONFLICT(id) DO UPDATE SET checkpoint=excluded.checkpoint", [bytes])?;
    Ok(())
}

struct Verified<'a> {
    node: &'a LightNode,
    snapshot: &'a [u8],
    policy: FreshnessPolicy,
}

impl Verified<'_> {
    fn valid(&self, signed: &SignedBinding, id: &str) -> bool {
        binding::verify(
            self.node,
            self.snapshot,
            signed,
            id,
            DeviceRole::Wallet,
            self.policy,
        )
        .is_ok()
    }

    fn apply(&self, db: &Connection, action: Action) -> Result<Value> {
        let identity = match &action {
            Action::Refresh => return Ok(json!({"ok":true, "height":self.node.height()})),
            Action::Lookup(id) => id,
            Action::Publish(signed) => &signed.binding.identity_id,
        };
        let old: Option<Vec<u8>> = db
            .query_row(
                "SELECT signed FROM directory WHERE identity=?1",
                [identity],
                |r| r.get(0),
            )
            .optional()?;
        let previous: Option<SignedBinding> =
            old.as_deref().map(serde_json::from_slice).transpose()?;
        let Action::Publish(ref signed) = action else {
            let current = previous
                .filter(|value| self.valid(value, identity))
                .ok_or(Absent)?;
            return Ok(json!({"version":1, "signed":current, "addresses":[]}));
        };
        if !self.valid(signed, identity) {
            return Err(Rejected);
        }
        if let Some(old) = previous {
            let (a, b) = (&old.binding, &signed.binding);
            if a == b && old.signature == signed.signature {
                return Ok(json!({"ok":true}));
            }
            if b.issued_ms <= a.issued_ms {
                return Err(Rejected);
            }
            // One published destination per wallet. A live destination may
            // renew its lease, but never silently change keys or move devices.
            // A revoked device no longer blocks a new enrolled wallet.
            if (a.device_key != b.device_key
                || a.transport_public_key != b.transport_public_key
                || a.signal_identity != b.signal_identity)
                && self.valid(&old, identity)
            {
                return Err(Rejected);
            }
        } else {
            let count: usize = db.query_row("SELECT count(*) FROM directory", [], |r| r.get(0))?;
            if count >= MAX_IDENTITIES {
                return Err(Unavailable);
            }
        }
        db.execute("INSERT INTO directory VALUES(?1, ?2) ON CONFLICT(identity) DO UPDATE SET signed=excluded.signed",
            params![identity, serde_json::to_vec(signed)?])?;
        Ok(json!({"ok":true}))
    }
}

fn serve(db: &mut Connection, public: Public, port: u16, action: Action) -> Result<Value> {
    // Across concurrent CLI calls the write lock covers the RPC snapshot,
    // proof verification and the comparison/update of a published binding.
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let mut node = resume(&tx, public)?;
    let initial = node.height();
    let deadline = Instant::now() + SYNC_BUDGET;
    let target: Snapshot = serde_json::from_slice(&rpc::get(
        port,
        "/v1/identity/snapshot",
        36 * 1024 * 1024,
        deadline,
    )?)?;
    if !target.proof_required
        || target.height == 0
        || target.height < initial
        || target.snapshot.is_empty()
        || target.snapshot.len() > MAX_SNAPSHOT_BYTES
    {
        return Err(Unavailable);
    }
    while node.height() < target.height {
        // A long catch-up may span several calls. Only verified contiguous
        // headers are checkpointed. Never serve entries from partial sync.
        if node.height() - initial >= MAX_STEPS
            || Instant::now() + Duration::from_millis(450) >= deadline
        {
            if node.height() > initial {
                persist(&tx, &node)?;
                tx.commit()?;
            }
            return Err(Unavailable);
        }
        let path = format!("/v1/identity/evidence/{}", node.height() + 1);
        let evidence = rpc::get(port, &path, MAX_EVIDENCE_BYTES, deadline)?;
        node.follow_wire(&evidence).map_err(|_| Unavailable)?;
        if node.checkpoint().ok_or(Unavailable)?.timestamp_ms
            > now_ms()?.saturating_add(MAX_FUTURE_MS)
        {
            return Err(Unavailable);
        }
    }
    let snapshot = target.snapshot.as_bytes();
    node.verify_identity_snapshot(snapshot)
        .map_err(|_| Unavailable)?;
    let policy = FreshnessPolicy {
        now_ms: now_ms()?,
        min_height: initial,
        max_age_ms: MAX_AGE_MS,
        max_future_ms: MAX_FUTURE_MS,
    };
    node.require_recent(policy).map_err(|_| Unavailable)?;
    if node.height() != initial {
        persist(&tx, &node)?;
    }
    let result = Verified {
        node: &node,
        snapshot,
        policy,
    }
    .apply(&tx, action);
    // Rejected and absent results still advance the verified height, so a
    // subsequent request cannot undo a newly observed revocation.
    if result != Err(Unavailable) {
        tx.commit()?;
    }
    result
}

fn run() -> Result<Value> {
    let args: Vec<_> = std::env::args().skip(1).collect();
    let [db, config, port, command @ ..] = args.as_slice() else {
        return Err(Rejected);
    };
    let port = port
        .parse::<u16>()
        .ok()
        .filter(|p| *p != 0)
        .ok_or(Rejected)?;
    let action = parse_action(command, io::stdin().lock())?;
    let public = serde_json::from_slice(&read_limited(File::open(config)?, MAX_PUBLIC_BYTES)?)?;
    serve(&mut database(Path::new(db))?, public, port, action)
}

fn main() -> ExitCode {
    match run() {
        Ok(result) => {
            println!("{result}");
            ExitCode::SUCCESS
        }
        Err(Absent) => ExitCode::from(4),
        Err(Rejected) => ExitCode::from(2),
        Err(Unavailable) => ExitCode::FAILURE,
    }
}
