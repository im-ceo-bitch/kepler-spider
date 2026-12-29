//! Two independent native hosts with a signed names registry, real Signal
//! sessions and loopback QUIC. The receiver never searches or installs the sender.
use super::*;
use libp2p::identity::Keypair;
use rand09::TryRngCore as _;
use serde_json::{json, Value};
use spider_chain::identity::commitment::NAME_CHAIN_ID;
use spyder_communication::native_host::{
    spyder_comm_host_close_v1, spyder_comm_host_command_v1, spyder_comm_host_open_with_events_v1, NativeHost,
};
use std::{
    ffi::c_void,
    net::{TcpListener, UdpSocket},
    sync::{mpsc, Arc, Mutex},
    thread,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

struct Device {
    name: &'static str,
    root: SigningKey,
    controller: SigningKey,
    device: SigningKey,
    transport: Keypair,
    signal: libsignal_protocol::IdentityKeyPair,
    database_key: [u8; 32],
    checkpoint: Mutex<Option<Value>>,
}

impl Device {
    fn new(name: &'static str, seed: u8) -> Self {
        Self {
            name,
            root: sk(seed),
            controller: sk(seed + 1),
            device: sk(seed + 2),
            transport: Keypair::generate_ed25519(),
            signal: libsignal_protocol::IdentityKeyPair::generate(
                &mut rand09::rngs::OsRng.unwrap_err(),
            ),
            database_key: [seed; 32],
            checkpoint: Mutex::new(None),
        }
    }
    fn id(&self) -> String {
        public_key(&self.root)
    }
    fn peer(&self) -> String {
        self.transport.public().to_peer_id().to_string()
    }
    fn claim(&self, reg: &IdentityRegistry) -> SignedOperation {
        let payload = Payload {
            version: VERSION,
            chain_id: reg.chain_id().into(),
            genesis_hash: reg.genesis_hash().into(),
            identity_id: self.id(),
            sequence: 2,
            valid_from: reg.height() + 1,
            valid_until: reg.height() + 10,
            author_key: public_key(&self.controller),
            operation: Operation::NameClaim {
                name: self.name.into(),
            },
        };
        SignedOperation {
            signature: hex::encode(crypto::sign(
                &self.controller,
                &payload.signing_bytes().unwrap(),
            )),
            payload,
            key_proof: None,
        }
    }
    fn signed(&self, registry: &Names) -> SignedBinding {
        let binding = Binding {
            chain_id: registry.set.chain_id.clone(),
            genesis_hash: registry.set.genesis_hash.clone(),
            identity_id: self.id(),
            device_key: public_key(&self.device),
            transport_public_key: hex::encode(
                self.transport
                    .public()
                    .try_into_ed25519()
                    .unwrap()
                    .to_bytes(),
            ),
            signal_identity: hex::encode(self.signal.identity_key().serialize()),
            issued_ms: registry.start,
            expires_ms: registry.start + 300000,
            suite: SUITE.into(),
        };
        SignedBinding {
            signature: hex::encode(
                self.device
                    .sign(&binding.signing_bytes().unwrap())
                    .to_bytes(),
            ),
            binding,
        }
    }
}

struct Names {
    dir: Scratch,
    set: ValidatorSet,
    start: u64,
    evidence: Vec<String>,
    ledger: Ledger,
    keys: Vec<SigningKey>,
}

impl Names {
    fn new(a: &Device, b: &Device) -> Self {
        let dir = Scratch::new();
        let start = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_millis() as u64
            - 1000;
        let ledger = Ledger::from_genesis(genesis(NAME_CHAIN_ID)).unwrap();
        let keys: Vec<_> = (71..75).map(sk).collect();
        let set = ValidatorSet::new(
            ledger.chain_id.clone(),
            ledger.genesis_hash.clone(),
            keys.iter()
                .map(|k| Validator {
                    public_key: public_key(k),
                    power: 1,
                })
                .collect(),
        )
        .unwrap();
        let mut registry = Self {
            dir,
            set,
            start,
            ledger,
            keys,
            evidence: vec![],
        };
        for step in 0..3 {
            let reg = registry.ledger.identity_registry().unwrap();
            let operations = [a, b]
                .into_iter()
                .map(|d| match step {
                    0 => register(reg, &d.root, &d.controller),
                    1 => pair(reg, &d.root, &d.controller, &d.device),
                    _ => d.claim(reg),
                })
                .collect();
            registry.advance(operations);
        }
        registry
    }
    fn advance(&mut self, operations: Vec<SignedOperation>) {
        let timestamp = self.start + self.evidence.len() as u64;
        let block = self
            .ledger
            .make_block_with_identity(vec![], operations, timestamp)
            .unwrap();
        let proof = evidence(&self.dir, &self.ledger, &self.set, &self.keys, block);
        self.evidence.push(String::from_utf8(wire(&proof)).unwrap());
        self.ledger.apply_block(proof.proposal.block).unwrap();
    }
    fn snapshot(&self) -> String {
        String::from_utf8(
            self.ledger
                .identity_registry()
                .unwrap()
                .snapshot_bytes()
                .unwrap(),
        )
        .unwrap()
    }
}

unsafe extern "C" fn persist(context: *mut c_void, data: *const u8, len: usize) -> i32 {
    // The host lifetime is bounded by its Device reference. Retain the
    // checkpoint outside the database to exercise native resume on reopen.
    let state = unsafe { &*context.cast::<Mutex<Option<Value>>>() };
    let Ok(value) = serde_json::from_slice(unsafe { std::slice::from_raw_parts(data, len) }) else {
        return 0;
    };
    let Ok(mut slot) = state.lock() else { return 0 };
    *slot = Some(value);
    1
}

unsafe extern "C" fn changed(context: *mut c_void, revision: u64) {
    // The worker must never wait for a consumer.
    let tx = unsafe { &*context.cast::<mpsc::SyncSender<u64>>() };
    let _ = tx.try_send(revision);
}

struct Host<'a> {
    // Stable allocation retained until Drop joins the worker, even if Host moves.
    _observer: Arc<mpsc::SyncSender<u64>>,
    changes: mpsc::Receiver<u64>,
    host: *mut NativeHost,
    device: &'a Device,
    buffer: Vec<u8>,
}

impl Drop for Host<'_> {
    fn drop(&mut self) {
        unsafe { spyder_comm_host_close_v1(self.host) }
    }
}

