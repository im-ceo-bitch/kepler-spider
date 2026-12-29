//! Refresh private subscriptions on every pass. No fallback to stale mappings.
use super::*;
use rusqlite::TransactionBehavior;

pub(super) struct Recipient {
    pub key: String,
    pub token: Zeroizing<String>,
    pub boxes: Vec<Vec<u8>>,
    grant: Option<(i64, i64)>,
    pub expires: i64,
}

pub(super) fn open(c: &Config, dry: bool) -> R<Option<Connection>> {
    let Some(file) = &c.subscriptions_db else {
        return Ok(None);
    };
    let flags = if dry {
        OpenFlags::SQLITE_OPEN_READ_ONLY
    } else {
        OpenFlags::SQLITE_OPEN_READ_WRITE
    };
    let db = Connection::open_with_flags(file, flags)?;
    db.busy_timeout(Duration::from_secs(2))?;
    db.execute_batch("PRAGMA trusted_schema=OFF;")?;
    if !dry {
        db.execute_batch("PRAGMA secure_delete=ON;PRAGMA synchronous=FULL;")?;
    }
    let path = std::fs::canonicalize(&c.mailbox_db)?;
    let matches: bool = db.query_row(
        "SELECT EXISTS(SELECT 1 FROM settings WHERE id=1 AND version=1 AND environment=?1
          AND topic=?2 AND mailbox_path=?3)",
        params![
            c.environment,
            c.topic,
            path.to_str().ok_or("invalid mailbox path")?
        ],
        |r| r.get(0),
    )?;
    if !matches {
        return Err("subscription environment or mailbox mismatch".into());
    }
    Ok(Some(db))
}

pub(super) fn load(c: &Config, db: Option<&Connection>, t: i64) -> R<Vec<Recipient>> {
    let Some(db) = db else {
        if c.subscriptions_db.is_some() {
            return Err("subscriptions unavailable".into());
        }
        let mut grouped: BTreeMap<&str, Vec<Vec<u8>>> = BTreeMap::new();
        for route in &c.routes {
            grouped
                .entry(&route.token)
                .or_default()
                .push(hex::decode(&route.mailbox)?);
        }
        return Ok(grouped
            .into_iter()
            .map(|(token, boxes)| Recipient {
                key: device_key(c, token),
                token: Zeroizing::new(token.to_owned()),
                boxes,
                grant: None,
                expires: i64::MAX,
            })
            .collect());
    };
    // Stable per-grant markers survive token renewal and rotation. Only the
    // fixed, locally approved mailbox IDs are ever eligible for notification.
    let mut query = db.prepare(
        "SELECT g.id,g.sequence,g.token,g.expires,a.mailbox,g.credential
           FROM grants g JOIN assignments a ON g.id=a.grant_id
          WHERE g.subscribed=1 AND g.token IS NOT NULL AND g.expires>?1 AND g.lease>?1
          ORDER BY g.id,a.mailbox LIMIT ?2",
    )?;
    let mut rows = query.query(params![t, (MAX_ROUTES + 1) as i64])?;
    let mut routes: Vec<Recipient> = Vec::new();
    let mut seen = HashSet::new();
    while let Some(row) = rows.next()? {
        let grant: i64 = row.get(0)?;
        let sequence: i64 = row.get(1)?;
        let token = Zeroizing::new(row.get::<_, String>(2)?);
        let expires: i64 = row.get(3)?;
        let mailbox: Vec<u8> = row.get(4)?;
        if grant <= 0
            || sequence <= 0
            || !hex_ok(&token, 32, 256)
            || mailbox.len() != 32
            || !seen.insert(mailbox.clone())
            || seen.len() > MAX_ROUTES
        {
            return Err("invalid subscription mapping".into());
        }
        if routes.last().and_then(|r| r.grant) != Some((grant, sequence)) {
            let credential: Vec<u8> = row.get(5)?;
            if credential.len() != 32 {
                return Err("invalid credential reference".into());
            }
            let key = device_key(c, &format!("grant:{grant}:{}", hex::encode(credential)));
            routes.push(Recipient {
                key,
                token,
                boxes: Vec::new(),
                grant: Some((grant, sequence)),
                expires,
            });
        }
        let entry = routes.last_mut().ok_or("missing grant")?;
        if entry.boxes.len() >= 128 {
            return Err("invalid assignment size".into());
        }
        entry.boxes.push(mailbox);
    }
    Ok(routes)
}

impl Recipient {
    pub fn sequence(&self) -> i64 {
        self.grant.map_or(0, |(_, sequence)| sequence)
    }

    // Check again immediately before dispatch. An unsubscribe or rotation
    // committed while pending markers were scanned invalidates the whole job.
    pub fn current(&self, db: Option<&Connection>, t: i64) -> R<bool> {
        if self.expires <= t {
            return Ok(false);
        }
        let Some((id, sequence)) = self.grant else {
            return Ok(db.is_none());
        };
        let db = db.ok_or("missing subscription store")?;
        Ok(db.query_row(
            "SELECT EXISTS(SELECT 1 FROM grants WHERE id=?1 AND sequence=?2
              AND token=?3 AND subscribed=1 AND expires>?4 AND lease>?4)",
            params![id, sequence, self.token.as_str(), t],
            |row| row.get(0),
        )?)
    }

    // A delayed APNs 410 must never erase a newer device token.
    pub fn invalidate(&self, db: Option<&Connection>) -> R<()> {
        let Some((id, sequence)) = self.grant else {
            return Ok(());
        };
        let db = db.ok_or("missing subscription store")?;
        let hash = Sha256::digest(self.token.as_bytes());
        db.execute(
            "UPDATE grants SET invalidated=?1,token=NULL,expires=0 WHERE id=?2 AND token=?3 AND sequence=?4 AND subscribed=1",
            params![&hash[..], id, self.token.as_str(), sequence],
        )?;
        Ok(())
    }
}

