//! Private, co-located APNs pilot worker. No HTTP listener, no Cloudflare,
//! no access to decrypted content. Certificate auth via system curl HTTP/2.
use rusqlite::{params,Connection,OpenFlags,OptionalExtension};
use serde::Deserialize;
use sha2::{Digest,Sha256};
use std::{collections::{BTreeMap,HashSet},error::Error,io::Write,path::{Path,PathBuf},process::{Command,Stdio},time::{Duration,SystemTime,UNIX_EPOCH}};
use zeroize::{Zeroize,Zeroizing};
type R<T>=Result<T,Box<dyn Error>>;
const PAYLOAD:&str=r#"{"aps":{"alert":{"title":"Spyder","body":"Open Spyder to check for updates."},"sound":"default"},"spyder_event":"messenger_v2"}"#;
const MAX_ROUTES:usize=1024;
const COOLDOWN:i64=60_000;
#[derive(Deserialize)] #[serde(deny_unknown_fields)]
struct Config { environment:String,topic:String,certificate:PathBuf,mailbox_db:PathBuf,state_db:PathBuf,routes:Vec<Route> }
#[derive(Deserialize)] #[serde(deny_unknown_fields)]
struct Route { mailbox:String,token:String }
impl Drop for Route {fn drop(&mut self){self.token.zeroize();}}
fn private_file(p:&Path)->R<()> {let m=std::fs::symlink_metadata(p)?;if !m.is_file(){return Err("not a regular private file".into())} #[cfg(unix)] {use std::os::unix::fs::PermissionsExt;if m.permissions().mode()&0o077!=0{return Err("file must have private permissions".into())}} Ok(())}
fn private_dir(p:&Path)->R<()> {let m=std::fs::symlink_metadata(p)?;if !m.is_dir(){return Err("state parent is not a directory".into())} #[cfg(unix)] {use std::os::unix::fs::PermissionsExt;if m.permissions().mode()&0o077!=0{return Err("state parent must be private".into())}} Ok(())}
fn hex_ok(s:&str,min:usize,max:usize)->bool{s.len()>=min&&s.len()<=max&&s.len()%2==0&&s.bytes().all(|c|c.is_ascii_digit()||(b'a'..=b'f').contains(&c))}
fn host(environment:&str)->R<&'static str>{match environment{"sandbox"=>Ok("api.sandbox.push.apple.com"),"production"=>Ok("api.push.apple.com"),_=>Err("invalid APNs environment".into())}}
fn validate(c:&Config)->R<()> {host(&c.environment)?;if c.topic!="com.spyder.wallet"||c.routes.len()>MAX_ROUTES||c.mailbox_db==c.state_db{return Err("invalid config".into())}let mut boxes=HashSet::new();for r in &c.routes{if !hex_ok(&r.mailbox,64,64)||!hex_ok(&r.token,32,256)||!boxes.insert(&r.mailbox){return Err("invalid or duplicate route".into())}}Ok(())}
fn now()->R<i64>{Ok(SystemTime::now().duration_since(UNIX_EPOCH)?.as_millis().try_into()?)}
fn device_key(c:&Config,token:&str)->String{let mut h=Sha256::new();h.update(b"SPYDER-PUSH-V1\0");h.update(c.environment.as_bytes());h.update(b"\0");h.update(c.topic.as_bytes());h.update(b"\0");h.update(token.as_bytes());hex::encode(h.finalize())}
const SCHEMA:&str=include_str!("../../../../docs/messenger/push-media/push-state.sql");
const SELECT:&str=include_str!("../../../../docs/messenger/push-media/push-select.sql");
fn candidates(mail:&Connection, state:&Connection, boxes:&[Vec<u8>],device:&str,t:i64)->R<Vec<(Vec<u8>,Vec<u8>)>> {
    let mut found=Vec::new();for b in boxes {let mut stmt=mail.prepare(SELECT)?;let rows=stmt.query_map(params![b,t],|r|r.get::<_,Vec<u8>>(0))?;for row in rows{let id=row?;if id.len()!=32{continue}let seen:bool=state.query_row("SELECT EXISTS(SELECT 1 FROM seen WHERE device=?1 AND mailbox=?2 AND packet=?3)",params![device,b,&id],|r|r.get(0))?;if !seen{found.push((b.clone(),id));}}}Ok(found)
}
fn attempt(c:&Config,token:&str)->R<u16>{
    // The token and payload are passed through stdin, not argv or logs. No shell.
    // System curl must support HTTP/2. TLS verification is never disabled.
    let config=Zeroizing::new(format!("url = \"https://{}/3/device/{}\"\nheader = \"apns-topic: {}\"\nheader = \"apns-push-type: alert\"\nheader = \"apns-priority: 10\"\nheader = \"apns-expiration: {}\"\nheader = \"apns-collapse-id: spyder-mailbox\"\nheader = \"content-type: application/json\"\ndata = \"{}\"\n",host(&c.environment)?,token,c.topic,now()?/1000+300,PAYLOAD.replace('"',"\\\"")));
    let mut child=Command::new("/usr/bin/curl").args(["--disable","--http2","--proto","=https","--tlsv1.2","--noproxy","*","--silent","--connect-timeout","5","--max-time","15","--output","/dev/null","--write-out","%{http_code} %{http_version}","--cert"]).arg(&c.certificate).args(["--config","-"]).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn()?;
    let write=child.stdin.take().ok_or("missing curl stdin")?.write_all(config.as_bytes());let result=child.wait_with_output()?;write?;if !result.status.success(){return Err("APNs transport failed".into())}let out=std::str::from_utf8(&result.stdout)?;let (status,version)=out.split_once(' ').ok_or("invalid APNs result")?;if version!="2"&&version!="2.0"{return Err("APNs HTTP/2 required".into())}Ok(status.parse()?)
}
fn run(c:&Config, dry:bool)->R<()> {
    let mail=Connection::open_with_flags(&c.mailbox_db,OpenFlags::SQLITE_OPEN_READ_ONLY)?;mail.busy_timeout(Duration::from_secs(2))?;
    let mut state=Connection::open(&c.state_db)?;private_file(&c.state_db)?;state.execute_batch(SCHEMA)?;state.busy_timeout(Duration::from_secs(2))?;
    let mut grouped:BTreeMap<&str,Vec<Vec<u8>>>=BTreeMap::new();for route in &c.routes{grouped.entry(&route.token).or_default().push(hex::decode(&route.mailbox)?);}
    // A revoked route is removed from both configuration and persistent state.
    // Operator stops the gateway, atomically replaces config, then restarts.
    if !dry {
        let tx=state.transaction()?;
        tx.execute_batch("CREATE TEMP TABLE active_routes(device TEXT NOT NULL,mailbox BLOB NOT NULL,PRIMARY KEY(device,mailbox));")?;
        for (token,boxes) in &grouped {let key=device_key(c,token);for b in boxes{tx.execute("INSERT INTO active_routes VALUES(?1,?2)",params![&key,b])?;}}
        tx.execute_batch(include_str!("../../../../docs/messenger/production-security/push-prune.sql"))?;
        tx.commit()?;
    }
    loop {let t=now()?;state.execute("DELETE FROM seen WHERE expires<=?1",[t])?;
        for (token,boxes) in &grouped {let key=device_key(c,token);let next:Option<i64>=state.query_row("SELECT next_ms FROM devices WHERE device=?1",[&key],|r|r.get(0)).optional()?;if next.is_some_and(|n|n>t){continue}
            let pending=candidates(&mail,&state,boxes,&key,t)?;if pending.is_empty(){continue}if dry{println!("pending notification ({} packet markers)",pending.len());continue}
            // Reserve cooldown before network I/O: crash or APNs uncertainty may
            // repeat a generic alert, but cannot cause unbounded immediate retries.
            state.execute("INSERT INTO devices VALUES(?1,?2) ON CONFLICT(device) DO UPDATE SET next_ms=excluded.next_ms",params![&key,t+COOLDOWN])?;
            let status=attempt(c,token).unwrap_or(0);
            if status==200 {let tx=state.transaction()?;for (b,id) in pending {tx.execute("INSERT OR IGNORE INTO seen VALUES(?1,?2,?3,?4)",params![&key,b,id,t+7*24*60*60*1000])?;}tx.commit()?;}
            else if status==400||status==410 {state.execute("UPDATE devices SET next_ms=?2 WHERE device=?1",params![&key,i64::MAX])?;eprintln!("APNs route disabled; operator must review registration");}
            else {let delay=if status==403 {900_000} else {120_000};state.execute("UPDATE devices SET next_ms=?2 WHERE device=?1",params![&key,t+delay])?;eprintln!("APNs retry scheduled");}
        }
        if dry{return Ok(())}std::thread::sleep(Duration::from_secs(15));
    }
}
fn main()->R<()> {let args:Vec<_>=std::env::args_os().collect();if args.len()!=2&&args.len()!=3{return Err("usage: spyder-push PRIVATE_CONFIG_JSON [--dry-run]".into())}let dry=args.len()==3;if dry&&args[2]!="--dry-run"{return Err("invalid option".into())}let path=Path::new(&args[1]);private_file(path)?;if std::fs::metadata(path)?.len()>512*1024{return Err("configuration too large".into())}let data=Zeroizing::new(std::fs::read(path)?);let c:Config=serde_json::from_slice(&data).map_err(|_|"invalid push config")?;validate(&c)?;private_file(&c.certificate)?;private_file(&c.mailbox_db)?;private_dir(c.state_db.parent().ok_or("state parent missing")?)?;if !c.state_db.exists(){#[cfg(unix)] use std::os::unix::fs::OpenOptionsExt;let mut o=std::fs::OpenOptions::new();o.write(true).create_new(true);#[cfg(unix)]{o.mode(0o600);}o.open(&c.state_db)?;}private_file(&c.state_db)?;run(&c,dry)}
#[cfg(test)] mod tests {use super::*;#[test] fn fixed_payload(){let p:serde_json::Value=serde_json::from_str(PAYLOAD).unwrap();assert_eq!(p["spyder_event"],"messenger_v2");assert!(!PAYLOAD.contains("token"));assert!(host("https://invalid").is_err());assert!(!hex_ok("aa\n",2,256));}#[test] fn filters_and_dedup(){let mail=Connection::open_in_memory().unwrap();mail.execute_batch("CREATE TABLE packets(mailbox BLOB,id BLOB,body BLOB,expires INTEGER);CREATE TABLE mailboxes(id BLOB,lease INTEGER);").unwrap();let b=vec![1u8;32];let id=vec![2u8;32];mail.execute("INSERT INTO mailboxes VALUES(?1,1000)",[&b]).unwrap();mail.execute("INSERT INTO packets VALUES(?1,?2,X'00',1000)",params![&b,&id]).unwrap();let s=Connection::open_in_memory().unwrap();s.execute_batch(SCHEMA).unwrap();assert_eq!(candidates(&mail,&s,&[b.clone()],"d",1).unwrap().len(),1);s.execute("INSERT INTO seen VALUES('d',?1,?2,1000)",params![&b,&id]).unwrap();assert!(candidates(&mail,&s,&[b],"d",1).unwrap().is_empty());}}
