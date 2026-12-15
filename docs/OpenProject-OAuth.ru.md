# Вход в OpenProject без Keycloak

IDE открывает страницу вашего OpenProject, вы входите как обычно и разрешаете доступ. Браузер сам возвращает вас в IDE. Пароль IDE не видит, секрет приложения не нужен.

Если в компании вход идёт через Keycloak, подойдёт [вход по коду устройства](OpenProject-Keycloak.ru.md).

## Настройка администратора (один раз)

1. Убедитесь, что OpenProject открывается по HTTPS с сертификатом, которому доверяет система. Адреса с `http://` IDE не принимает.
2. Откройте Administration → Authentication → OAuth applications и добавьте приложение.

| Поле | Значение |
|---|---|
| Name | ChillIt IDE |
| Redirect URI | `http://127.0.0.1:47821/callback` |
| Scopes | `api_v3` |
| Confidential | **Выключено** |
| Client credentials user | Пусто |

3. Сохраните и скопируйте Client ID. Это не секрет, его можно раздать всем пользователям.

Redirect URI должен совпадать полностью, вместе с портом: страница OpenProject разрешает браузеру переход только на записанный адрес.

## Вход в IDE

1. Нажмите OP в верхней панели и выберите OpenProject.
2. Введите адрес OpenProject без `/api/v3` и Client ID.
3. Нажмите Sign in with OpenProject, войдите в браузере и разрешите доступ.

Адрес и Client ID IDE хранит в своих настройках. Refresh token хранится в Keychain на macOS и в Windows Credential Manager, поэтому после перезапуска IDE входит сама. Access token остаётся только в памяти. Sign out удаляет сохранённый токен и отзывает его на сервере, если есть сеть.

После обновления IDE macOS может спросить доступ к записи «ChillIt IDE OpenProject»: выберите «Всегда разрешать». Если отказать, нужно войти заново.

## Если не получилось

| Что видно | Что проверить |
|---|---|
| OpenProject пишет про неверный клиент или redirect URI | Client ID и Redirect URI, включая порт и `/callback` |
| Turn off Confidential… | Приложение создано с включённым Confidential: выключить его в OpenProject |
| OpenProject rejected the sign-in | Проверить Client ID и Redirect URI |
| Port 47821 is in use by another app | Порт занят другой программой или вторым окном входа |
| Connection failed | Доступность сервера и сертификат |
| Браузер не вернулся в IDE | Не блокирует ли защитное ПО адрес 127.0.0.1 |

## Как это устроено

Authorization code с PKCE (S256). На время входа, не дольше 10 минут, IDE слушает `127.0.0.1:47821`. Из сети этот адрес недоступен. IDE принимает только ответ со своим одноразовым `state`, сразу после входа порт закрывается.
