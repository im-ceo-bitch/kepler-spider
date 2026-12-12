# Spyder Messenger 2.0 — Block 02: Direct Network

Накопительное обновление к исходному `kepler-spider-main.zip` (Block 01 + Block 02). Не является production release. Старый Cloudflare-транспорт мессенджера остаётся заблокирован; сторонние функции кошелька и исторические данные не удалены.

## Транспорт

- `spyder-relay`: самостоятельный Rust/libp2p Circuit Relay v2 (TCP/Noise/Yamux и QUIC). Нет базы переписки, финансовых ключей или доступа к Mailbox. Ограничены резервации (256/1 на peer), circuits (128/4 на peer), длительность (120 с), объём на circuit (4 MiB) и число соединений. Это начальные лабораторные лимиты, не результат нагрузочного теста. Сохранены стандартные rate limiters libp2p. Публичному развёртыванию ещё необходимы firewall, мониторинг, ограничения ресурсов, защита от злоупотреблений и отдельные операторы.
- Приложение получает 1–4 адреса независимых relay-узлов из подписанного/проверенного оператором конфигурационного ресурса сборки `SpyderMessengerNetwork.json`, поле `relay_addresses`. Каждый адрес завершается `/p2p/<PeerId>`, без `/p2p-circuit`. Реальный PeerId проверяется Rust. Дубликаты peer и self отклоняются. `workers.dev` запрещён; владение DNS и отсутствие стороннего прокси проверяет оператор.
- На старте создаются резервации, закрывшиеся слушатели переоткрываются не чаще 30 секунд; успешный вызов listen не означает, что relay уже доступен. Периодическое обслуживание остаётся локальным, без HTTP polling Cloudflare.
- Контакты остаются привязаны к проверенному Spyder ID и подписанному device binding. Сетевые адреса — подсказки, а не источник доверия. Прямые адреса и закреплённые circuit routes доступны libp2p, DCUtR пытается повысить соединение до прямого. Не гарантируется строгий последовательный выбор прямого dial перед relay: libp2p может выбрать доступный путь первым. Relay видит сетевые метаданные, но не открытый текст E2EE.
- Kademlia использует протокол `/spyder/discovery/1.0.0` для инфраструктуры; клиент добавляет закреплённые relay в bootstrap. Relay отвечает как DHT server, отфильтровывает запись record/provider. Никаких пользовательских записей имён, публичных адресов контактов или mailbox capabilities не публикуем через DHT. Поиск binding по имени всё ещё использует отдельно размещённые proof/directory HTTPS источники. Полноценное независимое развёртывание этих источников и публикация device binding — открытая задача.
- Directory может вернуть `addresses: []` при наличии подписанного binding; клиент выводит circuit routes по конфигурации. Невалидные подсказки не переопределяют закреплённые маршруты.
- Первое отправление durable frame идёт через live transport, а не параллельно в Mailbox. После завершения незавершённой/отклонённой попытки допускается временное хранение того же ciphertext на ранее настроенных узлах. Подтверждённый transport ACK для текста/вложения фиксируется в зашифрованном журнале; при рестарте он не приводит к лишней репликации. Transport ACK не равно Delivered/Read. Подтверждение Mailbox также не равно доставке.

## Локальная сборка relay (Linux/macOS с Rust)

Из корня репозитория:

```sh
cargo build --locked --release --manifest-path modules/spyder-communication/Cargo.toml --bin spyder-relay
# Исполняемый файл: modules/spyder-communication/target/release/spyder-relay
# Отдельная директория, под непривилегированным пользователем:
mkdir -m 700 relay-data
modules/spyder-communication/target/release/spyder-relay init relay-data/key.protobuf
# Заменить PUBLIC_IP фактическим адресом узла (не литералом):
modules/spyder-communication/target/release/spyder-relay relay-data/key.protobuf /ip4/0.0.0.0/tcp/4001 /ip4/PUBLIC_IP/tcp/4001 /ip4/0.0.0.0/udp/4001/quic-v1
```

В конфиг клиента добавить публичный адрес TCP с PeerId, напечатанным при init. Для отказоустойчивости развернуть минимум 2 независимых узла с разными ключами, не копировать приватный ключ. QUIC listener опционален; для его использования нужен публично достижимый UDP и отдельная проверка. Не публиковать тестовые адреса, не подменять genesis/validator set. Сборка приложения по существующей инструкции `docs/messenger/block10/startup-integration.md` с обновлённым config. Preflight требует relay pin, но не подтверждает доступность узла.

## Проверки и оставшиеся ограничения

- Rust: новые unit tests для route pinning, интеграция трёх swarm через relay, существующий QUIC loopback, тест перезапуска durable ACK. Запуск в CI: `cargo test --locked --manifest-path modules/spyder-communication/Cargo.toml --all-targets`; полный pipeline `bash modules/spyder-communication/tools/verify_block10.sh rust`.
- Swift: проверка schema, сериализации relay pins, пустых подсказок directory, preflight, совместимости native provider. Реальная Apple SDK сборка и сетевой тест между двумя iPhone обязательны.
- Mailbox provisioning, offline-first prekey exchange, отдельный APNs gateway, медиа, проверка смены сетей, фактический NAT traversal, аудит Signal/лицензий, нагрузка, миграция и физическое удаление legacy — следующие блоки. Production status остаётся false. Не использовать этот архив как доказательство готовности к TestFlight.
