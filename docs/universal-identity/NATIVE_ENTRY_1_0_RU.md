# Spyder ID — Native Entry 1.0

Накопительное обновление поверх переданного снимка `kepler-spider-main 2.zip`.
Применять из корня `kepler-spider` с заменой указанных файлов. Снимок уже
содержит предыдущие блоки Universal Identity; архив не повторяет их.
Bundle ID **com.spyder.wallet**. Отдельный `com.spyder.root` не относится к этой
авторизации и не изменяется. Версии, подпись, entitlements, workflow и текущие
данные приложения не меняются.

## Что изменилось

- Первый экран теперь один для обеих iOS-сборок, не зависит от флага
  `SPYDER_MESSENGER_V2`. Текст Spyder ID, оригинальный логотип, WalletTheme,
  Capsule и системная тема. Новые экраны имеют RU/EN/UZ тексты и Reduce Motion.
- Create Spyder ID / существующий Spyder ID → выбор способа доступа.
  Apple, Google, email OTP и Spyder ID/Passkey представлены независимо от чатов.
  Неактивный native handoff явно обозначается; доступен отдельный переход на
  `https://id.spyder.ac/sign-in`. Не считать браузерную cookie сессией iOS.
  Пока нет проверенного native handoff, при создании первым предлагается реально
  доступное создание на устройстве.
- Условия принимаются непосредственно перед выбранной операцией. Первый экран
  не блокируется длинным чекбоксом. Восстановление — отдельная ветка; выбор
  «существующий ID» никогда сам не создаёт новый ключ.
- Локальное создание использует существующую BIP39/Ed25519 архитектуру,
  Keychain и SpyderPersonalSetup. 24 слова не нужно копировать при регистрации;
  резервирование позднее остаётся в Security & Recovery. Данные старых ID и
  существующие маршруты импорта/восстановления не удаляются.
- При обнаружении сохранённого ключа, binding или Pass vault новая первичная
  идентичность не создаётся автоматически: предлагается восстановление.
- Genesis показывает фактические состояния локального ключа и идентичности,
  не симулирует сеть. Фото, имя, .spyder-черновик, описание и приватный Personal
  Space сохраняются через действующие хранилища. Сохранение привязано к текущей
  эпохе и проверенной локальной идентичности, повтор не дублирует Space.
  Профиль не публикуется и имя не обещается свободным. Pending-флаг не очищается
  до подтверждения сети; пользователь может войти в локальную часть без сети.
  После перезапуска незавершённая локальная настройка возобновляется. Несохранённые
  поля могут быть сброшены при уходе в фон; сохранённый черновик сохраняется.
- Режим без Messenger показывает сохранённый профиль и локальные Space; доступ
  к редактору использует имеющийся SpiderLocalProfileSettings. Сетевой режим
  сохраняет существующий экран регистрации/привязки и верификацию сети.
- Spyder Genesis: нативная точечная анимация, прогресс от реальных состояний,
  не таймер. Удалён выдуманный денежный показатель регистрации.

## Граница работы и подключение backend (Codex)

Проверен исходный код текущих Cloudflare Workers `spyder-id` и
`spyder-backend` без изменений ресурсов. В `spyder-id` существуют веб-маршруты
авторизации; согласованные маршруты native browser handoff отсутствуют. Наличие
веб-маршрута не подтверждает успешную настройку провайдера или вход. Здесь не
проводился реальный вход Apple/Google/Email и не изменялись Cloudflare/DNS.

Поскольку все методы native handoff в текущем подписываемом plist не прошли
проверку, `SpyderReviewedBrowserAuthMethods = []`,
`SpyderReviewedNativeDeviceAuth = false` оставлены без изменений. Нельзя включать
их по наличию кнопок на сайте. Этот ZIP исправляет клиент и локальную регистрацию,
но не завершает native↔web handoff, общую сессию, синхронизацию или доверенное
восстановление существующей iOS-идентичности через веб. Blockchain phase 2.

Задача для Codex с доступом к актуальному Web backend:

1. Использовать существующее хранилище аккаунтов `id.spyder.ac` и единый
   стабильный сервисный ID; не создавать параллельную таблицу пользователей
   с отдельной системой регистрации. Не сливать записи по email.
