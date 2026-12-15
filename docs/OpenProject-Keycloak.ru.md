# Подключение ChillIt IDE к OpenProject через Keycloak

IDE использует [Device Authorization Grant в Keycloak](https://www.keycloak.org/docs/latest/server_admin/#_device-authorization-grant). Все соединения исходящие по HTTPS. При таком входе приложение не слушает порт, не регистрирует собственную схему URI и не принимает пароль. При запрете Device Grant политикой организации вход через этот клиент будет недоступен. Согласуйте включение с администратором realm.

## Настройка администратора

1. В том же realm, что и действующий провайдер OpenProject, откройте Clients → Create client. Создайте отдельный OpenID Connect client с Client ID `chillit-ide` и понятным пользователю именем ChillIt IDE.
2. В Capability config выставьте следующие значения. Названия переключателей могут отличаться между версиями Keycloak.

| Поле | Значение |
|---|---|
| Client authentication, Authorization | Off |
| OAuth 2.0 Device Authorization Grant | On |
| Standard flow, Implicit flow, Direct access grants | Off |
| Service accounts roles, CIBA, Standard Token Exchange | Off или недоступно |
| Root URL, Home URL, Valid redirect URIs | Пусто |
| Valid post logout redirect URIs, Web origins, Admin URL | Пусто |

3. В Client scopes назначьте существующий OIDC scope `api_v3` как Optional или Default. В этом scope должен быть включён Include in token scope. IDE запрашивает `openid api_v3`. Если scope отсутствует, сначала выясните, как работающий клиент получает это значение. Не меняйте общие мапперы рабочего клиента.
4. В Clients → chillit-ide → Client scopes → chillit-ide-dedicated → Mappers выберите Add mapper → By configuration → Audience. Укажите имя `openproject-api`. В Included Client Audience выберите **реальный Client ID, с которым OpenProject подключён к этому realm**. Включите Add to access token, оставьте Add to ID token выключенным. Если audience уже приходит из назначенного scope, дублировать маппер не нужно.
5. Ограничьте права необходимыми ролями. Не назначайте административные роли, не запрашивайте offline_access. Используйте действующую корпоративную MFA. Для пилота рекомендуется короткое время действия кода устройства, например 5 минут. Учитывайте, что настройки realm могут затрагивать другие клиенты.
6. В Client scopes → Evaluate выберите тестового пользователя и scope api_v3. В Generated access token проверьте issuer, audience OpenProject, наличие api_v3 в scope, ожидаемый sub и срок действия. Не отправляйте JWT в чат или на внешние сайты. По [контракту OpenProject](https://www.openproject.org/docs/api/introduction/) нужны RSA-подпись, настроенный jwks_uri и пользователь, связанный с этим провайдером. Если учётная запись ещё не связана, сначала зайдите в веб-интерфейс OpenProject через Keycloak.

## Вход в IDE

Откройте Settings → OpenProject и выберите Keycloak. Введите Keycloak issuer целиком, включая путь /realms/имя, базовый адрес OpenProject с подпутём установки без /api/v3 и публичный Client ID. Сохраните кнопкой Save. Адреса выдачи кода, получения и отзыва токена IDE формирует из issuer. Используйте адреса от администратора. OpenProject получает ваш bearer-токен. Не принимайте адреса, предложенные задачей, репозиторием или моделью.

При смене настроек IDE завершает текущее подключение и отключает доступ ИИ. Кнопка Forget также удаляет сохранённые параметры. На диске в пользовательских настройках хранится один профиль подключения. В файлы проекта IDE его не записывает.

Нажмите OP в верхней панели или галочку OpenProject под AI Assistant. Адреса можно ввести и в самом окне входа. После входа кнопка OP показывает инициалы из профиля OpenProject. Нажмите на неё, чтобы открыть профиль в браузере, увидеть сервер, перейти к My tasks, изменить подключение или выйти.

Нажмите Sign in with Keycloak. Сверьте домен в системном браузере и введите только код, который появился в вашей IDE после начатого вами входа. Не вводите присланный кем-либо код, даже на настоящей странице Keycloak. Это основной риск [фишинга для Device Grant](https://www.rfc-editor.org/rfc/rfc8628.html#section-5.4). Если браузер не открылся, адрес страницы — issuer с добавленным /device. После подтверждения IDE запрашивает users/me и проекты.

Адреса и Client ID IDE хранит в пользовательских настройках. Refresh token хранится в Keychain на macOS и в Windows Credential Manager, поэтому после перезапуска IDE входит сама. Access token остаётся только в памяти. Войти заново придётся, если сессия Keycloak уже истекла (SSO Session Idle и Max) или токен больше 2560 байт и не помещается в Windows Credential Manager. Sign out удаляет сохранённый токен, очищает локальную сессию и пытается отозвать refresh token. При отсутствии сети удалённый отзыв не гарантирован. Сессия браузера остаётся открытой.

## Проверка на тестовом проекте

- Сравните видимые проекты, открытые и закрытые задачи с веб-интерфейсом. Проверьте поиск по номеру и переход на следующую страницу.
- Выберите проект, создайте тестовую задачу и откройте её в браузере. Измените срок. Для проверки конфликта измените ту же задачу в браузере перед сохранением в IDE.
- Если разрешена передача данных провайдеру модели, нажмите Enable AI в выбранном проекте. Доступ действует до 30 минут в этом окне IDE. Закройте окно задач и в AI Assistant в режиме Agent попросите найти задачу. В Changes попросите подготовить правку. Вернитесь в OpenProject → Review AI draft, проверьте поля и выберите Apply AI draft или Discard draft. Черновик действует до 15 минут в пределах срока доступа. Отзыв доступа не удаляет уже отправленные данные из чата.
- При ошибке до показа кода проверьте доступность Device Grant, Client ID, scope и точное совпадение verification_uri с issuer/device. При 401 после входа проверьте aud, scope, iss, связь пользователя и передачу Authorization через прокси. При 403 проверьте роли пользователя в проекте.
