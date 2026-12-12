# Spyder Wallet — Block 03 / Bitcoin & Solana Engine

Накопительный патч 01–03: распаковать в корень исходного `kepler-spider-main` либо поверх предыдущих патчей. Патч содержит только изменённые/добавленные файлы. Workflow и хранилище seed не меняются. Блок — реализация ограниченного базового контура Mainnet, **не релиз для хранения реальных средств**.

## Bitcoin
- Существующий BIP-84 receive address, проверка соответствия сжатому secp256k1 public key (HASH160). BIP-143 SIGHASH_ALL, строгая DER low-S, SegWit witness и локальный txid. Источник P2WPKH; получатели P2PKH/P2SH, P2WPKH/P2WSH, P2TR, проверка Base58Check/Bech32/Bech32m. Lightning и testnet не реализованы.
- Blockstream и mempool.space: проверка genesis, согласование подтверждённых UTXO, суммы и locking script; выбираются до 32 входов. Комиссия в сатоши, консервативный размер, ограничение 500000 sat и 500 sat/vB, dust 546 sat. Сдача на существующий проверенный адрес (осознанно не новый HD change address: прежний инвентарь не сканирует цепочку сдачи). Это снижает приватность, но не скрывает сдачу при восстановлении. Шесть подтверждений по двум провайдерам; не абсолютная финальность.
- Нет RBF/CPFP, PSBT/hardware wallet, мультиадресного сканирования, coinbase maturity filter и полной истории. Неподтверждённые или непригодные UTXO могут потребовать дополнительной ручной проверки. Согласование публичных API не является SPV-доказательством.

## Solana
- Native SOL SystemProgram.Transfer и обычный SPL Token Program TransferChecked; точные UInt64 lamports/token units. Mint вводится вручную; один пригодный source account на сумму, один существующий активный token account получателя. По двум RPC сверяются owner/mint/decimals/баланс, проверяются genesis, recent blockhash, last valid block height, getFeeForMessage, симуляция только с нулевой подписью. Локальная Ed25519 подпись через CryptoKit с ключом WalletCore и проверкой соответствия адресу. Отправка с preflight, проверка finalized двумя RPC.
- Нет автоматического создания ATA, Token-2022, распределения перевода между несколькими source accounts, приоритетных комиссий или автоматического поиска mint в новом экране. Изменения состояния token account между проверкой и исполнением не исключены. Общая история входящих средств остаётся существующей read-only функциональностью; новая история показывает локальные исходящие операции.

## Безопасность и UX
- Отдельный нативный экран из Home Send и asset detail, явная сеть, полный адрес и сумма, QR с plain address на поддерживаемых устройствах. Face ID/код через существующий WalletVault; закрытие/смена аккаунта/уход в фон инвалидируют локальный scope.
- BTC journal по адресу и общий Solana journal для SOL/SPL. Резерв до первого выхода подписанных байтов за пределы устройства; при неопределённом результате нет автоматической повторной отправки. При отсутствии окончательного статуса блокировка сохраняется (в том числе при истечении blockhash или dropped BTC); безопасное ручное/автоматическое восстановление требует отдельной работы. Журнал локальный, не синхронизируется между устройствами; seed recovery не восстанавливает журнал. Не использовать одновременно один seed на нескольких устройствах без сверки состояния сети. Никаких изменений в приватном хранилище и GitHub Actions.
- Используются публичные RPC; доступность, лимиты, приватность публичных адресов и Mainnet поведение требуют эксплуатационной проверки. Cloudflare и Spider Chain для этих переводов не требуются.

## Проверки
- `python -m pytest -q ci/tests/test_wallet_native_transfer.py ci/tests/test_wallet_tron_engine.py ci/tests/test_wallet_usdt_publication.py ci/tests/test_wallet_address_book_next.py ci/tests/test_spyder_p3_transaction_ux.py tests/test_wallet_block12_integrity.py`: **27 passed**, Swift 5/6 offline driver, independent Python BIP143 fixture, mock RPC, journal, source regression checks.
- `swiftc -frontend -parse` для новых/изменённых Swift-файлов, включая новый XCTest: syntax only, не Xcode build.
- `Tests/WalletNativeTransferSigningTests.swift`: два XCTest для реальной подписи с public mnemonic и проверки совпадения с receive address. Добавлены, **не запускались**: Apple SDK/WalletCore XCFramework недоступны в Linux. Нет симулятора, iPhone, живых RPC или денежных транзакций. Проверка с реальными средствами не проводилась; не использовать значительные суммы до Block 05.

Спецификации: https://github.com/bitcoin/bips/blob/master/bip-0143.mediawiki ; https://github.com/Blockstream/esplora/blob/master/API.md ; https://solana.com/developers/docs/core/transactions/transaction-structure ; https://solana.com/developers/docs/tokens/basics/transfer-tokens ; https://solana.com/docs/rpc/http/getfeeformessage .
