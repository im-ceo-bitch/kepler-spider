//! Local two-host regression. No synthetic transport, external peers or wall-clock
//! subtraction. The clock starts immediately before invoking the native send.
//! Receiver time includes event notification, history read and JSON decoding.
//! A single warm-up conversation and a warm reconnect are excluded.
use super::*;
use std::collections::{BTreeMap, BTreeSet};

const WINDOW: usize = 8;
const WAIT: Duration = Duration::from_secs(20);

fn samples(mut values: Vec<Duration>) -> Value {
    values.sort_unstable();
    let at = |p: usize| {
        let rank = (values.len() * p).div_ceil(100);
        values[rank - 1].as_micros() as u64
    };
    json!({"count": values.len(), "p50_us": at(50), "p95_us": at(95), "max_us": at(100)})
}

#[derive(Default)]
struct Timings {
    submit: Vec<Duration>,
    received: Vec<Duration>,
}

impl Timings {
    fn summary(self) -> Value {
        json!({"submit": samples(self.submit), "receiver_observed": samples(self.received)})
    }
}

struct Message {
    command: Value,
    id: String,
    started: Instant,
    submit: Duration,
}

impl Message {
    fn send(sender: &mut Host<'_>, peer: &str, sequence: usize) -> Self {
        let command = json!({"op":"send", "peer":peer,
            "client_id":format!("{:032x}", sequence + 1000),
            "text":format!("Тест доставки {sequence:04} · Spyder 🕷")});
        let request = command.clone();
        let started = Instant::now();
        let receipt = sender.call(request);
        let submit = started.elapsed();
        assert_eq!(receipt["committed"], true);
        let id = receipt["id"].as_str().unwrap().to_owned();
        assert!(!id.is_empty());
        Self {
            command,
            id,
            started,
            submit,
        }
    }

    fn retry(&self, sender: &mut Host<'_>) {
        let reply = sender.call(self.command.clone());
        assert!(
            reply["committed"] == true && reply["id"] == self.id,
            "idempotency mismatch"
        );
    }
}

fn await_receipts(sender: &mut Host<'_>, handle: &Value, batch: &[Message]) {
    let deadline = Instant::now() + WAIT;
    let command = json!({"op":"history_local","handle":handle,"limit":batch.len()});
    loop {
        let page = sender.call(command.clone());
        let rows = page["items"].as_array().unwrap();
        if batch.iter().all(|msg| {
            rows.iter().any(|row| {
                row["id"] == msg.id && row["outgoing"] == true && row["status"] == "delivered"
            })
        }) {
            return;
        }
        assert!(Instant::now() < deadline, "delivery receipt deadline");
        let _ = sender.changes.recv_timeout(Duration::from_millis(100));
    }
}

/// Read only the visible window per invalidation. Coalesced notifications are
/// supported. A second independent full pagination follows both restarts.
fn observe(
    mut receiver: Host<'_>,
    handle: &Value,
    initial_id: &str,
    serial: usize,
    tx: mpsc::Sender<(String, Instant)>,
    stop: mpsc::Receiver<()>,
) {
    let mut known = BTreeSet::from([initial_id.to_owned()]);
    while matches!(stop.try_recv(), Err(mpsc::TryRecvError::Empty)) {
        match receiver.changes.recv_timeout(Duration::from_millis(100)) {
            Ok(_) => (),
            Err(mpsc::RecvTimeoutError::Timeout) => continue,
            Err(_) => panic!("receiver subscription terminated"),
        }
        let limit = if known.len() < serial + 2 { 1 } else { WINDOW };
        let page = receiver.call(json!({"op":"history_local","handle":handle,"limit":limit}));
        let observed_at = Instant::now();
        for row in page["items"].as_array().unwrap() {
            let id = row["id"].as_str().unwrap();
            if known.insert(id.to_owned()) && tx.send((id.to_owned(), observed_at)).is_err() {
                return;
            }
        }
    }
}