impl<'a> Host<'a> {
    // The worker retains the device checkpoint callback. Registry data is
    // serialized on open, allowing finality to advance while a host is live.
    fn open(registry: &Names, device: &'a Device) -> Self {
        let checkpoint = device.checkpoint.lock().unwrap().clone();
        let config = serde_json::to_vec(&json!({
            "anchor":anchor(&registry.set),"validators":registry.set,"checkpoint":checkpoint,
            "database":registry.dir.0.join(format!("{}.sqlite",device.name)),
            "max_age_ms":300000,"max_future_ms":1000,"min_height":0
        }))
        .unwrap();
        let transport = device.transport.to_protobuf_encoding().unwrap();
        let (tx, changes) = mpsc::sync_channel(1);
        let observer = Arc::new(tx);
        let host = unsafe {
            spyder_comm_host_open_with_events_v1(
                config.as_ptr(),
                config.len(),
                device.database_key.as_ptr(),
                transport.as_ptr(),
                transport.len(),
                Some(persist),
                std::ptr::from_ref(&device.checkpoint).cast_mut().cast(),
                Some(changed),
                Arc::as_ptr(&observer).cast_mut().cast(),
            )
        };
        assert!(!host.is_null());
        let mut h = Self {
            _observer: observer,
            changes,
            host,
            device,
            buffer: vec![0; 4 * 1024 * 1024],
        };
        let height = checkpoint
            .as_ref()
            .map_or(0, |c| c["height"].as_u64().unwrap() as usize);
        let evidence = &registry.evidence[height..];
        h.call(json!({"op":"update_chain","evidence":evidence,"snapshot":registry.snapshot()}));
        h.call(
            json!({"op":"install_local","identity":device.id(),"signed":device.signed(registry)}),
        );
        h.call(
            json!({"op":"prepare_signal","identity_key":hex::encode(device.signal.serialize())}),
        );
        h
    }
    fn invoke(&mut self, command: &Value) -> Value {
        let data = serde_json::to_vec(command).unwrap();
        let n = unsafe {
            spyder_comm_host_command_v1(
                self.host,
                data.as_ptr(),
                data.len(),
                self.buffer.as_mut_ptr(),
                self.buffer.len(),
            )
        };
        assert!(n > 0, "host FFI failed for {}", command["op"]);
        serde_json::from_slice(&self.buffer[..n as usize]).unwrap()
    }
    fn call(&mut self, command: Value) -> Value {
        let mut reply = self.invoke(&command);
        assert_eq!(
            reply["ok"], true,
            "rejected {} on {}",
            command["op"], self.device.name
        );
        reply["value"].take()
    }
    fn wait(&mut self, command: Value, done: impl Fn(&Value) -> bool) -> Value {
        let deadline = Instant::now() + Duration::from_secs(20);
        loop {
            let value = self.call(command.clone());
            if done(&value) {
                return value;
            }
            assert!(
                Instant::now() < deadline,
                "timed out waiting for {} on {}",
                command["op"],
                self.device.name
            );
            thread::sleep(Duration::from_millis(50));
        }
    }
    fn listen(&mut self) -> String {
        let port = UdpSocket::bind("127.0.0.1:0")
            .unwrap()
            .local_addr()
            .unwrap()
            .port();
        let address = format!("/ip4/127.0.0.1/udp/{port}/quic-v1");
        self.call(json!({"op":"listen","address":address}));
        address
    }
}

struct Delivery<'a> {
    alice: Host<'a>,
    boris: Host<'a>,
    rows: Value,
    receipt: Value,
}

fn first_delivery<'a>(registry: &Names, a: &'a Device, b: &'a Device) -> Delivery<'a> {
    let mut alice = Host::open(registry, a);
    let mut boris = Host::open(registry, b);
    let address = boris.listen();
    let peer = alice.call(
        json!({"op":"install_peer","name":b.name,"identity":b.id(),"signed":b.signed(registry)}),
    );
    assert_eq!(peer, b.peer());
    alice.call(json!({"op":"address","peer":peer,"address":address}));
    alice.wait(
        json!({"op":"ensure_session","peer":peer,"local_name":a.name}),
        |state| {
            assert_ne!(state, "rejected");
            state == "ready"
        },
    );
    let requests = json!({"op":"message_requests"});
    assert_eq!(
        boris.call(requests.clone()),
        json!([]),
        "a prekey is not a message"
    );
    // Drain any prior enrollment update before sending the first message.
    while boris.changes.try_recv().is_ok() {}
    let send = json!({"op":"send","peer":peer,"text":"Привет!","client_id":"01".repeat(16)});
    let receipt = alice.call(send.clone());
    assert_eq!(receipt["committed"], true);
    assert_eq!(
        alice.call(send),
        receipt,
        "a retry must preserve the original event"
    );
    // No timer or polling. The first receiver callback must observe the
    // committed message through a fresh journal read.
    boris.changes.recv_timeout(Duration::from_secs(20)).expect("incoming message callback");
    let rows = boris.call(requests.clone());
    assert_eq!(rows.as_array().unwrap().len(), 1);
    let handle = &rows[0]["handle"];
    assert!(!handle.as_str().unwrap().is_empty());
    assert_eq!(
        rows,
        json!([{"identity":a.id(),"name":a.name,"peer":a.peer(),"handle":handle,"active":true}])
    );
    assert_eq!(
        boris.call(json!({"op":"message_requests","known":[a.id()]})),
        json!([])
    );
    assert_eq!(
        boris.call(requests.clone()),
        rows,
        "filtering should not discard a pending request"
    );
    assert_eq!(alice.call(requests), json!([]));
    Delivery {
        alice,
        boris,
        rows,
        receipt,
    }
}

fn answer(alice: &mut Host<'_>, boris: &mut Host<'_>) {
    let answer = boris.call(
        json!({"op":"send","peer":alice.device.peer(),"text":"Салам!","client_id":"02".repeat(16)}),
    );
    assert_eq!(answer["committed"], true);
    let received = alice.wait(
        json!({"op":"history","peer":boris.device.peer(),"limit":2}),
        |v| v["items"].as_array().is_some_and(|r| r.len() == 2),
    );
    assert!(received["items"]
        .as_array()
        .unwrap()
        .iter()
        .any(|row| row["id"] == answer["id"]
            && row["text"] == "Салам!"
            && row["outgoing"] == false));
}

fn request_flow(decision: &str, restart: bool) {
    let a = Device::new("alice", 31);
    let b = Device::new("boris", 41);
    let registry = Names::new(&a, &b);
    let Delivery {
        mut alice,
        mut boris,
        rows,
        receipt,
    } = first_delivery(&registry, &a, &b);
    let handle = &rows[0]["handle"];
    let requests = json!({"op":"message_requests"});
    if restart {
        drop(boris);
        assert!(b.checkpoint.lock().unwrap().is_some());
        boris = Host::open(&registry, &b);
        assert_eq!(
            boris.call(requests.clone()),
            rows,
            "restore without reverse lookup"
        );
    }
    let page = boris.call(json!({"op":"history_local","handle":handle,"limit":2}));
    assert_eq!(page["items"].as_array().unwrap().len(), 1);
    assert_eq!(page["items"][0]["id"], receipt["id"]);
    assert_eq!(page["items"][0]["text"], "Привет!");
    assert_eq!(page["items"][0]["local_read"], false);
    let mut resolve =
        json!({"op":"resolve_request","peer":a.peer(),"handle":handle,"decision":decision});
    let mut mismatched = resolve.clone();
    mismatched["peer"] = json!(b.peer());
    assert_eq!(boris.invoke(&mismatched)["ok"], false);
    assert_eq!(boris.call(requests.clone()), rows);
    assert_eq!(boris.call(resolve.clone()), Value::Null);
    assert_eq!(boris.call(resolve.clone()), Value::Null);
    resolve["decision"] = json!(if decision == "accept" {
        "block"
    } else {
        "accept"
    });
    assert_eq!(boris.invoke(&resolve)["ok"], false);
    assert_eq!(boris.call(requests.clone()), json!([]));
    let state = boris.call(json!({"op":"local_chat_state","handle":handle}));
    assert_eq!(state["privacy"]["blocked"], decision == "block");
    if decision == "accept" {
        if restart {
            // A new process has no live socket from the first exchange.
            // Supply a route *only* after the verified sender was accepted.
            // There is still no install_peer or name search on this side.
            let hint = alice.listen();
            boris.call(json!({"op":"address","peer":a.peer(),"address":hint}));
        }
        answer(&mut alice, &mut boris);
    }
    drop(boris);
    let mut reopened = Host::open(&registry, &b);
    assert_eq!(reopened.call(requests), json!([]));
    let state = reopened.call(json!({"op":"local_chat_state","handle":handle}));
    assert_eq!(state["privacy"]["blocked"], decision == "block");
    if decision == "block" {
        let rejected = reopened.invoke(
            &json!({"op":"resolve_request","peer":a.peer(),"handle":handle,"decision":"accept"}),
        );
        assert_eq!(
            rejected["ok"], false,
            "a duplicate action cannot bypass blocking"
        );
    }
}

