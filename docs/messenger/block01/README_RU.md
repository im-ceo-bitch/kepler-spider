# Spider Messenger — Block 01 / Wallet Architecture Audit

Дата: 08.12.2026. База: предоставленный `kepler-spider-main 4.zip`. Анализ исходников, не проверка работающего сервера. Этот блок добавляет документацию, воспроизводимые characterization tests и контрольный снимок исходного репозитория. Рабочий код, настройки подписи, UI, данные и деплой не меняются. Он не включает новый Messenger, SNS или Light Node.

## 1. Карта действующего кода

| Путь | Реализация / решение |
|---|---|
| `Console/ConsoleApp.swift` | Создаёт `SpyderChatStore`, APNs delegate и отдельный `SpyderWalletPushStore`. Сохранить жизненный цикл и разделение wallet/chat notifications. |
| `Console/Features/Chats/LegacyChatRouter.swift`, `ChatsHomeView.swift`, `SpyderConversationSession.swift`, `ChatDetailView.swift` | Активный SwiftUI чат — `SpyderDevnetChatsHomeView`, отдельная сессия для выбранной персоны. Сохранить UI, navigation, gate доступа, блокировку/очистку расшифрованного кэша; позже заменить backend под фасадом. |
| `Console/ChatLive/SpyderChatService.swift` | `SpyderChatStore`: профиль, `perform`, регистрация, keys, контакты, поиск, send/load, receipts, медиа, push, присутствие. MainActor, legacy id 32 hex, bearer `id.secret`. Чат и ключи не связаны с BIP-39. Основная граница замены. |
| `Console/ChatLive/SpyderChatEndpoint.swift` | Привязка к одному HTTPS origin; fallback к `kepler-spider.helloiumrah.workers.dev`. Только legacy adapter. Не переносить bearer между origin или в новые узлы. |
| `Console/Security/SpyderMessageCrypto.swift` | TOFU, X25519 ephemeral-to-static, HKDF-SHA256, ChaChaPoly, Ed25519; sender_box и recipient_box. Keychain, отдельные персоны. Не Signal/Double Ratchet, не PQC. Сохранить только для прежней истории до завершения миграции. |
| `Console/ChatLive/SpyderChatAttachment.swift`, `server/src/chat-media.mjs` | Случайный ключ ChaChaPoly на файл, описание и ключ в E2EE envelope; 2 МиБ, TTL 7 дней, quota 8 объектов на владельца / 128 всего в hub. Новому движку нужны resumable chunks, ограничения, локальное безопасное хранение. |
| `server/src/index.mjs`, `server/src/chat.mjs`, `server/wrangler.jsonc` | Один Worker; ChatHub `idFromName('spyder-chat-devnet-v1')` обслуживает профили, handle, контакты, ciphertext, receipts и push. Централизованная точка доступности и доверия к directory/receipt metadata. |
| `Console/LegacyChat/` | Историческая отдельная реализация, включая JSON LocalMessageStore без прикладного шифрования и legacy WebSocket. Не активный маршрут; не использовать для нового обмена, не читать/удалять прежние файлы автоматически. |
| `MessageChain/`, `protocol/`, `relay/` | Исследовательский JS/Cloudflare relay, hash-chain per conversation, операторский devnet token. Не production transport и не глобальный BFT. Не подключать вместо rust-libp2p; не выдавать операторский токен устройствам. |
| `Packages/SpyderCore/Sources/SpyderCore/Identity.swift`, `LocalIdentityStore.swift`, `DeviceRegistry.swift`, `DeviceRevocation.swift` | Уже существует PersonalIdentity, 24-словная BIP-39 совместимость, Ed25519 identity/device certificate и локальные отзыв/реестр. Не менять текущую деривацию или считать локальную подпись доказательством сетевой финальности. |
| `Shared/SpyderID/`, `Console/Security/WalletVault.swift`, `Console/Features/SpyderID/` | Сейф и доступ к секретам. Не передавать seed, recovery key, wallet signing key или пароль в messenger/relay. |
| `Console/SpiderDevnet/SpiderCertifiedWalletClient.swift`, `SpiderDevnetStore.swift`, `SpiderProtocolV1.swift` | Swift HTTPS client, pinned chain ID/genesis, status and finality fields, canonical transaction ID checks. Нет локальной проверки подписей BFT quorum, переходов validator set или Merkle proof. Это gateway client, не Light Node. Дублирующая папка `SpiderDevnet/` вне активного source path `Console`. |
| `Console/Features/Chats/SpyderChatPayments.swift`, `SpyderSPDChatAddress.swift`, `SpyderTransferEnvelope.swift`, `Console/WalletCore/WalletUSDTChatBinding.swift` | Платёжные payload и привязка адресов; сохранить существующие проверки, подтверждения, изоляцию финансового подписания и transfer journal. |
| `project.yml`, `Config/Console.entitlements`, `.github/workflows/` | iOS 17, Swift 5.10, iPhone/iPad/Mac Catalyst, bundle `com.spyder.wallet`. Не меняются в Block 01. |