pub(super) fn prune(state: &mut Connection, routes: &[Recipient], t: i64) -> R<()> {
    let tx = state.transaction_with_behavior(TransactionBehavior::Immediate)?;
    tx.execute("DELETE FROM seen WHERE expires<=?1", [t])?;
    tx.execute_batch(
        "CREATE TEMP TABLE active_routes(device TEXT NOT NULL,mailbox BLOB NOT NULL,
                      PRIMARY KEY(device,mailbox));",
    )?;
    for entry in routes {
        for b in &entry.boxes {
            tx.execute(
                "INSERT INTO active_routes VALUES(?1,?2)",
                params![&entry.key, b],
            )?;
        }
    }
    tx.execute_batch(include_str!(
        "../../../../../docs/messenger/production-security/push-prune.sql"
    ))?;
    tx.commit()?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn config() -> Config {
        Config {
            environment: "sandbox".into(),
            topic: "com.spyder.wallet".into(),
            certificate: "/private/cert".into(),
            mailbox_db: "/private/mail".into(),
            state_db: "/private/state".into(),
            routes: Vec::new(),
            subscriptions_db: Some("/private/subscriptions".into()),
        }
    }

    fn subscriptions() -> Connection {
        let db = Connection::open_in_memory().unwrap();
        db.execute_batch(include_str!(
            "../../../../../deploy/messenger/subscriptions.sql"
        ))
        .unwrap();
        db.execute(
            "INSERT INTO grants(credential,lease,sequence,subscribed,token,expires)
             VALUES(zeroblob(32),500,1,1,?1,200)",
            ["a".repeat(64)],
        )
        .unwrap();
        for b in [1u8, 2] {
            db.execute("INSERT INTO assignments VALUES(?1,1)", [vec![b; 32]])
                .unwrap();
        }
        db
    }

    #[test]
    fn rotation_does_not_replay_accepted_packets_or_lose_new_route_to_late_error() {
        let c = config();
        let db = subscriptions();
        let first = load(&c, Some(&db), 1).unwrap();
        assert_eq!(first.len(), 1);
        let one = &first[0];
        assert_eq!(one.boxes.len(), 2);
        assert!(one.current(Some(&db), 1).unwrap());
        assert!(!one.current(Some(&db), 200).unwrap());
        assert!(load(&c, Some(&db), 200).unwrap().is_empty());

        db.execute("UPDATE grants SET sequence=2,token=?1", ["b".repeat(64)])
            .unwrap();
        assert!(!one.current(Some(&db), 2).unwrap());
        one.invalidate(Some(&db)).unwrap();
        let second = load(&c, Some(&db), 2).unwrap();
        assert_eq!(second.len(), 1);
        let two = &second[0];
        assert_eq!(one.key, two.key);
        assert_ne!(one.token.as_str(), two.token.as_str());
        assert!(two.current(Some(&db), 3).unwrap());
        two.invalidate(Some(&db)).unwrap();
        assert!(!two.current(Some(&db), 4).unwrap());
        assert!(load(&c, Some(&db), 4).unwrap().is_empty());
        let invalidated: Vec<u8> = db
            .query_row("SELECT invalidated FROM grants", [], |r| r.get(0))
            .unwrap();
        assert_eq!(invalidated, Sha256::digest(two.token.as_bytes()).to_vec());
    }

    #[test]
    fn revoke_before_dispatch_and_prune_state() {
        let c = config();
        let db = subscriptions();
        let mut state = Connection::open_in_memory().unwrap();
        state.execute_batch(SCHEMA).unwrap();
        let rows = load(&c, Some(&db), 1).unwrap();
        let route = &rows[0];
        state
            .execute(
                "INSERT INTO seen VALUES(?1,?2,X'01',100)",
                params![&route.key, &route.boxes[0]],
            )
            .unwrap();
        state
            .execute("INSERT INTO devices VALUES(?1,1000)", [&route.key])
            .unwrap();
        prune(&mut state, &rows, 1).unwrap();
        let size = |s: &Connection| {
            s.query_row(
                "SELECT (SELECT count(*) FROM seen)+(SELECT count(*) FROM devices)",
                [],
                |r| r.get::<_, i64>(0),
            )
            .unwrap()
        };
        assert_eq!(size(&state), 2);
        db.execute("DELETE FROM grants", []).unwrap();
        assert!(!route.current(Some(&db), 2).unwrap());
        let empty = load(&c, Some(&db), 3).unwrap();
        assert!(empty.is_empty());
        prune(&mut state, &empty, 3).unwrap();
        assert_eq!(size(&state), 0);
    }

    #[test]
    fn never_fall_back_to_static_routes_for_an_unavailable_or_invalid_db() {
        let mut c = config();
        let db = subscriptions();
        assert!(validate(&c).is_ok());
        assert!(load(&c, None, 1).is_err());
        db.execute("UPDATE grants SET token=?1", ["\"".repeat(64)])
            .unwrap();
        assert!(load(&c, Some(&db), 1).is_err());
        c.routes.push(Route {
            mailbox: "b".repeat(64),
            token: "d".repeat(64),
        });
        assert!(validate(&c).is_err());
        c.subscriptions_db = None;
        assert!(validate(&c).is_ok());
        assert_eq!(load(&c, None, 1).unwrap().len(), 1);
    }
}
