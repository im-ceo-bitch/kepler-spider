//! One notification can cover many opaque packets. Only a provider success
//! acknowledges this batch to the worker. Mailbox delivery remains independent.
use super::{live_routes::Recipient, *};
use std::collections::HashMap;

const IDLE_RECHECK: i64 = 60_000;
const MAX_ALERT_AGE: i64 = 300_000;
const MARKER_LIFETIME: i64 = 7 * 24 * 60 * 60 * 1_000;
type Packet = (Vec<u8>, Vec<u8>);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum Outcome {
    Accepted,
    Unregistered,
    NeedsCorrection,
    Retry(i64),
}

impl Outcome {
    pub(super) fn parse(bytes: &[u8]) -> R<Self> {
        // curl adds the final line. Never print or persist the provider body.
        let (body, summary) = std::str::from_utf8(bytes)?
            .rsplit_once('\n')
            .ok_or("missing HTTP result")?;
        let (code, version) = summary.split_once(' ').ok_or("missing HTTP version")?;
        if !matches!(version, "2" | "2.0") {
            return Err("APNs HTTP/2 required".into());
        }
        #[derive(Deserialize)]
        struct ErrorBody<'a> {
            reason: &'a str,
        }
        let status = code.parse::<u16>()?;
        Ok(match status {
            200 => Self::Accepted,
            410 => Self::Unregistered,
            400 if serde_json::from_str::<ErrorBody<'_>>(body)
                .is_ok_and(|e| e.reason == "IdleTimeout") =>
            {
                Self::Retry(COOLDOWN)
            }
            429 => Self::Retry(retry_delay(status)),
            // A broken topic, certificate or device token requires intervention.
            // Keep the grant intact. A 400 is not proof of token revocation.
            400..=499 => Self::NeedsCorrection,
            _ => Self::Retry(retry_delay(status)),
        })
    }
}

// Take this sample *before* reading the queues. No write between scanning
// and sleeping can be swallowed. Each PRAGMA is compared on the same handle.
#[derive(PartialEq)]
struct Versions(i64, i64, Option<i64>);

fn version(db: &Connection) -> R<i64> {
    Ok(db.query_row("PRAGMA data_version", [], |r| r.get(0))?)
}

#[derive(Default)]
pub(super) struct Queue {
    cursor: usize,
    previous: Option<Vec<(String, Vec<Vec<u8>>)>>,
    paused: HashMap<String, i64>,
    idle: Option<(Versions, i64, i64)>,
}

struct Job<'a> {
    entry: &'a Recipient,
    packets: Vec<Packet>,
}

// Avoid alerts for packets already consumed while devices were being
// scheduled. Only inspect metadata. Even with an active registration an
// individual mailbox or packet may have a much earlier expiry.
fn recheck(mail: &Connection, job: &mut Job<'_>, t: i64) -> R<Option<i64>> {
    let mut query = mail.prepare_cached(
        "SELECT min(p.expires, m.lease) FROM packets p JOIN mailboxes m ON p.mailbox=m.id
          WHERE p.mailbox=?1 AND p.id=?2 AND p.body IS NOT NULL AND p.expires>?3 AND m.lease>?3",
    )?;
    let mut latest = 0;
    let mut active = Vec::with_capacity(job.packets.len());
    for (b, id) in job.packets.drain(..) {
        if let Some(expiry) = query
            .query_row(params![&b, &id, t], |r| r.get::<_, i64>(0))
            .optional()?
        {
            latest = latest.max(expiry);
            active.push((b, id));
        }
    }
    job.packets = active;
    if job.packets.is_empty() {
        return Ok(None);
    }
    let deadline = latest
        .min(job.entry.expires)
        .min(t.saturating_add(MAX_ALERT_AGE));
    Ok(Some(deadline))
}

fn reserve(state: &Connection, entry: &Recipient, t: i64) -> R<bool> {
    Ok(state.execute(
        "INSERT INTO devices VALUES(?1,?2) ON CONFLICT(device) DO UPDATE SET
         next_ms=excluded.next_ms WHERE devices.next_ms<=?3",
        params![&entry.key, t.saturating_add(COOLDOWN), t],
    )? == 1)
}