#[test]
fn composer_command_reconciles_lost_callback_without_sending_twice() {
    let a = Device::new("alice", 51);
    let b = Device::new("boris", 61);
    let registry = Names::new(&a, &b);
    let Delivery { mut alice, mut boris, rows, receipt } = first_delivery(&registry, &a, &b);
    let handle = alice.call(json!({"op":"conversation","peer":b.peer()}));
    let client = "12345678-1234-1234-1234-123456789abc";
    let body = "Подтверждаю";
    let stage = json!({"op":"composer_draft","peer":b.peer(),"handle":handle,"client_id":client,
                       "text":body,"reply_to":receipt["id"],"check_only":false});
    let mut check = stage.clone();
    check["check_only"] = json!(true);
    let commit = json!({"op":"send","peer":b.peer(),"composer_handle":handle,"client_id":client,
                        "text":body,"reply_to":receipt["id"]});
    let state = json!({"op":"local_chat_state","handle":handle});
    assert!(alice.call(check.clone())["id"].is_null());
    assert_eq!(alice.call(state.clone())["draft"], "");
    assert_eq!(alice.invoke(&commit)["ok"], false);
    let mut invalid = stage.clone();
    invalid["handle"] = rows[0]["handle"].clone();
    assert_eq!(alice.invoke(&invalid)["ok"], false);
    let prepared = alice.call(stage.clone());
    assert_eq!(prepared["handle"], handle);
    assert_eq!(prepared["state"]["draft_client_id"], client);
    assert_eq!(prepared["state"]["privacy"]["blocked"], false);
    let mut changed = commit.clone();
    changed["reply_to"] = Value::Null;
    assert_eq!(alice.invoke(&changed)["ok"], false);
    let response = alice.call(commit.clone());
    assert_eq!(response["committed"], true);
    let observed = alice.call(check.clone());
    assert_eq!(observed["id"], response["id"]);
    assert!(observed["state"]["draft_client_id"].is_null());
    assert_eq!(observed["state"]["draft"], "");
    // A repeated native call must return the first event even after the
    // composer has already moved on to another draft.
    alice.call(json!({"op":"change_local_chat","handle":handle,
                      "change":{"kind":"draft","text":"Следующее","reply":null}}));
    assert_eq!(alice.call(stage)["id"], response["id"]);
    assert_eq!(alice.call(commit), response);
    assert_eq!(alice.call(state.clone())["draft"], "Следующее");
    check["text"] = json!("Подтверждаю!");
    assert_eq!(alice.invoke(&check)["ok"], false);
    let incoming = json!({"op":"history_local","handle":rows[0]["handle"],"limit":8});
    let page = boris.wait(incoming, |p| p["items"].as_array().is_some_and(|items| items.len() >= 2));
    assert_eq!(page["items"].as_array().unwrap().len(), 2);
    assert_eq!(page["items"][0]["id"], response["id"]);
    assert_eq!(page["items"][0]["reply_to"], receipt["id"]);
    assert_eq!(page["items"][0]["text"], body);
    let outgoing = alice.wait(json!({"op":"history","peer":b.peer(),"limit":8}),
                              |p| p["items"][0]["status"] == "delivered");
    assert_eq!(outgoing["items"].as_array().unwrap().len(), 2);
    let forwarded = json!({"op":"send","peer":b.peer(),"client_id":"3a".repeat(16),
                           "text":"Следующее","keep_draft":true});
    let mut invalid = forwarded.clone();
    invalid["composer_handle"] = handle;
    assert_eq!(alice.invoke(&invalid)["ok"], false);
    assert_eq!(alice.call(forwarded)["committed"], true);
    assert_eq!(alice.call(state)["draft"], "Следующее");
}

#[test]
fn first_message_and_reply_without_reverse_search() {
    request_flow("accept", false);
}
#[test]
fn after_restart_the_same_verified_request_can_be_accepted_and_answered() {
    request_flow("accept", true);
}
#[test]
fn unseen_request_survives_restart_and_can_be_declined() {
    request_flow("decline", true);
}
#[test]
fn blocking_a_request_persists_across_restarts() {
    request_flow("block", true);
}

#[test]
fn recovery_revokes_a_pending_sender_before_resume() {
    let a = Device::new("alice", 31);
    let b = Device::new("boris", 41);
    let mut registry = Names::new(&a, &b);
    let rows = first_delivery(&registry, &a, &b).rows;
    let handle = &rows[0]["handle"];

    // Both hosts are offline. The next finalized checkpoint revokes all of
    // Alice's devices while her old signed binding is still within its TTL.
    let recovery = recover_all(
        registry.ledger.identity_registry().unwrap(),
        &a.root,
        &sk(60),
        10,
    )
    .unwrap();
    registry.advance(vec![recovery]);
    let mut boris = Host::open(&registry, &b);
    assert_eq!(boris.call(json!({"op":"chain_height"})), 4);
    assert_eq!(boris.call(json!({"op":"message_requests"})), json!([]));
    let accept =
        json!({"op":"resolve_request","peer":a.peer(),"handle":handle,"decision":"accept"});
    assert_eq!(boris.invoke(&accept)["ok"], false);
    assert_eq!(
        boris.invoke(&json!({"op":"conversation","peer":a.peer()}))["ok"],
        false
    );
}

