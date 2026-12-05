# Spyder Wallet — аудит сборки 2026-12-05

## База

Восстановлены исходный `kepler-spider-main 5.zip` и накопительное обновление `console-update-spyder-native-header-fix.zip`, затем `console-update-spyder-build-hotfix.zip` и `console-update-spyder-icloud-pause.zip`. Это локальная реконструкция, а не прямой checkout текущего GitHub-коммита. Сверены SHA-256 всех 686 файлов реконструированной базы; пропавших файлов нет. Отличаются только пять существующих файлов, перечисленных ниже; добавлена новая проверка и этот отчёт.

## Подтвержденные ошибки

Журнал `logs_128472488824.zip`, шаг 12 Compile and archive iOS Release, Xcode 26.6:
- `SpyderPassSpeech.swift:65`: `cannot assign to value: 'error' is immutable`, `cannot assign value of type 'String' to type 'any Error'`. Внутри `catch` явная запись в `self.error` вместо неявного объекта исключения. Локальное распознавание и отказ от сети неизменны.
- `WalletRootView.swift:167`: `the compiler is unable to type-check this expression in reasonable time`. Корневая цепочка модификаторов разбита на шесть opaque `some View` свойств; типы Binding для sheet и fullScreenCover заданы явно. Порядок всех модификаторов и обработчиков сохранен. Нет AnyView, дополнительных .id, замены состояния, отключения навигации или секретных страниц.
- `PersonalStorageView.swift:136`: предупреждение об actor-isolated role в Task.detached. Значение role захватывается на исходном MainActor до создания задачи. Функция аутентификации, ключи и формат не изменены.

Другие предупреждения исходного лога (неиспользуемое значение, trailing closure, Sendable, устаревшие Keychain API) не являются причиной текущего падения. Не менялись финансовые и Keychain операции ради устранения предупреждений.

## Изменения проверки

- `ci/tests/test_spyder_release_compile_regressions.py`: три защитные проверки известных проблем. Они статические, не заменяют компиляцию SwiftUI.
- `tests/test_spyder_motion_kit.py`: устаревший контракт `!introSeen` заменён проверками фактического алгоритма выбора persisted seen-key для NativeSplashKit и legacy-режимов, сохранены проверки закрытия заставки, добавлена проверка безопасного маршрута WalletUnlockView. Функциональность Splash не изменялась.
- `ci/verify_native_experience_release.sh`: unsigned device Release preflight с отключённым кешем компиляции, отключенным Catalyst и отдельным DerivedData. Существующие CI workflows не изменены.

## Проверки в текущей Linux-среде (Swift 6.2.1, Node 22.16.0)

- Основной набор: 270 тестов, 267 успешны, 3 пропущены (Apple SDK); 79.205 секунд. Три новые статические регрессии запущены отдельно: 3/3.
- Корневой Python-набор: после корректировки старого контракта Splash 31/31.
- Swift frontend parse, по отдельности, все 277 файлов в Console, Shared, Packages, Extensions, Tests: 0 ошибок. Это синтаксическая проверка, не Apple typecheck.
- `ci/verify_repo.py`: 175 Swift-файлов Console, 10 манифестов Assets, ресурсы, plist, entitlements, host-only target: успешно.
- Оба XcodeGen YAML-профиля: разбор, локальные пути к пакетам, source paths, plist и entitlements; iCloud-разрешения по-прежнему отключены.
- NativeComposerKit 17/17, NavigationOverlayKit 16/16, NativeSplashKit 16/16 (Linux-доступные тесты).
- MessageChain 7/7, дополнительные Node-тесты 7/7, сервер npm run check 56/56.
- Bash syntax preflight script: успешно.

## Обязательный release gate

Полной компиляции Apple SDK, подписанного архива, TestFlight и физического Face ID в этой среде НЕ было. Нельзя гарантировать отсутствие новых диагностик Xcode и runtime crash. До публикации инженер должен выполнить на macOS:

```bash
bash ci/verify_native_experience_release.sh apple
```

Этот шаг собирает полный unsigned Release, не меняет сертификаты, не публикует приложение. На GitHub Actions после него требуется обычный TestFlight workflow, с clean_build=true при наличии этого параметра, и успешный подписанный archive/export/upload. Не отключать существующие проверки. После установки на физический iPhone — проверка открытия Spyder Pass после Face ID, повторного открытия, блокировки и возврата с фона. Не удалять существующий кошелёк для проверки. Если процесс падает после Face ID, нужен системный .ips crash report.

## Установка

Наложить ZIP поверх последней версии с `icloud-pause`. Это точечное обновление после накопительных блоков, а не полный исходный репозиторий. Не загружать предыдущие ZIP повторно поверх него. Bundle ID, entitlements, App Groups, Keychain groups, iCloud-pause, финансовые ключи, транзакции, балансы, шифрование и прежний UI не изменены. Не трогать настройки Apple Developer.