impl Queue {
    // Only the short network attempts run on worker threads. SQLite access
    // and cooldown reservations stay serialized on the owning thread.
    pub(super) fn poll(
        &mut self,
        c: &Config,
        mail: &Connection,
        state: &mut Connection,
        subscriptions: Option<&Connection>,
        dry: bool,
        clock: impl Fn() -> R<i64>,
        send: impl Fn(&str, i64) -> Outcome + Sync,
    ) -> R<()> {
        let t = clock()?;
        let versions = Versions(
            version(mail)?,
            version(state)?,
            subscriptions.map(version).transpose()?,
        );
        if !dry
            && self
                .idle
                .as_ref()
                .is_some_and(|(v, from, until)| v == &versions && *from <= t && t < *until)
        {
            return Ok(());
        }
        self.idle = None;
        let routes = live_routes::load(c, subscriptions, t)?;
        let mut wake = t.saturating_add(IDLE_RECHECK);
        if !dry {
            let shape: Vec<_> = routes
                .iter()
                .map(|r| (r.key.clone(), r.boxes.clone()))
                .collect();
            if self.previous.as_ref() != Some(&shape) {
                live_routes::prune(state, &routes, t)?;
                self.previous = Some(shape);
            } else {
                state.execute("DELETE FROM seen WHERE expires<=?1", [t])?;
            }
            // Don't keep credentials or tokens in the idle scheduler. A new
            // registration sequence or a corrected worker restart can resume.
            let mut hold = HashMap::new();
            for entry in &routes {
                if self.paused.get(&entry.key) == Some(&entry.sequence()) {
                    hold.insert(entry.key.clone(), entry.sequence());
                }
                wake = wake.min(entry.expires);
            }
            self.paused = hold;
        }
        let mut jobs = Vec::new();
        let mut query = state.prepare_cached("SELECT next_ms FROM devices WHERE device=?1")?;
        for offset in 0..routes.len() {
            let index = (self.cursor + offset) % routes.len();
            let entry = &routes[index];
            if self.paused.contains_key(&entry.key) {
                continue;
            }
            let next: Option<i64> = query.query_row([&entry.key], |r| r.get(0)).optional()?;
            if let Some(n) = next.filter(|n| *n > t) {
                wake = wake.min(n);
                continue;
            }
            let packets = candidates(mail, state, &entry.boxes, &entry.key, t)?;
            if packets.is_empty() {
                continue;
            }
            if dry {
                println!("pending notification ({} packet markers)", packets.len());
                continue;
            }
            jobs.push(Job { entry, packets });
            if jobs.len() == MAX_IN_FLIGHT {
                self.cursor = (index + 1) % routes.len();
                wake = t; // finish the queue even if the databases are quiet
                break;
            }
        }
        drop(query);
        if dry {
            return Ok(());
        }
        let results = std::thread::scope(|scope| {
            let send = &send;
            let handles: Vec<_> = jobs
                .iter_mut()
                .map(|job| -> R<_> {
                    let Some(deadline) = recheck(mail, job, clock()?)? else {
                        return Ok(None);
                    };
                    let entry = job.entry;
                    let at = clock()?;
                    if deadline <= at
                        || !entry.current(subscriptions, at)?
                        || !reserve(state, entry, at)?
                    {
                        return Ok(None);
                    }
                    // Round down to whole seconds for APNs. In the last
                    // partial second permit immediate delivery only.
                    let expiry = if deadline / 1000 == at / 1000 {
                        0
                    } else {
                        deadline / 1000
                    };
                    let token = entry.token.as_str();
                    Ok(Some(scope.spawn(move || send(token, expiry))))
                })
                .collect();
            handles
                .into_iter()
                .map(|handle| {
                    handle.map(|task| task.map(|h| h.join().unwrap_or(Outcome::Retry(COOLDOWN))))
                })
                .collect::<Vec<_>>()
        });
        // If one reservation failed, still persist successful siblings before
        // propagating the local error. A dropped result could replay an alert.
        let mut failure = None;
        for (job, result) in jobs.into_iter().zip(results) {
            match result.and_then(|result| {
                let Some(status) = result else {
                    wake = t;
                    return Ok(());
                };
                self.record(state, subscriptions, job, status, clock()?)?;
                if status == Outcome::Unregistered {
                    wake = t;
                }
                Ok(())
            }) {
                Ok(()) => (),
                Err(err) => failure = Some(err),
            }
        }
        if let Some(err) = failure {
            return Err(err);
        }
        self.idle = Some((versions, t, wake));
        Ok(())
    }

    fn record(
        &mut self,
        state: &mut Connection,
        subscriptions: Option<&Connection>,
        job: Job<'_>,
        status: Outcome,
        finished: i64,
    ) -> R<()> {
        let entry = job.entry;
        let delay = match status {
            Outcome::Accepted => {
                let tx = state.transaction()?;
                {
                    let mut mark =
                        tx.prepare_cached("INSERT OR IGNORE INTO seen VALUES(?1,?2,?3,?4)")?;
                    for (b, id) in job.packets {
                        mark.execute(params![
                            &entry.key,
                            b,
                            id,
                            finished.saturating_add(MARKER_LIFETIME)
                        ])?;
                    }
                }
                tx.commit()?;
                return Ok(());
            }
            Outcome::Unregistered if subscriptions.is_some() => {
                // A late response must not invalidate a newer registration
                // even when the exact same device token was reused.
                entry.invalidate(subscriptions)?;
                return Ok(());
            }
            Outcome::Unregistered => {
                eprintln!("APNs registration no longer active");
                retry_delay(410)
            }
            Outcome::NeedsCorrection => {
                self.paused.insert(entry.key.clone(), entry.sequence());
                eprintln!("APNs registration paused pending configuration or registration update");
                retry_delay(400)
            }
            Outcome::Retry(delay) => delay,
        };
        if subscriptions.is_none() || entry.current(subscriptions, finished)? {
            state.execute(
                "UPDATE devices SET next_ms=?2 WHERE device=?1",
                params![&entry.key, finished.saturating_add(delay)],
            )?;
        }
        Ok(())
    }
}
