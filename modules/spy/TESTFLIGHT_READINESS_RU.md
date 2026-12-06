# SPY 0.3 — TestFlight readiness hotfix

Основание: исходный репозиторий `kepler-spider-main 2.zip` и накопительный ZIP 01–04. Это overlay-обновление, не полная копия репозитория. Накопительные архивы 01–04 отдельно не нужны.

## Найденные проблемы

- В исходном Wallet отсутствовал `SpyderPassChatCapture.swift`, хотя `SpyderVaultChatView`, `SpyderPassIntelligencePolicy` и CI обращались к нему. Восстановлена консервативная локальная реализация по существующим вызовам; исходная потерянная версия недоступна. Добавлены шесть сценариев к действующему Swift-драйверу.
- `WalletRootView` не передавал обязательный `store:` при создании `SpyderIDVisualPreview`. Добавлен стабильный `@StateObject` и явная блокировка при смене вкладки, уходе в фон и исчезновении корневого экрана.
- Пять тестов исходного репозитория уже падали до SPY: четыре проверяли устаревшую строку lifecycle, один — старый порядок логотипа и старые названия заголовков. Проверки согласованы с текущим интерфейсом; добавлены проверки явной блокировки root-store. Финансовые сценарии и тесты не отключены.
- Стандартный TestFlight workflow генерировал только `project.yml`, поэтому SPY не попадал в сборку. Добавлен отдельный экспериментальный выбор `spy_mode`, device-only подготовка Rust XCFramework и явный Swift include path для C module map. Обычная конфигурация по умолчанию не подключает Rust.
- Автораспаковщик защищает `.github/workflows`: файл workflow приложен в `modules/spy/tools/testflight-stable.yml`, его нужно перенести вручную.

## Установка и проверка

1. Загрузить только `console-update-spy-01-04-testflight-fix.zip` в корень репозитория. Дождаться успешного `Console — Auto Unpack Update` и появления файлов в коммите.
2. Скопировать `modules/spy/tools/testflight-stable.yml` в `.github/workflows/testflight-stable.yml` (заменить существующий файл вручную; не создавать второй workflow). Сохранены старое имя workflow, bundle ID, логика номера сборки, подпись, профиль, export и upload. Если реальный workflow изменялся после предоставленного ZIP, сначала сравнить изменения.
3. GitHub Actions → Spyder Wallet - TestFlight Manual Signing → Run workflow → `spy_mode: validate`. Этот режим не использует Apple secrets, не подписывает и не загружает приложение; он компилирует Rust, проверяет тесты и собирает полный Wallet Release с SPY для физического iOS устройства.
4. После зелёной проверки сохранить/проверить `Cargo.lock` из artifact `spy-validation-cargo-lock`, поместить его в `modules/spy/Cargo.lock` для воспроизводимости. Затем запустить `spy_mode: testflight`, `preflight_only: false`. У обычного режима `off` старый путь сборки без SPY. В обоих экспериментальных режимах разрешена генерация отсутствующего lockfile с предупреждением; это не production supply-chain approval.
5. На устройстве проверить Vault → SPY, создание/открытие с паролем и карточкой, открытие через iOS Files/Telegram, уход в фон, ошибочный пароль и повреждённый файл. Использовать только тестовые данные.

## Фактические результаты локальной проверки

- Базовый репозиторий до изменений: 277 тестов, 5 failures, 1 error, 3 skipped.
- Объединённый репозиторий после исправлений: 277 тестов, 274 passed, 3 skipped, 0 failures/errors. Пропуски: проверки, требующие Apple iOS SDK.
- SPY reference: 28/28 Python; Swift codec: точные байты эталона, обрезка/дописывание/переполнение, оба профиля, 4096 seeded malformed inputs; Swift bindings typecheck и C header syntax check пройдены.
- MessageChain: 7/7 Node tests.
- Swift frontend parse для 188 Console Swift-файлов и Shared в обычном и SPY_EXPERIMENTAL режимах: успешно (не Apple SDK typecheck).
- Сгенерированный XcodeGen YAML и plist проверены на сохранение targets, SwiftPM dependencies, bundle ID, entitlements и старых деклараций типов. YAML workflow и синтаксис 17 shell steps проверены.

## Ограничения

Linux не содержит Xcode, Apple SDK, Cargo/Rust, XcodeGen, Apple signing secrets. Нативный Rust build, Xcode archive, подпись, экспорт, TestFlight upload и runtime на iPhone не выполнены. Нельзя обещать отсутствие любых ошибок сборки. Текущий проект привязан к существующему Xcode 26.6 и macOS runner; их доступность проверяется в CI. SPY остаётся experimental, до независимого аудита не использовать для настоящих секретов. Восстановленный PassChatCapture не является побайтовой копией утраченного оригинала.
