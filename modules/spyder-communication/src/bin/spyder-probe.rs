//! One authenticated check of the operator's own relay or dedicated canary.
//! No wallet, directory lookup, DHT bootstrap, or service registration over the wire.
//! Only stable diagnostic codes and durations leave the process.
use futures::StreamExt;
use libp2p::{
    identity,
    multiaddr::Protocol,
    relay,
    request_response::{Event, Message},
    swarm::SwarmEvent,
    Multiaddr, PeerId, Swarm,
};
use rand_core::{OsRng, RngCore};
use serde::{Deserialize, Serialize};
use serde_json::json;
use spyder_communication::{
    direct_network::{checked_peer_address, DirectNetwork},
    mailbox::{self, Capabilities, Packet, Request, Response},
    transport::{self, Behaviour, BehaviourEvent},
    wire::{CipherFrame, TransportAck},
};
use std::{
    fs::{self, File, OpenOptions},
    io::{Read, Write},
    path::{Path, PathBuf},
    process::ExitCode,
    time::{Duration, Instant},
};
use zeroize::Zeroizing;

type Result<T> = std::result::Result<T, &'static str>;
const PURPOSE: &str = "spyder-mailbox-probe";
const FILE_LIMIT: u64 = 2048;
const TIMEOUT: Duration = Duration::from_secs(15);

fn target(raw: &str) -> Result<(PeerId, Multiaddr)> {
    if raw.len() > 512 {
        return Err("invalid_address");
    }
    let addr: Multiaddr = raw.parse().map_err(|_| "invalid_address")?;
    let Some(Protocol::P2p(pin)) = addr.iter().last() else {
        return Err("missing_peer");
    };
    let endpoint = checked_peer_address(addr, pin).map_err(|_| "invalid_address")?;
    Ok((pin, endpoint))
}

fn client() -> Result<Swarm<Behaviour>> {
    transport::build(identity::Keypair::generate_ed25519()).map_err(|_| "transport")
}

fn challenge() -> Result<[u8; 32]> {
    let mut bytes = [0; 32];
    OsRng.try_fill_bytes(&mut bytes).map_err(|_| "randomness")?;
    Ok(bytes)
}

fn frame(bytes: &[u8; 32]) -> CipherFrame {
    CipherFrame {
        version: 1,
        kind: 3,
        ciphertext: bytes.to_vec(),
    }
}

async fn relay_check(raw: &str) -> Result<()> {
    let (relay_id, _) = target(raw)?;
    let mut sender = client()?;
    let mut recipient = client()?;
    let (a, b) = (*sender.local_peer_id(), *recipient.local_peer_id());
    let pins = [raw.to_owned()];
    let mut routes = DirectNetwork::new(&pins, b).map_err(|_| "relay_pin")?;
    routes.maintain(&mut recipient);
    // Neither endpoint listens directly. Accept an ACK only after arrival
    // over the reserved circuit between our two fresh, pinned test peers.
    let bytes = challenge()?;
    let (mut reserved, mut listening, mut relayed, mut received) = (false, false, false, false);
    let mut request = None;
    loop {
        if reserved && listening && request.is_none() {
            DirectNetwork::new(&pins, a)
                .map_err(|_| "relay_pin")?
                .add_peer_routes(&mut sender, b);
            request = Some(
                sender
                    .behaviour_mut()
                    .messages
                    .send_request(&b, frame(&bytes)),
            );
        }
        tokio::select! {
            ev = recipient.select_next_some() => match ev {
                SwarmEvent::ConnectionEstablished{peer_id,connection_id,endpoint,..}
                    if peer_id == relay_id && !endpoint.is_relayed() => {
                        routes.connected(&mut recipient,peer_id,connection_id);
                    },
                SwarmEvent::ConnectionClosed{peer_id,..} if peer_id == relay_id => return Err("relay_closed"),
                SwarmEvent::OutgoingConnectionError{..} => return Err("relay_connection"),
                SwarmEvent::ListenerError{..} | SwarmEvent::ListenerClosed{..} => return Err("relay_listener"),
                SwarmEvent::Behaviour(BehaviourEvent::Relay(relay::client::Event::ReservationReqAccepted{relay_peer_id,..}))
                    if relay_peer_id == relay_id => reserved = true,
                SwarmEvent::NewListenAddr{address,..} if address.iter().any(|p|matches!(p,Protocol::P2pCircuit)) => listening=true,
                SwarmEvent::Behaviour(BehaviourEvent::Messages(Event::Message{peer,message:Message::Request{request,channel,..},..})) => {
                    if peer != a || request.version != 1 || request.kind != 3 || request.ciphertext != bytes {
                        return Err("relay_frame");
                    }
                    received = true;
                    recipient.behaviour_mut().messages.send_response(channel,TransportAck{accepted_for_processing:true})
                        .map_err(|_|"relay_reply")?;
                }
                _=>{}
            },
            ev = sender.select_next_some() => match ev {
                SwarmEvent::ConnectionEstablished{peer_id,endpoint,..} if peer_id == b => {
                    if !endpoint.is_relayed() { return Err("direct_bypass"); }
                    relayed = true;
                }
                SwarmEvent::Behaviour(BehaviourEvent::Messages(Event::Message{peer,message:Message::Response{request_id,response,..},..})) => {
                    return if peer == b && request == Some(request_id) && received && relayed && response.accepted_for_processing {
                        Ok(())
                    } else { Err("relay_ack") }
                }
                SwarmEvent::Behaviour(BehaviourEvent::Messages(Event::OutboundFailure{..})) => return Err("relay_delivery"),
                _=>{}
            }
        }
    }
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct ProbeFile<'a> {
    version: u8,
    purpose: &'a str,
    peer: &'a str,
    read: &'a str,
    write: &'a str,
}

