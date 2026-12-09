# Spyder Pass — BLOCK 15 / Responses SSE Fix

Точечное обновление после Unified Account Build Repair. База: kepler-spider-main 9.zip + console-update-spyder-unified-account-build-repair.zip. Не устанавливать прежние накопительные ZIP. В архиве только PassSIWC.swift, PassSIWCContract.swift, существующий Swift-драйвер тестов и этот документ.

Наблюдение на iPhone: MODEL_RESPONSE · INVALID_MODEL_RESPONSE. Каталог моделей больше не является местом отказа. Точное тело ответа сервера неизвестно. Исправлены обнаруженные недостатки SSE-декодера, но не доказана причина конкретного отказа.

- Обработка фрейминга SSE (LF/CRLF/CR, BOM, именованные события, UTF-8, многострочные data).
- Извлечение финального текста assistant/output_text из response.completed, даже если промежуточные delta не получены. Итоговый текст заменяет, а не дублирует delta. Явно ошибочный статус отвергается; отсутствие дублирующего status не отвергает валидное событие завершения.
- Успех требует терминального response.completed и непустого текста; обрыв, отказ, incomplete или malformed SSE не активируют чат. Лимиты памяти сохранены.
- Диагностика причин, в том числе UNEXPECTED_JSON, UNEXPECTED_HTML, MISSING_COMPLETION, EMPTY_OUTPUT_TEXT, INVALID_EVENT_JSON, STREAM_FAILED, STREAM_INCOMPLETE и структурированные коды ошибок подписки. Без публикации тела ответа, токенов, паролей или текста запроса.
- Сохранён официальный POST /v1/responses, OAuth access token, stream=true, store=false. Нет платного fallback или статической подмены моделей.
- OAuth-регистрация, Keychain, каталог, UI, Wallet, Messenger, Spyder ID, workflow, криптографическое хранилище и Bundle ID не изменены.

Документация: https://developers.openai.com/siwc/token-sharing-open-source/models-and-inference и https://developers.openai.com/siwc/token-sharing-open-source/errors-and-recovery

После Auto Unpack собрать новый TestFlight и нажать «Проверить подключение» с уже сохранённой авторизацией. Не удалять приложение и не входить повторно без явной ошибки авторизации. При отказе передать строку диагностики, но не токены.

Проверки: 116 исполняемых сценариев SIWC, 4 теста MobileSIWC, Swift syntax parse, verify_repo.py. Реальный API-вызов с подпиской пользователя, сборка Xcode и устройство недоступны.
