# Spider Messenger — Production Experience 1.0 / Block 08

Статус: накопительный инженерный кандидат 01–08, **не production-ready**. Ни одна внешняя проверка не объявлена выполненной. Все прежние незакрытые обязательства сохранены. Обновление не затрагивает финансовые функции, не возвращает Cloudflare и не включает фиктивную вкладку звонков.

## Изменения
- Обновлён устаревший тест маршрутизации авторизации: обязательная локальная сессия, проверка pending Genesis и разбор ссылки перед передачей в главный экран. Старый тест проверял форму `SpyderIdentityOnlyRootView()` до QR binding и останавливал полный unittest.
- Введён фиксированный SHA-256-манифест текущего накопительного снимка, полученный из исходного архива `kepler-spider-main 6.zip` + точных файлов архива Blocks 01–07 + изменений Block 08. Старые манифесты и оригинальный исторический verifier сохранены. Новый CI проверяет именно текущие файлы, запрещает отсутствующие/изменённые/лишние файлы в исходных каталогах, symlink и traversal. Манифест не обновляется автоматически при проверке; это контроль целостности, не цифровая подпись и не доказательство безопасности. При изменении кода после данного снимка нужен явный пересмотр хешей. Временные `.build`, `target`, `__pycache__` исключены. GitHub workflows не перезаписываются и не закреплены в новом manifest.
- Активный `verify_block10.sh` вызывает актуальный Swift/Python/SQL/Node suite и сохраняет Cargo `--locked` matrix, включая Signal, MLS, FFI, server-fixtures и production features. Исторический тест удалённого ChatHub не исполняется в текущем кандидате: его исходник и прежний verifier оставлены для отдельного исторического аудита. Добавлены проверки native C ABI double, Swift provider typecheck, checkpoint и account operation. Подлинная Apple SDK компиляция требует macOS. Режим release по-прежнему жёстко заблокирован.
- Rust Push Gateway: требуются абсолютные пути, файлы сертификата/конфигурации/Mailbox и mutable state DB должны быть раздельными, включая канонические пути и hardlink inode на Unix. Новый Rust regression test добавлен, но не исполнен: Cargo недоступен. Доверенный приватный каталог и остановка процесса перед редактированием остаются необходимыми; это не защита от конкурентной замены файлов в недоверенном каталоге.
- Обновлены причины 14 прежних release gates и добавлены явные gates групп, Nearby, moderation и данных. Все 18 заблокированы. Старые документы не переписываются задним числом.

## Проверка
```sh
python3 ci/verify_production_snapshot.py
python3 -m unittest discover -s ci/tests -v
bash ci/verify_messenger_testflight.sh local
node --test MessageChain/tests/*.test.mjs
bash ci/verify_messenger_testflight.sh rust
# На macOS: полный unsigned compile/link candidate (не публикация)
bash modules/spyder-communication/tools/verify_block10.sh rust
# Намеренно ненулевой код до независимой приёмки
python3 ci/messenger_release_status.py
```
В GitHub Actions сначала вручную запустить **Spider Messenger — Candidate validation**, не TestFlight upload. Это использует существующий workflow. `testflight-stable.yml` в корне — не активный workflow; архив не меняет `.github/workflows`. Перед TestFlight нужны реальные reviewed network JSON, одобрение лицензии libsignal и действующие credentials. Никаких фиктивных секретов или самовольного деплоя.

## Открытые требования приёмки
- 01: реальное создание двух ID и имён, профили, QR-перенос и отзыв.
- 02: развёртывание независимых relay/mailbox/discovery, автоматическое размещение, первый офлайн-контакт, network failover, приватные маршруты.
- 03: E2EE группы, удаление у всех, исчезающие сообщения, полная история и provenance пересылки.
- 04: большие и offline-вложения, реальные звонки, WebRTC/TURN/CallKit, завершение voice UX.
- 05: автоматический authenticated APNs enrollment/rotation/revoke, реальные push и background tests.
- 06: Nearby без интернета, запросы, публичные профили.
- 07: глобальная блокировка/жалобы, trusted devices, encrypted chat backup, независимое удаление Messenger, документы и оператор поддержки.
- 08: locked Cargo, реальный Xcode/IPA, физические iPhone, независимый аудит/фаззинг/нагрузка/лицензии, миграция и App Store readiness.

Критерий пилота: два новых пользователя на физических iPhone создают Spider ID, находят друг друга, обмениваются зашифрованными сообщениями при разных сетевых условиях и подтверждают получение после разблокировки. Проверить смену/отзыв устройств и отсутствие доступа к чужим Pass данным. Не использовать для критических сообщений и единственных копий данных. Для скорости измерять p50/p95 от локального commit до подтверждённого сохранения на получателе; APNs принятие и Mailbox receipt не равны доставке на устройство.
