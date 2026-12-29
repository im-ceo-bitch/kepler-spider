//! Real SQLite, deterministic time, synthetic HTTP responses. No APNs calls.
use super::{dispatch::Queue, *};
use std::cell::Cell;
use std::sync::Mutex;

fn fixture(count: u8) -> (Config, Connection, Connection) {
    let mut c = Config {
        environment: "sandbox".into(),
        topic: "com.spyder.wallet".into(),
        certificate: "/private/cert".into(),
        mailbox_db: "/private/mail".into(),
        state_db: "/private/state".into(),
        routes: vec![],
        subscriptions_db: None,
    };
    let mail = Connection::open_in_memory().unwrap();
    mail.execute_batch(
        "CREATE TABLE packets(mailbox BLOB,id BLOB,body BLOB,expires INTEGER,PRIMARY KEY(mailbox,id));
         CREATE TABLE mailboxes(id BLOB PRIMARY KEY,lease INTEGER);"
    ).unwrap();
    for i in 1..=count {
        let b = vec![i; 32];
        c.routes.push(Route {
            mailbox: hex::encode(&b),
            token: hex::encode(&b),
        });
        mail.execute("INSERT INTO mailboxes VALUES(?1,5000000)", [&b])
            .unwrap();
        mail.execute("INSERT INTO packets VALUES(?1,?1,X'01',3000000)", [&b])
            .unwrap();
    }
    let state = Connection::open_in_memory().unwrap();
    state.execute_batch(SCHEMA).unwrap();
    (c, mail, state)
}

fn count(db: &Connection, table: &str) -> i64 {
    db.query_row(&format!("SELECT COUNT(*) FROM {table}"), [], |r| r.get(0))
        .unwrap()
}

#[test]
fn http_status_and_transport_policy() {
    assert_eq!(Outcome::parse(b"\n200 2").unwrap(), Outcome::Accepted);
    assert_eq!(
        Outcome::parse(b"{\"reason\":\"Unregistered\"}\n410 2.0").unwrap(),
        Outcome::Unregistered
    );
    assert_eq!(
        Outcome::parse(b"{\"reason\":\"BadDeviceToken\"}\n400 2").unwrap(),
        Outcome::NeedsCorrection
    );
    assert_eq!(
        Outcome::parse(b"{\"reason\":\"IdleTimeout\"}\n400 2").unwrap(),
        Outcome::Retry(COOLDOWN)
    );
    assert_eq!(Outcome::parse(b"\n503 2").unwrap(), Outcome::Retry(900_000));
    assert_eq!(Outcome::parse(b"\n429 2").unwrap(), Outcome::Retry(120_000));
    assert!(Outcome::parse(b"\n200 1.1").is_err());
    assert!(Outcome::parse(b"\n200").is_err());
}

#[test]
fn retries_do_not_ack_and_accepted_bursts_do_not_repeat_after_restart() {
    let (mut c, mail, mut state) = fixture(2);
    c.routes[1].token = c.routes[0].token.clone();
    let attempts = Mutex::new(Vec::new());
    let mut queue = Queue::default();
    let mut pass = |q: &mut Queue, t, status| {
        q.poll(
            &c,
            &mail,
            &mut state,
            None,
            false,
            || Ok(t),
            |_, expiry| {
                attempts.lock().unwrap().push(expiry);
                status
            },
        )
        .unwrap();
        count(&state, "seen")
    };
    assert_eq!(pass(&mut queue, 1000, Outcome::Retry(900_000)), 0);
    assert_eq!(pass(&mut Queue::default(), 900_999, Outcome::Accepted), 0);
    assert_eq!(pass(&mut queue, 901_000, Outcome::Accepted), 2);
    assert_eq!(pass(&mut Queue::default(), 1_100_000, Outcome::Accepted), 2);
    assert_eq!(*attempts.lock().unwrap(), vec![301, 1201]);
}

#[test]
fn full_batches_drain_without_mailbox_writes_or_starvation() {
    let (c, mail, mut state) = fixture(19);
    let mut queue = Queue::default();
    for (t, n) in [(1000, 8), (3000, 16), (5000, 19), (7000, 19), (80000, 19)] {
        queue
            .poll(
                &c,
                &mail,
                &mut state,
                None,
                false,
                || Ok(t),
                |_, _| Outcome::Accepted,
            )
            .unwrap();
        assert_eq!(count(&state, "seen"), n);
    }
}

#[test]
fn read_or_expired_while_scanning_never_reserves_or_alerts() {
    for change in [
        "UPDATE packets SET body=NULL",
        "UPDATE packets SET expires=1001",
        "UPDATE mailboxes SET lease=1001",
    ] {
        let (c, mail, mut state) = fixture(1);
        let now = Cell::new(1000);
        let calls = Mutex::new(0);
        Queue::default()
            .poll(
                &c,
                &mail,
                &mut state,
                None,
                false,
                || {
                    let t = now.get();
                    if t == 1001 {
                        mail.execute(change, [])?;
                    }
                    now.set(t + 1);
                    Ok(t)
                },
                |_, _| {
                    *calls.lock().unwrap() += 1;
                    Outcome::Accepted
                },
            )
            .unwrap();
        assert_eq!(*calls.lock().unwrap(), 0);
        assert_eq!(count(&state, "devices"), 0);
    }
}

