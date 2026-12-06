# SPY 0.3 / Block 04 — Production & Security (candidate, NOT production)

## Реализовано
- Сохранены wire-профили 1/2 и парольный fixture из Block 01 без изменения байтов.
- Независимый HPKE test oracle: RFC 9180 A.2.1, отдельный identity-v1 fixture, подмена каждого байта, неверный ключ, повреждение, подписи публичной карточки, малый порядок X25519. Python oracle использует cryptography и libsodium; не включается в приложение. Это проверка спецификации, а не проверка Rust или CryptoKit.
- Swift transport: проверка заголовка обоих профилей, строгие имя/MIME, точное байтовое сравнение имён, 4096 детерминированных случайных входов; actor bridge для identity.
- Rust C ABI: отказ при непустом выходном буфере (не терять ownership), ограничение параллельных вызовов через try_lock, код 6 (busy). Добавлены regression tests и fixture — не выполнялись без cargo.
- Host Wallet: отдельный адаптер получения ключа SPY, подтверждение связки существующего устройства/идентичности/24 слов, подписанная карточка, ручная сверка полного ID по отдельному каналу, выбор Password/Spyder ID. Не изменены финансовые ключи, схемы, транзакции, существующий Vault и его форматы. Адаптер использует существующий защищённый доступ к seed (без записи, передачи или выдачи seed в UI; очистка памяти Swift best effort). Root compromise affects all derived domains. Сохранены парольный режим без аккаунта и ограничения по просмотру.
- Открытие файлов через ограниченные чтения, O_NOFOLLOW и fstat на открытом дескрипторе, отмена чтения, сброс при background/lock, отсутствие автоматического извлечения/выполнения.
- Отдельный opt-in macOS verification script; lockfile должен быть создан, проверен и зафиксирован. Нормальный XcodeGen project.yml, plist и CI не изменены.

## Фактически проверено в Linux
- `bash tools/test-local.sh`: 28/28 Python tests, Swift byte-exact compatibility, metadata/header negative tests, 4096 malformed inputs, Swift bridge typecheck (без линковки Rust), C header syntax, bash script syntax.
- `swiftc -frontend -parse -D SPY_EXPERIMENTAL ...`: изменённые Apple UI sources синтаксически разобраны. Не является typecheck/build.
- RFC 9180 A.2.1: independent oracle matches key, nonce and ciphertext.
- Тестовая генерация plist/spec на копии исходного репозитория, overlay comparison (см. RESULTS_04.txt).

## Release blockers
- Нет Rust toolchain/Xcode/Apple CryptoKit в этой среде: cargo test, C ABI runtime, Rust HPKE cross-implementation fixture, Apple CryptoKit card test, SwiftUI typecheck, Xcode/iOS/Catalyst builds и signed device tests не выполнены. Cargo.lock отсутствует; dependency audit не выполнен. Нельзя считать эти блоки пройденными по исходникам.
- Нет независимого криптографического/платформенного аудита и замеров пикового RAM/CPU на iPhone. 64 MiB wire cap не гарантирует пригодность такого размера на устройстве; streaming не реализован. Weak passwords allow offline guessing. Header/size/transport metadata visible; no remote revocation or sender authentication.
- Полноценный PDF/image/media viewer, подпись документа, Vault indexing, Spyder Storage, public registry, standalone Reader, Android JNI и автоматический каталог ключей остаются незавершёнными. Текущий UI показывает только текст и список вложений; шифрованный файл отправляется через Files. Публичную карточку можно отправить системным ShareLink.
- Identity source is experimental, not enabled in stable TestFlight. Before use: run verification script on Mac, check actual device/Telegram/Files/Face ID, restore matching root, verify no background data exposure, negative tests and security audit. No real confidential data before review.