#[derive(Serialize)]
struct Registration<'a> {
    read: &'a str,
    write_commitment: &'a str,
}

fn secret(value: &str) -> Result<Zeroizing<[u8; 32]>> {
    if value.len() != 64
        || !value
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
    {
        return Err("invalid_capability");
    }
    let mut bytes = Zeroizing::new([0; 32]);
    hex::decode_to_slice(value, &mut bytes[..]).map_err(|_| "invalid_capability")?;
    if *bytes == [0; 32] {
        return Err("invalid_capability");
    }
    Ok(bytes)
}

fn decode(data: &[u8], pin: PeerId) -> Result<Capabilities> {
    let probe: ProbeFile<'_> = serde_json::from_slice(data).map_err(|_| "invalid_probe")?;
    if probe.version != 1
        || probe.purpose != PURPOSE
        || probe.peer != pin.to_string()
        || probe.read == probe.write
    {
        return Err("invalid_probe");
    }
    Ok(Capabilities {
        read: secret(probe.read)?,
        write: secret(probe.write)?,
    })
}

#[cfg(unix)]
fn private_parent(path: &Path) -> Result<&Path> {
    use std::os::unix::fs::MetadataExt;
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    let meta = fs::symlink_metadata(parent).map_err(|_| "private_directory")?;
    if !meta.is_dir() || meta.mode() & 0o7777 != 0o700 {
        return Err("private_directory");
    }
    Ok(parent)
}
#[cfg(not(unix))]
fn private_parent(_: &Path) -> Result<&Path> {
    Err("unix_required")
}

fn create(path: &Path, bytes: &[u8]) -> Result<()> {
    let parent = private_parent(path)?;
    let mut options = OpenOptions::new();
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options
        .write(true)
        .create_new(true)
        .open(path)
        .map_err(|_| "create_private_file")?;
    file.write_all(bytes)
        .and_then(|_| file.sync_all())
        .and_then(|_| File::open(parent)?.sync_all())
        .map_err(|_| "write_private_file")
}

fn read_private(path: &Path, lock: bool) -> Result<(File, Zeroizing<Vec<u8>>)> {
    private_parent(path)?;
    let meta = fs::symlink_metadata(path).map_err(|_| "private_file")?;
    if !meta.is_file() || meta.len() > FILE_LIMIT {
        return Err("private_file");
    }
    let file = File::open(path).map_err(|_| "private_file")?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        let actual = file.metadata().map_err(|_| "private_file")?;
        if actual.mode() & 0o7777 != 0o600
            || actual.nlink() != 1
            || meta.ino() != actual.ino()
            || meta.dev() != actual.dev()
        {
            return Err("private_file");
        }
    }
    if lock {
        file.try_lock().map_err(|_| "probe_in_use")?;
    }
    let mut bytes = Zeroizing::new(Vec::with_capacity(FILE_LIMIT as usize + 1));
    (&file)
        .take(FILE_LIMIT + 1)
        .read_to_end(&mut bytes)
        .map_err(|_| "private_file")?;
    if bytes.len() > FILE_LIMIT as usize {
        return Err("private_file");
    }
    Ok((file, bytes))
}

