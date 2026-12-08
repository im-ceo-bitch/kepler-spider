# Spider Pass — ChatGPT Connection / BLOCK 01

> Историческая инструкция первоначального подключения. Для накопительного BLOCK 02/03 актуальные изменения и ограничения — в `SPIDER_PASS_CHATGPT_BLOCK02_03_RU.md`.

Overlay для `kepler-spider-main 6.zip`. Только первый блок: OAuth через существующий адаптер OpenClaw из Kelvin, отдельное подключение Spider Pass, список моделей и проверка реальным фиксированным запросом `SPIDER_PASS_OK`. Чат с произвольными сообщениями, инструментами сейфа, streaming и интерактивными ответами относятся к следующим блокам. Текущий локальный сценарий сохранения и поиска остаётся доступен, без вызовов Gemini или локальной LLM из чата. Исходные файлы этих движков оставлены для совместимости с существующими конфигурациями проекта; не удаляются архивным overlay.

## Установка в репозиторий

Загрузить один `console-update-spider-pass-chatgpt-block01.zip` в корень kepler-spider. Существующий Console — Auto Unpack Update распознаёт это имя. Проверить изменения и запустить текущий TestFlight workflow. XcodeGen автоматически включает Swift-файлы из Console. Bundle ID, signing, workflows, хранилище и схемы записей не менялись.

## Один раз на доверенном Mac с OpenClaw

Из обновлённого checkout (Python 3.9+):

```sh
python3 tools/spyder-pass/bridge.py configure --executable "$(command -v openclaw)"
python3 tools/spyder-pass/bridge.py pair
python3 tools/spyder-pass/bridge.py serve
```

Последняя команда запускает foreground bridge на 127.0.0.1:8766. Для постоянной работы можно установить собственный launchd job после живой проверки. Не закрывать процесс при тесте. Kelvin не меняется. Используется отдельная директория `~/.spider-pass-chatgpt` с правами 0700; ключ пары хранится на Mac только в виде SHA-256, OpenClaw хранит собственные OAuth-данные в изолированном профиле. Профиль не переносится из Kelvin автоматически.

Настроить приватный HTTPS reverse proxy на этот порт. Например, на уже настроенном Tailscale, **только если порт 8443 свободен и не занят Kelvin**, можно использовать `tailscale serve --bg --https=8443 http://127.0.0.1:8766` (проверить `tailscale serve status` и доступность команды в установленной версии). В iPhone вводится HTTPS origin, например `https://your-mac.example-tailnet.ts.net:8443`, без пути. Не использовать Funnel, публичный reverse proxy или прямую публикацию HTTP-порта. iPhone должен иметь доступ к этому частному адресу. HTTPS с обычной проверкой сертификата; нет ATS-исключений и перенаправлений. Не публиковать ключ пары в GitHub, чате или логах.

## На iPhone

1. Разблокировать Spider Pass → меню `…` → ChatGPT.
2. Ввести приватный HTTPS origin, Workspace UUID и Pairing token, показанные на Mac. Сохранить.
3. Нажать «Подключить ChatGPT». Если OpenClaw выдаёт поддерживаемый device code, открыть официальный адрес OpenAI и ввести код. После Safari вернуться в Spider Pass и снова открыть настройки ChatGPT (если сейф заблокировался — разблокировать). OAuth-операция продолжает работать на Mac, даже когда экран закрыт. Явная отмена останавливает отслеживаемую операцию.
4. Выбрать доступную модель, нажать «Проверить модель». Зелёный статус не имитируется: `VERIFIED` выставляется только после корректного ответа CLI. Если bridge перезапущен, при открытии настроек восстанавливается сохранённый профиль и проверяется сохранённая модель. Повторная авторизация требуется при истечении/отзыве OAuth.
5. «Отключить аккаунт» выполняет logout в отдельном профиле. «Удалить подключение с устройства» удаляет ключ пары из Keychain iPhone, но не отзывает его на Mac. Для отзыва `python3 tools/spyder-pass/bridge.py revoke`; желательно сначала выполнить logout. Новая пара создаёт новый профиль; старые OAuth-файлы остаются на Mac до явного удаления владельцем.

## Границы безопасности

- На BLOCK 01 HTTP-маршрут принимает только status/start/inspect/test/cancel/disconnect. `prompt`, файлы, история, база, произвольные инструменты отклоняются. Фиксированный тестовый запрос не содержит данных пользователя.
- Ключ пары в Keychain iPhone — WhenUnlockedThisDeviceOnly. OAuth-токены остаются в OpenClaw на Mac. Маскированный email возможен в ответе статуса. Нет автоматического fallback на платный API. Нет наследования API-ключей окружения.
- Изоляция профиля не равна OS sandbox; доверенный OpenClaw и Mac обязательны. Реальные CLI-команды и формат ответа должны быть подтверждены на установленной версии. Browser-only callback не поддерживается этим адаптером.
- Динамические логотипы (BLOCK 05): при первом появлении нового публичного сервиса ChatGPT предлагает идентификатор/публичный домен; приложение загружает проверенный ресурс, кэширует локально по идентификатору и повторно использует. Секретные значения, email, путь к записи или приватный URL не отправляются источнику логотипов. Логотип и карточка связываются с записью; отсутствие сети не мешает сохранению. Это согласованное требование, ещё не реализованное в BLOCK 01.

## Проверки в Linux

```sh
python3 -m unittest discover -s tools/spyder-pass/tests -v
python3 -m unittest discover -s ci/tests -p 'test_spyder_pass*.py'
swiftc -typecheck Console/Features/SpyderID/SpyderPassChatGPTClient.swift
swiftc -frontend -parse Console/Features/SpyderID/SpyderPassChatGPTSettings.swift Console/Features/SpyderID/SpyderVaultChatView.swift
swiftc Console/Features/SpyderID/SpyderPassChatGPTClient.swift tools/spyder-pass/tests/swift/ConnectionChecks.swift -o /tmp/pass-connection-checks && /tmp/pass-connection-checks
```

Результаты: 13/13 тестов Python (включая имитатор CLI и HTTP bridge), 21/21 существующих тестов Spider Pass, Swift typecheck транспортного клиента, Swift parse изменённых SwiftUI-файлов и исполняемые проверки контракта — успешны. Xcode/SwiftUI typecheck, Simulator, TestFlight, реальный OAuth/OpenClaw, устройства и private HTTPS не проверялись. Нельзя гарантировать отсутствие ошибок сборки до реального Xcode build. Нет подтверждения тарифа только по OAuth; доступность определяется реальным запросом модели. До production-приёмки пройти живой сценарий входа, отмены, квоты, восстановления после Safari/перезапуска и выхода.
