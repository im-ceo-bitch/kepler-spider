# Установка и приёмка Spyder iOS 01–08

## 1. Установка

- Сделайте резервную копию текущей ветки. База архива — commit 41a8a2406667141454637aaea200480420ea90dd. Если после него внесены независимые правки, проверьте diff до наложения.
- Загрузите **только** console-update-spyder-universal-identity-block01-08.zip в корень репозитория. Не устанавливайте прежние 01–07 ZIP. Дождитесь успешного Console — Auto Unpack Update. Проверяйте diff; workflow сам не заменяется архивом.
- Запустите вручную Spider Messenger — Candidate validation. Job candidate-tests должен быть зелёным; release-approval намеренно остаётся blocked, пока не выполнена реальная приёмка. Наличие source candidate не является разрешением на публикацию.
- Дополнительная воспроизводимая проверка на машине с Xcode, Swift, Rust и зависимостями:

```bash
python3 ci/verify_production_snapshot.py
python3 -m unittest discover -s ci/tests
python3 ci/verify_spyder_web_contract.py --web-openapi /path/to/current-web-openapi.json
python3 ci/messenger_acceptance.py --output ../spyder-acceptance-01 --rust --network-config /path/to/reviewed-network.json --web-openapi /path/to/current-web-openapi.json
```

Папка отчёта должна быть новой, вне репозитория. Сравнение доказывает только структурное совпадение документации, не наличие сервиса. Проводить HTTP и security e2e отдельно на выделенном тестовом стенде. Не сохранять credentials, device tokens, root keys или реальные секреты в репозитории или отчётах.

## 2. Web и блокчейн

- Согласовать 35 операций openapi-block06.json с актуальной веткой Web, включая 31 пока отсутствующую в предоставленном Web v07 snapshot. Согласовать 4 общие операции, базовый URL и схемы; актуальное состояние production неизвестно.
- Web-приложение должно владеть собственным подтверждённым OAuth/Passkey/OTP flow, native использует одноразовый challenge/exchange, точный redirect, proof и отдельно scoped bearer. Backend обязан атомарно сопоставлять стабильный ID, запретить повторную привязку чужого ID, проверять роли, expiry/replay и отзыв. Не возвращать cookie/CSRF-сессию как native bearer.
- Прогнать новый iOS ID, старый seed-based ID, web-first ID, Apple/Google/email/passkey, cancel, expiry, replay, offline, duplicate, linking, revocation, logout/delete и восстановление на другом устройстве. Нет обязательного показа 24 слов на первом запуске. Не включать reviewed browser/native flags до реального соглашения, настройки providers и этих тестов.
- Подготовить реальные проверенные bootstrap/relay/mailbox/registry, genesis, chain commitment, sponsor/submission и APNs. В существующем TestFlight workflow обязательны reviewed SPYDER_MESSENGER_NETWORK_JSON и SPYDER_SIGNAL_DISTRIBUTION_APPROVED (после независимого обзора условий распространения Signal, не устанавливать искусственно).

## 3. Два физических iPhone

- Новый пользователь без сети: создать локальную идентичность, отложить Genesis, открыть ID, Spaces, Card, Signature, Pass. Убедиться, что имя и публичная страница не обозначены зарегистрированными. Выключить/перезапустить, вернуться к Genesis, закончить регистрацию; проверить отсутствие второго runtime и дублей регистрации.
- Обновить существующую установленную версию: разблокировка, старый root/seed, секреты Pass, AutoFill, переписки и история, вложения; не удалять исходную БД/Keychain. Проверить lock/background, смену сеанса, отмену и повтор.
- Web-first ID / iOS-first ID: восстановление доступа, связывание устройств, revocation и доказательство одного стабильного ID. Клонирование seed/ID или привязка чужого аккаунта недопустимы.
- Spaces: редактировать Personal/Business/Friends, preview/publish, конфликт версий, роли, запрет чужой мутации, видимость; публичный Safari.
- Card: export PNG/PDF/vCard, QR и NDEF payload, актуальная публичная ссылка, отзыв/ротация; физическая запись NFC и Wallet остаются отдельно deferred.
- Signature: подписать оригинал, проверить detached proof, изменить 1 байт и получить отказ; чужой receipt, revoked, stale, business role, offline verification и сканер. Не считать локальную подпись идентифицированной или квалифицированной электронной подписью.
- Messenger: direct, relay за NAT, offline mailbox, offline first contact, дубль, подтверждение, повтор после перезапуска, APNs, вложение, потеря сети и смена Wi-Fi/mobile. Не заявлять скорость, надёжность, отсутствие серверных зависимостей или E2EE-приёмку сверх измеренных данных. Calls, groups и финансы не включены в текущую поставку.

## 4. До App Store

- Закрыть RELEASE_GATE_V1.json и исторические Messenger gates фактическими доказательствами, не редактировать их для обхода запрета.
- Проверить архив Xcode, signing, entitlements, privacy manifest всех SDK, privacy labels/политику, необходимые пользовательские соглашения, удаление аккаунта/отзыв, поддержку и злоупотребления, лицензии и независимый аудит безопасности. 
- Только после выполнения сборочных и сетевых требований вручную использовать Spider Messenger - TestFlight для тестирования. TestFlight не равен production. Не публиковать неподтверждённые функции.
