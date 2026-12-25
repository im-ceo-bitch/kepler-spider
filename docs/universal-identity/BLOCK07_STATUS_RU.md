# Spyder iOS — Block 07: Messenger & Pass Preservation

Контрольная точка продолжает 01–06 на исходном commit 41a8a2406667141454637aaea200480420ea90dd. Это реализация и локальная проверка слоя интеграции, не релиз и не заявление о развёрнутой сети.

## Изменения

- Runtime lease Messenger: точный identity ticket (root account + ID + epoch) и отдельная попытка запуска. Идемпотентное согласование между SwiftUI change handler и startup task; закрытие прежнего provider и очищение только временных расшифрованных кешей. Ошибка/результат старого запуска не закрывает и не заменяет новый provider. Локальный профиль проверяется до публикации.
- Живая авторизация через WalletAccess на границе операций, без web bearer и без включения старого Cloudflare backend. Старый дочерний чат не включает native decryption. Inbox, presence, network-name status и приглашения используют текущий ticket. При неподтверждённом запуске остаётся существующая повторная попытка до 30 секунд; Rust exclusive database lease не снят. Быстрый повторный вход может ждать завершения старого native host.
- ChatDetailView и media sheets получают epoch исходной страницы; delayed read/typing, draft, send/edit/forward и attachment transfer не переадресуются новому сеансу. При suspend/reset прежние данные UI не восстанавливаются в чужом контексте. Возвращение в прежний диалог — только для текущего подтверждённого ID и известного контакта. Восстановление сохраняет последний уже записанный encrypted draft, не обещает сохранение последних несохранённых символов при аварийном закрытии.
- Pass: локальный биометрический/системный запрос по-прежнему обязателен независимо от sign-in и общей блокировки. Временный Pass lease привязан к epoch WalletAccess; проверка перед чтением, мутацией, экспортом, sync и публикацией расшифрованных записей. Первичная проверенная привязка существующего legacy vault может изменить epoch в рамках одного синхронно завершённого успешного открытия. Отмена или смена контекста не публикует старый результат. Вход из shortcut отложен до active; устаревшая модалка подключения не открывает новый сеанс.
- Chats, Contacts, Spider Pass, Spyder ID, Spaces, Card, Signature сохранены. Calls скрыта до реального CallKit/WebRTC; группы и финансовые функции не добавлены. Никакой новой внешней auth, миграции, Keychain namespace, SQL schema, смены протокола или перезаписи vault. Существующие системные права, исходники сетевого движка и хранилища сохранены. 98 неизменённых файлов закреплены отдельным SHA-256 baseline. Не обещаем импорт истории старого Cloudflare-провайдера, перенос секретов между устройствами, новое включение AutoFill extension или APNs gateway.

## Проверки

- 105 Python CI tests: 84 passed / 21 skipped / 0 failed; новая группа 6 tests: 5 passed / 1 skipped. Skipped — отсутствует Swift.
- Дополнительные независимые тесты: Mailbox plan 8/8, node inventory 11/11, provision batch 10/10, APNs SQL 8/8, production security 14/14. Source-SQL mailbox checks и libsodium XChaCha20-Poly1305 test vector + rejection (3/3) прошли; это не выполнение Rust или физическая доставка.
- Existing Apple candidate tests: 6 passed, 1 failure (network-preflight needs swiftc), 3 errors (clang/ruby unavailable). Тот же preflight на Block06 имеет ту же ошибку отсутствия swiftc. Не заменять компиляцию «успешными» заглушками.
- Native Swift driver 07 входит в CI для Swift 5/6, но здесь не запущен. Xcode build, simulator, Rust/Cargo, Apple Sign In, APNs, Secure Enclave, Switch/Face ID на iPhone и реальные сеть/офлайн-доставка не выполнены.
- Статический repo verifier: 157 Swift files, 8 asset manifests, без смены entitlement/workflow. Сравнение с предыдущим блоком и пересборка cumulative overlay выполняются до фиксации контрольной точки.

## Обязательная проверка на блоке 08 / перед публикацией

1. Apple SDK: собирать неизменённые production/testflight targets, проверка Swift 5/6 standalone policy и Apple typecheck/link; Rust suite, native ABI, конфигурация доверенной сети и сеть на VPS.
2. Два физических iPhone, разные соединения: подтверждённые ID, приглашение и контакт; Direct P2P, NAT/relay, реальная offline Mailbox delivery, повторная доставка без дубля, read receipt только после commit. Измерить p50/p95; не заявлять скорости до замеров.
3. Закрывать приложение или менять локальный сеанс во время запуска, поиска, отправки, просмотра/загрузки файла и системного запроса Pass. Смена старой/новой попытки не должна открыть чужие данные или закрыть новый provider. Проверить background/foreground, повтор входа с тем же ID и выключенной общей Face ID.
4. Обновление поверх реальной существующей установки: пароли, записи, резервная копия, история Pass, сообщения, draft и контакты остаются доступными после авторизации; испорченный или отсутствующий key — fail closed без замены/удаления. Обязательна отдельная проверка старых 12/24-word аккаунтов и первого binding.
5. APNs gateway и Web native auth/session — реальный подтверждённый контракт и деплой; разрешения/отзыв, неизвестные исходы, отсутствие plaintext. Без ложного успеха. Calls, группы, финансовые и неподтверждённые gateway-сценарии не включать.

Production readiness: **false** до выполнения указанных gates. Один ZIP 01–08 после следующего блока по просьбе владельца.