fn history(host: &mut Host<'_>, handle: &Value, expected: usize) -> Vec<Value> {
    let mut rows = Vec::new();
    let mut cursor = None;
    // Bound the number of pages even if a regression corrupts pagination.
    for _ in 0..=(expected + 2).div_ceil(32) {
        let page =
            host.call(json!({"op":"history_local","handle":handle,"limit":32,"before":cursor}));
        rows.extend(page["items"].as_array().unwrap().iter().cloned());
        if page["next"].is_null() {
            return rows;
        }
        let next = page["next"].as_u64().unwrap();
        assert!(next > 0 && cursor.is_none_or(|last| next < last));
        cursor = Some(next);
    }
    panic!("history exceeded expected page count");
}

#[derive(Default)]
struct Audit {
    ids: BTreeSet<String>,
    duplicates: usize,
    corrupt: usize,
    unexpected: usize,
}

fn audit(rows: &[Value], messages: &[Message], warm: &[String], outgoing: bool) -> Audit {
    let mut audit = Audit::default();
    let expected: BTreeMap<_, _> = messages
        .iter()
        .map(|msg| (msg.id.as_str(), &msg.command["text"]))
        .collect();
    assert_eq!(
        expected.len(),
        messages.len(),
        "distinct clients shared an event"
    );
    let mut seen = BTreeSet::new();
    for row in rows {
        let id = row["id"].as_str().unwrap();
        if !seen.insert(id) {
            audit.duplicates += 1;
        }
        if warm.iter().any(|key| key == id) {
            continue;
        }
        let Some(text) = expected.get(id) else {
            audit.unexpected += 1;
            continue;
        };
        if &row["text"] != *text || row["outgoing"] != outgoing || row["local_read"] != false {
            audit.corrupt += 1;
        } else if !outgoing || row["status"] == "delivered" {
            audit.ids.insert(id.to_owned());
        }
    }
    assert!(
        warm.iter().all(|id| seen.contains(id.as_str())),
        "warm-up lost"
    );
    audit
}