fn init(probe: &Path, registration: &Path, peer: &str) -> Result<()> {
    let id: PeerId = peer.parse().map_err(|_| "invalid_peer")?;
    if id.to_string() != peer || probe == registration || registration == pending(probe) {
        return Err("invalid_init");
    }
    private_parent(probe)?;
    private_parent(registration)?;
    for file in [probe, registration, &pending(probe)] {
        if !matches!(fs::symlink_metadata(file),Err(e) if e.kind() == std::io::ErrorKind::NotFound)
        {
            return Err("private_file_exists");
        }
    }
    let caps = Capabilities::generate().map_err(|_| "randomness")?;
    let read = Zeroizing::new(hex::encode(&caps.read[..]));
    let write = Zeroizing::new(hex::encode(&caps.write[..]));
    let row = ProbeFile {
        version: 1,
        purpose: PURPOSE,
        peer,
        read: &read,
        write: &write,
    };
    let reg = Registration {
        read: &read,
        write_commitment: &hex::encode(mailbox::write_hash(&caps.write)),
    };
    create(
        probe,
        &Zeroizing::new(serde_json::to_vec(&row).map_err(|_| "probe_encoding")?),
    )?;
    create(
        registration,
        &Zeroizing::new(serde_json::to_vec(&reg).map_err(|_| "probe_encoding")?),
    )
}

fn pending(probe: &Path) -> PathBuf {
    let mut path = probe.as_os_str().to_owned();
    path.push(".pending");
    path.into()
}

struct Canary {
    node: Swarm<Behaviour>,
    peer: PeerId,
    caps: Capabilities,
}
impl Canary {
    async fn request(&mut self, cmd: Request) -> Result<Response> {
        let id = self
            .node
            .behaviour_mut()
            .mailboxes
            .send_request(&self.peer, cmd);
        loop {
            match self.node.select_next_some().await {
                SwarmEvent::Behaviour(BehaviourEvent::Mailboxes(Event::Message {
                    peer,
                    message:
                        Message::Response {
                            request_id,
                            response,
                            ..
                        },
                    ..
                })) if peer == self.peer && request_id == id => {
                    if matches!(response, Response::Rejected) {
                        return Err("mailbox_rejected");
                    }
                    return Ok(response);
                }
                SwarmEvent::Behaviour(BehaviourEvent::Mailboxes(Event::OutboundFailure {
                    request_id,
                    ..
                })) if request_id == id => return Err("mailbox_unavailable"),
                _ => {}
            }
        }
    }

    async fn fetch(&mut self) -> Result<Vec<Packet>> {
        match self
            .request(Request::Fetch {
                read: *self.caps.read,
                limit: mailbox::FETCH_LIMIT,
            })
            .await?
        {
            Response::Packets { items } => Ok(items),
            _ => Err("mailbox_fetch"),
        }
    }

    fn matches(&self, items: &[Packet], bytes: &[u8; 32]) -> bool {
        let [item] = items else { return false };
        item.id == mailbox::packet_id(&self.caps.id(), &frame(bytes))
            && item.frame.version == 1
            && item.frame.kind == 3
            && item.frame.ciphertext == *bytes
    }

    async fn put(&mut self, bytes: &[u8; 32]) -> Result<()> {
        let frame = frame(bytes);
        let expected = mailbox::packet_id(&self.caps.id(), &frame);
        match self
            .request(Request::Put {
                mailbox: self.caps.id(),
                write: *self.caps.write,
                frame,
            })
            .await?
        {
            Response::Stored { packet } if packet == expected => Ok(()),
            _ => Err("mailbox_store"),
        }
    }

