# Spyder Universal Identity Architecture — Block 01

База: предоставленный kepler-spider-main.zip, commit 41a8a2406667141454637aaea200480420ea90dd. Архив overlay из изменённых и новых файлов, без удаления файлов и без изменений workflows.

## Реализовано в исходном коде

- Идентичность: строго версионированная ссылка (chain_id, genesis_hash, identity_id), Ed25519 совместима с существующими ключами. Локальная метка аккаунта не передаётся сервису. Никакой смены Keychain, seed, схемы хранилища, устройств или истории.
- WalletAccess сохраняет старый критерий локальной авторизации, но формирует identityTicket через общий read-only адаптер; повреждённая/отсутствующая/чужая привязка не создаёт новую сессию. Миграция без перезаписи данных.
- Новая строго ограниченная подпись native_device_signin: фиксированный audience, отдельный криптографический домен, client_nonce, challenge_id, nonce, сеть, ID, устройство и TTL. Только устройство с ролью wallet, через локальную пользовательскую аутентификацию. Ключи и фразы не экспортируются.
- Native-only coordinator: генерация nonce системным CSPRNG, проверка исходной сессии, проверка свежего реестра через уже существующий Light Node, одноразовая попытка/ответ, отмена и запрет выдачи результата после изменения epoch. Не обращается к Web сам и не запускается автоматически.
- Контракт HTTP обмена, точные канонические байты, допустимые границы service session metadata и локальная lease-политика. Никаких новых секретов, токенов и провайдеров в устройстве или репозитории.
- OpenAPI, публичный тестовый вектор, тесты Python/Node и portable Swift driver в существующем CI discover. No new dependencies in app.
- 8-блочный Master Plan и дизайн-геометрия Lattice Mobile. Текущий UI, цвета, логотип, локализация, навигация, Pass, Messenger, Push, Rust, entitlements и проект XcodeGen не менялись. Новые страницы запланированы в блоках 02–03.

## Важные границы

Это не готовая новая авторизация. Google/Apple/email/Passkey, HTTPS клиент и backend exchange, вход с другого устройства, new-identity controller/Passkey registration, полноценное восстановление и UI остаются следующими этапами. V1 sign-in proof предназначен только для уже зарегистрированного доверенного устройства. Web должен реализовать и подтвердить тот же контракт, а актуальный блокчейн — необходимые расширения до включения web-first creation. Текущий identity_id основан на существующей Ed25519 модели; нельзя подменять его OAuth subject или WebAuthn ключом.

Только текущая кандидатская сеть names-devnet из проверенной bundled конфигурации. Никакой новой сети, VPS, AASA, associated domains, provider OAuth или секретов не развернуто и не настроено. Закрывать production gates запрещено. При запуске native sign-in в следующем блоке необходимо связать coordinator cancel с lifecycle/session changes и реализовать pinned TLS exchange с server-side nonce consumption/revocation/ACL.

## Проверка на macOS

Из корня:
- python3 -m unittest discover -s ci/tests -p test_universal_identity_block01.py -v
- python3 ci/verify_production_snapshot.py
- python3 -m unittest discover -s ci/tests -v
- bash ci/verify_messenger_testflight.sh local
- bash ci/verify_messenger_testflight.sh rust
- существующая штатная Xcode/TestFlight сборка (с reviewed config и credentials).

Отдельно проверить два физических iPhone и Web, включая создание ID, вход, восстановление, изменение epoch, отзыв и сбои. Запуск этой команды или успешный portable driver НЕ подтверждает безопасность реальной сети или App Store readiness.

Точные результаты текущего прогона в TEST_REPORT.json. 