#[test]
fn refresh_chain_keeps_a_live_session_only_until_verified_revocation() {
    let a = Device::new("alice", 31);
    let b = Device::new("boris", 41);
    let mut registry = Names::new(&a, &b);
    let Delivery { mut alice, mut boris, rows, .. } = first_delivery(&registry, &a, &b);
    boris.call(json!({"op":"resolve_request","peer":a.peer(),"handle":rows[0]["handle"],"decision":"accept"}));
    let chat = json!({"op":"conversation","peer":b.peer()});
    let handle = alice.call(chat.clone());
    let old = registry.snapshot();
    assert_eq!(alice.call(json!({"op":"refresh_chain","evidence":[],"snapshot":old})), true);

    registry.advance(vec![]);
    let wrong = json!({"op":"refresh_chain","evidence":&registry.evidence[3..],"snapshot":old});
    assert_eq!(alice.invoke(&wrong)["ok"], false);
    assert_eq!(alice.call(json!({"op":"chain_height"})), 3);
    assert_eq!(a.checkpoint.lock().unwrap().as_ref().unwrap()["height"], 3);
    assert_eq!(alice.call(chat.clone()), handle);

    let refresh = json!({"op":"refresh_chain","evidence":&registry.evidence[3..],"snapshot":registry.snapshot()});
    assert_eq!(alice.call(refresh.clone()), true);
    assert_eq!(boris.call(refresh), true);
    assert_eq!(alice.call(chat.clone()), handle);
    assert_eq!(a.checkpoint.lock().unwrap().as_ref().unwrap()["height"], 4);
    // No new installation, address hint or prekey exchange on either host.
    answer(&mut alice, &mut boris);

    let reg = registry.ledger.identity_registry().unwrap();
    let revoke = spider_chain::identity::device::revoke_device(
        reg, &a.id(), &public_key(&a.device), &a.controller, 10,
    ).unwrap();
    registry.advance(vec![revoke]);
    let refresh = json!({"op":"refresh_chain","evidence":&registry.evidence[4..],"snapshot":registry.snapshot()});
    assert_eq!(alice.call(refresh.clone()), false);
    assert_eq!(boris.call(refresh), false);
    assert_eq!(alice.invoke(&chat)["ok"], false);
    assert_eq!(boris.invoke(&json!({"op":"mailbox_wake"}))["ok"], false);
    assert_eq!(b.checkpoint.lock().unwrap().as_ref().unwrap()["height"], 5);
    assert_eq!(boris.call(json!({"op":"refresh_chain","evidence":[],"snapshot":registry.snapshot()})), false);
    boris.call(json!({"op":"install_local","identity":b.id(),"signed":b.signed(&registry)}));
    assert_eq!(boris.invoke(&json!({"op":"conversation","peer":a.peer()}))["ok"], false);
}

#[test]
fn checkpoint_refresh_drops_activity_and_requires_fresh_routes() {
    let a = Device::new("alice", 31);
    let b = Device::new("boris", 41);
    let mut registry = Names::new(&a, &b);
    let Delivery { mut alice, mut boris, rows, .. } = first_delivery(&registry, &a, &b);
    boris.call(json!({"op":"resolve_request","peer":a.peer(),"handle":rows[0]["handle"],"decision":"accept"}));
    let conversation = json!({"op":"conversation","peer":b.peer()});
    let handle = alice.call(conversation.clone());
    let history = json!({"op":"history_local","handle":handle,"limit":8});
    let committed = alice.wait(history.clone(), |p| p["items"][0]["status"] == "delivered");
    let activity = json!({"op":"peer_activity","peer":b.peer()});
    boris.call(json!({"op":"presence","peer":a.peer(),"online":true}));
    alice.wait(activity.clone(), |v| v["online"] == true);

    // A rejected snapshot must not publish its checkpoint, remove the
    // current proof, or change the local journal.
    let old_snapshot = registry.snapshot();
    registry.advance(vec![]);
    let evidence = &registry.evidence[3..];
    let invalid = json!({"op":"update_chain","evidence":evidence,"snapshot":old_snapshot});
    assert_eq!(alice.invoke(&invalid)["ok"], false);
    assert_eq!(alice.call(json!({"op":"chain_height"})), 3);
    assert_eq!(a.checkpoint.lock().unwrap().as_ref().unwrap()["height"], 3);
    assert_eq!(alice.call(conversation.clone()), handle);
    assert_eq!(alice.call(history.clone()), committed);

    // An intermediate head carries no verified identity snapshot yet.
    assert_eq!(alice.call(json!({"op":"follow_chain","evidence":evidence})), 4);
    let owner = json!({"op":"install_local","identity":a.id(),"signed":a.signed(&registry)});
    let send = json!({"op":"send","peer":b.peer(),"client_id":"fe".repeat(16),"text":"Подожди"});
    for denied in [&owner, &conversation, &activity, &send] {
        assert_eq!(alice.invoke(denied)["ok"], false, "stale {}", denied["op"]);
    }
    assert_eq!(alice.invoke(&json!({"op":"network_reconnected"}))["ok"], false);
    assert_eq!(alice.invoke(&json!({"op":"mailbox_wake"}))["ok"], false);
    alice.call(json!({"op":"update_chain","evidence":[],"snapshot":registry.snapshot()}));
    alice.call(owner);
    assert_eq!(alice.invoke(&send)["ok"], false, "local enrollment is insufficient");
    assert_eq!(alice.call(history.clone()), committed);

    alice.call(json!({"op":"install_peer","name":b.name,"identity":b.id(),"signed":b.signed(&registry)}));
    assert_eq!(alice.call(conversation), handle);
    assert_eq!(alice.call(activity), json!({"online":false,"typing":false}));
    assert_eq!(alice.call(history), committed);
    // Re-verification preserves the established session and allows the
    // same previously refused client command to commit exactly once.
    let sent = alice.call(send.clone());
    assert_eq!(sent["committed"], true);
    assert_eq!(alice.call(send), sent);
}

#[test]
fn device_revocation_stops_an_active_contact_and_its_local_sender() {
    revoke_active_contact(false);
}

#[test]
fn account_recovery_stops_an_active_contact_and_its_local_sender() {
    revoke_active_contact(true);
}

fn revoke_active_contact(recovery: bool) {
    let a = Device::new("alice", 31);
    let b = Device::new("boris", 41);
    let mut registry = Names::new(&a, &b);
    let Delivery { mut alice, mut boris, rows, receipt } = first_delivery(&registry, &a, &b);
    let handle = &rows[0]["handle"];
    boris.call(json!({"op":"resolve_request","peer":a.peer(),"handle":handle,"decision":"accept"}));
    let history = json!({"op":"history_local","handle":handle,"limit":8});
    let original = boris.call(history.clone());
    assert_eq!(original["items"][0]["id"], receipt["id"]);
    alice.wait(json!({"op":"history","peer":b.peer(),"limit":8}),
               |v| v["items"][0]["status"] == "delivered");

    let relay = Keypair::generate_ed25519().public().to_peer_id().to_string();
    let caps = spyder_communication::mailbox::Capabilities::generate().unwrap();
    let config = json!({"op":"configure_mailboxes","peer":a.peer(),"read":[],
        "write":[{"relay":relay,"mailbox":hex::encode(caps.id()),"write":hex::encode(*caps.write)}]});
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let hint = json!({"op":"mailbox_address","relay":relay,"address":tcp_hint(&listener)});
    boris.call(config.clone());
    boris.call(hint.clone());
    let old = a.signed(&registry);
    let current = registry.ledger.identity_registry().unwrap();
    let operation = if recovery {
        recover_all(current, &a.root, &sk(60), 10).unwrap()
    } else {
        spider_chain::identity::device::revoke_device(
            current, &a.id(), &public_key(&a.device), &a.controller, 10,
        ).unwrap()
    };
    registry.advance(vec![operation]);
    let update = json!({"op":"update_chain","evidence":&registry.evidence[3..],"snapshot":registry.snapshot()});
    boris.call(update.clone());
    boris.call(json!({"op":"install_local","identity":b.id(),"signed":b.signed(&registry)}));
    let install = json!({"op":"install_peer","name":a.name,"identity":a.id(),"signed":old});
    let reply = json!({"op":"send","peer":a.peer(),"text":"Уже здесь","client_id":"fb".repeat(16)});
    let denied = [
        install, reply, config, hint,
        json!({"op":"ensure_session","peer":a.peer(),"local_name":b.name}),
        json!({"op":"presence","peer":a.peer(),"online":true}),
        json!({"op":"typing","peer":a.peer(),"active":true}),
        json!({"op":"mark_read","peer":a.peer(),"id":receipt["id"]}),
        json!({"op":"peer_activity","peer":a.peer()}),
        json!({"op":"address","peer":a.peer(),"address":tcp_hint(&listener)}),
    ];
    for attempt in &denied {
        assert_eq!(boris.invoke(attempt)["ok"], false, "revoked peer {}", attempt["op"]);
    }
    assert_eq!(boris.call(history.clone()), original);

    // The same proof revokes the sender's own authorization even though
    // the old signed binding and active Signal session have not expired.
    alice.call(update);
    for attempt in [
        json!({"op":"install_local","identity":a.id(),"signed":old}),
        json!({"op":"network_reconnected"}),
        json!({"op":"mailbox_wake"}),
        json!({"op":"send","peer":b.peer(),"text":"Привет","client_id":"ab".repeat(16)}),
    ] {
        assert_eq!(alice.invoke(&attempt)["ok"], false, "revoked sender {}", attempt["op"]);
    }
    drop(boris);
    let mut reopened = Host::open(&registry, &b);
    assert_eq!(reopened.call(history), original);
    for attempt in &denied {
        assert_eq!(reopened.invoke(attempt)["ok"], false, "reopened {}", attempt["op"]);
    }
}