## 2. Критические ограничения и приоритеты

- P0: потеря исторических данных при отключении legacy: ChatHub хранит последние 300 envelope; `/v2/messages` отдаёт последние 100, `/v3/messages` — retained log с clear_through. Старые данные могут уже отсутствовать; медиа истекают через 7 суток. Ни миграция, ни backup не восстановят удалённые данные. `encryptedCache` — память процесса, не долговременный архив.
- P0: первая выдача peer keys зависит от сервера (TOFU); после pin смена ключа отклоняется. Отсутствуют доказательства привязки к Spyder ID, ротация Ratchet/forward secrecy и post-compromise recovery. Компрометация статического ключа расшифровки может раскрыть исторические envelope. Сервер проверяет форму encrypted payload; проверка Ed25519 подписи находится на клиенте. Не выдавать текущее шифрование за Signal.
- P0: старый ID — случайные 16 bytes; canonical personal ID — 32-byte public key. Нельзя автоматически сопоставить через никнейм, адрес кошелька, seed или сходство имени. Старые `@username` централизованы, смена освобождает старое имя; `_` не соответствует предложенному SNS формату.
- P0: существующая финальность в Wallet зависит от ответа gateway, не от light-client proof. Требуется исходный код актуальной SpiderBFT chain и её форматы доказательств.
- P1: `ChatDetailView` polling 3 s; `ChatsHomeView` 10 s online / 6 s disconnected. `loadMessages` выполняет health + key activation + peer key fetch + history; `sendMessage` также выполняет несколько запросов, затем load. `send()` ждёт сети перед очисткой draft. Нет гарантии мгновенной доставки. Нужны события, durable outbox, immutable message ID, без повторной отправки после ACK loss. Серверная дедупликация действует только в retained log: после pruning старый client_id снова принимается (воспроизведено тестом).
- P1: sender ACK, delivered и read разделены в API, есть проверки авторизации получателя и блокировка. Сохранить эти semantics; сейчас receipt timestamps задаёт hub, а не проверяемая подписанная квитанция. Push — только сигнал, не доказательство доставки.
- P1: для chat HTTPS `URLSession.shared` вместо отдельной policy no-redirect/ephemeral; отдельно тестировать redirects, origin binding и concurrency при смене персоны. Не утверждаем, что произошла утечка.
- P1: звонки WebRTC/CallKit/PushKit в активном chat path отсутствуют. APNs уже есть для chat и wallet. На iOS фоновые/VoIP wakeups зависят от Apple, на Spyder OS — системный daemon. Не обещать независимость от APNs в iOS.
- P1: приватность: текущие персоны, public/private/hidden, limit unknown, блокировки, muted/archived/delete boundaries должны мигрировать отдельно. Нельзя раскрыть private persona через общий публичный ID, автоматически соединить её с main identity или опубликовать платёжный адрес.

## 3. Целевая граница и миграция

`SwiftUI -> ChatFacade (async typed API/events) -> portable Rust core -> crypto/session + encrypted local store/outbox + transport (libp2p/QUIC/relay)`. Identity/SNS resolver использует локально проверенные доказательства Light Node. Media WebRTC/Opus — отдельный engine, signaling через защищённую коммуникацию, независимые STUN/TURN; проверка identity привязывает DTLS fingerprints, для групповых звонков отдельное E2EE решение. UI не показывает транспорт. Не помещать сообщения, receipt, файлы, контакты или их хеши в SpiderBFT. Проверка финальности не на hot path отправки существующей сессии.