#[test]
fn grant_bounds_expiration_and_late_invalidation_respects_same_token_renewal() {
    let (mut c, mail, mut state) = fixture(1);
    let db = Connection::open_in_memory().unwrap();
    db.execute_batch(include_str!(
        "../../../../../deploy/messenger/subscriptions.sql"
    ))
    .unwrap();
    db.execute(
        "INSERT INTO grants(credential,lease,sequence,subscribed,token,expires)
        VALUES(zeroblob(32),500000,1,1,?1,12500)",
        [&c.routes[0].token],
    )
    .unwrap();
    db.execute("INSERT INTO assignments VALUES(?1,1)", [vec![1u8; 32]])
        .unwrap();
    c.routes.clear();
    c.subscriptions_db = Some("/private/subscriptions".into());
    let times = Cell::new(0);
    let attempts = Mutex::new(Vec::new());
    Queue::default()
        .poll(
            &c,
            &mail,
            &mut state,
            Some(&db),
            false,
            || {
                let step = times.get();
                if step == 3 {
                    db.execute("UPDATE grants SET sequence=2,expires=300000", [])?;
                }
                times.set(step + 1);
                Ok(1000)
            },
            |_, expiration| {
                attempts.lock().unwrap().push(expiration);
                Outcome::Unregistered
            },
        )
        .unwrap();
    assert_eq!(*attempts.lock().unwrap(), vec![12]);
    assert_eq!(count(&state, "seen"), 0);
    assert_eq!(
        live_routes::load(&c, Some(&db), 1000).unwrap()[0].sequence(),
        2
    );
}

#[test]
fn dry_run_keeps_state_unmodified_and_rejections_wait_for_correction() {
    let (c, mail, mut state) = fixture(1);
    let attempts = Mutex::new(0);
    let mut queue = Queue::default();
    for (t, dry) in [(1, true), (2, false), (1_000_000, false)] {
        queue
            .poll(
                &c,
                &mail,
                &mut state,
                None,
                dry,
                || Ok(t),
                |_, _| {
                    *attempts.lock().unwrap() += 1;
                    Outcome::NeedsCorrection
                },
            )
            .unwrap();
        assert_eq!(count(&state, "seen"), 0);
        if dry {
            assert_eq!(count(&state, "devices"), 0);
        }
    }
    assert_eq!(*attempts.lock().unwrap(), 1);
}

#[test]
fn external_mailbox_commit_wakes_idle_reader_and_cooldown_wakes_without_further_writes() {
    let (c, _, mut state) = fixture(1);
    let path = std::env::temp_dir().join(format!(
        "spyder-push-external-{}-{}.sqlite",
        std::process::id(),
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    ));
    std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&path)
        .unwrap();
    let writer = Connection::open(&path).unwrap();
    writer
        .execute_batch(
            "PRAGMA journal_mode=WAL;
        CREATE TABLE packets(mailbox BLOB,id BLOB,body BLOB,expires INTEGER);
        CREATE TABLE mailboxes(id BLOB PRIMARY KEY,lease INTEGER);",
        )
        .unwrap();
    writer
        .execute("INSERT INTO mailboxes VALUES(?1,5000000)", [vec![1u8; 32]])
        .unwrap();
    let reader = Connection::open_with_flags(&path, OpenFlags::SQLITE_OPEN_READ_ONLY).unwrap();
    let mut queue = Queue::default();
    let attempts = Mutex::new(Vec::new());
    let mut pass = |t| {
        queue
            .poll(
                &c,
                &reader,
                &mut state,
                None,
                false,
                || Ok(t),
                |_, _| {
                    attempts.lock().unwrap().push(t);
                    Outcome::Accepted
                },
            )
            .unwrap();
    };
    pass(1000);
    for i in [1u8, 2] {
        writer
            .execute(
                "INSERT INTO packets VALUES(?1,?2,X'01',3000000)",
                params![vec![1u8; 32], vec![i; 32]],
            )
            .unwrap();
        pass(1000 + 2000 * i64::from(i));
    }
    pass(62_999);
    pass(63_000);
    assert_eq!(*attempts.lock().unwrap(), [3000, 63000]);
    assert_eq!(count(&state, "seen"), 2);
    drop(reader);
    drop(writer);
    std::fs::remove_file(path).unwrap();
}

#[test]
fn one_failed_reservation_preserves_success_for_its_sibling() {
    let (c, mail, mut state) = fixture(2);
    state
        .execute_batch(
            "CREATE TRIGGER fail_second BEFORE INSERT ON devices
        WHEN EXISTS(SELECT 1 FROM devices)
        BEGIN SELECT RAISE(FAIL,'injected failure'); END;",
        )
        .unwrap();
    let result = Queue::default().poll(
        &c,
        &mail,
        &mut state,
        None,
        false,
        || Ok(1000),
        |_, _| Outcome::Accepted,
    );
    assert!(result.is_err());
    assert_eq!(count(&state, "seen"), 1);
    state.execute_batch("DROP TRIGGER fail_second;").unwrap();
    let calls = Mutex::new(0);
    Queue::default()
        .poll(
            &c,
            &mail,
            &mut state,
            None,
            false,
            || Ok(90000),
            |_, _| {
                *calls.lock().unwrap() += 1;
                Outcome::Accepted
            },
        )
        .unwrap();
    assert_eq!(count(&state, "seen"), 2);
    assert_eq!(*calls.lock().unwrap(), 1);
}
