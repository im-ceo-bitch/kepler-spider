# Spyder Native Experience 3.0 — Block 01

Дата: 1 декабря 2026. Статус: реализация кода и локальная статическая приёмка; Xcode и визуальная приёмка остаются обязательными перед закрытием релизного блока.

## База и аудит источников

| Источник | Ревизия / происхождение | Решение |
|---|---|---|
| Spyder | `kepler-spider-main.zip`, GitHub ZIP comment `62c7b4d4c654e04f0a6b93d5aa36f5493a6e83bf`, 551 файл, 3 050 744 байта | Основной репозиторий, данные, безопасность, бизнес-логика, дизайн-токены и настройки сборки остаются. |
| Telegram iOS | `Telegram-iOS-master.zip`, GitHub ZIP comment `4334a025cfdfcbf10ed5d98d5f07914797e7c19f`, 40 522 файла, 190 336 817 байт | GPL v2 или более поздняя; архитектурный референс, не включён в приложение. |
| Liquid Glass Examples | `pchelnikov/Liquid-Glass-Examples`, публичная ветка main проверена по GitHub 01.12.2026, 33 примера, MIT | Референс системных API, без копирования кода/ресурсов или добавления зависимости. Архив этого источника не предоставлен; конкретный SHA не зафиксирован. |

SHA-256 входных архивов:
- Spyder: `f14422283dc0509c5e7336f64b3a825b43924e858a0866747af429db278f8b10`
- Telegram: `3371a4bc4c1f385caba64d6d1a1a8345b549c76d05fb851fb6bb039ae116d6b4`

В исходной версии Spyder уже есть системные TabView, NavigationStack, ToolbarItem, List, searchable, sheet, контекстные меню, жесты, темы и базовый glassEffect для композера. Не заменяем их новыми имитациями. Дизайн-стандарт — корневой DESIGN_RULES.md. Hotfix 3.0.1 требует настоящих navigationTitle, а не заголовков, помещённых в кнопку toolbar. Сохраняем этот более поздний контракт: выравнивание системного заголовка решает ОС. На iOS 26 не применяем toolbarTitleAlignment: публичный метод требует iOS 27.2 SDK, а текущий workflow использует Xcode 26.6. Для отдельного изменения выравнивания потребуется визуальная приёмка.

### Telegram: карта зависимостей (для Block 02, без переноса GPL)

Пути внутри `Telegram-iOS-master/`:
- `submodules/ChatListUI/` — 60 файлов; список диалогов.
- `submodules/TelegramUI/Components/Chat/` — 548 файлов; компоненты переписки.
- `submodules/TelegramUI/Components/GlassBackgroundComponent/` — 7 файлов; BUILD требует Display, ComponentFlow, ComponentDisplayAdapters, UIKitRuntimeUtils, AppBundle и MeshTransform.
- `submodules/TelegramUI/Components/LiquidLens/` — 6 файлов; BUILD требует Display, ComponentFlow и GlassBackgroundComponent.
- `submodules/TelegramUI/Components/GlassBarButtonComponent/` — 2 файла; BUILD требует AsyncDisplayKit, Display, ComponentFlow, GlassBackgroundComponent и BundleIconComponent.
- `submodules/TelegramCallsUI/` и `submodules/CallListUI/` — 160 и 10 файлов; не включать в продукт.
- `submodules/TelegramUI/Components/Stories/` — 59 файлов; не включать в продукт.

Это не полный граф зависимостей Telegram: его уточнение для конкретного маршрута входит в Block 02. Запрещено копировать фрагменты GPL, ресурсы Telegram, движок связи или серверные протоколы без отдельного лицензионного решения. Независимая реализация на публичных API не требует переноса этих модулей. Лицензионная политика будущего распространения производного Telegram-кода не утверждена; прямой перенос заблокирован. Для MIT-кода при будущем копировании сохранить соответствующее авторское и лицензионное уведомление. Код блока написан для существующего Spyder с использованием публичных API, а не импортирован из галереи. Не снимаются существующие ограничения прав на artwork из `Packages/SpyderNativeCollection/NOTICE.md`.

Источники: https://telegram.org/apps, https://core.telegram.org/api/obtaining_api_id, https://github.com/pchelnikov/Liquid-Glass-Examples, https://github.com/pchelnikov/Liquid-Glass-Examples/blob/main/LICENSE, https://developer.apple.com/documentation/SwiftUI/Applying-Liquid-Glass-to-custom-views, https://developer.apple.com/documentation/swiftui/view/toolbartitlealignment(_:).

## Реализация