#[test]
fn replying_from_a_known_chat_clears_the_request_without_a_second_decision() {
    let a = Device::new("alice", 31);
    let b = Device::new("boris", 41);
    let registry = Names::new(&a, &b);
    let Delivery {
        mut alice,
        mut boris,
        rows,
        ..
    } = first_delivery(&registry, &a, &b);
    assert_eq!(
        boris.call(json!({"op":"message_requests","known":[a.id()]})),
        json!([])
    );
    answer(&mut alice, &mut boris);
    assert_eq!(boris.call(json!({"op":"message_requests"})), json!([]));
    let stale = json!({"op":"resolve_request","peer":a.peer(),"handle":rows[0]["handle"],"decision":"block"});
    assert_eq!(boris.invoke(&stale)["ok"], false);
    drop(boris);
    let mut reopened = Host::open(&registry, &b);
    assert_eq!(reopened.call(json!({"op":"message_requests"})), json!([]));
}

#[test]
fn inbox_stamps_are_local_and_follow_visible_journal_changes() {
    let a = Device::new("alice", 51);
    let b = Device::new("boris", 61);
    let registry = Names::new(&a, &b);
    let Delivery { mut alice, mut boris, rows, receipt } = first_delivery(&registry, &a, &b);
    let handle = &rows[0]["handle"];
    let target = json!({"peer":a.peer(), "handle":handle});
    let stamps = json!({"op":"inbox_stamps","targets":[target]});
    let first = boris.call(stamps.clone());
    assert_eq!(first[0]["handle"], *handle);
    assert_eq!(first[0].as_object().unwrap().len(), 5);
    let before = first[0]["version"].as_u64().unwrap();
    assert!(before > 0);
    assert_eq!(boris.call(stamps.clone()), first);
    for targets in [
        json!([target,target]),
        json!([{"peer":a.peer(),"handle":"f".repeat(64)}]),
        json!([{"peer":a.peer(),"handle":handle,"read":true}]),
        json!(vec![target.clone(); 129]),
    ] {
        assert_eq!(boris.invoke(&json!({"op":"inbox_stamps","targets":targets}))["ok"], false);
    }
    let local = json!({"op":"history_local","handle":handle,"limit":1});
    assert_eq!(boris.call(local.clone())["items"][0]["local_read"], false);
    boris.call(json!({"op":"change_local_chat","handle":handle,"change":{"kind":"draft","text":"draft","reply":null}}));
    assert_eq!(boris.call(stamps.clone()), first);
    boris.call(json!({"op":"resolve_request","peer":a.peer(),"handle":handle,"decision":"accept"}));
    boris.call(json!({"op":"mark_read","peer":a.peer(),"id":receipt["id"]}));
    let read = boris.call(stamps.clone())[0]["version"].as_u64().unwrap();
    assert!(read > before);
    assert_eq!(boris.call(local.clone())["items"][0]["local_read"], true);
    boris.call(json!({"op":"hide_message","handle":handle,"id":receipt["id"]}));
    let hidden = boris.call(stamps.clone())[0]["version"].as_u64().unwrap();
    assert!(hidden > read);
    assert_eq!(boris.call(local)["items"], json!([]));
    answer(&mut alice, &mut boris);
    assert!(boris.call(stamps)[0]["version"].as_u64().unwrap() > hidden);
}

#[test]
fn offline_commit_reopens_and_redials_after_a_failed_endpoint_once() {
    let a = Device::new("alice", 51);
    let b = Device::new("boris", 61);
    let registry = Names::new(&a, &b);
    let Delivery { mut alice, boris, rows, .. } = first_delivery(&registry, &a, &b);
    let outgoing = json!({"op":"history","peer":b.peer(),"limit":8});
    alice.wait(outgoing.clone(), |p| p["items"][0]["status"] == "delivered");
    drop(boris);
    drop(alice);

    // Sender offline, with no address hints. Persist a new message after
    // restoring an existing Signal session. Then stop both OS threads.
    let install = json!({"op":"install_peer","name":b.name,"identity":b.id(),"signed":b.signed(&registry)});
    let send = json!({"op":"send","peer":b.peer(),"text":"Когда вернёшься","client_id":"ab".repeat(16)});
    let mut alice = Host::open(&registry, &a);
    alice.call(install.clone());
    let committed = alice.call(send.clone());
    assert_eq!(committed["committed"], true);
    assert_eq!(alice.call(outgoing.clone())["items"][0]["status"], "queued");
    drop(alice);

    // A single address hint supplied before a refused TCP dial. libp2p
    // evicts it on failure. Do not install or supply the address again.
    let mut alice = Host::open(&registry, &a);
    alice.call(install);
    let port = std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
    let address = format!("/ip4/127.0.0.1/tcp/{port}");
    alice.call(json!({"op":"address","peer":b.peer(),"address":address}));
    let before = alice.call(json!({"op":"changes"})).as_u64().unwrap();
    assert_eq!(alice.call(send.clone()), committed);
    alice.wait(json!({"op":"changes"}), |v| v.as_u64().unwrap() >= before+2);
    assert_eq!(alice.call(outgoing.clone())["items"][0]["status"], "queued");

    let mut boris = Host::open(&registry, &b);
    boris.call(json!({"op":"listen","address":address}));
    let wake = json!({"op":"network_reconnected"});
    assert_eq!(alice.invoke(&json!({"op":"network_reconnected","peer":b.peer()}))["ok"],false);
    for _ in 0..12 { assert_eq!(alice.call(wake.clone()), Value::Null); }
    let incoming = json!({"op":"history_local","handle":rows[0]["handle"],"limit":8});
    let page = boris.wait(incoming.clone(), |p| p["items"].as_array().unwrap().len() >= 2);
    assert_eq!(page["items"].as_array().unwrap().len(),2);
    assert_eq!(page["items"][0]["id"],committed["id"]);
    assert_eq!(page["items"][0]["local_read"],false);
    alice.wait(outgoing.clone(), |p| p["items"][0]["status"] == "delivered");
    assert_eq!(alice.call(send),committed);
    boris.call(json!({"op":"mark_read","peer":a.peer(),"id":committed["id"]}));
    let page=alice.wait(outgoing, |p| p["items"][0]["status"] == "read");
    assert_eq!(page["items"].as_array().unwrap().len(),2);
    assert_eq!(boris.call(incoming)["items"].as_array().unwrap().len(),2);
}

