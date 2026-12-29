//! Private, co-located APNs pilot worker. No HTTP listener, no Cloudflare,
//! no access to decrypted content. Certificate auth via system curl HTTP/2.
use rusqlite::{params,Connection,OpenFlags,OptionalExtension};
use serde::Deserialize;
use sha2::{Digest,Sha256};
use std::{collections::{BTreeMap,HashSet},error::Error,io::Write,path::{Path,PathBuf},process::{Command,Stdio},time::{Duration,SystemTime,UNIX_EPOCH}};
use zeroize::{Zeroize,Zeroizing};
#[path = "spyder-push/live_routes.rs"]
mod live_routes;
type R<T>=Result<T,Box<dyn Error>>;
const PAYLOAD:&str=r#"{"aps":{"alert":{"title":"Spider Messenger","loc-key":"SPIDER_PUSH_GENERIC_BODY"},"sound":"default"},"spyder_event":"messenger_v2"}"#;
const MAX_ROUTES:usize=1024;
const COOLDOWN:i64=60_000;
const MAX_IN_FLIGHT:usize=8;
const POLL_INTERVAL:Duration=Duration::from_secs(2);
// APNs 410 is an invalidated token. 400 can also mean a provider/payload
// error; never silently mark all such devices permanently revoked.
fn retry_delay(status:u16)->i64{match status{410=>i64::MAX,400|403|404|405|413=>900_000,429=>120_000, _=>60_000}}
#[derive(Deserialize)] #[serde(deny_unknown_fields)]
struct Config { environment:String,topic:String,certificate:PathBuf,mailbox_db:PathBuf,state_db:PathBuf,routes:Vec<Route>,subscriptions_db:Option<PathBuf> }
#[derive(Deserialize)] #[serde(deny_unknown_fields)]
struct Route { mailbox:String,token:String }
impl Drop for Route {fn drop(&mut self){self.token.zeroize();}}
fn private_file(p:&Path)->R<()> {let m=std::fs::symlink_metadata(p)?;if !m.is_file(){return Err("not a regular private file".into())} #[cfg(unix)] {use std::os::unix::fs::PermissionsExt;if m.permissions().mode()&0o077!=0{return Err("file must have private permissions".into())}} Ok(())}
fn private_dir(p:&Path)->R<()> {let m=std::fs::symlink_metadata(p)?;if !m.is_dir(){return Err("state parent is not a directory".into())} #[cfg(unix)] {use std::os::unix::fs::PermissionsExt;if m.permissions().mode()&0o077!=0{return Err("state parent must be private".into())}} Ok(())}
// Reject aliases (including hard links) before opening the mutable state DB.
// The configuration directory must still be trusted and not concurrently edited.
fn distinct_files(a:&Path,b:&Path)->R<()> {
    if std::fs::canonicalize(a)?==std::fs::canonicalize(b)? {return Err("private files must be distinct".into())}
    #[cfg(unix)] {
        use std::os::unix::fs::MetadataExt;
        let x=std::fs::metadata(a)?;let y=std::fs::metadata(b)?;
        if x.dev()==y.dev()&&x.ino()==y.ino(){return Err("private files must be distinct".into())}
    }
    Ok(())
}
fn hex_ok(s:&str,min:usize,max:usize)->bool{s.len()>=min&&s.len()<=max&&s.len()%2==0&&s.bytes().all(|c|c.is_ascii_digit()||(b'a'..=b'f').contains(&c))}
fn host(environment:&str)->R<&'static str>{match environment{"sandbox"=>Ok("api.sandbox.push.apple.com"),"production"=>Ok("api.push.apple.com"),_=>Err("invalid APNs environment".into())}}
fn validate(c:&Config)->R<()> {
    if let Some(path) = &c.subscriptions_db {
        if !path.is_absolute() || !c.routes.is_empty() || path == &c.state_db {
            return Err("dynamic subscriptions require an isolated database and empty static routes".into());
        }
    }
    host(&c.environment)?;if c.topic!="com.spyder.wallet"||c.routes.len()>MAX_ROUTES||c.mailbox_db==c.state_db||![&c.certificate,&c.mailbox_db,&c.state_db].iter().all(|p|p.is_absolute()){return Err("invalid config".into())}let mut boxes=HashSet::new();for r in &c.routes{if !hex_ok(&r.mailbox,64,64)||!hex_ok(&r.token,32,256)||!boxes.insert(&r.mailbox){return Err("invalid or duplicate route".into())}}Ok(())}
fn now()->R<i64>{Ok(SystemTime::now().duration_since(UNIX_EPOCH)?.as_millis().try_into()?)}
fn device_key(c:&Config,token:&str)->String{let mut h=Sha256::new();h.update(b"SPYDER-PUSH-V1\0");h.update(c.environment.as_bytes());h.update(b"\0");h.update(c.topic.as_bytes());h.update(b"\0");h.update(token.as_bytes());hex::encode(h.finalize())}
const SCHEMA:&str=include_str!("../../../../docs/messenger/push-media/push-state.sql");
const SELECT:&str=include_str!("../../../../docs/messenger/push-media/push-select.sql");
fn candidates(mail:&Connection, state:&Connection, boxes:&[Vec<u8>],device:&str,t:i64)->R<Vec<(Vec<u8>,Vec<u8>)>> {
    let mut found=Vec::new();for b in boxes {let mut stmt=mail.prepare(SELECT)?;let rows=stmt.query_map(params![b,t],|r|r.get::<_,Vec<u8>>(0))?;for row in rows{let id=row?;if id.len()!=32{continue}let seen:bool=state.query_row("SELECT EXISTS(SELECT 1 FROM seen WHERE device=?1 AND mailbox=?2 AND packet=?3 AND expires>?4)",params![device,b,&id,t],|r|r.get(0))?;if !seen{found.push((b.clone(),id));}}}Ok(found)
}
fn attempt(c:&Config,token:&str)->R<u16>{
    // The token and payload are passed through stdin, not argv or logs. No shell.
    // System curl must support HTTP/2. TLS verification is never disabled.
    let config=Zeroizing::new(format!("url = \"https://{}/3/device/{}\"\nheader = \"apns-topic: {}\"\nheader = \"apns-push-type: alert\"\nheader = \"apns-priority: 10\"\nheader = \"apns-expiration: {}\"\nheader = \"apns-collapse-id: spyder-mailbox\"\nheader = \"content-type: application/json\"\ndata = \"{}\"\n",host(&c.environment)?,token,c.topic,now()?/1000+300,PAYLOAD.replace('"',"\\\"")));
    let mut child=Command::new("/usr/bin/curl").args(["--disable","--http2","--proto","=https","--tlsv1.2","--noproxy","*","--silent","--connect-timeout","5","--max-time","15","--output","/dev/null","--write-out","%{http_code} %{http_version}","--cert"]).arg(&c.certificate).args(["--config","-"]).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn()?;
    let write=child.stdin.take().ok_or("missing curl stdin")?.write_all(config.as_bytes());let result=child.wait_with_output()?;write?;if !result.status.success(){return Err("APNs transport failed".into())}let out=std::str::from_utf8(&result.stdout)?;let (status,version)=out.split_once(' ').ok_or("invalid APNs result")?;if version!="2"&&version!="2.0"{return Err("APNs HTTP/2 required".into())}Ok(status.parse()?)
}
// The Linux erasure executor uses flock(2) on this same private inode.
// Keep the lock across the full route snapshot, curl calls and marker writes.
// Never block erasure during the poll sleep. Dry runs remain strictly read-only.
fn dispatch_lock(c: &Config, dry: bool) -> R<Option<std::fs::File>> {
    if dry || c.subscriptions_db.is_none() {
        return Ok(None);
    }
    let path = c.state_db.with_file_name("worker.lock");
    let mut options = std::fs::OpenOptions::new();
    options.read(true).write(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    match options.create_new(true).open(&path) {
        Ok(file) => Ok(Some(file)),
        Err(err) if err.kind() == std::io::ErrorKind::AlreadyExists => {
            private_file(&path)?;
            Ok(Some(options.create_new(false).open(&path)?))
        }
        Err(err) => Err(err.into()),
    }
}
fn run(c:&Config, dry:bool)->R<()> {
    let dispatch = dispatch_lock(c, dry)?;
    if let Some(lock) = &dispatch { lock.lock()?; }
    let mail=Connection::open_with_flags(&c.mailbox_db,OpenFlags::SQLITE_OPEN_READ_ONLY)?;mail.busy_timeout(Duration::from_secs(2))?;
    // A dry run is read-only with respect to persistent state, including when
    // no state database exists yet. No APNs calls or cooldown reservations.
    let mut state=if dry && !c.state_db.exists(){let db=Connection::open_in_memory()?;db.execute_batch(SCHEMA)?;db}
        else if dry{private_file(&c.state_db)?;Connection::open_with_flags(&c.state_db,OpenFlags::SQLITE_OPEN_READ_ONLY)?}
        else{private_file(&c.state_db)?;let db=Connection::open(&c.state_db)?;db.execute_batch(SCHEMA)?;db};
    state.busy_timeout(Duration::from_secs(2))?;
    let subscriptions = live_routes::open(c, dry)?;
    let mut cursor = 0usize;
    let mut previous = None;
    loop {
        let t = now()?;
        let routes = live_routes::load(c, subscriptions.as_ref(), t)?;
        if !dry {
            let shape: Vec<_> = routes.iter().map(|r| (r.key.clone(), r.boxes.clone())).collect();
            if previous.as_ref() != Some(&shape) {
                live_routes::prune(&mut state, &routes, t)?;
                previous = Some(shape);
            } else {
                state.execute("DELETE FROM seen WHERE expires<=?1", [t])?;
            }
        }
        // Bound concurrent HTTP/2 attempts and rotate the start index. SQLite
        // remains single-writer; only curl network I/O runs concurrently.
        let mut jobs = Vec::new();
        for offset in 0..routes.len() {
            let index = (cursor + offset) % routes.len();
            let entry = &routes[index];
            let next: Option<i64> = state.query_row(
                "SELECT next_ms FROM devices WHERE device=?1", [&entry.key], |r| r.get(0)
            ).optional()?;
            if next.is_some_and(|n| n > t) { continue; }
            let pending = candidates(&mail, &state, &entry.boxes, &entry.key, t)?;
            if pending.is_empty() { continue; }
            if dry {
                println!("pending notification ({} packet markers)", pending.len());
                continue;
            }
            let reserved = state.execute(
                "INSERT INTO devices VALUES(?1,?2) ON CONFLICT(device) DO UPDATE SET
                 next_ms=excluded.next_ms WHERE devices.next_ms<=?3",
                params![&entry.key, t+COOLDOWN, t],
            )?;
            if reserved == 0 { continue; }
            jobs.push((entry, pending));
            if jobs.len() == MAX_IN_FLIGHT { cursor = (index + 1) % routes.len(); break; }
        }
        if dry { return Ok(()); }
        let results = std::thread::scope(|scope| -> R<Vec<u16>> {
            let mut handles = Vec::new();
            for (entry, _) in &jobs {
                let valid = entry.current(subscriptions.as_ref(), now()?)?;
                handles.push(valid.then(|| scope.spawn(move || attempt(c, &entry.token).unwrap_or(0))));
            }
            Ok(handles.into_iter().map(|h| h.map_or(0, |task| task.join().unwrap_or(0))).collect())
        })?;
        for ((entry, pending), status) in jobs.into_iter().zip(results) {
            let finished = now()?;
            if status == 200 {
                let tx = state.transaction()?;
                for (b, id) in pending {
                    tx.execute("INSERT OR IGNORE INTO seen VALUES(?1,?2,?3,?4)",
                        params![&entry.key, b, id, finished+7*24*60*60*1000])?;
                }
                tx.commit()?;
            } else {
                let delay = if status == 410 && subscriptions.is_some() {
                    entry.invalidate(subscriptions.as_ref())?;
                    COOLDOWN
                } else { retry_delay(status) };
                state.execute("UPDATE devices SET next_ms=?2 WHERE device=?1",
                    params![&entry.key, finished.saturating_add(delay)])?;
                if status == 410 {
                    eprintln!("APNs route invalidated; fresh device registration required");
                } else { eprintln!("APNs retry scheduled"); }
            }
        }
        drop(routes);
        if let Some(lock) = &dispatch { lock.unlock()?; }
        std::thread::sleep(POLL_INTERVAL);
        if let Some(lock) = &dispatch { lock.lock()?; }
    }
}
fn main()->R<()> {let args:Vec<_>=std::env::args_os().collect();if args.len()==2 && args[1]=="--erasure-protocol" { println!("dispatch-lock-v1"); return Ok(()); }if args.len()!=2&&args.len()!=3{return Err("usage: spyder-push PRIVATE_CONFIG_JSON [--dry-run]".into())}let dry=args.len()==3;if dry&&args[2]!="--dry-run"{return Err("invalid option".into())}let path=Path::new(&args[1]);private_file(path)?;if std::fs::metadata(path)?.len()>512*1024{return Err("configuration too large".into())}let data=Zeroizing::new(std::fs::read(path)?);let c:Config=serde_json::from_slice(&data).map_err(|_|"invalid push config")?;validate(&c)?;
    if let Some(db) = &c.subscriptions_db {
        private_dir(db.parent().ok_or("missing private subscription parent")?)?;
        private_file(db)?;
        for other in [path, &c.mailbox_db, &c.certificate] { distinct_files(db, other)?; }
        if c.state_db.exists() { distinct_files(db, &c.state_db)?; }
    }
    private_file(&c.certificate)?;private_file(&c.mailbox_db)?;private_dir(c.state_db.parent().ok_or("state parent missing")?)?;if !dry&&!c.state_db.exists(){#[cfg(unix)] use std::os::unix::fs::OpenOptionsExt;let mut o=std::fs::OpenOptions::new();o.write(true).create_new(true);#[cfg(unix)]{o.mode(0o600);}o.open(&c.state_db)?;}if c.state_db.exists(){private_file(&c.state_db)?;distinct_files(&c.mailbox_db,&c.state_db)?;distinct_files(&c.certificate,&c.state_db)?;distinct_files(path,&c.state_db)?;}distinct_files(&c.certificate,&c.mailbox_db)?;distinct_files(path,&c.mailbox_db)?;distinct_files(path,&c.certificate)?;run(&c,dry)}
#[cfg(test)] mod tests {use super::*;#[test] fn fixed_payload(){let p:serde_json::Value=serde_json::from_str(PAYLOAD).unwrap();assert_eq!(p["spyder_event"],"messenger_v2");assert!(!PAYLOAD.contains("token"));assert!(host("https://invalid").is_err());assert!(!hex_ok("aa\n",2,256));assert_eq!(retry_delay(410),i64::MAX);assert!(retry_delay(400)<i64::MAX);assert!(retry_delay(429)>=60_000);}#[test] fn filters_and_dedup(){let mail=Connection::open_in_memory().unwrap();mail.execute_batch("CREATE TABLE packets(mailbox BLOB,id BLOB,body BLOB,expires INTEGER);CREATE TABLE mailboxes(id BLOB,lease INTEGER);").unwrap();let b=vec![1u8;32];let id=vec![2u8;32];mail.execute("INSERT INTO mailboxes VALUES(?1,1000)",[&b]).unwrap();mail.execute("INSERT INTO packets VALUES(?1,?2,X'00',1000)",params![&b,&id]).unwrap();let s=Connection::open_in_memory().unwrap();s.execute_batch(SCHEMA).unwrap();assert_eq!(candidates(&mail,&s,&[b.clone()],"d",1).unwrap().len(),1);s.execute("INSERT INTO seen VALUES('d',?1,?2,1000)",params![&b,&id]).unwrap();assert!(candidates(&mail,&s,&[b],"d",1).unwrap().is_empty());}}

#[cfg(all(test,unix))] mod file_isolation_tests {
    use super::*;
    #[test] fn rejects_alias_and_hardlink() {
        let dir=std::env::temp_dir().join(format!("spyder-push-isolation-{}-{}",std::process::id(),SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos()));
        std::fs::create_dir(&dir).unwrap();
        let a=dir.join("mail");let b=dir.join("state");let c=dir.join("alias");
        std::fs::write(&a,b"mail").unwrap();std::fs::write(&b,b"state").unwrap();std::fs::hard_link(&a,&c).unwrap();
        assert!(distinct_files(&a,&a).is_err());assert!(distinct_files(&a,&c).is_err());assert!(distinct_files(&a,&b).is_ok());
        std::fs::remove_dir_all(dir).unwrap();
    }
}
