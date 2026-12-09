# Восстановление совместимости Spyder Pass и Unified Account

База: kepler-spider-main 9.zip (SHA-256: e5e2b854210a7e932fd10d4df9ddd483eae648e7df688cd896917127331207c5).
Применять только к этому состоянию репозитория, не поверх более новых параллельных изменений. Сначала сделать отдельную резервную ветку. Загружать один console-update ZIP в корень, дождаться Auto Unpack и запустить TestFlight из нового коммита. Старые накопительные архивы не применять.

## Изменения
- Восстановлены маршруты Wallet/Identity-only, устойчивое восстановление незавершённого onboarding и границы финансовой активации.
- Восстановлены проверка владельца Pass перед публикацией расшифрованных данных и привязка к корневой личности.
- Восстановлены условный запуск и маршрутизация candidate Messenger; release-флаг не включён.
- Один старый тест заставки теперь проверяет эквивалентный новый switch маршрутов; ни один тест не исключён.
- Хеши двух существующих контрольных реестров обновлены только для изменённых путей. Это проверка согласованности, не независимый аудит или разрешение production.
- SIWC, модельный каталог, данные сейфа, криптографические примитивы, подписи и workflow не изменены.

## Проверки
Полный Python-прогон: 301, 298 успешных, 3 пропущены из-за отсутствия Apple SDK, 0 ошибок. После последней локальной корректировки независимости push Wallet повторно пройдены 6 связанных наборов: 22 успешных, 1 пропущен. Swift parse (обычный и candidate), verify_repo.py, контрольный реестр Messenger, MessageChain 7/7 — PASS. Xcode, TestFlight, фактический вход GPT и физические устройства не проверены.

## Хеши изменённых файлов (вход → выход)

`Console/ConsoleApp.swift`
- до: `39d42150c40102653e10b6ad8028b6eab3ade92ad9f996c325c7486e03acdd48`
- после: `65d1e505b0e64dcd1d046a9297b71edcaaa4717aa753a078ecb8d963c656b3a8`

`Console/WalletRootView.swift`
- до: `52d3b6d77c06f31d7c9c7705c99927725bbf742f67d735e18c2e2bc6653c4ca5`
- после: `b466400fa5a1aa0bb826d4d233258e782d03b30343b7338d2fb1b47a74647e98`

`Console/Security/WalletVault.swift`
- до: `36b90890852cc83a38f6396c923c6b6573228559a4488c3f6e4e033bf4339ff9`
- после: `2e1053180b868dec56f3e8502758891e77498176a22d2299c15e844cf9c645dc`

`Console/Features/SpyderID/SpyderIDStore.swift`
- до: `472501573b8ade12537330cb2b8657f6199227d90013d44d82cf95e89ea94d4e`
- после: `dc1298662c53136c6edc0cc2d7dafd440c8355c39700b4f008ac15b40d39eaab`

`Console/Features/SpyderID/SpyderIDVisualPreview.swift`
- до: `1c0ab5a8b2c23fdc787e58745d6cc429b1aa8c0359f1f951fe1bbab6472bc676`
- после: `a24291e80c2cafde5fa86fbe8736c7f1b4b290d0d92a22c3e05365d3c2d8baac`

`ci/tests/test_spyder_native_components_integration.py`
- до: `5195c7036298211d6defcf654305e35210406f701283121958ff5edfddccdc53`
- после: `f2cc5a6a788bbc305e2f5a459f32ecfc09ac0aa8752d0328b508e0bcb206726c`

`docs/unified-account/baseline-overrides.json`
- до: `65301dc5893179e5cbaf539c5b171c1fd660828b8e53eb351ac6bea7b6834285`
- после: `9ecd7f1a1bf6ede0fb87959ba6107345f6e067daa3b9e75d1f8855a22eb33db6`

`docs/messenger/block10/ci-recovery-sha256.json`
- до: `dc45b8ff80d2ab4c82bd6f254d00600e98fbc470e4741e351d6d7e06b21546ad`
- после: `453d97041f63f50fdbdf8e68dce73b42d828422c566cb5de24edff14687a836c`

## Предыдущие ожидаемые хеши реестра Messenger (до исправления)
```json
{
  "Console/ConsoleApp.swift": "d684bf1fbd2604b0b29723736262bfa0b578762c5073b23984cc5773726eef60",
  "Console/Features/SpyderID/SpyderIDStore.swift": "f1b16d7ac4d97e82392949bb769eb9ad99966a4148fed4cb99b4b9a0520275af",
  "Console/Features/SpyderID/SpyderIDVisualPreview.swift": "e29f2efbd15f6f86a0d1db80ae893de636f3c68ad8217cf75de1604626e3e73f",
  "Console/Security/WalletVault.swift": "8528c04205c63a24feca9ad2851c006427a085295c3eaa50bf0a0f5991f0bfd1",
  "Console/WalletRootView.swift": "ae6aa72b64e42e5d71152b01dcbbef2906d5cca881a1007ce8490e6f45432da4",
  "ci/tests/test_spyder_native_components_integration.py": "7de809912d36da32b8cc6ac30cdcd70b40a5fcbdc534b43b66e5c11b5a56d9e9",
  "docs/unified-account/baseline-overrides.json": "65301dc5893179e5cbaf539c5b171c1fd660828b8e53eb351ac6bea7b6834285"
}
```
