# Spider Messenger + Spyder Light Node — Master Implementation Plan 1.0

Первая интеграция: Spider Wallet (`com.spyder.wallet`), затем Spyder OS. Цель — UX как iMessage/Telegram с криптографическим владением идентичностью и независимой доставкой. Все блоки ниже — план, кроме выполненного source audit. Выбор конкретных версий, лицензий и конфигураций библиотек требует отдельной проверки до их подключения.

| Block | Содержание / критерий выхода |
|---|---|
| 01 Audit | Карта активных/legacy/experimental компонентов, риски, миграционный контракт, immutable baseline, 3 characterization tests. Source audit готов; live QA остаётся. |
| 02 Light Node | Rust verifier SpiderBFT (не Helios для Ethereum). Checkpoint, canonical headers, quorum signatures, validator transitions, finalized state proofs, anti-rollback, peer diversity, bounded storage, adaptive background sync. Локальная проверка SPD, ID/device/keys/revocation, SNS. Без full chain или роли validator. Gate: реальные chain source/test vectors. |
| 03 SNS & Identity | Бесплатные операции identity/name без SPD, gas и фиктивных переводов, без телефона/email; claim `.spyder`, uniqueness, lookup, prefix search, ownership proof, renewal/rename/recovery policy, anti-spam, QR/contact requests, privacy modes, optional payment alias; домен к постоянному ID, не к телефону. Правила имён подлежат согласованию. |
| 04 Communication foundation | Rust core, audited E2EE protocol (Signal family/PQXDH + compatible Ratchet subject to license and integration review), unique device keys, verified peer binding, key rotation, forward secrecy and PCS, no downgrade; rust-libp2p/QUIC, peer discovery, NAT traversal; FFI with stable ABI and platform adapters, encrypted local SQLite or equivalent. UI unchanged initially. |
| 05 Instant messaging | Optimistic local UI after durable enqueue, retry and dedup, ordered/paginated history, authenticated receipts, read/typing/presence/reactions/replies/editing, blocked/mute/delete/privacy controls. Sender online; receiver can be offline. No chain wait for every message. |
| 06 Distributed delivery | Independent relay operators, self-hosting, bounded ciphertext queues, TTL/quota/rate limits, authenticated mailbox access, multi-relay failover, no operator master key, store-and-forward, data minimization, IPv4/IPv6/CGNAT and Wi-Fi/cellular transitions. Relay acceptance != delivered. |
| 07 Media & sync | Photos, videos, files, voice notes, encrypted resumable/chunked attachments, bounded memory, verified downloads; groups using MLS subject to implementation review; device enrollment/revocation, encrypted cross-device history sync, explicit backup and recovery without wallet private key exposure. |
| 08 Calls | WebRTC, Opus, ICE/STUN/TURN, secure signaling and authenticated media identity; voice/video, incoming/outgoing/ringing/declined/missed, reconnect, codec adaptation, jitter/noise/echo controls. 1:1 E2EE; group media needs explicit E2EE design, not just an SFU. iOS CallKit/PushKit/APNs subject to platform requirements. |
| 09 Wallet & OS | Preserve payments and user controls, wallet notifications distinct from chat; optional transfer/request in chat verified by separate financial signer; native iMessage-like UX with no transport terms; integrate OS system services, Light Node in Settings, Spyder Pulse where appropriate, two system privacy modes (standard/maximum privacy), local Wi-Fi/Bluetooth as optional separate path subject to earlier online requirement, not a default requirement for remote messages. Linux/Spyder OS adapters for network/key storage/audio/video/notifications; iOS limitations explicit. |
| 10 Production | External crypto review, dependency and license audit, supply-chain hardening, reproducible builds, FFI and parser fuzzing, failure and abuse tests, load/latency/energy/device measurements, rollback and recovery rehearsal, independent node operations, privacy threat model, staged release. No production-ready claims before acceptance. |

## Shared non-negotiable invariants

- No chat payloads, metadata or hashes on blockchain. No mandatory per-message gas or finality wait. No wallet signing key, mnemonic, vault recovery secret or master decryption key in transport/relay.
- Open interoperable protocol and operator independence; no claim of true decentralization until multiple independent operators actually exist. No mandatory corporate endpoint for new protocol. iOS APNs and platform restrictions are a separate dependency, not solved by libp2p.
- E2EE on by default, signed identity proofs for trust, no plaintext fallback, no silent key replacement. Both modes use strong crypto; privacy mode may trade off latency for IP/metadata protection. No automatic cross-persona links.
- UI: normal search by name, avatar and conversation, send/read indicators, video/voice call, no P2P/relay choice; existing navigation and design preserved until explicit UI update.
- Established sessions may continue during chain downtime subject to validated freshness/revocation policy. First contact/name claim/payment proof requires appropriate current proof; do not fabricate verified state.

## Proposed measurement targets (not measured yet)

| Metric | Initial target / conditions |
|---|---|
| Local send UI response | p95 <=50 ms on supported test device, measure separately from durable commit/transport; display pending until accepted |
| Message delivery | p95 <=300 ms for warm established sessions with both devices online and good network; actual delivery = recipient authenticated durable commit; separate cold, relay and offline tests |
| Call connect after answer | 1–3 s target; measure separately from ringing and push delay |
| One-way audio delay | <=150 ms target under good network; report distribution and jitter/loss |
| Reliability | No lost acknowledged messages within documented retention guarantee; duplicate display count zero in deterministic retry/reorder/crash tests; characterize availability and relay expiry instead of unconditional promise |
| Energy and RAM | Baseline iPhone 11, iPhone 13 mini and Galaxy S9; compare foreground idle, background, transfer and call; no numeric thresholds claimed without baseline |
| Fees | 0 SPD for communication/identity operations; actual SPD financial transfers retain wallet rules |

