# Spyder Messenger 2.0 — Block 01 Native Rust Cutover

Статус: инженерный исходный патч, **не релиз**. Цель: закрыть старый транспорт во всех вариантах сборки и сохранить существующий Swift–Rust путь. Без связанной нативной библиотеки или проверенного сетевого профиля новый мессенджер недоступен. Отсутствие связи не приводит к Cloudflare fallback. Старый backend и его данные не удалены, чтобы не разрушить историю и независимые финансовые уведомления.

## Изменения

- `SpyderMessengerCutoverPolicy`: всегда native-only; `nativeLinked` показывает, что сборка запрошена с флагом `SPYDER_MESSENGER_V2` (не подтверждает фактическую связь с сетью). `requireLegacy()` всегда отклоняет запрос.
- Registry, bootstrap и startup требуют нативный build-флаг; проверка identity/session не ослаблена. Без флага нельзя даже зарегистрировать тестовый провайдер. Existing Rust bridge/FFI остаётся единственным допустимым путём. Никаких подставных ключей или сетевых адресов.
- На экране чатов отдельные состояния отсутствующей библиотеки и отсутствующего сетевого профиля. Нет кнопки бессмысленного повторного подключения в такой сборке.
- Конфигурация новых proof/directory origins запрещает `workers.dev`, включая поддомены, регистр и завершающую точку DNS. Это защита от известного legacy endpoint, а не доказательство отсутствия Cloudflare за custom domain; оператор обязан проверить инфраструктуру.
- Старые секреты и сообщения не мигрированы и не стираются. Платёжные компоненты и обычная конфигурация `project.yml`, Cloudflare Worker и workflow не изменены. При применении патча к обычной сборке вкладка чатов будет недоступна, пока не подключена Rust-библиотека; не публиковать как готовый мессенджер.

## Проверка и запуск разработки

Из корня репозитория на macOS (Xcode, XcodeGen, Rust, protobuf, cmake, ninja):

```sh
bash modules/spyder-communication/tools/verify_block10.sh rust
python3 modules/spyder-communication/tools/build_apple_candidate.py --network-preflight --network-config /absolute/path/SpyderMessengerNetwork.json
python3 modules/spyder-communication/tools/build_apple_candidate.py --platform device --network-config /absolute/path/SpyderMessengerNetwork.json
```

Существующий Apple candidate script собирает настоящий Rust static archive, проверяет ABI и компилирует отдельный **unsigned** Apple target. Это не установка на устройство и не публикация. Нужны действительные genesis hash, validator set, proof/directory origins, endpoint регистрации и проверка их принадлежности сети. Профиль реальной сети отсутствует в присланном архиве. Не использовать тестовые значения из unit tests.

## Проверено в текущем окружении

- `ci/verify_repo.py`: 228 Swift-файлов, 11 asset manifests; успешно.
- `ci/verify_messenger_block09.py`: 0 необъяснённых расхождений. В исходном ZIP было 34 расхождения с историческим baseline (включая 5 отсутствующих старых путей), 7 с recovery manifest (один файл изменён также этим патчем). `supplied-snapshot.json` фиксирует точные исходные SHA-256 или отсутствие, не подменяет предыдущий baseline. Это не аудит изменений, внесённых до патча.
- 8 отдельных Python suites: 29 тестов успешно.
- Node.js: 73/73 успешно (старый backend и протоколы, не тест P2P).
- Swift: 26 проверок cutover в каждой из двух конфигураций; тест конфигурации сети; provisioning lifecycle с test backend и блокировка регистрации без build-флага; проверки маршрутизации/черновиков/повторного старта в Swift 5 и 6; 10 call policy, 14 checkpoint, 24 bridge ABI checks с C test double. Не считать их реальной Rust/Apple интеграцией.
- Общий `verify_block10.sh local` был прерван лимитом времени среды после bridge ABI checks; полного PASS нет. Отдельные targeted tests, указанные выше, выполнены. Rust/Cargo, Xcode, симулятор, физические устройства, публичная сеть и нагрузка не проверены.

## Что остаётся до окончания перехода

1. Locked Rust build + Apple SDK compile/link и проверенный сетевой профиль, затем изолированная подписанная сборка для двух устройств.
2. Direct network: DHT/QUIC/DCUtR/relay, live directory, реальная доставка между двумя пользователями.
3. Mailbox network: независимые узлы, автоматическая выдача маршрутов, prekeys для offline first contact, TTL/ACK/dedup, сохранение данных при рестарте.
4. Push & Media: свой Rust APNs gateway, медиа и звонки, отключение старых chat APNs токенов при миграции.
5. Production security: сохранение/миграция истории, лицензия libsignal, нагрузка и аудит; только затем выключение старых публичных chat routes, backup и согласованное удаление ChatHub. Отдельные сервисы кошелька, если требуется, мигрировать отдельным этапом. Никогда не удалять Durable Object с существующими данными до проверки миграции.

`docs/messenger/block10/release-status.json` сохраняет production_ready=false. Нет обхода релизного запрета.
