# Wallet — Block 03: интеграционный кандидат

Накопительный патч 01–03. Старый UI, существующий чат, финансовый код, Keychain, Bundle ID и workflow не изменены. В `modules/spyder-light-node/chain` та же версия исходников, что в патче blockchain. FFI v1 сохраняет ABI, добавляет три локальных JSON query (в `trustedConfiguration.query`, не в ответе пира):

```json
{"kind":"resolve_name","name":"Asis.spyder"}
{"kind":"search_names","prefix":"as","limit":20}
{"kind":"prepare_name_claim","name":"asis","identity_id":"<64 lowercase hex>"}
```

Все используют свежий checkpoint по локальной политике и точную строку канонического snapshot. `resolve_name` возвращает `name`, `record` (nullable, owner identity_id, claimed_at, retired_at), `height`; search — `records` (name + record), `height`. Подготовка возвращает `payload`, `signing_bytes_hex`, `requires_controller_signature`, `height`. Подписывает только существующий доверенный host signer; UI показывает подтверждение, не экспортирует ключи. Ответ `ok:false` не содержит новый checkpoint. Протокол `live_tip_proven:false` остаётся неизменным.

Не включать в Xcode target до Block 09 и проверки Rust. Требуются host networking, защищённое хранение checkpoint и управление controller ключом (вне FFI). При новой сети использовать новые pins, отдельное хранилище checkpoint, не мигрировать автоматически финансовые данные.

Валидация после распаковки в корень Wallet:
```
python3 ci/verify_messenger_block01.py
cd modules/spyder-light-node/chain
cargo test --locked --test messenger_names --test messenger_light_node --test identity_block01 --test identity_block02 --test identity_block03_05
python3 tools/messenger_names_fixture.py
cd ../ffi
cargo test --locked
```
Проверка Rust и реальные устройства пока не выполнены. Следующий блок 04: коммуникационное ядро Rust, libp2p/QUIC, E2EE и сессии. Не создавать второй аккаунт чата. Имя используется для поиска, ID — для адресации и сохранения диалога.