fn tcp_hint(listener: &TcpListener) -> String {
    format!("/ip4/127.0.0.1/tcp/{}", listener.local_addr().unwrap().port())
}

#[test]
fn prekey_uses_second_hint_while_first_tcp_handshake_is_stalled() {
    stalled_prekey(false);
}

#[test]
fn new_hint_supersedes_a_stalled_prekey_without_rejecting_the_user() {
    stalled_prekey(true);
}

fn stalled_prekey(late: bool) {
    let a = Device::new("alice", 51);
    let b = Device::new("boris", 61);
    let registry = Names::new(&a, &b);
    let mut alice = Host::open(&registry, &a);
    let mut boris = Host::open(&registry, &b);
    let peer = alice.call(
        json!({"op":"install_peer","name":b.name,"identity":b.id(),"signed":b.signed(&registry)}),
    );
    // Keep both hints on TCP so transport preferences cannot skip the first.
    // The kernel completes its TCP handshake, but nobody speaks libp2p there.
    let stalled = TcpListener::bind("127.0.0.1:0").unwrap();
    stalled.set_nonblocking(true).unwrap();
    let live = tcp_hint(&TcpListener::bind("127.0.0.1:0").unwrap());
    boris.call(json!({"op":"listen","address":live}));
    alice.call(json!({"op":"address","peer":peer,"address":tcp_hint(&stalled)}));
    let started = Instant::now();
    let _old = if late {
        assert_eq!(alice.call(json!({"op":"ensure_session","peer":peer,"local_name":a.name})), "pending");
        Some(loop {
            if let Ok((connection, _)) = stalled.accept() { break connection; }
            assert!(started.elapsed() < Duration::from_secs(4));
            thread::sleep(Duration::from_millis(5));
        })
    } else { None };
    alice.call(json!({"op":"address","peer":peer,"address":live}));
    alice.wait(
        json!({"op":"ensure_session","peer":peer,"local_name":a.name}),
        |state| {
            // Polling a pending request never starts a second one. A rejected
            // result would allow the next poll to retry, so fail immediately.
            assert!(state == "pending" || state == "ready", "{state}");
            state == "ready"
        },
    );
    let elapsed = started.elapsed();
    eprintln!("loopback prekey with stalled first TCP hint: {elapsed:?}");
    assert!(elapsed < Duration::from_secs(6), "waited for the stale dial: {elapsed:?}");
    if !late { stalled.accept().expect("the stalled hint was never dialed"); }
    assert_eq!(boris.call(json!({"op":"message_requests"})), json!([]));
}

#[derive(Clone, Copy, Debug)]
enum DirectHint {
    Absent,
    Locked,
    Refused,
    Stalled,
    SilentStream,
    BlockDuringStream,
    AcceptedStream,
}

#[tokio::test(flavor="multi_thread",worker_threads=2)]
async fn mailbox_wake_fetches_committed_ciphertext_without_faking_a_receipt() {
    mailbox_roundtrip(DirectHint::Absent).await;
}

#[tokio::test(flavor="multi_thread",worker_threads=2)]
async fn sealed_mailbox_delivers_after_receiver_shutdown_without_a_second_hint() {
    mailbox_roundtrip(DirectHint::Locked).await;
}

#[tokio::test(flavor="multi_thread",worker_threads=2)]
async fn mailbox_falls_back_after_a_refused_tcp_dial() {
    mailbox_roundtrip(DirectHint::Refused).await;
}

#[tokio::test(flavor="multi_thread",worker_threads=2)]
async fn mailbox_stores_before_a_stalled_tcp_handshake_times_out() {
    mailbox_roundtrip(DirectHint::Stalled).await;
}

#[tokio::test(flavor="multi_thread",worker_threads=2)]
async fn silent_live_stream_falls_back_with_identical_ciphertext() {
    mailbox_roundtrip(DirectHint::SilentStream).await;
}

#[tokio::test(flavor="multi_thread",worker_threads=2)]
async fn blocking_during_live_stream_prevents_mailbox_copy() {
    mailbox_roundtrip(DirectHint::BlockDuringStream).await;
}

#[tokio::test(flavor="multi_thread",worker_threads=2)]
async fn accepted_live_stream_cancels_mailbox_without_faking_delivery() {
    mailbox_roundtrip(DirectHint::AcceptedStream).await;
}