`Console/Design/SpyderNativeExperience.swift` — общий слой:
- `SpyderNativeTabPolicy`: оригинальный системный TabView; системное сворачивание на iOS 26+ только на корневом списке чатов в компактной ширине без модального окна, с исключением Reduce Motion и accessibility Dynamic Type. На других вкладках — `.never`, на iOS 17–18 — прежняя системная панель. Отдельные wallet/network path и очистка приватной вкладки сохранены.
- `SpyderNativeControlGroup`: общий GlassEffectContainer для соседних контролов, без собственного рендеринга; обычный контент на старых OS и при Reduce Transparency.
- `SpyderControlGlass`: системный glassEffect только на контролах; реакция только на доступные интерактивные элементы; непрозрачная семантическая поверхность при Reduce Transparency/старой ОС.
- `SpyderNativeComposer`: общая нижняя панель чата и локального Vault Chat, сохранены собственные callbacks, FocusState, draft, безопасная область, privacy shield, очистка при блокировке. При старой ОС стандартный bar, при Reduce Transparency непрозрачный canvas.
- `spyderNativeSheetChrome`: общий индикатор системной sheet, без изменения detents, dismiss, аутентификации или действий.

Изменения применены к WalletRootView, Review Demo, WalletHomeView, ChatDetailView, SpyderVaultChatView, WalletSettingsView и WalletCatalogViews. Нейтральный tint общей навигации, красный остаётся фирменным CTA. Вторичные быстрые действия кошелька используют native glass; основное действие отправления и баланс не меняются. Общие компоненты не получают доступ к данным кошелька/сейфа, ключам или сети. Верхние toolbar, search, List, swipe и системные transitions сохранены, поскольку уже нативные. Произвольные morph/union/новые экраны не добавлены: подключать такие переходы только к реальным утверждённым сценариям Block 02/03; системная реакция и композиция glass уже работают на уровне API.

## Контракт следующих блоков

02: Messenger Experience — существующий MessageChain и SpyderChatStore, адаптация списка/переписки/профилей/вложений; без Calls/Stories; голосовые сообщения не исключать. Не заявлять поддержку серверных групп, каналов, ботов, вложений и других функций, пока не подключены фактические API. 03: Wallet/Vault/Spyder ID — собственные функции и данные, визуальная адаптация. 04: интеграция и регрессии. Никакого Telegram backend или смены Bundle ID.

## Проверки и обязательная приёмка на Apple SDK

Запустить `python3 ci/verify_repo.py`, `python3 -m unittest discover -s ci/tests -p 'test_spyder_native_experience_block01.py'` на macOS с выбранным Xcode 26.6. Новый Apple SDK test выполняет typecheck двух файлов foundation (на Linux пропускается). Существующий workflow TestFlight не меняется. Для сборки на macOS: `xcodegen generate --spec project.yml`, затем `xcodebuild -project Console.xcodeproj -scheme Console -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build` с установленными/доступными зависимостями. Визуальная приёмка: iPhone 11, iPhone 13 mini; light/dark/system, RU/EN, Dynamic Type, Reduce Motion, Reduce Transparency, VoiceOver. На iOS 17/18 проверить стандартную нижнюю панель и композер без glass; на iOS 26 проверить сворачивание чатов, возврат на Wallet, Vault и ID, возврат жестом, клавиатуру, доступ к меню и модальным страницам, входящие push/deep link, отсутствие прежних данных Vault при переключении вкладки/блокировке. Проверить реальный transfer flow без реальной отправки денег и не менять ключи. Отдельно проверить iPad/Catalyst при доступности.

При отсутствии Xcode сборка и визуальная приёмка не считаются пройденными. Не заявлять готовность production/TestFlight до получения фактических результатов. Никаких изменений CI, backend, Keychain, seed, криптографии, серверов, App Group, entitlement, plist или project.yml.

### Фактически выполнено на Linux

- `ci/verify_repo.py`: PASS (145 Swift-файлов в Console, 10 asset manifests, сохранены app plist, App Group и Keychain entitlement).
- 13 выбранных наборов регрессий: 61 проверка, 59 PASS, 2 SKIP (Apple SDK typecheck), 0 FAIL/ERROR; включены существующие тесты навигации, дизайна, чата, кошелька и Vault, в том числе исполняемый тест модели Vault через Swift.
- `swiftc -frontend -parse` для всех 145 Swift-файлов Console: PASS (синтаксис, не проверка типов SwiftUI).
- Xcode build, Simulator, реальное устройство и TestFlight: НЕ ВЫПОЛНЕНЫ; Apple SDK отсутствует. Не утверждаем, что графические состояния прошли визуальную приёмку.
