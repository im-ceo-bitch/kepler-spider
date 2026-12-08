# Spider Wallet — Messenger Block 02, cumulative candidate

Это добавочный overlay для исходного репозитория Wallet, включает Block 01. Старый чат и все исходные файлы сохранены байт-в-байт. В дальнейшем старый движок должен быть заменён целиком, интерфейс сохранён; нет задачи переносить старый centralized transport в новую систему. До завершения полного Major Update ни один новый модуль не подключён к production target или сети.

`modules/spyder-light-node/chain` — зафиксированная копия реального Rust crate SpiderBFT 0.5.2 с новым verifier. `ffi` — отдельный staticlib с C ABI, `apple` — Swift bridge. Общий исходник `src/light_node.rs` синхронизирован с blockchain patch. Код не переписан вручную на Swift. Вендоринг целого chain crate используется только как временный source pin; в дальнейшем выделить согласованный библиотечный crate для iOS/Linux/Spyder OS. Старые Rust binaries из chain не запускаются на устройстве.

## Контракт FFI v1
`spyder_light_verify_v1(trusted_ptr, trusted_len, proof_ptr, proof_len, out_ptr, capacity)`
- Trusted configuration создаётся ТОЛЬКО хостом: `anchor` (chain_id, genesis_hash, validator_set_hash), `validators` (chain_id, genesis_hash, members), `local_checkpoint` (null для genesis), `now_ms`, `max_age_ms`, `max_future_ms`, `min_height`, `query` (null или locally selected query).
- `query` для устройства: `{"kind":"device","identity_id":"<64 hex>","device_key":"<64 hex>","role":"wallet"}`; для баланса: `{"kind":"balance","address":"<spider address>","asset":"SPD"}`.
- Proof envelope из неподтверждённых данных: `{"evidence":["<exact certificate JSON object as a string>"],"snapshot":null}`. Для query передать `snapshot` строкой из snapshot route; не изменять её байты. Remote cannot override expected query, network anchor, checkpoint, clock. Query identity role checks enrollment only, not private-key possession.
- Return JSON: `ok:true`, checkpoint, within_freshness_policy, live_tip_proven:false, result; `ok:false` без checkpoint. Positive byte count does not imply success. Host stores verified checkpoint atomically in protected local storage BEFORE publishing verified state. Do not use proof response to create trusted config. To sync while querying old tip, first submit evidence with no query, commit checkpoint; then fetch matching snapshot and query. If mismatched, retry safely with same or newer verified height.
- C: buffers non-overlapping; no NUL, negative return boundary error. Output maximum 128 KiB; Swift adapter makes one call off UI thread. `verify` returns raw JSON and throws only bridge errors, caller must check `ok`.

## Локальная проверка / интеграция
From Wallet repo:
```
cargo fmt --manifest-path modules/spyder-light-node/chain/Cargo.toml --all
cargo fmt --manifest-path modules/spyder-light-node/ffi/Cargo.toml --all
cargo test --locked --manifest-path modules/spyder-light-node/chain/Cargo.toml --test messenger_light_node
cargo test --locked --manifest-path modules/spyder-light-node/ffi/Cargo.toml
python3 ci/verify_messenger_block01.py
```
Before real Apple integration build/test staticlib and XCFramework for targets aarch64-apple-ios, aarch64-apple-ios-sim (and x86_64-apple-ios simulator if needed), integrate C module map, test actual link and release signing. This update does NOT modify Xcode/Workflow or TestFlight, does NOT include prebuilt binaries.

Linux available checks: Swift `-typecheck` with C module, clang C/C++ header checks, deterministic Python fixture and original Wallet SHA-256 baseline. Rust compilation/tests cannot run here (no toolchain / no network). Need CI first. Check block02 chain contract for network/proof limitations, pending secure checkpoint and multi-peer sync, epoch transitions, compact proofs, device key-possession binding, real-device acceptance. Block 02 is a candidate foundation, not completed production integration. Do not activate or remove existing UI/engine yet. Block 03 SNS must use actual consensus mutation and independent proof, not local usernames or invented Merkle format.
