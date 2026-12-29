//! One-signer, zero-issuance names devnet for an isolated Unix pilot.
//! Never share its signing directory or treat this as fault-tolerant consensus.
//! Only public.json (the independent light-client pin) can leave the host.
use super::*;
use crate::{
    address,
    consensus::Validator,
    identity::commitment::NAME_CHAIN_ID,
    ledger::{Asset, Ledger},
    light_node::TrustAnchor,
    SPD, SPD_DECIMALS,
};
use std::{
    fs::{DirBuilder, File, OpenOptions},
    net::Ipv4Addr,
    os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt},
    path::Path,
    time::{SystemTime, UNIX_EPOCH},
};

type Result<T> = std::result::Result<T, Box<dyn Error>>;
const MODE: &str = "spider-names-devnet-1-single-signer-v1";
const SUBMISSION_INTERVAL_MS: u64 = 1_000;
const DEFAULT_INTERVAL_MS: u64 = 60_000;

fn now_ms() -> Result<u64> {
    Ok(SystemTime::now()
        .duration_since(UNIX_EPOCH)?
        .as_millis()
        .try_into()?)
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Settings {
    private_pilot: String,
    genesis_timestamp_ms: u64,
    rpc_port: u16,
    tx_port: u16,
    interval_ms: u64,
}

impl Settings {
    fn validate(&self) -> Result<()> {
        if self.private_pilot != MODE
            || self.genesis_timestamp_ms == 0
            || self.rpc_port < 1024
            || self.tx_port < 1024
            || self.rpc_port == self.tx_port
            || !(SUBMISSION_INTERVAL_MS..=300_000).contains(&self.interval_ms)
        {
            return Err("invalid names pilot parameters".into());
        }
        Ok(())
    }

    fn chain(&self, key: &SigningKey) -> Result<(Genesis, Public)> {
        self.validate()?;
        let signer = key.verifying_key().to_bytes();
        // Bind genesis itself to the fresh public key, even if two pilots
        // initialize in the same millisecond. The one account holds no assets.
        let genesis = Genesis {
            chain_id: NAME_CHAIN_ID.into(),
            timestamp_ms: self.genesis_timestamp_ms,
            assets: vec![Asset {
                id: SPD.into(),
                decimals: SPD_DECIMALS,
                initial_supply: 0,
            }],
            accounts: [(address::from_public_key(&signer), Default::default())].into(),
        };
        let ledger = Ledger::from_genesis(genesis.clone())?;
        let validators = ValidatorSet::new(
            ledger.chain_id.clone(),
            ledger.genesis_hash.clone(),
            vec![Validator {
                public_key: hex::encode(signer),
                power: 1,
            }],
        )?;
        let anchor = TrustAnchor {
            chain_id: ledger.chain_id,
            genesis_hash: ledger.genesis_hash,
            validator_set_hash: validators.hash(),
        };
        Ok((genesis, Public { anchor, validators }))
    }
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Public {
    anchor: TrustAnchor,
    validators: ValidatorSet,
}

fn write_new(path: &Path, data: &[u8]) -> Result<()> {
    let mut output = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(path)?;
    output.write_all(data)?;
    output.sync_all()?;
    Ok(())
}

fn initialize(dir: &Path, settings: &Settings) -> Result<Vec<u8>> {
    if !dir.is_absolute() {
        return Err("pilot directory must be absolute".into());
    }
    let mut seed = [0; 32];
    File::open("/dev/urandom")?.read_exact(&mut seed)?;
    let key = SigningKey::from_bytes(&seed);
    let (genesis, public) = settings.chain(&key)?;
    let pins = serde_json::to_vec_pretty(&public)?;
    // No overwrite or auto-repair. On partial initialization, inspect the old
    // directory and start over in a new one with a new trust anchor.
    DirBuilder::new().mode(0o700).create(dir)?;
    write_new(&dir.join("validator.key"), &seed)?;
    let state = dir.join("state");
    DirBuilder::new().mode(0o700).create(&state)?;
    drop(Reactor::open(&state, genesis, public.validators, key)?);
    File::open(&state)?.sync_all()?;
    write_new(&dir.join("public.json"), &pins)?;
    // Only publish the runnable configuration once all state exists.
    write_new(
        &dir.join("validator.json"),
        &serde_json::to_vec_pretty(settings)?,
    )?;
    File::open(dir)?.sync_all()?;
    File::open(dir.parent().ok_or("missing parent")?)?.sync_all()?;
    Ok(pins)
}

/// spider-validator init-pilot /absolute/new-dir [RPC_PORT TX_PORT [INTERVAL_MS]]
/// Defaults to 127.0.0.1:7820 (read), :7821 (submit), 60 s idle blocks.
pub fn init(args: &[String]) -> Result<()> {
    let (rpc_port, tx_port, interval_ms) = match args {
        [_] => (7820, 7821, DEFAULT_INTERVAL_MS),
        [_, rpc, tx] => (rpc.parse()?, tx.parse()?, DEFAULT_INTERVAL_MS),
        [_, rpc, tx, ms] => (rpc.parse()?, tx.parse()?, ms.parse()?),
        _ => return Err(
            "usage: spider-validator init-pilot /absolute/new-dir [RPC_PORT TX_PORT [INTERVAL_MS]]"
                .into(),
        ),
    };
    let settings = Settings {
        private_pilot: MODE.into(),
        genesis_timestamp_ms: now_ms()?,
        rpc_port,
        tx_port,
        interval_ms,
    };
    let pins = initialize(Path::new(&args[0]), &settings)?;
    std::io::stdout().write_all(&pins)?;
    Ok(())
}

fn private_path(path: &Path, directory: bool) -> Result<()> {
    let meta = fs::symlink_metadata(path)?;
    let valid = if directory {
        meta.is_dir() && meta.mode() & 0o777 == 0o700
    } else {
        meta.is_file() && meta.mode() & 0o777 == 0o600 && meta.nlink() == 1 && meta.len() <= 4096
    };
    if !valid {
        return Err("unsafe pilot path, permissions, links or size".into());
    }
    Ok(())
}

fn reopen(path: &Path, settings: &Settings) -> Result<Reactor> {
    let dir = path.parent().ok_or("pilot directory required")?;
    if !path.is_absolute() || path != dir.join("validator.json") {
        return Err("pass the absolute path to the generated validator.json".into());
    }
    private_path(dir, true)?;
    private_path(path, false)?;
    let key_file = dir.join("validator.key");
    private_path(&key_file, false)?;
    let seed: [u8; 32] = fs::read(key_file)?
        .try_into()
        .map_err(|_| "invalid pilot key")?;
    let key = SigningKey::from_bytes(&seed);
    let (genesis, public) = settings.chain(&key)?;
    let pins = dir.join("public.json");
    private_path(&pins, false)?;
    let saved: Public = serde_json::from_slice(&fs::read(pins)?)?;
    if saved.anchor != public.anchor || saved.validators.hash() != public.anchor.validator_set_hash
    {
        return Err("pilot key, genesis or public anchor mismatch".into());
    }
    let state = dir.join("state");
    private_path(&state, true)?;
    // Reactor::open also initializes empty labs, so check the persistent
    // signer and certified journal before asking it to replay this pilot.
    for dir in ["certified", "signer", "signer/locks", "signer/votes"] {
        if !fs::symlink_metadata(state.join(dir))?.is_dir() {
            return Err("missing or unsafe pilot state directory".into());
        }
    }
    for file in [
        "reactor.json",
        "certified/manifest.json",
        "signer/identity.json",
    ] {
        if !fs::symlink_metadata(state.join(file))?.is_file() {
            return Err("missing or unsafe pilot state file".into());
        }
    }
    let mut reactor = Reactor::open(&state, genesis, public.validators, key)?;
    // Finish a crash-reserved proposal before accepting new operations. A
    // replayed commit would otherwise clear requests queued after restart.
    let next = reactor
        .height()
        .checked_add(1)
        .ok_or("pilot height exhausted")?;
    let candidate = state.join(format!("candidate-{next}-{}.json", reactor.round()));
    if candidate.try_exists()? {
        let now = now_ms()?;
        if !fs::symlink_metadata(&candidate)?.is_file()
            || fs::metadata(&candidate)?.len() > FRAME as u64
        {
            return Err("unsafe pilot candidate".into());
        }
        let block: crate::block::Block = serde_json::from_slice(&fs::read(candidate)?)?;
        if block.timestamp_ms > now {
            return Err("wall clock behind the reserved pilot proposal".into());
        }
        certify(&mut reactor, now)?;
    }
    Ok(reactor)
}

fn listener(port: u16) -> Result<TcpListener> {
    let socket = TcpListener::bind((Ipv4Addr::LOCALHOST, port))?;
    socket.set_nonblocking(true)?;
    Ok(socket)
}

/// One height at a time. Do not synthesize historical blocks for downtime
/// or advance a stalled/backwards clock to force a new certificate.
fn advance(reactor: &mut Reactor, settings: &Settings, now: u64) -> Result<bool> {
    let last = reactor.certified_journal().ledger.blocks.last();
    let previous = last.map_or(settings.genesis_timestamp_ms, |b| b.timestamp_ms);
    let interval = if last.is_none() {
        1
    } else if !reactor.pending_identity().is_empty() {
        SUBMISSION_INTERVAL_MS
    } else {
        settings.interval_ms
    };
    if now.saturating_sub(previous) < interval {
        return Ok(false);
    }
    certify(reactor, now)?;
    Ok(true)
}

fn certify(reactor: &mut Reactor, now: u64) -> Result<()> {
    let height = reactor.height();
    // The normal reactor reserves a proposal, records both vote steps
    // and verifies the commit. No direct writes to a journal or registry.
    for _ in 0..4 {
        reactor.tick(now)?;
        if reactor.height() > height {
            return Ok(());
        }
    }
    Err("single-signer pilot failed to certify its next height".into())
}

pub(super) fn run(path: &Path, bytes: &[u8]) -> Result<()> {
    let settings: Settings = serde_json::from_slice(bytes)?;
    let mut reactor = reopen(path, &settings)?;
    let rpc = listener(settings.rpc_port)?;
    let tx = listener(settings.tx_port)?;
    loop {
        let accepted = crate::tx_ingress::poll_ingress(&tx, &mut reactor, now_ms()?)?;
        let progressed = advance(&mut reactor, &settings, now_ms()?)?;
        // A client closing its read socket must not terminate signing.
        let reads = match crate::certified_rpc::poll_validator_wallet_rpc(&rpc, &reactor) {
            Ok(count) => count,
            Err(error) => {
                eprintln!("pilot read RPC: {error}");
                0
            }
        };
        if accepted == 0 && !progressed && reads == 0 {
            thread::sleep(Duration::from_millis(10));
        }
    }
}

#[cfg(test)]
mod tests;