async fn mailbox_roundtrip(hint: DirectHint) {
    use futures::StreamExt;
    use libp2p::{
        request_response::{Event, Message, ProtocolSupport},
        swarm::SwarmEvent, SwarmBuilder,
    };
    use spyder_communication::{
        mailbox::{self, Capabilities, MailboxStore, Response},
        mailbox_transport,
    };

    // A real loopback node and two native hosts. Only this trusted test
    // operator provisions the directional capabilities.
    let mut node = SwarmBuilder::with_new_identity()
        .with_tokio()
        .with_quic()
        .with_behaviour(|_| mailbox_transport::behaviour(ProtocolSupport::Inbound))
        .unwrap()
        .build();
    let relay = node.local_peer_id().to_string();
    node.listen_on("/ip4/127.0.0.1/udp/0/quic-v1".parse().unwrap()).unwrap();
    let address = tokio::time::timeout(Duration::from_secs(5),async {
        loop {
            if let SwarmEvent::NewListenAddr { address, .. } = node.select_next_some().await {
                break format!("{address}/p2p/{relay}");
            }
        }
    }).await.unwrap();
    let mut store = MailboxStore::open(std::path::Path::new(":memory:"), &[9;32]).unwrap();
    let caps = Capabilities::generate().unwrap();
    store.register_batch_local(&[(*caps.read,mailbox::write_hash(&caps.write))], &[9;32],100).unwrap();
    let (events, rx) = std::sync::mpsc::channel();
    let (stored, packets) = std::sync::mpsc::channel();
    let service = tokio::spawn(async move {
        while let Some(event) = node.next().await {
            if let SwarmEvent::Behaviour(Event::Message {
                message: Message::Request { request, channel, .. }, ..
            }) = event {
                let response = store.handle_network(request, 101).unwrap();
                let stage = match &response {
                    Response::Stored{packet} => { stored.send(*packet).unwrap(); "stored" },
                    Response::Packets{items} if items.is_empty() => "empty",
                    Response::Packets{items} if items.len()==1 => "fetched",
                    Response::Deleted => "deleted",
                    _ => panic!("unexpected mailbox response")
                };
                node.behaviour_mut().send_response(channel,response).unwrap();
                if events.send((stage, Instant::now())).is_err() { break; }
            }
        }
    });
    let next = || rx.recv_timeout(Duration::from_secs(12)).unwrap().0;

    let a = Device::new("alice", 51);
    let b = Device::new("boris", 61);
    let registry = Names::new(&a, &b);
    let Delivery { mut alice, boris, rows, .. } = first_delivery(&registry, &a, &b);
    let outgoing = json!({"op":"history","peer":b.peer(),"limit":8});
    alice.wait(outgoing.clone(), |p| p["items"][0]["status"] == "delivered");
    drop(alice);
    drop(boris);

    // After restart neither side has a live route to the other. The
    // receiver's first mailbox poll sees nothing and enters the idle delay.
    let mut boris = Host::open(&registry,&b);
    let routes = json!([{"relay":relay,"address":address}]);
    boris.call(json!({"op":"import_mailbox_plan","plan":{
        "owner":b.peer(),"peer":a.peer(),"addresses":routes,
        "read":[{"relay":relay,"read":hex::encode(*caps.read)}],"write":[]
    }}));
    assert_eq!(next(),"empty");
    // During lock the recipient host and keys are entirely out of service.
    let parked = if matches!(hint, DirectHint::Locked) { drop(boris); None } else { Some(boris) };
    let mut alice = Host::open(&registry,&a);
    alice.call(json!({"op":"install_peer","name":b.name,"identity":b.id(),"signed":b.signed(&registry)}));
    alice.call(json!({"op":"import_mailbox_plan","plan":{
        "owner":a.peer(),"peer":b.peer(),"addresses":routes,"read":[],
        "write":[{"relay":relay,"mailbox":hex::encode(caps.id()),"write":hex::encode(*caps.write)}]
    }}));
    let mut stream = None;
    let stalled = match hint {
        DirectHint::SilentStream | DirectHint::BlockDuringStream | DirectHint::AcceptedStream => {
            // This local node owns B's test transport key only. Keep the
            // authenticated stream open without running the recipient journal.
            let mut direct = spyder_communication::transport::build(b.transport.clone()).unwrap();
            direct.listen_on("/ip4/127.0.0.1/udp/0/quic-v1".parse().unwrap()).unwrap();
            let address = tokio::time::timeout(Duration::from_secs(4), async {
                loop {
                    if let SwarmEvent::NewListenAddr { address, .. } = direct.select_next_some().await {
                        break address.to_string();
                    }
                }
            }).await.unwrap();
            alice.call(json!({"op":"address","peer":b.peer(),"address":address}));
            stream = Some(direct);
            None
        }
        DirectHint::Absent | DirectHint::Locked => None,
        DirectHint::Refused | DirectHint::Stalled => {
            let listener = TcpListener::bind("127.0.0.1:0").unwrap();
            listener.set_nonblocking(true).unwrap();
            let address = tcp_hint(&listener);
            // Drop the bound socket before advertising a refused endpoint,
            // or retain the listener without completing protocol negotiation.
            let retained = matches!(hint, DirectHint::Stalled).then_some(listener);
            alice.call(json!({"op":"address","peer":b.peer(),"address":address}));
            retained
        }
    };
    let send = json!({"op":"send","peer":b.peer(),"text":"offline relay","client_id":"ee".repeat(16)});
    // Bound the first send through the operator's actual store transaction.
    // The stalled case must finish well before the 10s transport timeout.
    let limit = Duration::from_secs(if stalled.is_some() { 6 } else { 4 });
    let started = Instant::now();
    let committed = alice.call(send);
    assert_eq!(committed["committed"], true);
    let mut held = None;
    if let Some(direct) = stream.as_mut() {
        use spyder_communication::{transport::BehaviourEvent, wire::TransportAck};
        let (channel, frame) = tokio::time::timeout(Duration::from_secs(4), async {
            loop {
                if let SwarmEvent::Behaviour(BehaviourEvent::Messages(Event::Message {
                    peer, message: Message::Request { request, channel, .. }, ..
                })) = direct.select_next_some().await {
                    assert_eq!(peer.to_string(), a.peer());
                    break (channel, request);
                }
            }
        }).await.unwrap();
        if matches!(hint, DirectHint::AcceptedStream) {
            direct.behaviour_mut().messages.send_response(channel, TransportAck {
                accepted_for_processing: true,
            }).unwrap();
            tokio::time::timeout(Duration::from_secs(4), async {
                while !matches!(direct.select_next_some().await,
                    SwarmEvent::Behaviour(BehaviourEvent::Messages(Event::ResponseSent { .. }))) {}
            }).await.unwrap();
            alice.wait(outgoing.clone(), |page| page["items"][0]["status"] == "sent");
        } else {
            held = Some((channel, mailbox::packet_id(&caps.id(), &frame)));
        }
        if matches!(hint, DirectHint::BlockDuringStream) {
            let handle = alice.call(json!({"op":"conversation","peer":b.peer()}));
            let state = alice.call(json!({"op":"change_local_chat","handle":handle,
                "change":{"kind":"block_contact","value":true}}));
            assert_eq!(state["privacy"]["blocked"], true);
        }
        if !matches!(hint, DirectHint::SilentStream) {
            // Longer than the 750 ms live grace period. A receipt from this
            // stand-in must never mark the event delivered or read.
            assert!(matches!(rx.recv_timeout(Duration::from_millis(1300)), Err(mpsc::RecvTimeoutError::Timeout)));
            let expected = if held.is_some() { "queued" } else { "sent" };
            assert_eq!(alice.call(outgoing)["items"][0]["status"], expected);
            service.abort();
            return;
        }
    }
    let (stage, stored_at) = rx.recv_timeout(limit.saturating_sub(started.elapsed()))
        .unwrap_or_else(|error| panic!("{hint:?}: no mailbox store within {limit:?}: {error}"));
    assert_eq!(stage, "stored");
    if let Some((_, expected)) = &held {
        assert_eq!(packets.try_recv().unwrap(), *expected, "different ciphertext stored");
    }
    let elapsed = stored_at.duration_since(started);
    eprintln!("loopback send to mailbox store with {hint:?} direct hint: {elapsed:?}");
    assert!(elapsed < limit, "{hint:?}: mailbox fallback took {elapsed:?}");
    let _connection = stalled.as_ref().map(|listener| {
        let (stream, _) = listener.accept().expect("sender skipped the stalled TCP route");
        stream.set_nonblocking(false).unwrap();
        stream.set_read_timeout(Some(Duration::from_secs(1))).unwrap();
        let mut first_byte = [0u8; 1];
        assert_eq!(stream.peek(&mut first_byte).unwrap(), 1, "missing handshake bytes");
        stream
    });
    let sender_history=alice.call(outgoing.clone());
    assert_eq!(sender_history["items"][0]["id"],committed["id"]);
    assert_eq!(sender_history["items"][0]["status"],"queued");
    drop(alice);

    let incoming = json!({"op":"history_local","handle":rows[0]["handle"],"limit":8});
    let mut boris = match parked {
        Some(mut host) => {
            assert_eq!(host.call(incoming.clone())["items"].as_array().unwrap().len(),1);
            if matches!(hint, DirectHint::Absent) {
                assert_eq!(host.invoke(&json!({"op":"mailbox_wake","peer":a.peer()}))["ok"], false);
                assert_eq!(host.call(json!({"op":"mailbox_wake"})), Value::Null);
            } else { host.call(json!({"op":"network_reconnected"})); }
            host
        }
        None => Host::open(&registry, &b),
    };
    assert_eq!(next(),"fetched");
    assert_eq!(next(),"deleted");
    let received=boris.call(incoming.clone());
    assert_eq!(received["items"][0]["id"],committed["id"]);
    assert_eq!(received["items"][0]["text"],"offline relay");
    assert_eq!(received["items"][0]["local_read"],false);
    assert_eq!(received["items"].as_array().unwrap().len(),2);
    drop(boris);

    // The sealed route must survive a receiver restart. No packet remains.
    let mut boris = Host::open(&registry,&b);
    assert_eq!(boris.call(incoming),received);
    assert_eq!(next(),"empty");

    // Only the authentic recipient can advance the sender's status. A live
    // retry of the same committed frame must not append a second copy.
    let listen = boris.listen();
    let mut alice = Host::open(&registry,&a);
    alice.call(json!({"op":"install_peer","name":b.name,"identity":b.id(),"signed":b.signed(&registry)}));
    alice.call(json!({"op":"address","peer":b.peer(),"address":listen}));
    alice.call(json!({"op":"network_reconnected"}));
    alice.wait(outgoing, |page| page["items"][0]["status"] == "delivered");
    let page=boris.call(json!({"op":"history_local","handle":rows[0]["handle"],"limit":8}));
    assert_eq!(page["items"].as_array().unwrap().len(),2);
    service.abort();
}

