# Spyder Universal Identity — Authentication & Genesis (Block 02)

Статус: клиент iOS + предложенный расширенный контракт Web; **не развёрнутый API**.
Действующий контракт доказательства Block 01 сохраняется без изменения: `SPYDER_UNIVERSAL_IDENTITY_CONTRACT_V1.md`, `openapi.json`, `test-vector-v1.json`. Полная аддитивная спецификация: `openapi-block02.json`.

## 1. Проверенная база Web

Исследован `spyder-web-update-id-block01-07.zip` от 25.12.2026. В `docs/spyder-id/07-openapi.json` существуют `/v1/auth/register`, `/v1/auth/login`, `/v1/auth/recover`, `/v1/session` и API Spaces/Card/Signature. Новый контракт ниже в этом архиве отсутствует. Не смешивать прежние cookies, recovery-коды веб-аккаунта, username и локальную Ed25519-личность. Не включать флаги до совместимого серверного деплоя и проверки.

## 2. Единое владение ID

- Канонический субъект — `(chain_id, genesis_hash, identity_id)`; для этого кандидата цепочка `spider-names-devnet-1`. Root и device keys существующего iOS не меняются.
- Apple, Google, Email OTP, Passkey — способы **аутентификации в сервисе**, не автоматически криптографическое владение ID. Провайдерские subject и email не становятся identity_id. Одинаковый email не основание для автоматического связывания.
- Web-first аккаунт без проверенного владения — draft. Если Web считает ID привязанным, клиент всё равно не получает локального ключа, не снимает блокировку, не может подписывать, читать Spider Pass или историю сообщений. Строго запрещено создавать новый native ID при каждом входе через social.
- Для полного использования ID, созданного на Web, отдельно нужен взаимно согласованный протокол enrollment/recovery: авторизованное существующее устройство или проверяемый корневой controller, подтверждение реестром, новые device keys и соответствующее безопасное восстановление E2EE. Не реализовывать синтетическую конверсию WebAuthn/Google/Apple в Ed25519 seed. Не отправлять seed, recovery keys или private keys на server.
- Локальная регистрация iOS остаётся без обязательного копирования 24 слов: существующая мнемоника генерируется и хранится защищённо, код устройства/подтверждение Keychain сохраняются. Резервирование позднее и восстановление старых 24 слов/Keychain сохраняются.

## 3. Browser handoff — новый API (только разрешённая сборка)

iOS 17+, ASWebAuthenticationSession. Доверенный origin строго `https://id.spyder.ac`, клиент `com.spyder.wallet`, redirect URI строго `spyder://identity-auth/callback`. Схема уже зарегистрирована приложением для ссылок; callback другой host/path, не invitation. В будущем лучше перейти на верифицированный HTTPS universal link после проверки AASA и профилей подписи. TLS/ATS штатные, нет обходов trust; сертификатный pinning отдельно не реализован.

### Authorize

`GET /api/v1/identity/browser/authorize`:
```text
version=1
method=apple|google|email|passkey
client_id=com.spyder.wallet
redirect_uri=spyder://identity-auth/callback
state=<32 random bytes, base64url no padding, 43 chars>
code_challenge=<SHA256(ASCII verifier), base64url no padding, 43 chars>
code_challenge_method=S256
purpose=native_service_signin
```
Сервер валидирует все поля, связывает попытку с интерактивным UI веб-сайта, запрещает open redirects и запросы от неизвестных клиентов. Провайдер OIDC использует собственный state/nonce, проверяет issuer/audience/signature/expiry на сервере, не принимает identity/email по текстовому параметру. Apple/Google требуют реальные provider registrations, явное согласие и соответствующую privacy policy. Email OTP: унифицированные ответы, короткий TTL, лимиты по IP/аккаунту/устройству, ограничение попыток, resend cooldown, одноразовое потребление. Passkey: HTTPS WebAuthn с RP ID id.spyder.ac, exact origin, challenge, UV, credential ownership/revocation; не пересылать assertion в iOS как право на локальное хранилище. Ни один вариант не импортирует private key.

После успешной проверки — только точный callback с `state` и `code`. Code — непрозрачные случайные 43–128 base64url символов без padding, срок не более 60 секунд, связан с методом, клиентом, redirect/state/challenge и browser login. Вся попытка iOS независимая, максимум 300 секунд. Никаких access tokens, ID tokens, email, seed, profile, scopes в URL. Отмена — закрытие browser session. Ошибка — безопасная страница на origin без выдачи кода.

