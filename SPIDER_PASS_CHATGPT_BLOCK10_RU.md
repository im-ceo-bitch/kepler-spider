# BLOCK 10 — Native Sign in with ChatGPT

## Что меняется
Основная карточка ChatGPT открывает экран нативного OAuth и автоматически начинает авторизацию при первом входе. В обычном интерфейсе нет полей URL, UUID, ключа bridge или API key. После callback приложение проверяет state, PKCE, nonce, подпись RS256 ID token (ключи только из официального JWKS), issuer/audience/expiry, выданные scopes. Оно получает каталог моделей аккаунта, выполняет реальный запрос проверки и только тогда разрешает чат. Токены и refresh хранятся отдельно в Keychain ThisDeviceOnly; выбранная модель сохраняется. Приватные операции, локальное хранилище и фильтры облачных данных не изменены. Ответ читается как SSE и принимается только после response.completed; существующий renderer получает завершённый структурированный ответ (это не потоковая отрисовка текста).

## ВАЖНО: необходима настройка разработчиком перед рабочей сборкой
В исходниках **нет выданного OpenAI OAuth client ID для Spider** и подтверждённого callback-домена. Не используйте чужой client ID, API key, произвольные callback URL или динамическую desktop-регистрацию с loopback на iPhone. Без этой настройки UI покажет SIWC_NOT_CONFIGURED; вход не начнётся. Этот ZIP не разворачивает сервер и не регистрирует приложение у OpenAI.

1. Получите доступ к Sign in with ChatGPT и зарегистрируйте публичный мобильный OAuth client для Spider с разрешением ChatGPT plan usage (identity-only недостаточно). Укажите точный HTTPS callback на принадлежащем вам домене. В зависимости от доступности продукта требуется одобрение OpenAI. https://developers.openai.com/siwc/request-client-id
2. В Apple Developer включите Associated Domains для существующего app ID `com.spyder.wallet`, обновите provisioning profile в существующем процессе подписи. Используйте реальный App ID prefix из Apple Developer (обычно Team ID). Новый bundle ID не создавайте.
3. В корне репозитория выполните скрипт с **реальными** значениями (шаблоны ниже не рабочие значения):

```
python3 tools/spyder-pass/configure_mobile_siwc.py \
  --client-id YOUR_ISSUED_OAIAPP_CLIENT_ID \
  --redirect-uri YOUR_REGISTERED_HTTPS_CALLBACK \
  --app-id-prefix YOUR_APP_ID_PREFIX \
  --aasa-output /tmp/apple-app-site-association
```

Скрипт записывает публичный client ID и callback в `Config/Console-Info.plist`, дополняет Associated Domains в двух существующих entitlements и генерирует AASA. Проверьте изменения, опубликуйте/объедините AASA на том же HTTPS-домене по `/.well-known/apple-app-site-association` (JSON, без редиректов; не уничтожайте ранее существующие привязки). На callback-пути не логируйте параметры OAuth и не отдавайте сторонние скрипты. Подтвердите, что профиль подписи разрешает новые entitlements. Обычный ZIP не меняет entitlements или Info.plist самостоятельно, чтобы не сломать текущую подпись.
4. Соберите штатный TestFlight после commit конфигурации. Требуется iOS 17.4+ для HTTPS callback в ASWebAuthenticationSession. На 17.0–17.3 приложение сохраняет возможность локального доступа и показывает понятную ошибку, не меняя deployment target.
5. Нажмите «Подключить ChatGPT», выполните вход в системном браузере, подтвердите использование плана, дождитесь проверки модели. После успешного входа приложение вернётся в Pass; существующая авторизация самого зашифрованного сейфа остаётся обязательной. Обычный вход в Wallet не менялся.

## OpenClaw
Нативный маршрут использует документированный SIWC + Responses API непосредственно, без OpenClaw, Mac или промежуточного сервера исполнения. Это осознанное отличие от первоначальной схемы: официальный OpenClaw SIWC callback является loopback на хосте OpenClaw, а сервер на iPhone в этой архитектуре отсутствует. Уже сохранённые пары OpenClaw продолжают работать через старый адаптер; их можно выбрать явно. Новые пары вручную в UI не создаются. Если требуется именно исполнение через OpenClaw, а не прямой Responses API, нужен отдельный заранее развёрнутый Gateway с авторизованным механизмом регистрации устройства, и его нельзя подменить одним OAuth client ID. Такой gateway не был предоставлен и в этом обновлении не развёрнут. Нет переключения на платный API без согласия.

Документация: https://developers.openai.com/siwc/native-mobile ; https://developers.openai.com/siwc/token-sharing-open-source/models-and-inference ; https://docs.openclaw.ai/providers/openai/setup

## Проверка
- 37/37 тестов `test_spyder_pass*.py` (включая 4 новых теста; 39 исполняемых сценариев мобильного контракта).
- 23 существующих теста bridge успешно завершились до остановки полного набора на длительном тесте `test_large_prompt_and_duplex_pipe`; результат полного bridge-набора не подтверждён.
- Swift parser проверил шесть изменённых Swift-файлов; portable Swift contract typecheck выполнен. Apple SDK / Xcode / TestFlight / реальные токены / реальный callback не проверены на Linux.
- Реальный OAuth client, AASA, профиль и разрешения ChatGPT plan usage необходимы для end-to-end теста.
- Независимый аудит безопасности не проводился. Не считать production-ready до проверок.
