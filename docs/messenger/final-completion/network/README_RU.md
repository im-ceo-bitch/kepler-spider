# Spider Messenger — Final Completion 01 / Network

Инженерное накопительное обновление поверх Production Experience 01–08, **не готовая production-сеть**. В нём сохранены восемь блоков и запрет на Cloudflare backend, финансовые функции и фиктивную вкладку звонков. Исходные workflows и Cargo dependencies не меняются.

## Реализовано

- Directory failover: зеркало, вернувшее синтаксически правильный, но отвергнутый native Light Node signed binding, больше не блокирует остальные зеркала. Следующее зеркало запрашивается лениво только после явного `command rejected`, максимум восемь попыток. Адреса отвергнутой записи не устанавливаются. При отмене, смене сессии, неопределённом I/O и некорректном native reply попытка прерывается. Существующие проверки владельца имени, pinned transport, device enrollment, свежести доказательств и Signal session не ослаблены. Это не новый протокол публикации профиля, и failover не означает доступность prekey offline.
- Rust Mailbox: новая операторская команда `register-batch-local` для 1–128 записей одного узла. Единая транзакция с проверкой admission, уникальности, лимита узла и неизменности writer commitment. Продление lease теми же capabilities, откат всего пакета при конфликте, сохранение существующих TTL и лимитов. CLI не выводит capabilities. Сетевой Register остаётся запрещённым. Rust-тест добавлен, не выполнен в этой среде.
- Операторский `deploy/messenger/provision_batch.py`: собирает приватные файлы регистрации в один пакет; обновляет APNs routes для существующих непросроченных Mailbox в рамках одного private config, отклоняет конфликт владельца токена и повторяющиеся записи. Требуются доверенные операторские входы; владение APNs-токеном на устройстве инструмент не удостоверяет. Нет внешнего HTTP endpoint. Не выдаёт локальное обновление config за доставку APNs.

## Пилотная эксплуатация (на действующих Linux-узлах)

Сначала проверенный locked build бинарников. Для каждого узла отдельно, в доверенном административном каталоге с правами 0700, собрать только его приватные регистрационные записи (см. `docs/messenger/production-experience/block02/README_RU.md` и `mailbox_plan.py`):

```sh
python3 deploy/messenger/provision_batch.py mailbox-batch /private/batch.json /private/a.register.json /private/b.register.json
# Остановить именно этот Mailbox daemon; исключить других писателей БД.
spyder-mailbox register-batch-local /var/lib/spyder-mailbox/mailbox.sqlite /var/lib/spyder-mailbox/admission.hex /private/batch.json
# Возобновить daemon и проверить доступность закреплённого PeerId.
```

Операторские файлы read/write commitments чувствительны: не помещать в Git, архив обновления, публичный каталог, DHT, логи или сообщения. Не объединять записи разных узлов без явного операторского контроля. Пакет можно повторить для renew, но нельзя считать восстановленным содержимое уже истёкшего Mailbox. Срок lease — 30 дней, TTL сообщения — до 7 дней, прежние квоты остаются. Команда не предназначена для вызова из пользовательского приложения.

Для APNs, после проверки владельца устройства доверенным оператором, остановить соответствующий Gateway и передать приватный JSON-массив объектов `mailbox` (64 hex, публичный хеш read capability) и `token` (APNs-токен, приватно). Не передавать read capability в push config. Проверить стабильное состояние БД; выполнить:

```sh
python3 deploy/messenger/provision_batch.py push-batch /private/push-config.json /private/routes.json --gateway-stopped
# Перезапустить Gateway; выполнить его dry-run и отдельно испытать APNs.
```

`--gateway-stopped` — подтверждение оператора, не автоматическая проверка процесса. Один файл конфигурации обновляется атомарно; глобальная транзакция между независимыми узлами не обещается. Не менять существующие маршруты чужого токена; использовать ранее подготовленный операторский rotate/revoke. Проверить конфигурацию APNs, topic и сертификат на реальном хосте.

## Проверки

```sh
python3 deploy/messenger/test_provision_batch.py
python3 modules/spyder-communication/tools/verify_mailbox_sql.py
bash ci/verify_messenger_testflight.sh local
# Отдельно на машине с Cargo:
cargo test --locked --manifest-path modules/spyder-communication/Cargo.toml --lib batch_registration_tests
bash modules/spyder-communication/tools/verify_block10.sh rust
```

Все результаты локальных проверок отделять от Xcode, Rust, физических устройств и фактических сетевых проверок. Не считать загруженный ZIP действующим развёртыванием.

## Не закрыто

Автоматическая регистрация Mailbox обычным пользователем и authenticated capability exchange, офлайн prekey для первого знакомства, автоматическое продление lease из клиента, подписанная публикация профилей и обновление каталога, автоматическая авторизованная подписка APNs и dedup между независимыми узлами, реальное развёртывание и проверка двух iPhone. Для них нужны протокол допуска с ограничениями на злоупотребления, доказательства привязки устройства, безопасный обмен capability без публичного read-токена, отзыв и обновление ключей. Не заменять это открытой регистрацией либо общим admission-токеном в приложении. Никакие production gates не закрыты. Блоки Communication Completion, Identity & Privacy Completion и Final Production Acceptance ещё не начинались.
