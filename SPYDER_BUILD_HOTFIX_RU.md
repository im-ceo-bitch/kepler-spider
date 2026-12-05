# Spyder Wallet — CI hotfix

База: console-update-spyder-native-header-fix.zip (уже установленное обновление).

Причины из logs_128425154839.zip: Composer.swift:146 — SwiftUI type-check timeout; test_wallet_portfolio_ui.py:16 — прежний контракт заголовка.

Исправления: раздельные opaque View-выражения для композиции, анимаций, picker, доступности и lifecycle; явные CGFloat и AnyTransition для панелей. Старый тест проверяет новый горизонтальный заголовок в toolbar, вне ScrollView. Apple SDK gate не отключён.

Проверка: swiftc -frontend -parse -target arm64-apple-ios17.0 — успешно. Linux не содержит Apple SDK; сборка Xcode, TestFlight и тесты на iPhone не выполнены.

Результат локального CI:
```

----------------------------------------------------------------------
Ran 267 tests in 55.907s

OK (skipped=3)
```

Загрузить только этот ZIP через существующий распаковщик поверх последнего обновления. Не менять signing, workflow или данные приложения.