    async fn remove_own(&mut self, bytes: &[u8; 32]) -> Result<()> {
        // Never forward a deletion ID supplied by a remote mailbox.
        let packet = mailbox::packet_id(&self.caps.id(), &frame(bytes));
        if !matches!(
            self.request(Request::Delete {
                read: *self.caps.read,
                packet
            })
            .await?,
            Response::Deleted
        ) || !self.fetch().await?.is_empty()
        {
            return Err("mailbox_delete");
        }
        Ok(())
    }
}

async fn mailbox_check(raw: &str, file: &Path) -> Result<()> {
    let (peer, address) = target(raw)?;
    let (_lock, data) = read_private(file, true)?;
    let caps = decode(&data, peer)?;
    let mut node = client()?;
    transport::add_address(&mut node, peer, address);
    let mut canary = Canary { node, peer, caps };
    let journal = pending(file);
    let seen = canary.fetch().await?;
    // If an earlier run died after a put, replay only that exact operation.
    // A retained tombstone makes it safe even after a lost delete response.
    match fs::symlink_metadata(&journal) {
        Ok(_) => {
            let (_, nonce) = read_private(&journal, false)?;
            let bytes = nonce.as_slice().try_into().map_err(|_| "invalid_journal")?;
            if !seen.is_empty() && !canary.matches(&seen, bytes) {
                return Err("unexpected_packet");
            }
            canary.put(bytes).await?;
            canary.remove_own(bytes).await?;
            fs::remove_file(&journal).map_err(|_| "journal_cleanup")?;
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            if !seen.is_empty() {
                return Err("unexpected_packet");
            }
        }
        _ => return Err("invalid_journal"),
    }
    let bytes = challenge()?;
    create(&journal, &bytes)?;
    canary.put(&bytes).await?;
    let fetched = canary.fetch().await?;
    if !canary.matches(&fetched, &bytes) {
        return Err("mailbox_frame");
    }
    canary.remove_own(&bytes).await?;
    fs::remove_file(journal).map_err(|_| "journal_cleanup")
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> ExitCode {
    let start = Instant::now();
    let args: Vec<_> = std::env::args().skip(1).collect();
    let (service, response) = match args.as_slice() {
        [cmd, probe, reg, peer] if cmd == "init" => {
            ("init", init(Path::new(probe), Path::new(reg), peer))
        }
        [cmd, addr] if cmd == "relay" => (
            "relay",
            tokio::time::timeout(TIMEOUT, relay_check(addr))
                .await
                .unwrap_or(Err("timeout")),
        ),
        [cmd, addr, probe] if cmd == "mailbox" => (
            "mailbox",
            tokio::time::timeout(TIMEOUT, mailbox_check(addr, Path::new(probe)))
                .await
                .unwrap_or(Err("timeout")),
        ),
        _ => ("usage", Err("arguments")),
    };
    let mut result =
        json!({"service":service,"ok":response.is_ok(),"elapsed_ms":start.elapsed().as_millis()});
    if let Err(error) = response {
        result["error"] = json!(error);
    }
    println!("{result}");
    if response.is_ok() {
        ExitCode::SUCCESS
    } else {
        ExitCode::FAILURE
    }
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use std::os::unix::fs::{symlink, DirBuilderExt, PermissionsExt};

    struct Scratch(PathBuf);
    impl Scratch {
        fn new() -> Self {
            let path = std::env::temp_dir().join(format!(
                "spyder-canary-{}",
                hex::encode(challenge().unwrap())
            ));
            fs::DirBuilder::new().mode(0o700).create(&path).unwrap();
            Self(path)
        }
    }
    impl Drop for Scratch {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn require_one_direct_pinned_address() {
        let peer = PeerId::random();
        let base = format!("/ip4/127.0.0.1/tcp/4100/p2p/{peer}");
        assert_eq!(target(&base).unwrap().0, peer);
        for invalid in [
            "/ip4/127.0.0.1/tcp/1".to_owned(),
            format!("{base}/p2p-circuit/p2p/{peer}"),
            format!("/ip4/127.0.0.1/udp/0/quic-v1/p2p/{peer}"),
            format!("/dns4/demo.workers.dev/tcp/443/p2p/{peer}"),
        ] {
            assert!(target(&invalid).is_err());
        }
    }

    #[test]
    fn private_files_are_exclusive_and_operator_only() {
        let dir = Scratch::new();
        let peer = PeerId::random();
        let pin = peer.to_string();
        let probe = dir.0.join("caps");
        let reg = dir.0.join("reg");
        init(&probe, &reg, &pin).unwrap();
        assert!(init(&probe, &reg, &pin).is_err());
        let (file, data) = read_private(&probe, true).unwrap();
        assert!(read_private(&probe, true).is_err());
        drop(file);
        let caps = decode(&data, peer).unwrap();
        assert!(decode(&data, PeerId::random()).is_err());
        let record: serde_json::Value = serde_json::from_slice(&fs::read(reg).unwrap()).unwrap();
        assert_eq!(
            record["write_commitment"],
            hex::encode(mailbox::write_hash(&caps.write))
        );
        assert!(record.get("write").is_none());
        let link = dir.0.join("link");
        symlink(&probe, &link).unwrap();
        assert!(read_private(&link, true).is_err());
        fs::set_permissions(&probe, fs::Permissions::from_mode(0o644)).unwrap();
        assert!(read_private(&probe, true).is_err());
    }

    #[tokio::test]
    async fn interrupted_probe_recovers_only_its_own_packet() {
        use libp2p::{request_response::ProtocolSupport, SwarmBuilder};
        use spyder_communication::{mailbox::MailboxStore, mailbox_transport};
        let dir = Scratch::new();
        let probe = dir.0.join("probe");
        let mut node = SwarmBuilder::with_new_identity()
            .with_tokio()
            .with_quic()
            .with_behaviour(|_| mailbox_transport::behaviour(ProtocolSupport::Inbound))
            .unwrap()
            .build();
        let peer = *node.local_peer_id();
        node.listen_on("/ip4/127.0.0.1/udp/0/quic-v1".parse().unwrap())
            .unwrap();
        let address = tokio::time::timeout(TIMEOUT, async {
            loop {
                if let SwarmEvent::NewListenAddr { address, .. } = node.select_next_some().await {
                    break format!("{address}/p2p/{peer}");
                }
            }
        })
        .await
        .unwrap();
        init(&probe, &dir.0.join("reg"), &peer.to_string()).unwrap();
        let caps = decode(&fs::read(&probe).unwrap(), peer).unwrap();
        let mut store = MailboxStore::open(Path::new(":memory:"), &[7; 32]).unwrap();
        store
            .register_batch_local(
                &[(*caps.read, mailbox::write_hash(&caps.write))],
                &[7; 32],
                100,
            )
            .unwrap();
        let prior = challenge().unwrap();
        let put = |nonce| Request::Put {
            mailbox: caps.id(),
            write: *caps.write,
            frame: frame(nonce),
        };
        create(&pending(&probe), &prior).unwrap();
        assert!(matches!(
            store.handle_network(put(&prior), 101),
            Ok(Response::Stored { .. })
        ));
        let check = || tokio::time::timeout(TIMEOUT, mailbox_check(&address, &probe));
        let service = tokio::spawn(async move {
            while let Some(ev) = node.next().await {
                if let SwarmEvent::Behaviour(Event::Message {
                    message:
                        Message::Request {
                            request, channel, ..
                        },
                    ..
                }) = ev
                {
                    let response = store.handle_network(request, 102).unwrap();
                    node.behaviour_mut()
                        .send_response(channel, response)
                        .unwrap();
                }
            }
        });
        check().await.unwrap().unwrap();
        assert!(!pending(&probe).exists());
        let mut client = Canary {
            node: client().unwrap(),
            peer,
            caps,
        };
        transport::add_address(&mut client.node, peer, target(&address).unwrap().1);
        let other = challenge().unwrap();
        tokio::time::timeout(TIMEOUT, client.put(&other))
            .await
            .unwrap()
            .unwrap();
        assert_eq!(check().await.unwrap(), Err("unexpected_packet"));
        create(&pending(&probe), &prior).unwrap();
        assert_eq!(check().await.unwrap(), Err("unexpected_packet"));
        let items = tokio::time::timeout(TIMEOUT, client.fetch())
            .await
            .unwrap()
            .unwrap();
        assert!(client.matches(&items, &other));
        service.abort();
    }
}
