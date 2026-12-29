use super::*;
use rand_core::{OsRng, RngCore};
use std::{io::Write, net::TcpListener, path::PathBuf, thread};

struct Scratch(PathBuf);
impl Scratch {
    fn new() -> Self {
        let path = std::env::temp_dir().join(format!("spyder-directory-{:016x}", OsRng.next_u64()));
        let mut dir = fs::DirBuilder::new();
        #[cfg(unix)]
        {
            use std::os::unix::fs::DirBuilderExt;
            dir.mode(0o700);
        }
        dir.create(&path).unwrap();
        Self(path)
    }
}
impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[test]
fn input_only_accepts_a_bounded_signed_binding_and_canonical_lookup_id() {
    let input: Value =
        serde_json::from_str(include_str!("../../../test-vectors/binding-v1.json")).unwrap();
    let mut signed = input["signed_binding"].clone();
    let action = ["publish".to_owned()];
    let bytes = signed.to_string();
    assert!(matches!(
        parse_action(&action, bytes.as_bytes()),
        Ok(Action::Publish(_))
    ));
    let duplicate = format!(r#"{{"signature":"",{}"#, &bytes[1..]);
    assert!(matches!(
        parse_action(&action, duplicate.as_bytes()),
        Err(Rejected)
    ));
    let oversized = format!("{}{}", bytes, " ".repeat(MAX_BINDING_BYTES));
    assert!(matches!(
        parse_action(&action, oversized.as_bytes()),
        Err(Rejected)
    ));
    signed["addresses"] = json!(["/dns4/invalid"]);
    assert!(matches!(
        parse_action(&action, signed.to_string().as_bytes()),
        Err(Rejected)
    ));
    assert!(matches!(
        parse_action(&["lookup".into(), "A".repeat(64)], io::empty()),
        Err(Rejected)
    ));
}

#[cfg(unix)]
#[test]
fn private_database_rejects_links_unsafe_permissions_and_other_apps() {
    use std::os::unix::fs::{symlink, PermissionsExt};
    let dir = Scratch::new();
    let file = dir.0.join("db");
    drop(database(&file).unwrap());
    assert_eq!(
        fs::metadata(&file).unwrap().permissions().mode() & 0o777,
        0o600
    );
    let alias = dir.0.join("alias");
    symlink(&file, &alias).unwrap();
    assert!(database(&alias).is_err());
    fs::remove_file(&alias).unwrap();
    fs::hard_link(&file, &alias).unwrap();
    assert!(database(&file).is_err());
    fs::remove_file(&alias).unwrap();
    fs::set_permissions(&file, fs::Permissions::from_mode(0o644)).unwrap();
    assert!(database(&file).is_err());
    fs::set_permissions(&file, fs::Permissions::from_mode(0o600)).unwrap();
    Connection::open(&file)
        .unwrap()
        .execute_batch("PRAGMA application_id=1234")
        .unwrap();
    assert!(database(&file).is_err());
    fs::set_permissions(&dir.0, fs::Permissions::from_mode(0o755)).unwrap();
    assert!(database(&alias).is_err());
}

fn single_response(response: String) -> u16 {
    let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
    let port = listener.local_addr().unwrap().port();
    thread::spawn(move || {
        let (mut stream, _) = listener.accept().unwrap();
        stream
            .set_read_timeout(Some(Duration::from_secs(3)))
            .unwrap();
        let mut bytes = [0; 1024];
        assert!(stream.read(&mut bytes).unwrap() > 0);
        stream.write_all(response.as_bytes()).unwrap();
    });
    port
}

#[test]
fn rpc_rejects_redirects_bad_framing_and_oversized_responses() {
    for (status, headers) in [
        ("302 Found", "Location: http://invalid\r\nContent-Length: 2"),
        ("200 OK", "Content-Length: 3"),
        ("200 OK", "Content-Length: 2\r\nContent-Length: 2"),
        ("200 OK", "Content-Length: 2\r\nTransfer-Encoding: chunked"),
        ("200 OK", "Content-Length: 2\r\nContent-Encoding: gzip"),
    ] {
        let port = single_response(format!(
            "HTTP/1.1 {status}\r\nContent-Type: application/json\r\n{headers}\r\n\r\n{{}}"
        ));
        assert_eq!(
            rpc::get(
                port,
                "/v1/identity/snapshot",
                32,
                Instant::now() + SYNC_BUDGET
            ),
            Err(Unavailable)
        );
    }
    let port = single_response(
        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n{}".into(),
    );
    assert_eq!(
        rpc::get(
            port,
            "/v1/identity/snapshot",
            1,
            Instant::now() + SYNC_BUDGET
        ),
        Err(Unavailable)
    );
}

#[cfg(feature = "server-fixtures")]
mod certified {
    use super::*;
    use ed25519_dalek::{Signer, SigningKey};
    use spider_chain::{
        bft_phase2::{Ballot, Phase2Quorum, Phase2VoteGuard},
        bft_proposal::SignedProposal,
        certified_rpc::{serve_wallet_rpc, SharedJournal},
        consensus::{Validator, VoteGuard},
        finality_gate::{FinalityEvidence, FinalityJournal},
        identity::{
            device::{
                pairing_payload, public_key, register_identity, revoke_device, PairingRequest,
            },
            SignedOperation,
        },
        ledger::{Asset, Genesis, Ledger},
        SPD,
    };
    use spyder_communication::binding::{Binding, SUITE};
    use std::sync::{Arc, Mutex};

    fn key(n: u8) -> SigningKey {
        SigningKey::from_bytes(&[n; 32])
    }

    struct Pilot {
        journal: SharedJournal,
        validators: ValidatorSet,
        dir: Scratch,
        now: u64,
    }

    impl Pilot {
        fn new(now: u64) -> Self {
            let dir = Scratch::new();
            let genesis = Genesis {
                chain_id: NAME_CHAIN_ID.into(),
                timestamp_ms: 1,
                assets: vec![Asset {
                    id: SPD.into(),
                    decimals: 9,
                    initial_supply: 0,
                }],
                accounts: Default::default(),
            };
            let ledger = Ledger::from_genesis(genesis.clone()).unwrap();
            let validators = ValidatorSet::new(
                ledger.chain_id,
                ledger.genesis_hash,
                vec![Validator {
                    public_key: public_key(&key(71)),
                    power: 1,
                }],
            )
            .unwrap();
            let journal =
                FinalityJournal::open(dir.0.join("chain"), genesis, validators.clone()).unwrap();
            let registration = register_identity(
                journal.ledger.identity_registry().unwrap(),
                &key(11),
                &key(12),
                20,
            )
            .unwrap();
            let pilot = Self {
                journal: Arc::new(Mutex::new(journal)),
                validators,
                dir,
                now,
            };
            pilot.append(registration);
            pilot
        }

        fn public(&self) -> Public {
            let v = &self.validators;
            Public {
                anchor: TrustAnchor {
                    chain_id: v.chain_id.clone(),
                    genesis_hash: v.genesis_hash.clone(),
                    validator_set_hash: v.hash(),
                },
                validators: v.clone(),
            }
        }

        fn db(&self) -> Connection {
            database(&self.dir.0.join("directory.sqlite")).unwrap()
        }

        fn append(&self, op: SignedOperation) {
            let mut journal = self.journal.lock().unwrap();
            let block = journal
                .ledger
                .make_block_with_identity(vec![], vec![op], self.now + journal.ledger.height())
                .unwrap();
            let height = block.height;
            let set = &self.validators;
            let k = key(71);
            let guard = VoteGuard::open(self.dir.0.join("proposals")).unwrap();
            let proposal =
                SignedProposal::sign(set, &k, &guard, &journal.ledger, 0, block).unwrap();
            let guard = Phase2VoteGuard::open(self.dir.0.join("votes")).unwrap();
            let target = Ballot::Block(proposal.block.hash.clone());
            let prevotes = Phase2Quorum {
                votes: vec![guard.prevote(set, &k, height, 0, target.clone()).unwrap()],
            };
            let precommits = Phase2Quorum {
                votes: vec![guard
                    .precommit(set, &k, height, 0, target, &prevotes)
                    .unwrap()],
            };
            journal
                .append(FinalityEvidence {
                    proposal,
                    prevotes,
                    precommits,
                    view_changes: vec![],
                })
                .unwrap();
        }

        fn pair(&self, role: DeviceRole) {
            let op = {
                let journal = self.journal.lock().unwrap();
                let reg = journal.ledger.identity_registry().unwrap();
                let p =
                    pairing_payload(reg, &public_key(&key(11)), &public_key(&key(13)), role, 20)
                        .unwrap();
                PairingRequest::create(p, &key(13))
                    .unwrap()
                    .approve(&key(12), reg)
                    .unwrap()
            };
            self.append(op)
        }

        fn request(&self, action: Action) -> Result<Value> {
            let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
            let port = listener.local_addr().unwrap().port();
            let mut db = self.db();
            let current = resume(&db, self.public()).unwrap().height();
            let requests = (self.journal.lock().unwrap().ledger.height() - current + 1) as usize;
            let journal = self.journal.clone();
            let server = thread::spawn(move || serve_wallet_rpc(listener, journal, Some(requests)));
            let result = serve(&mut db, self.public(), port, action);
            if result != Err(Unavailable) {
                server.join().unwrap().unwrap();
            }
            result
        }

        fn signed(&self, issued_ms: u64) -> SignedBinding {
            let binding = Binding {
                chain_id: NAME_CHAIN_ID.into(),
                genesis_hash: self.validators.genesis_hash.clone(),
                identity_id: public_key(&key(11)),
                device_key: public_key(&key(13)),
                transport_public_key: public_key(&key(14)),
                signal_identity: format!("05{}", "23".repeat(32)),
                issued_ms,
                expires_ms: issued_ms + 86_400_000,
                suite: SUITE.into(),
            };
            sign(binding)
        }
    }

    fn sign(binding: Binding) -> SignedBinding {
        SignedBinding {
            signature: hex::encode(key(13).sign(&binding.signing_bytes().unwrap()).to_bytes()),
            binding,
        }
    }

    #[test]
    fn live_certified_rpc_publish_renew_reopen_and_revoke() {
        let t = now_ms().unwrap() - 10_000;
        let pilot = Pilot::new(t);
        pilot.pair(DeviceRole::Wallet);
        let signed = pilot.signed(t);
        let id = signed.binding.identity_id.clone();
        let lookup = || Action::Lookup(id.clone());
        assert_eq!(
            pilot.request(Action::Refresh),
            Ok(json!({"ok":true, "height":2}))
        );
        assert_eq!(pilot.request(lookup()), Err(Absent));
        for _ in 0..2 {
            assert_eq!(
                pilot.request(Action::Publish(signed.clone())),
                Ok(json!({"ok":true}))
            );
        }
        let fresh = pilot.signed(t + 10);
        assert_eq!(
            pilot.request(Action::Publish(fresh.clone())),
            Ok(json!({"ok":true}))
        );
        assert_eq!(pilot.request(Action::Publish(signed)), Err(Rejected));
        for dt in [10, 11] {
            let mut swap = pilot.signed(t + dt).binding;
            swap.transport_public_key = public_key(&key(15));
            assert_eq!(pilot.request(Action::Publish(sign(swap))), Err(Rejected));
        }
        let mut swap = pilot.signed(t + 12).binding;
        swap.signal_identity = format!("05{}", "48".repeat(32));
        assert_eq!(pilot.request(Action::Publish(sign(swap))), Err(Rejected));
        assert_eq!(
            pilot.request(lookup()),
            Ok(json!({"version":1, "signed":fresh, "addresses":[]}))
        );
        let revoke = {
            let journal = pilot.journal.lock().unwrap();
            revoke_device(
                journal.ledger.identity_registry().unwrap(),
                &id,
                &public_key(&key(13)),
                &key(11),
                20,
            )
            .unwrap()
        };
        pilot.append(revoke);
        assert_eq!(pilot.request(lookup()), Err(Absent));
        assert_eq!(resume(&pilot.db(), pilot.public()).unwrap().height(), 3);
        assert_eq!(pilot.request(Action::Publish(fresh)), Err(Rejected));
        // A stale provider cannot undo the newly persisted revocation.
        let body = json!({"height":2, "snapshot":"{}", "proof_required":true}).to_string();
        let port = single_response(format!(
            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{body}",
            body.len()
        ));
        assert_eq!(
            serve(&mut pilot.db(), pilot.public(), port, lookup()),
            Err(Unavailable)
        );
    }

    #[test]
    fn reject_revoked_or_non_wallet_stale_future_and_bad_signature() {
        let t = now_ms().unwrap() - 10_000;
        let other = Pilot::new(t);
        other.pair(DeviceRole::Os);
        assert_eq!(
            other.request(Action::Publish(other.signed(t))),
            Err(Rejected)
        );
        let pilot = Pilot::new(t);
        pilot.pair(DeviceRole::Wallet);
        let mut bad = pilot.signed(t);
        bad.signature = "00".repeat(64);
        assert_eq!(pilot.request(Action::Publish(bad)), Err(Rejected));
        let expired = pilot.signed(t - 86_400_000);
        assert_eq!(pilot.request(Action::Publish(expired)), Err(Rejected));
        assert_eq!(
            pilot.request(Action::Publish(pilot.signed(t + 120_000))),
            Err(Rejected)
        );
        for bad_time in [t - MAX_AGE_MS, t + MAX_FUTURE_MS + 60_000] {
            let stale = Pilot::new(bad_time);
            assert_eq!(stale.request(Action::Refresh), Err(Unavailable));
            assert_eq!(resume(&stale.db(), stale.public()).unwrap().height(), 0);
        }
    }
}
