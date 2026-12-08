# Block 06 — Distributed Relay Network (source candidate)

Накопительный overlay 01–06 для Spider Wallet; blockchain overlay 02–03 не изменён. Не активирует новый чат. Никаких изменений исходных 745 файлов Wallet. No production deployment.

## Архитектура

- `mailbox.rs`: независимый mailbox store-and-forward protocol `/spyder/mailbox/1.0.0`. На каждый контакт, направление, устройство и relay отдельная пара случайных 256-битных capabilities. Получатель создаёт ящик (`Register`), writer получает только write capability и mailbox ID через аутентифицированный приватный канал. Read capability не публикуется. Запись не даёт права чтения/удаления. Relay хранит хеш read (ID) и write (commitment), opaque E2EE frames, expiry. Не принимает wallet seed или plaintext. Это capability-based access, не доверенная identity directory. Сетевой сервер знает IP, PeerID, размеры, частоту, capability и может сопоставлять ciphertext. Не обещать анонимность.
- SQLite WAL + synchronous FULL: commit до `Stored`/`Deleted`; `Fetch` не удаляет. Digest packet ID scoped by mailbox, duplicate Put idempotent. Delete после durable authenticated local receive; bounded tombstone до expiry. Сервер не может гарантировать физическое стирание на SSD/backups. Злонамеренный relay может лгать о хранении, удалять или задерживать данные. Истинная доставка — только E2EE receipt Block 05.
- `mailbox_transport.rs`: libp2p CBOR request-response, separate protocol, limits 512 KiB request/2 MiB response, 16 concurrent streams, 15 sec timeout; pinned peer/request context for upload and fetch; scoped packet verification, read route locally bound to conversation handle. Up to three relay routes, independent capabilities, same ciphertext as direct path. `dispatch_with_relays` single `due()` pass, optional no-direct policy; host chooses reachability and route list, supplies addresses and schedules fetch after reconnect/foreground and backoff. No new HTTP dependency. Do not call direct_ack on Stored. Do not display Sent/Delivered based on relay storage. No public DHT capability publication.
- `src/bin/spyder-mailbox.rs`: standalone independently hosted candidate, TCP/Noise/Yamux or QUIC, stable operator key, local SQLite, operator-specific registration token, periodic purge, coarse rate caps. No hardcoded company node. Single writer and dedicated data directory, restricted file permissions, protected disk and isolated process required. Use private test network only until audited.

## Preliminary configuration (not approved production limits)

7 days packet TTL (or earlier lease end); 30 days mailbox lease, renewal with same credentials/admission; maximum 1024 mailboxes, 512 live packets/mailbox, 8192 live packets globally; 8192 total rows/mailbox and 131072 globally incl. tombstones; max 4 fetch records per request; frame cap inherited 64 KiB. Active ciphertext maximum ~512 MiB excluding SQLite/WAL/indices, not a physical disk quota. Daemon: up to 100 requests/10s/peer, 2000 total/10s, 1024 tracked peers/window; application-level only, not transport DDoS protection. Quotas reject new writes, never silently evict existing messages. Tombstones expire, long-delayed retries may reinsert; endpoint dedup required. Operator token can be distributed independently; public self-service anti-Sybil and revocation need further design.

## Local run after compilation on Rust-enabled system

```
cd modules/spyder-communication
bash tools/verify_block06.sh
mkdir -m 700 relay-data
cargo run --bin spyder-mailbox -- init relay-data/peer.key relay-data/admission.hex
cargo run --bin spyder-mailbox -- relay-data/mailbox.db relay-data/peer.key relay-data/admission.hex /ip4/127.0.0.1/udp/42001/quic-v1
```

`init` generates a new libp2p key and random admission token, writes new files (Unix mode 0600), prints only public PeerId. If init partially fails, review generated files before retry; do not overwrite existing identity. Run each independent node with its own key/DB/token/port. Clients must pin its authenticated PeerId, provision capability through trusted contact setup and use verified binding. Do not distribute read/admission tokens in chat logs, DHT, repository or command-line arguments. No public internet deployment guide until rate/connection/storage and security acceptance. `spyder-mailbox` is storage relay, not libp2p circuit relay server or TURN media relay; those are separate infrastructure roles.

## Tests and open gates

Executed: Python direct extraction of SQL from new Rust source and independent SHA-256 domain check: persistence across DB reopen, mailbox isolation, duplicate uniqueness, scoped deletion/tombstone, expiry and cascade. Legacy Node regression 73/73, original file baseline 745/745. Bash syntax pass. Rust compiler/Cargo unavailable; new Rust storage tests (3) and QUIC register/put/fetch/delete fixture prepared but NOT run. No actual relay started, no real E2EE test, no Xcode/TestFlight, no load/latency/energy results. `verify_block06.sh` returns 2 if Cargo absent. Codec API checked against libp2p 0.56 docs: https://libp2p.github.io/rust-libp2p/libp2p/request_response/cbor/type.Behaviour.html.

Open gates: persistent Signal adapter (no plaintext fallback); end-to-end capability provisioning/rotation/revocation; private authenticated first-contact and prekey distribution; full runtime, fetch/delete tracking and durable retry, address bootstrap, independent node discovery, selection and failover scheduling; multi-device routes; encrypted persisted capability storage; background delivery on iOS; adaptive polling/notification strategy; receipt-only queue completion through relay (direct ACK currently only completion for receipt packets, must not substitute relay ACK; authenticated completion protocol or explicit retention/backpressure policy needed); malformed or out-of-order head-of-queue packets may block later fetch batches, need pagination/quarantine policy; per-request key freshness and trusted time/rollback; transport connection quotas, DB resource limits, fair queueing, independent operators, actual NAT/CGNAT and network switch tests; no relay confidentiality/anonymity beyond endpoint E2EE guaranteed. No actual runtime switch before these gates. User-facing original UI and financial code stay intact. Next Block 07 Media, Groups & Synchronization; preserve these outstanding acceptance gates.