Benchmark warm/cold P2P, relay, CGNAT, 1%/5% loss, network switch, airplane/offline recipient, forced app termination, relay shutdown, chain unavailable, device revoked, repeated ACK loss, invalid and stale proofs. Record network RTT, time window, device/build, transport (diagnostics only), p50/p95/p99, failure and retry counts. User-visible delivery must not be simulated.

## Накопительный статус 01–03
01: аудит завершён. 02: исходники Light Node и FFI подготовлены, без Rust build gate. 03: SNS реализован как исследовательский код на отдельном name devnet, операции и verified lookup готовы к интеграционным тестам. См. block03/README_RU.md и CHAIN_CONTRACT_RU.md. Оба последних блока не приняты production; активная сеть и Wallet не изменены. Реализация QR, профилей, защиты от Sybil, сетевого sync, защищённых checkpoint и окончательной миграции остаётся в плане. Следующий 04: Communication Foundation.

## Накопительный статус 01–04
04: добавлен отдельный `modules/spyder-communication` с signed device binding, transport candidate libp2p/QUIC, опциональным upstream Signal lab adapter, encrypted SQLite records и proof FFI. См. block04/README_RU.md. Rust compilation, persistent ratchet state, prekey distribution, runtime, iOS linking, real networking/latency, license gate и интеграция с действующим Wallet остаются открыты. Блок 05 — durable messaging/outbox/inbox, end-to-end receipts, история и пользовательские события; не переключать legacy backend до общей приёмки. Blockchain 02–03 не изменён в Block 04.

## Накопительный статус 01–05
05: добавлены durable instant-messaging state machine, staged ratchet transaction contract, encrypted outbox/inbox/history, retry/reconnect/dedup, authenticated receipts, text/replies/edits/reactions, local privacy/read/activity events, libp2p direct-request adapter. См. block05/README_RU.md. Block 05 — source candidate; Rust не скомпилирован, fixture tests не запущены; постоянный upstream E2EE adapter, runtime, real proof refresh, offline relay, multi-device, FFI/SwiftUI integration, abuse/retention and live acceptance остаются открыты. 73 legacy tests passed, 745 original files unchanged. Следующий — 06 Distributed Delivery. Blockchain patch 02–03 не изменён. Накопительный overlay не активировать и не загружать отдельно до согласованного major cutover.

## Накопительный статус 01–06
06: добавлены отдельный capability mailbox protocol, durable relay SQLite, bounded TTL/tombstones/quotas, client upload/fetch adapters, same-ciphertext fan-out до 3 узлов, standalone experimental daemon. См. block06/README_RU.md. SQL checks and 73 legacy tests passed, 745 original files unchanged; Rust/QUIC tests not run. Actual provisioning, scheduler, receipt-only queue completion, permanent Signal adapter, end-to-end runtime and public deployment gates remain open. Blockchain 02–03 unchanged. Следующий — 07 Media, Groups & Synchronization. Major Update not active.

## Накопительный статус 01–07
07: attachment manifests + independent authenticated encrypted chunks, resume/export validation, direct libp2p chunk pull, attachment history action, dedicated same-ID encrypted history-page archive, MLS credential binding and optional upstream OpenMLS lab. См. block07/README_RU.md. Independent libsodium fixture passed; new Rust/MLS tests not compiled. Offline blob replication, actual MLS runtime/durable membership, secure sync provisioning/ratchet/transport and live history merge remain mandatory acceptance gates. No production switch, blockchain 02–03 unchanged. Следующий — 08 Voice & Video Calls.

## Накопительный статус 01–08
08: `calls.rs` bounded 1:1 call controller, authenticated transient call signals through transactional messenger (no mailbox/history), identity context + replay window, initial offer/answer/ICE/restart/termination, optional Apple WebRTC/CallKit shells and executable Swift relay-only policy tests. См. block08/README_RU.md. 73 legacy tests passed, 745 original files unchanged, Swift policy 10 scenarios passed. Rust and active iOS SDK/WebRTC/CallKit not compiled; no live calls. Persistent ratchet/runtime, native build/linking and media/capture/codec/PushKit provider, multi-device ring arbitration, relay configuration, measured call reliability remain gates, together with previous blocks. Next 09 Wallet & Spyder OS Integration; no production switch until all acceptance gates. Blockchain 02–03 unchanged.

## Накопительный статус 01–09
09: частичная интеграция — Runtime композиция проверенного имени/ID, LightNode, durable journal и direct Swarm; кандидатный Swift backend contract, build-time fail-closed boundary, search `.spyder`, typed operations и event subscriptions, lock lifecycle, queued marker. См. block09/README_RU.md и original-delta.json. 739/745 оригинальных файлов неизменны, 6 целевых replacements; 73 Node legacy tests, 50 Swift policy checks. Cargo/Xcode отсутствуют, нет рабочего native provider, нет production cutover, полноценной MLS/relay/media/calls/sync и OS runtime. Следующий 10 Security & Production Readiness должен закрыть все накопленные release blockers, не просто написать тесты. Blockchain 02–03 unchanged.

## Накопительный статус 01–10
10: добавлены атомарная идемпотентность client ID в Rust journal/runtime (Rust test подготовлен), монотонная checkpoint policy и отдельный Apple Keychain candidate adapter, скрипт локальных/Rust проверок, новый изолированный ручной CI workflow и явный запрет production approval. См. block10/README_RU.md и release-status.json. Локально 73 Node + 74 Swift scenarios passed. Rust/Xcode и сквозная интеграция не подтверждены; 12 release gates открыты, старый движок не отключён, Major Update НЕ готов к TestFlight. Нельзя считать этап 10 завершённым или 100% готовностью. Blockchain overlay 02–03 unchanged.
