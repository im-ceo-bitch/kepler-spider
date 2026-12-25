# Spyder Platform 1.0 — 8 крупных блоков iOS

Согласованный приоритет: ID / Spaces / Card / Signature, сохранить Messenger и Pass. Единая идентификация с id.spyder.ac. Без обязательных 24 слов, финансов и групповых чатов. Существующие Seed-based ID остаются совместимыми.

1. Universal Identity Architecture — контракт, стабильная идентичность, адаптер существующего Keychain и проверенного реестра, узкая подпись для native-входа, сессионная политика, миграция без изменения ключей.
2. Authentication & Genesis — Passkey, Apple, Google, Email OTP, вход своим ID, полноценные состояния регистрации, восстановление после прерывания, интеграция с Web.
3. Spyder ID & Application Experience — ID как основная вкладка, профиль, безопасность и устройства, настройки, RU/EN/UZ, нативный дизайн.
4. Spaces & Studio — пространства, редактор, шаблоны, роли, публикация и синхронизация.
5. Card & Distribution — виртуальные и NFC карты, Apple Wallet при готовности, vCard, печать и материалы распространения.
6. Signature — утверждённый визуальный компонент, сканер, криптоподписывание и проверка, персональные и бизнес-полномочия.
7. Messenger & Pass Preservation — интеграция, проверка сетевой доставки, секретного хранилища и совместимости.
8. Commercial Production & Release — реальная сеть, безопасность, Xcode, TestFlight, физические устройства и публикация.

## Дизайн

Изучен Lattice Mobile (архив 2026-12-23, ClientConfigurator/Sources/Core/DesignSystem.swift). Для последующих НОВЫХ страниц используем принцип системных адаптивных поверхностей и continuous corners: карточка 28 pt, hero 34 pt, компактная карточка 19 pt, контрол 56 pt, компактная иконка 46 pt. Сохраняем существующие токены Spyder WalletTheme (canvas white/#101010, ink #111111/#F5F5F5, surface #F4F4F4/#232323, accent #D71920, pageInset 20). Используем системный шрифт, Capsule/Apple-native навигацию, Dynamic Type, контраст. Не переносим палитру, шрифты, логотипы, активы, бизнес-логику и зависимости Lattice. Не менять текущие экраны в архитектурном блоке 01. Реализация новых страниц — следующие блоки.

## Контрольная точка iOS 01–03

Block 03 продолжает Block 02 без пересоздания корневого аккаунта: основная вкладка ID, профиль и фото, проверенные сетевые статусы, отдельная безопасность/устройства/настройки и локализация. Существующие Messenger и Pass остаются доступны. Технический отчёт: BLOCK03_STATUS_RU.md / BLOCK03_TEST_REPORT.json.

Пользователь ещё не устанавливал обновления 01–02. Следующие блоки продолжаются от накопительной контрольной точки 01–03 на исходной базе 41a8a2406667141454637aaea200480420ea90dd. Пользователь запросил один ZIP с блоками 01–08 после завершения восьмого блока, без промежуточных архивов для загрузки.

## Контрольная точка iOS 01–04

Block 04: Spyder Spaces & Studio, защищённые локальные черновики, нативное редактирование и preview, фотографии и секции, управление публикацией и командой через согласованный, пока не развёрнутый native gateway. Схема совместима с Web v07. Видимость/права/серверные мутации отделены от локального ID. См. BLOCK04_STATUS_RU.md, BLOCK04_TEST_REPORT.json, SPYDER_NATIVE_SPACES_CONTRACT_V1_BLOCK04.md и openapi-block04.json. Следующий блок 05 Card & Distribution использует сохранённые локальные данные или подтверждённые сетевые страницы, не создаёт фиктивные публичные URL. Итоговый ZIP по-прежнему только после 08.

## Контрольная точка iOS 01–05

Block 05: Spyder Card & Distribution — виртуальные/печатные карты личного и бизнес-пространства, выбор сотрудника, реальные QR/vCard/NDEF и PNG/PDF/social exports, видео, управляемые физические ссылки и отзыв. Локальная карточка не публикует сайт; сетевые экспорты требуют текущий проверенный публичный snapshot. Native bearer card gateway пока отключён и не развёрнут. CoreNFC write и Apple Wallet signed pass не представляются готовыми; см. BLOCK05_STATUS_RU.md, BLOCK05_TEST_REPORT.json, SPYDER_NATIVE_CARD_CONTRACT_V1_BLOCK05.md и openapi-block05.json. Далее 06 Signature. Итоговый ZIP только после 08.

## Контрольная точка iOS 01–06

Block 06: Spyder Signature — точный утверждённый native mark и SVG, отдельный локальный P-256 ключ Secure Enclave, подпись оригинального файла и detached JSON/PNG, проверка SHA-256/commitment/подписи/свежего отзыва, сканирование QR, личные и корпоративные сетевые receipts, запросы и отзыв. Локальная подпись не идентифицирует личность, сетевой gateway использует отдельные scopes и остаётся выключенным до приёмки; Web receipt не является on-chain или qualified signature. См. BLOCK06_STATUS_RU.md, BLOCK06_TEST_REPORT.json, SPYDER_NATIVE_SIGNATURE_CONTRACT_V1_BLOCK06.md, openapi-block06.json. Далее 07 Messenger & Pass Preservation. Выдать один ZIP 01–08 после 08.

## Контрольная точка iOS 01–07

Block 07: разграничение native Messenger по точному локальному ID, эпохе авторизации и попытке запуска; проверка живого сеанса перед публикацией асинхронных результатов, прежние ключи и файловое состояние не изменяются. Чат и вложения используют контекст исходного экрана, не чужой новый сеанс. Pass сохраняет независимую LocalAuthentication, принимает первую подтверждённую привязку атомарно и закрывает доступ при изменении эпохи. Существующие Rust-модули, Signal/QUIC/relay/mailbox, SQLite, форматы и системные права оставлены без изменений. См. BLOCK07_STATUS_RU.md и BLOCK07_TEST_REPORT.json. Production gate остаётся закрыт: нет Apple SDK, Rust/Swift build и физической сетевой приёмки. Последний блок 08 — release integration & acceptance; один накопительный ZIP после 08.

## Итоговая контрольная точка iOS 01–08

Заключительный блок исправляет Genesis и передачу владения runtime, добавляет честный локальный режим до сетевой регистрации, полный source-level regression gate, проверку Web OpenAPI, privacy resource и operator runbook. Все восемь исходных блоков собраны накопительно; **production остаётся blocked**. Смотри BLOCK08_STATUS_RU.md, BLOCK08_TEST_REPORT.json, BLOCK08_WEB_COMPATIBILITY.json, RELEASE_GATE_V1.json, BLOCK08_RELEASE_RUNBOOK_RU.md. Единый ZIP относительно исходного commit 41a8a2406667141454637aaea200480420ea90dd.
