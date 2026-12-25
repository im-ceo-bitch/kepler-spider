# iOS Block 02 — Authentication & Genesis

25.12.2026. Накопительное обновление относительно исходного архива `kepler-spider-main.zip` (commit 41a8a2406667141454637aaea200480420ea90dd); включает Block 01 и Block 02. Не заменяет весь репозиторий; архив распаковывается в его корень.

## Что реализовано

- Новый начальный экран Spyder ID в нативном SwiftUI, с Light/Dark/System, существующей палитрой, едиными компонентами и геометрией из ранее согласованной Lattice-референции. ScrollView, системный размер текста, адаптация ширины, официальные SF Symbols, отдельные доступные подписи. Прямое локальное создание ID с выбранными условиями, варианты Apple/Google/Email, раскрываемый Continue with Spyder ID, Passkey, 24 слова и Keychain.
- Локальное создание по защищённому существующему механизму, без требования записать 24 слова на начальном экране. Не изменяет существующую мнемонику, формат ключей и защищённое хранилище. Восстановление старых ID сохраняется. Создание/восстановление локально и подтверждение имени в реестре — отдельные фактические этапы.
- Browser auth client: ASWebAuthenticationSession, CSPRNG state/verifier, PKCE S256, точный callback, one-use exchange, timeout, cancellation, ограниченный Web grant, явный logout. Для четырёх способов единый first-party auth handoff (Apple/Google/Email OTP/Passkey проходят в Web, не нативные SDK). Аккаунт Web или результат входа не разблокирует native Root/Pass/Messenger, не создаёт дублирующий ID. Сервисный токен используется только в текущем экране, другие продуктовые API будут подключаться позже.
- В Spider ID добавлен маршрут входа на id.spyder.ac существующим доверенным устройством: challenge -> verified registry -> user-presence Ed25519 proof -> exchange -> ограниченный lease; strict origin, без redirects/cookies/cache, bounded JSON. При отсутствии reviewed backend маршруты показывают реальную недоступность.
- Genesis: отметка test network, возобновление проверки при возвращении из фона, кнопка приостановки, доступ к существующему восстановлению даже перед финализацией. Прогресс по существующим подтверждениям, не декоративный таймер. Старая pending-operation политика и защита от повторной отправки не удалены. Открытие полной навигации по-прежнему только через существующий verified Genesis; офлайн-пользователь может сохранить recovery, но не обходит регистрацию. Главная вкладка ID — блок 03.
- Ключевые настройки отсутствуют в текущей конфигурации по умолчанию: Apple/Google/Email/Passkey и native device Web exchange gated в подписанном Info.plist. Критерии включения описаны в согласованном новом контракте; независимое исследование Web Block 01–07 выявило старые /v1/auth routes, а не это новое API.
- Не изменены исходники Rust, ключи, local storage, app-lock policy, entitlement, XcodeGen, GitHub workflows, нижняя навигация, обработчики уведомлений, Messenger и Pass. Верификатор TestFlight дополнен portable тестами идентификации.

## Что остаётся незавершённым вне iOS-клиента

1. Реальный backend Web OAuth/OIDC/OTP/WebAuthn + nonce, PKCE exchange, identity-linking, серверные ограничения/отзыв.
2. Протокол web-first root/controller и enrollment/recovery существующего ID на новом устройстве. Это не решается простым входом Google или Passkey. Сейчас полная native авторизация только локальными ключами/восстановлением.
3. Проверка реальных Apple/Google credentials, App Review UI branding, корректного RP ID и, при переходе на universal callback, AASA/Associated Domains. Не изменено provisioning и signing. Полная iOS RU/EN/UZ, Spaces read/write и постоянная data-session интеграция — следующие этапы.
4. Xcode, Swift driver, SDK ABI, реальная сеть, два физических iPhone, light/dark/VoiceOver/Dynamic Type — требуется отдельный прогон. Не готово к продакшену, не закрывает production gates.

## Результаты
- 74 Python unittest test cases: 58 успешных, 16 skipped (Swift отсутствует), 0 failures; новая suite: 5 successful, 1 skipped.
- 51 дополнительных сетевых Python-тестов и 7 Node-тестов — passed. SQL/mailbox and libsodium vector passed. Browser OpenAPI schema: 2 valid и 10 invalid shapes проверены независимым jsonschema.
- Apple candidate suite: 6/10 passed; 1 failure network preflight (отсутствует swiftc), 3 errors (отсутствуют clang/ruby). Тот же результат воспроизведён на неизменённом Block 01. Это блокеры среды, не подтверждение успешной сборки.
- Проверяется строгий манифест исходников без ослабления production_ready=false. См. BLOCK02_TEST_REPORT.json.

Порядок: загрузить один накопительный ZIP в корень репозитория, использовать прежний штатный Unpack/TestFlight механизм. Перед активацией auth API передать `SPYDER_UNIVERSAL_AUTH_CONTRACT_V1_BLOCK02.md` в Web/backend ветку.