1. Снимок исходников, тесты, инвентаризация (этот блок). До релиза провести на устройствах проверку реальных сохранённых identity/contacts/history и замер текущих задержек. Никакие пользовательские данные из архива не экспортируются.
2. Добавить независимый proof verifier (Block 02) и SNS (03) в новых модулях. Новые namespace Keychain и база; старые namespace read-only для мигратора, ни одного автоматического wipe. При locked/corrupt/missing key остановить операцию, не создавать замену. Проверить подписи/chain proof, freshness, trusted checkpoint, rollback и revocation.
3. Каждый legacy профиль получает локальное соответствие `(legacy origin, legacy persona ID) -> new identity/device` только при доказанном владении обоими ключами и consent. Legacy challenge должен подписываться legacy Ed25519; новый challenge — допустимым новым identity/device ключом; обе подписи связаны с одной версированной транзакцией миграции, origin, nonce, expiry и целевой идентичностью. Не раскрывать private persona. Нет proof -> оставить профиль legacy, не объединять. Это проект контракта, отсутствующий сейчас API.
4. Импортировать доступную проверенную историю на устройстве в новую зашифрованную БД, включая ID, направление, timestamps, receipt provenance, настройки, clear boundaries, ссылки и проверенные медиа. Сначала staged copy, атомарный commit, повторяемость, проверка counts/hash и выборочная проверка расшифровки. Без plaintext temporary files, логов или облачных export. Не сбрасывать read/blocked. Старые ciphertext ключи не использовать в новых сессиях.
5. Для обоих участников, прошедших mutual verification, открыть отдельную новую версионированную сессию E2EE. Разделить legacy/new routes и versioned envelopes; не downgrade после неудачи новой сессии. Не dual-send. Отправка/доставка новая только после готовности обеих сторон. Offline очередь фиксируется до отправки, retry одного ID; подтверждение durable relay != delivered; delivered только после authenticated receive и commit, read только по явному показу/политике.
6. Canary в отдельном тестовом профиле, затем opt-in тест iPhone 11 / 13 mini и Catalyst. Rollback только отключением нового route для ещё не мигрировавших диалогов; новые сообщения остаются в защищённой БД, не отправляются повторно по legacy. Старый транспорт отключать только после подтверждённого экспорта/политики retention и готовности клиентов; никакой автоматической очистки.

## 4. SNS / `.spyder` — предварительный проект, не утверждённый окончательно

Имя — публичный alias к постоянному Spyder ID, не новый ключ, не DNS TLD. Предложение: 3–32 ASCII символа `[a-z0-9-]`, без ведущего/замыкающего дефиса; case-insensitive ввод, строгая canonical form. Один основной handle на публичный ID, без SPD/gas, без телефона/email. Изолировать системные имена. Непередаваемость в v1; старое имя tombstone, не переотдавать автоматически. Политика длины, смены, reserved names, privacy и Sybil/anti-squatting остаётся к согласованию. Existing `user_name` не превращать в `user-name` автоматически (коллизия).

Chain record: normalized name -> identity commitment/ID, record version, ownership epoch, status; registry enforces unique claim, authenticated mutation, replay protection, revocation, atomic rename. На chain только публичные данные с осознанным согласием. Contact/payment/device data — раздельные signed capabilities; финансовый alias opt-in. Prefix search indexer — недоверенный, может цензурировать; exact lookup proof через независимые peers; результат поиска verified только после proof against locally verified finalized state + freshness. Existing chats pinned to ID, not name. Не публиковать profile contacts или device network endpoints в публичный реестр.

## 5. Gate перед началом Block 02

Нужен актуальный chain repo или спецификация + vectors: canonical header/chain ID/genesis, validator set and weights, signature scheme/domain, quorum certificate encoding & rules, validator set update proofs, finality/epoch/height, state root algorithm/key encoding, membership/non-membership proof, checkpoint bootstrap/update, peer protocol and proof endpoints, bounds, threat model. Текущий wallet contract — исторический handoff, не источник истины для актуального SpiderBFT. Без этого не создавать фиктивные Merkle proofs или считать RPC `finalized:true` проверенной финальностью. См. `CHAIN_HANDOFF_RU.md`.

## 6. Проверка и обновление

Из корня репозитория:

```
python3 ci/verify_repo.py
node --test server/test/*.mjs
node --test tests/*.test.mjs MessageChain/tests/*.test.mjs
node --test docs/messenger/block01/legacy-characterization.test.mjs
python3 ci/verify_messenger_block01.py
```

Последние тесты документируют legacy limitations, не нормативы для нового протокола. Verifier проверяет неизменность всех файлов исходного ZIP; при дальнейшей разработке изменение baseline ожидаемо, audit script перечислит его. Патч не включает workflow, production sources или delete manifest. Установка в Git — overlay файлов из ZIP в корень репозитория. Имя `console-update*.zip` может запустить существующую auto-unpack цепочку; для данного документального блока предпочтительно ручное извлечение/commit без автоматической сборки. Нативную сборку Xcode/Simulator/TestFlight, реальную сеть и устройства здесь не тестировали; нет macOS/Xcode и актуальной chain source. Не менять номер build для документации.