2. Использовать для Apple именно App ID `com.spyder.wallet` (проверить текущую
   конфигурацию и уже существующую группу перед изменением), связать веб
   Services ID с соответствующей группой и доменом `id.spyder.ac`. Не трогать
   `com.spyder.root`, не перегруппировывать существующие аккаунты без миграции.
   Google OAuth и Resend OTP — в существующем проекте, без дубликатов и без
   раскрытия секретов. Проверить все методы от начала до конца.
3. В существующем Worker/бэкенде реализовать точный контракт из
   `SPYDER_UNIVERSAL_AUTH_CONTRACT_V1_BLOCK02.md` и `openapi-block02.json`:
   - `GET /api/v1/identity/browser/authorize`, client_id `com.spyder.wallet`,
     redirect `spyder://identity-auth/callback`, методы apple/google/email/passkey,
     high-entropy state, PKCE S256, TTL попытки 300 s; связать с подтверждённым
     браузерным входом. Никаких bearer/private data в callback URL.
   - `POST /api/v1/identity/browser/exchange`, атомарное одноразовое потребление
     кода ≤60 s, строгая проверка state/client/redirect/method/purpose/PKCE.
     Ответ `BrowserGrant` — только read scope `profile.read`, `spaces.read`,
     ≤15 min, признак draft/linked, точный `linked_account` лишь при проверенной
     привязке. `Cache-Control: no-store`. Не выдавать refresh token или write.
   - `POST /api/v1/identity/session/logout` (204), отзыв grant. Не направлять
     эти адреса на SPA/HTML или на произвольный редирект API. Не изменять
     существующие веб cookie потоки и публикации профилей.
4. Не включать доверенное native device enrollment до независимой проверки
   действующим протоколом. Passkey/OAuth/OTP дают лишь доступ к сервису, не
   восстанавливают локальную мнемонику, не открывают Spyder Pass и переписку,
   не подписывают документы. Web-first enrollment требует отдельной
   криптографически проверяемой привязки или восстановления существующего ID.
5. Проверить отрицательные кейсы: неправильные state/PKCE, replay, expired,
   повторный callback, ошибочный provider subject, коллизии аккаунтов,
   отозванные сессии, rate limits OTP, отсутствие seed/ключей в запросах и логах.
   Только после проверки на iPhone включать **конкретные проверенные** методы
   в подписываемом `Config/Console-Info.plist`; не включать device grant заодно.
   Для реального end-to-end onboarding Web-first требуется также согласовать
   создание/возврат нативного профиля после web login; этот ZIP намеренно не
   выдаёт временный read grant за полноценную локальную авторизацию.

## Проверка и сборка

В Linux: `python3 -m unittest discover -s ci/tests -p 'test_*.py'` — **119
тестов, 97 прошли, 22 пропущены** (без Swift). Добавлены source-level tests и
XCTest для entry policy, callback и grant validation. Swift toolchain, Xcode,
симулятор, устройство, подпись и TestFlight здесь не запускались; нельзя
утверждать, что сборка проверена. Требуется macOS:

```sh
xcodegen generate --spec project.yml
xcodebuild -project Console.xcodeproj -scheme Console -configuration Release \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
xcodebuild -project Console.xcodeproj -scheme Console -showdestinations
# Выбрать существующий симулятор из вывода; подставить его UDID:
xcodebuild -project Console.xcodeproj -scheme Console \
  -destination 'platform=iOS Simulator,id=<SIMULATOR_UDID>' \
  -only-testing:ConsoleTests/SpyderNativeEntryTests test
```

Проверить обе конфигурации приложения (обычная и существующая Messenger V2
candidate через штатный release runbook, без обхода его проверок). На iPhone:
RU/UZ/EN, светлая/тёмная темы, Dynamic Type, новый ID без 24-словного экрана,
наличие прежних ключей, восстановление 24 слов, уход в фон во время Genesis,
повторный запуск, отказ Face ID/кода устройства, сохранение фото и черновика,
отключение сети, существующий Pass/Chat/Calls/Contacts/Card/Signature,
отдельный веб-вход и отсутствие ложного локального unlock. Не отправлять
сборку в TestFlight до успешной проверки применимой конфигурации.