#[test]
fn native_delivery_load() {
    let count = match std::env::var("SPYDER_LOAD_MESSAGES") {
        Ok(raw) => raw
            .parse::<usize>()
            .expect("expected integer message count"),
        Err(std::env::VarError::NotPresent) => 8,
        Err(_) => panic!("invalid message count"),
    };
    assert!(
        (8..=300).contains(&count),
        "SPYDER_LOAD_MESSAGES must be in 8..=300"
    );
    let serial = count / 2;
    let offline = count.min(WINDOW);
    let a = Device::new("alice", 51);
    let b = Device::new("boris", 61);
    let registry = Names::new(&a, &b);
    let deadline = Instant::now() + Duration::from_secs(220);
    let Delivery {
        mut alice,
        mut boris,
        rows,
        receipt,
    } = first_delivery(&registry, &a, &b);
    let incoming = &rows[0]["handle"];
    boris.call(
        json!({"op":"resolve_request", "peer":a.peer(), "handle":incoming, "decision":"accept"}),
    );
    let peer = b.peer();
    let outgoing = alice.call(json!({"op":"conversation","peer":peer}));
    alice.wait(
        json!({"op":"history_local","handle":outgoing,"limit":1}),
        |v| v["items"][0]["status"] == "delivered",
    );
    drop((alice, boris));

    let install =
        json!({"op":"install_peer","name":b.name,"identity":b.id(),"signed":b.signed(&registry)});
    let sender = || {
        let mut host = Host::open(&registry, &a);
        host.call(install.clone());
        host
    };
    // An accepted contact is no longer in the pending-request list. On a
    // cold start the app restores both verified directory bindings.
    let incoming_route =
        json!({"op":"install_peer","name":a.name,"identity":a.id(),"signed":a.signed(&registry)});
    let initial_id = receipt["id"].as_str().unwrap();
    let mut all = Vec::with_capacity(count + offline);
    let mut single = Timings::default();
    let mut burst = Timings::default();
    let mut retries = 0;
    let mut warm_ids = vec![initial_id.to_owned()];
    thread::scope(|scope| {
        let (address_tx, address_rx) = mpsc::channel();
        let (tx, rx) = mpsc::channel();
        let (stop, stopped) = mpsc::channel();
        let reg = &registry;
        let device = &b;
        let route = incoming_route.clone();
        scope.spawn(move || {
            let mut receiver = Host::open(reg, device);
            receiver.call(route);
            address_tx.send(receiver.listen()).unwrap();
            observe(receiver, incoming, initial_id, serial, tx, stopped);
        });
        let mut alice = sender();
        let address = address_rx.recv_timeout(WAIT).unwrap();
        alice.call(json!({"op":"address","peer":peer,"address":address}));
        let warm = Message::send(&mut alice, &peer, 0);
        assert!(rx.recv_timeout(WAIT).unwrap().0 == warm.id);
        await_receipts(&mut alice, &outgoing, std::slice::from_ref(&warm));
        warm_ids.push(warm.id);
        while all.len() < count {
            assert!(Instant::now() < deadline, "online run exceeded budget");
            let start = all.len();
            let sequential = start < serial;
            let width = if sequential {
                1
            } else {
                WINDOW.min(count - start)
            };
            for index in start..start + width {
                all.push(Message::send(&mut alice, &peer, index + 1));
            }
            let batch = &all[start..];
            batch[0].retry(&mut alice);
            retries += 1;
            let elapsed = if sequential { &mut single } else { &mut burst };
            let mut samples_seen = BTreeSet::new();
            for _ in 0..width {
                let (id, at) = rx
                    .recv_timeout(WAIT)
                    .expect("receiver notification deadline");
                let msg = batch
                    .iter()
                    .find(|m| m.id == id)
                    .expect("unexpected delivery");
                assert!(samples_seen.insert(id));
                elapsed.submit.push(msg.submit);
                elapsed
                    .received
                    .push(at.checked_duration_since(msg.started).unwrap());
            }
            await_receipts(&mut alice, &outgoing, batch);
        }
        stop.send(()).unwrap();
    });

    // No recipient or route. Commit new events with the first sender offline.
    let mut alice = sender();
    for index in count..count + offline {
        all.push(Message::send(&mut alice, &peer, index + 1));
    }
    let queued = alice.call(json!({"op":"history_local","handle":outgoing,"limit":offline}));
    assert_eq!(queued["items"].as_array().unwrap().len(), offline);
    assert!(queued["items"]
        .as_array()
        .unwrap()
        .iter()
        .all(|r| r["status"] == "queued"));
    drop(alice);

    // Reopen and replay both acknowledged and queued client IDs before
    // supplying an address. A duplicate must return the exact same event.
    let mut alice = sender();
    for msg in &all {
        assert!(Instant::now() < deadline, "restart run exceeded budget");
        msg.retry(&mut alice);
        retries += 1;
    }
    let mut boris = Host::open(&registry, &b);
    boris.call(incoming_route);
    let address = boris.listen();
    let reconnect = Instant::now();
    alice.call(json!({"op":"address","peer":peer,"address":address}));
    alice.call(json!({"op":"network_reconnected"}));
    await_receipts(&mut alice, &outgoing, &all[count..]);
    let recovery_us = reconnect.elapsed().as_micros() as u64;
    drop((alice, boris));

    // Count durable rows in both reopened journals, without new live routes.
    let sent = audit(
        &history(&mut Host::open(&registry, &a), &outgoing, all.len()),
        &all,
        &warm_ids,
        true,
    );
    let received = audit(
        &history(&mut Host::open(&registry, &b), incoming, all.len()),
        &all,
        &warm_ids,
        false,
    );
    let lost = sent.ids.difference(&received.ids).count();
    let report = json!({
        "scope":"loopback_quic_signal_lab", "production_ready":false,
        "online":count, "offline_queued":offline, "warmup_excluded":warm_ids.len(),
        "burst_window":WINDOW, "committed":all.len(), "retries":retries,
        "acknowledged":sent.ids.len(), "received":received.ids.len(),
        "missing":all.len()-received.ids.len(), "missing_acknowledged":lost,
        "duplicates":received.duplicates, "sender_duplicates":sent.duplicates,
        "corrupt":sent.corrupt+received.corrupt, "unexpected":sent.unexpected+received.unexpected,
        "sequential":single.summary(), "burst":burst.summary(),
        "reconnect_to_all_offline_acks_us":recovery_us
    });
    println!("\nSPYDER_LOAD_V1 {report}");
    assert_eq!(sent.ids.len(), all.len());
    assert_eq!(received.ids.len(), all.len());
    assert_eq!(
        lost + sent.duplicates
            + received.duplicates
            + sent.corrupt
            + received.corrupt
            + sent.unexpected
            + received.unexpected,
        0
    );
    assert!(Instant::now() < deadline, "load exceeded total budget");
}
