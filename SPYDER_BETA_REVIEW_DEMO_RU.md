# Spyder Wallet — Beta Review Demo V1

Патч поверх kepler-spider-main 4.zip (совместим с ранее выданным ID/Vault V1). Не меняет workflow, entitlements, подпись, реальные кошельки, backend или seed. Изменяет только стартовый экран и добавляет отдельную демонстрационную сессию. Доступна из первого экрана чистой установки: «Открыть демо · Explore demo». Выход уничтожает состояние сессии. Только синтетические данные: не вводить настоящие секреты. Демо не использует реальный движок транзакций, хранилище секретов или сетевой чат.

## Проверка на iPhone
- Чистая установка → Explore demo → Wallet → Send (10.25) → Receive → проверить историю и баланс.
- ID → изменить имя, открыть предпросмотр Sign in with Spyder и Connected Accounts.
- Vault → найти Google, показать пример пароля, добавить/редактировать/удалить запись.
- Chat → ввести тестовое сообщение и открыть Vault.
- Exit → снова Explore demo → исходные тестовые данные. Обычное создание кошелька должно работать как прежде.
- Для фактических функций ревьюер может выйти из демо и создать новый тестовый кошелёк без использования реальных средств. Доступность сетевых, фиатных и аппаратных функций отдельно проверить перед отправкой на review; демо не охватывает их целиком. Sign in with Spyder и Connected Accounts в текущей версии только предпросмотр.

## Beta App Review Notes (English)
Spyder Wallet does not require a conventional username/password account to create a wallet. On the welcome screen, tap “Explore demo” (also shown as “Открыть демо”) to access a local interactive sample session without a recovery phrase or real funds. The Wallet, ID, Vault and Chat sections demonstrate sample balance changes and activity, local identity editing, sample password entry/search/edit/delete, and local messages. Demo transfers and messages are simulated, and sample entries are held only in memory. Sign in with Spyder and Connected Accounts are interface previews, not live integrations. To inspect the real wallet setup and available security features, exit the demo and select Create a wallet; create a new test wallet and use no real funds or credentials. Some network and device-dependent features require additional conditions; contact us if you need further access.

## Validation
Foundation-only demo model compiled and exercised on Linux; Swift parser and ci/verify_repo.py passed. Full CI unit suite not completed in this environment. XCTest added but not run on iOS. No macOS/Xcode, simulator, device, TestFlight or Apple review result verified here.