#[test]
fn offline_burst_recovers_across_two_restarts_without_dupes() {
    let a = Device::new("alice", 51);
    let b = Device::new("boris", 61);
    let registry = Names::new(&a, &b);
    let Delivery { mut alice, boris, rows, .. } = first_delivery(&registry, &a, &b);
    let outgoing = json!({"op":"history","peer":b.peer(),"limit":32});
    alice.wait(outgoing.clone(), |p| p["items"][0]["status"] == "delivered");
    drop(boris);
    drop(alice);

    let install = json!({"op":"install_peer","name":b.name,"identity":b.id(),"signed":b.signed(&registry)});
    let mut ids = std::collections::BTreeSet::new();
    let mut commands = Vec::new();
    let mut alice = Host::open(&registry,&a);
    alice.call(install.clone());
    // Four full direct windows, no live endpoint and no mailbox address.
    for index in 0..16 {
        let command = json!({"op":"send","peer":b.peer(),"text":format!("burst-{index}"),
                             "client_id":format!("{:032x}",index+100)});
        let result = alice.call(command.clone());
        assert!(ids.insert(result["id"].as_str().unwrap().to_owned()));
        commands.push((command, result));
    }
    drop(alice);
    let mut alice = Host::open(&registry,&a);
    alice.call(install.clone());
    for (command, result) in commands {
        assert_eq!(alice.call(command), result);
    }
    drop(alice);

    let mut boris = Host::open(&registry,&b);
    let address = boris.listen();
    let mut alice = Host::open(&registry,&a);
    alice.call(install);
    alice.call(json!({"op":"address","peer":b.peer(),"address":address}));
    alice.call(json!({"op":"network_reconnected"}));
    alice.wait(outgoing, |page| {
        let messages = page["items"].as_array().unwrap();
        messages.len() == 17 && messages.iter().all(|m| m["status"] == "delivered")
    });
    drop(alice);
    drop(boris);
    let mut boris = Host::open(&registry,&b);
    let page = boris.call(json!({"op":"history_local","handle":rows[0]["handle"],"limit":32}));
    let messages = page["items"].as_array().unwrap();
    assert_eq!(messages.len(),17);
    for item in messages.iter().filter(|m| m["text"] != "Привет!") {
        assert!(ids.remove(item["id"].as_str().unwrap()));
        assert_eq!(item["local_read"], false);
    }
    assert!(ids.is_empty());
}

/// A renewal signed by the enrolled device is accepted with new timestamps.
/// A different transport or Signal identity requires an explicit recovery.
/// A rejected candidate must not poison the original contact or session.
#[test]
fn signed_contact_changes_do_not_silently_rebind_after_restart() {
    let a = Device::new("alice", 51);
    let b = Device::new("boris", 61);
    let replacement = Device::new("boris", 61);
    let registry = Names::new(&a, &b);
    let Delivery { mut alice, boris, .. } = first_delivery(&registry, &a, &b);
    let handle = alice.call(json!({"op":"conversation","peer":b.peer()}));
    let local = json!({"op":"history_local","handle":handle,"limit":8});
    let history = alice.wait(local.clone(), |page| page["items"][0]["status"] == "delivered");
    drop(boris);
    drop(alice);

    let install = |mut signed: SignedBinding| {
        signed.signature = hex::encode(b.device.sign(&signed.binding.signing_bytes().unwrap()).to_bytes());
        json!({"op":"install_peer","name":b.name,"identity":b.id(),"signed":signed})
    };
    let mut transport = b.signed(&registry);
    transport.binding.transport_public_key = replacement.signed(&registry).binding.transport_public_key;
    let mut signal = b.signed(&registry);
    signal.binding.signal_identity = replacement.signed(&registry).binding.signal_identity;
    let mut renewal = b.signed(&registry);
    renewal.binding.issued_ms += 1;
    renewal.binding.expires_ms += 1;
    let renew = install(renewal);
    let changed = [install(transport), install(signal), install(replacement.signed(&registry))];
    for _ in 0..2 {
        let mut host = Host::open(&registry, &a);
        for candidate in &changed {
            assert_eq!(host.invoke(candidate)["ok"], false);
        }
        assert_eq!(host.invoke(&json!({"op":"conversation","peer":replacement.peer()}))["ok"], false);
        assert_eq!(host.call(local.clone()), history);
        assert_eq!(host.call(renew.clone()), b.peer());
        assert_eq!(host.call(json!({"op":"conversation","peer":b.peer()})), handle);
        assert_eq!(host.call(json!({"op":"ensure_session","peer":b.peer(),"local_name":a.name})), "ready");
    }
}

#[test]
fn journal_refuses_other_transport_or_storage_key_before_serving_local_history() {
    use spyder_communication::native_host::spyder_comm_host_open_v1;
    let a = Device::new("alice", 51);
    let b = Device::new("boris", 61);
    let registry = Names::new(&a, &b);
    let mut host = Host::open(&registry, &a);
    host.call(json!({"op":"install_peer","name":b.name,"identity":b.id(),"signed":b.signed(&registry)}));
    let handle = host.call(json!({"op":"conversation","peer":b.peer()}));
    host.call(json!({"op":"change_local_chat","handle":handle,"change":{"kind":"pin","value":true}}));
    drop(host);

    let cfg = serde_json::to_vec(&json!({
        "anchor":anchor(&registry.set),"validators":registry.set,
        "checkpoint":a.checkpoint.lock().unwrap().clone(),
        "database":registry.dir.0.join("alice.sqlite"),
        "max_age_ms":300000,"max_future_ms":1000,"min_height":0
    })).unwrap();
    for (storage, transport) in [(&b.database_key, &a.transport), (&a.database_key, &b.transport)] {
        let raw = transport.to_protobuf_encoding().unwrap();
        let result = unsafe {
            spyder_comm_host_open_v1(cfg.as_ptr(), cfg.len(), storage.as_ptr(), raw.as_ptr(), raw.len(),
                Some(persist), std::ptr::from_ref(&a.checkpoint).cast_mut().cast())
        };
        if !result.is_null() { unsafe { spyder_comm_host_close_v1(result) }; }
        assert!(result.is_null());
    }
    let mut restored = Host::open(&registry, &a);
    assert_eq!(restored.call(json!({"op":"local_chat_state","handle":handle}))["pinned"], true);
}

#[path = "load_validation.rs"]
mod load_validation;
