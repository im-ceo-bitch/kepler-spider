# Spider Messenger — подготовка нативного TestFlight

База: kepler-spider-main 5.zip (12 декабря 2026). Это инженерное обновление для сборки и внутреннего пилота, НЕ подтверждение готовности публичного App Store-релиза.

## Установка

1. Загрузить `console-update-spider-messenger-release-prep.zip` в корень существующего репозитория и дождаться успешного Auto Unpack.
2. Заменить содержимое `.github/workflows/testflight-stable.yml` содержимым файла `testflight-stable.yml` из корня репозитория. Auto Unpack специально защищает `.github/workflows`; он не может выполнить этот шаг. Не удалять auto-unpack. Устаревшие финансовые workflows `spyder-usdt-check.yml` и `console-cloudflare-deploy.yml` можно удалить вручную, если они ещё существуют.
3. Actions → Spider Messenger – TestFlight → Run workflow. Оставить `compile_only=true`, `preflight_only=false`, `upload_internal_pilot=false`. Этот режим не требует конфигурации сети или сертификатов, выполняет Rust-тесты, строит статический XCFramework под arm64 iOS, проверяет C ABI реальным линкером, генерирует Xcode-проект с SPYDER_MESSENGER_V2 и выполняет unsigned Xcode build. Никакой публикации.
4. Для подписанного внутреннего пилота после успешной проверки установить реальный `SPYDER_MESSENGER_NETWORK_JSON` в Settings → Secrets and variables → Actions → New repository secret. Это содержимое проверенного JSON, не base64. Не добавлять приватные ключи валидаторов, seed-фразы, токены APNs или администраторские пароли в конфигурацию приложения: она попадёт в bundle. Требуются существующие Apple signing secrets. `compile_only=false` и `upload_internal_pilot=false` создают подписанный архив и IPA без отправки в Apple. Только после проверки лицензии libsignal и прав распространения оператор может установить `SPYDER_SIGNAL_DISTRIBUTION_APPROVED=true` в Actions variables и явно выбрать `upload_internal_pilot=true` для внутреннего тестирования. Не отправлять этот пилот на публичное ревью без завершения release gates.

## Изоляция

- `spider-chain` по-прежнему поддерживает серверный режим `full-node`, необходимый для имеющихся сетевых узлов и генерации тестовых доказательств. В iOS сборку он не включается: зависимость имеет `default-features=false`, явные mobile features — только `transport,signal-lab`. Перед сборкой проверяется Cargo dependency graph. Серверные fixture-тесты включают `server-fixtures` отдельно.
- Ledger, transfer signing, проверка финансовых балансов, RPC/узел/валидация финансовых транзакций и серверные signing journals исключены из мобильного профиля. FFI не принимает запрос `balance`. Неизменённые wire-структуры транзакций и balance_root остаются только как части подписанного блокчейн-коммитмента, чтобы не ломать проверку уже выпущенных доказательств. Это не функции кошелька, но физически серверный код остаётся в репозитории. Не удалять `chain` целиком.
- Сохранены три вкладки, локальный Pass, идентичность, прежние Bundle ID `com.spyder.wallet`, App Group, Keychain, версия и Apple signing contract. Переименование Bundle ID без миграции не делалось.
- Установлен compile-time запрет неподключённого iOS Release. В signed pilot включён `SPYDER_MESSENGER_V2`, но не `SPYDER_MESSENGER_CALLS` (WebRTC/PushKit/TURN не завершены). Старый Worker не используется как fallback.
- Исправлены старые тесты навигации, ранее ссылавшиеся на удалённую вкладку Wallet. Исторические манифесты предыдущих стадий не выдаются за текущую проверку. Новый workflow проверяет текущие исходники напрямую.

## Реальные сетевые требования

Конфигурация: `version=1`, `anchor` (chain_id=`spider-names-devnet-1`, genesis_hash, validator_set_hash), `validators` (chain_id, genesis_hash, canonical sorted members с public_key/power), `proof_origins` и `directory_origins` (по 2–8 независимых HTTPS origin), `identity_submit_origin` (один из proof origins), `listen_addresses` (1–8 multiaddr), `relay_addresses` (1–4 действительных libp2p multiaddr), `max_age_ms`, `max_future_ms`, `minimum_height=0` для новой установки. Проверяются схема, соответствие сети и точный SHA-256 коммитмент состава валидаторов. Конфигурация не доказывает доступность или независимость узлов. Никаких тестовых хешей и фиктивных серверов в signed pilot не подставлено.

Репозиторий содержит Rust-код relay/mailbox/push и проверку identity proof. Не содержит подтверждённого production deployment, готовой публичной публикации подписанных peer profiles, автоматического offline first-contact и полноценной push/call инфраструктуры. Сначала требуется развернуть/подключить реальные узлы и каталог, затем зарегистрировать два Spider ID и проверить текст в обе стороны на двух iPhone с разными сетями. Проверить повторный запуск, потерю сети, смену Wi-Fi/сотовой сети, блокировку, отзыв устройства, отсутствие передачи секретов Pass, доставку и удаление данных. Не отключать проверку сертификатов или подменять trusted checkpoints.

## Выполненные проверки

- 45 текущих Python/Swift тестов — PASS; 10 тестов генерации Apple spec/ABI (с локальными doubles) — PASS.
- Локальные группы проверок mailbox, push SQL, security, media vector, Swift cutover, network config, identity provisioning, native provider и peer directory — PASS.
- Swift parse с native flag; проверка трёх вкладок и сохранённых entitlements.
- Cargo/rustc, Xcode, live network, signed iOS archive и две реальные iPhone в этом окружении недоступны. Результаты не подменены фиктивным PASS. `ci/messenger_release_status.py` сохраняет исходный блокирующий статус; новый workflow предоставляет отдельно проверку и внутренний пилот, не утверждение release readiness.