### Exchange

`POST /api/v1/identity/browser/exchange`, JSON:
```json
{"version":1,"method":"passkey","client_id":"com.spyder.wallet","redirect_uri":"spyder://identity-auth/callback","code":"<single-use code>","code_verifier":"<43 char base64url>","state":"<43 char base64url>"}
```
Сервер атомарно сверяет S256, state, method, client, redirect, purpose и TTL, потребляет код, предотвращает повторное использование даже при сетевом сбое. У клиента нет автоматических повторов mutating auth requests. При неоднозначном ответе новая попытка. Rate limiting, no enumeration, не логировать code, verifier, token, OTP и cookies.

Ответ 200, `application/json`, `Cache-Control: no-store`; `BrowserGrant` из OpenAPI: version=1, audience, purpose, method, state, kind=draft|linked, linked_account=null для draft или точная AccountReference для linked (с подтверждённой сервером привязкой), issued_ms, expires_ms (≤15 мин), scopes только profile.read и/или spaces.read, access_token base64url 32–4096 без padding, token_type=Bearer. Не выдавать refresh token. Не давать browser grant право записи или локальной авторизации. В этой версии iOS показывает статус сеанса, не реализует просмотр/редактирование Web Spaces — следующий этап.

## 4. Native device proof

Endpoint/подписываемые байты/формат запроса не меняются:
- POST /api/v1/identity/device/challenge
- POST /api/v1/identity/device/exchange
- POST /api/v1/identity/session/logout

Проверить обе стороны по уже выданному public vector; клиент перед подписью проверяет Light Node, chain/genesis/device, проверяет локальную эпоху и запрашивает user presence. Сервер самостоятельно проверяет свежую финализацию, роль/отзыв устройства, подпись, срок и атомарно потребляет challenge. Дескриптор должен совпадать с подписанной попыткой. Access token непрозрачный base64url 32–4096; для общего контракта уточнение формата токена требуется и Web backend. Допустимые scopes прежние, profile/спaces read/write; на сервере обязательны object-level ACL и проверка отзыва/срока. Не использовать bearer как доказательство полномочий подписания документа.
 
## 5. Lifecycle и API

App использует ephemeral URLSession без cookies/cache/credentials, exact-origin HTTPS, запрещает redirects на API, cap 32 KiB ответов, ≤25 секунд на ресурс. Дескрипторы и токены в памяти — не Keychain, UserDefaults или логи. Отмена, фон, смена/блокировка ID, уход со страницы и истечение очищают локальный сеанс. При явном logout отправляется POST /api/v1/identity/session/logout (204); локальный clear происходит до запроса. Если отзыв не подтверждён, серверный токен может жить до ограниченного TTL, явно сообщаем об этом. Не выдавать рабочий login если API недоступен. Этап 02 login UI проверяет сеанс; общего long-lived web data session и sync ещё нет.

## 6. Что требуется от Web-разработчика

1. Не удалять исторические Web accounts/Spaces/Card/Signature. Добавить новые endpoints и миграцию explicit linking; старые endpoints могут сосуществовать, но не выдавать прежнее восстановление как on-chain ownership.
2. Настроить провайдеры, backend security (OIDC, passkey, OTP, state/PKCE, code atomic consumption, revoke, ACL, rate limiting, no-store).
3. Добавить таблицу соответствий сервисной учётной записи и канонического ID, уникальность subject и конфликт linking — явный отказ до подтверждения владения. Не брать identity_id из email. 
4. Отдельно согласовать web-first root/controller и доверенное enrollment/recovery для реальной работы всех защищённых функций. Сохранить реальные сообщения вне blockchain.
5. Пройти негативные тесты: неверные state/PKCE, expiry, replay, duplicate callback, wrong device/chain/audience, revoked key, OAuth substitution, no compromise of native Pass/Chat, failure during commit, account collision.
6. Только после staging проверки на реальных устройствах заполнить `SpyderReviewedBrowserAuthMethods` и/или `SpyderReviewedNativeDeviceAuth` в plist подписанного приложения. По умолчанию пустой список и false. Не включать их удалённым флагом или на основе наличия старого Web API.

