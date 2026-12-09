# GitHub Actions: secrets и variables

Два независимых набора — по репозиториям. Пересекаются только `TS_*`, `SERVER_*`
и пароли инфраструктуры.

| Где | Репозиторий | Workflow | Что делает |
|---|---|---|---|
| **Бэкенд** | `N4d3sh1k4-UCust-Developing/UCust-Backend` | `.github/workflows/main.yml` | собирает 10 образов и деплоит приложение в `~/projects/ucust` |
| **OPS** | `N4d3sh1k4-UCust-Developing/ops` | `.github/workflows/deploy.yml` | поднимает PostgreSQL / RabbitMQ / MinIO, создаёт БД |

Задаются в **Settings → Secrets and variables → Actions** соответствующего
репозитория. Environments не используются.

> Реальные значения секретов в файле не дублируются — только смысл, формат и
> несекретные значения (URL, email). Секреты живут только в GitHub.
>
> ⚠️ Push в `master`/`main` бэкенда запускает пересборку **и деплой** (в
> workflow нет `paths`-фильтра). У ops есть `paths`-фильтр: правка только
> документации деплой не запускает.

---

# Часть 1. Бэкенд (`UCust-Backend`)

## Secrets — обязательные

| Переменная | Где используется | Значение / формат |
|---|---|---|
| `SUBMODULES_PAT` | `actions/checkout` (`submodules: recursive`) | PAT с read-доступом ко всем `backend-*` и сервисным репозиториям организации. Без него сабмодули не склонируются |
| `SERVER_TAILSCALE_IP` | ssh/scp в deploy-джобе (host) | Tailscale-IP сервера, не публичный. В Java-коде не читается |
| `SERVER_USER` | ssh/scp | `n4d3sh1k4` |
| `SERVER_SSH_KEY` | ssh/scp | приватный SSH-ключ (PEM/OpenSSH) |
| `TS_OAUTH_CLIENT_ID` | `tailscale/github-action` | OAuth-клиент Tailscale, тег `tag:ci` |
| `TS_OAUTH_SECRET` | `tailscale/github-action` | секрет того же клиента |
| `POSTGRES_PASSWORD` | security, user, business, billing, gen-ort, content, audit | пароль `ETA_DBUser` (общий на все БД). Должен совпадать с `POSTGRES_PASSWORD` в ops. `DB_PASSWORD` оставлен как fallback в workflow/compose |
| `RABBITMQ_PASS` | security, user, business, notification, billing, gen-ort, audit | пароль `service-user`; дефолт `servicepassword`. Должен совпадать с `RABBITMQ_PASS` в ops |
| `JWT_SECRET_ACCESS` | gateway, security, billing, gen-ort | база подписи access-токенов, base64, одинаковая во всех сервисах |
| `DEFAULT_ADMIN_EMAIL` | security | `superadmin@adminparadise.ru` — админ создаётся при первом старте |
| `DEFAULT_ADMIN_PASSWORD` | security | пароль дефолтного админа; применяется только при создании |
| `YANDEX_CLIENT_ID` / `YANDEX_CLIENT_SECRET` | security | OAuth Яндекса (веб + mobile) |
| `VK_CLIENT_ID` / `VK_CLIENT_SECRET` | security | OAuth VK |
| `GEO_API_URL` | security | `http://ip-api.com/json/{ip}?lang=ru&fields=status,country,city` — claim `city` |
| `INTERNAL_API_SECRET` | gen-ort (исходящие к AI + callback), billing (`/internal/quota/*`), user-service (`/internal/users/*`), social-integration (`/internal/**`), AI-контур | общий S2S-секрет `X-Internal-Secret`. Должен **совпадать** с `.env` AI-контура. Пустой = 401 на `/internal/**`, блокировка квот/фичей и публикации |
| `AI_ORCHESTRATOR_ENDPOINT` | gen-ort | база Единого Шлюза: `http://10.0.0.2:8000` (без пути) |
| `SUPPORT_EMAIL` | notification | `support@ucust.com` |
| `FRONTEND_URL` | notification | `https://ucust.ru` — ссылки в письмах |
| `MAIL_HOST` | notification | `smtp.gmail.com` |
| `MAIL_PORT` | notification | `587` |
| `MAIL_USERNAME` | notification | логин SMTP (полный адрес) |
| `MAIL_PASSWORD` | notification | пароль приложения SMTP |
| `MAIL_SSL` | notification | `false` (для 587 — STARTTLS) |
| `MAIL_FROM` | notification | `contact@n4d3sh1k4.site` |
| `MAIL_FROM_NAME` | notification | отображаемое имя, дефолт `UCust` |
| `CONTENT_MINIO_ACCESS_KEY` | content-service | `content-service-user` |
| `CONTENT_MINIO_SECRET_KEY` | content-service | пароль этого юзера; должен совпадать с ops-репозиторием |
| `GEN_ORCHESTRATION_MINIO_ACCESS_KEY` | gen-ort (медиа постов) | `generative-orchestration-user` (scoped-юзер из `minio-init`) |
| `GEN_ORCHESTRATION_MINIO_SECRET_KEY` | gen-ort (медиа постов) | пароль этого юзера; должен совпадать с ops-репозиторием |
| `USER_MINIO_ACCESS_KEY` / `USER_MINIO_SECRET_KEY` | user-service (аватары) | `user-service-user` / пароль; должен совпадать с ops-репозиторием |
| `BUSINESS_MINIO_ACCESS_KEY` / `BUSINESS_MINIO_SECRET_KEY` | business-service (логотипы) | `business-service-user` / пароль; должен совпадать с ops-репозиторием |

## Secrets — необязательные

| Переменная | Где используется | Значение / формат |
|---|---|---|
| `TELEGRAM_BOT_TOKEN` | gen-ort (verify канала), social-integration (бот по умолчанию) | токен любого бота из @BotFather. Основной бэкенд владеет токеном; AI-контуру он больше не нужен. Админ может переопределить через `/admin/social/telegram/bot` |
| `TELEGRAM_BOT_PROXY` | gen-ort (verify канала) | HTTP-прокси, дефолт `http://xray:1080` (xray в app-стеке) |
| `SIS_TOKEN_ENCRYPTION_KEY` | social-integration-service | AES-256 ключ (base64 от 32 байт) для токенов соцсетей. Без него prod-профиль не стартует. Генерировать: `openssl rand -base64 32` |
| `SIS_TOKEN_KEY_ID` | social-integration-service | секрет, идентификатор активного ключа, дефолт `k1`; при ротации старый ключ добавляется в `retired-keys` |
| `SIS_VK_CLIENT_ID` / `SIS_VK_CLIENT_SECRET` | social-integration-service | OAuth-приложение VK для привязки сообществ (scope `groups,offline`). Не заданы → используются `VK_CLIENT_ID/SECRET` |
| `SIS_OAUTH_PROVIDER_CALLBACK_BASE_URL` | social-integration-service | публичный callback SIS, который регистрируется в OAuth-приложении провайдера: `https://api.ucust.ru/api/v0/social/oauth` (старое имя `SIS_OAUTH_CALLBACK_BASE_URL` — fallback) |
| `SIS_OAUTH_FRONTEND_RETURN_URL` | social-integration-service | куда вернуть браузер после OAuth: `https://ucust.ru/settings/social` (старое имя `SIS_OAUTH_FRONTEND_CALLBACK_URL` — fallback) |
| `CONTENT_MINIO_PUBLIC_BASE_URL` | content-service | **устарело**: старое имя публичного URL бакета контента. Работает как fallback для variable `CONTENT_ASSETS_PUBLIC_BASE_URL`; после её создания секрет можно удалить |

`GITHUB_TOKEN` создавать не нужно — выдаётся Actions автоматически (login в `ghcr.io`).

## Variables (`vars.*`)

| Переменная | Обяз. | Значение |
|---|---|---|
| `CORS_ALLOWED_ORIGINS` | нет | origin'ы через запятую **без пробелов**: `https://ucust.ru,https://www.ucust.ru,https://adm.ucust.n4d3sh1k4.site,https://svoadmin.ucust.ru`. Не задана → тот же список по умолчанию в compose и `application-prod.yml` |
| `APP_OAUTH2_REDIRECT_URI` | нет | redirect URI для Яндекс/VK OAuth2: `https://api.ucust.ru/api/v0/login/oauth2/code/{registrationId}`. Должен быть зарегистрирован в консолях провайдеров. Не задан → дефолт из `security-service/application-prod.yml` |
| `POSTGRES_USER` | нет | дефолт `ETA_DBUser`; должен совпадать с `POSTGRES_USER` в ops |
| `RABBITMQ_USER` | нет | дефолт `service-user`; должен совпадать с `RABBITMQ_USER` в ops |
| `GEN_ORCHESTRATION_MEDIA_PUBLIC_BASE_URL` | нет | публичный URL бакета медиа: `https://api.ucust.ru/s3/generative-orchestration`; должен быть доступен AI-контуру. Старое имя `MINIO_PUBLIC_BASE_URL` — fallback |
| `USER_AVATARS_PUBLIC_BASE_URL` | нет | публичный URL бакета аватаров: `https://api.ucust.ru/s3/user-service/` (со слэшем на конце). Старое имя `USER_MINIO_PUBLIC_BASE_URL` — fallback |
| `CONTENT_ASSETS_PUBLIC_BASE_URL` | нет | публичный URL бакета контента: `https://api.ucust.ru/s3/content-service`. Старое имя-секрет `CONTENT_MINIO_PUBLIC_BASE_URL` — fallback |
| `EMAIL_LOGO_URL` | нет | публичный URL логотипа для писем: `https://api.ucust.ru/s3/content-service/brand/email-logo.png`. Файл загружается в админке (content-service → брендбук, «Логотип для писем») и перезаписывается по постоянному ключу. Не задан → этот же URL в compose |
| `SIS_OAUTH_PROVIDER_CALLBACK_BASE_URL` | нет | публичный callback SIS, регистрируемый в OAuth-приложении VK: `https://api.ucust.ru/api/v0/social/oauth` |
| `SIS_OAUTH_FRONTEND_RETURN_URL` | нет | возврат браузера после привязки: `https://ucust.ru/settings/social` |

## Не идут через Actions (только `.env` на сервере)

Читаются из `~/projects/ucust/.env` или дефолтов `docker-compose.yml`.

| Переменная | Дефолт | Где используется | Было на сервере |
|---|---|---|---|
| `QUOTA_FREE_UNLIMITED` | `false` | billing (FREE = `-1` во всех лимитах) | `true` |
| `MINIO_ENDPOINT` | `http://minio:9000` | content, gen-ort | не задан |
| `MINIO_S3_URI` | `http://minio:9000` | gateway (`/s3/**`) | не задан |

## Что ломается, если секрет пустой

| Пустой | Последствие |
|---|---|
| `AI_ORCHESTRATOR_ENDPOINT` | все генерации/анализы падают (`AI orchestrator execution failed`) |
| `INTERNAL_API_SECRET` | billing отдаёт 401 на `/internal/**` → квоты не проверяются; user-service 401 → ручное создание постов всегда `403`; SIS 401 → публикация не проходит |
| `TELEGRAM_BOT_TOKEN` | SIS: привязка/публикация без пользовательского токена; GOS: verify Telegram → fallback `t.me` → `verified: false` из RU-сети |
| `SIS_TOKEN_ENCRYPTION_KEY` | social-integration-service не стартует (prod strict) → привязки соцсетей и публикация недоступны |
| `SIS_TOKEN_KEY_ID` | пусто → `k1`; менять только вместе с ключом, иначе новые токены не расшифруются |
| `CONTENT_MINIO_*` | content-service стартует, но загрузка PDF/логотипа падает (compose подставит дефолт `content-service-user`, если секрет передан пустым) |

`AI_SERVICE_URI` в коде **не используется** (остаток от удалённого
`AIServiceClient`) — добавлять не нужно, можно удалить из secrets.

---

# Часть 2. OPS (`ops`)

Отдельный репозиторий, отдельные secrets. Variables не используются.

## Secrets

| Переменная | Обязательна | Где используется | Значение / формат |
|---|---|---|---|
| `TS_OAUTH_CLIENT_ID` / `TS_OAUTH_SECRET` | да | `tailscale/github-action` | тот же OAuth-клиент, что в бэкенде |
| `SERVER_TAILSCALE_IP` | да | ssh/scp | Tailscale-IP сервера |
| `SERVER_USER` | да | ssh/scp | `n4d3sh1k4` |
| `SERVER_SSH_KEY` | да | ssh/scp | тот же ключ, что в бэкенде |
| `POSTGRES_PASSWORD` | да | `postgres-db` | пароль `ETA_DBUser`; **равен** `POSTGRES_PASSWORD` бэкенда (бывш. `DB_PASSWORD`) |
| `RABBITMQ_USER` | нет | `rabbitmq` | дефолт `service-user`; совпадает с `RABBITMQ_USER` бэкенда |
| `RABBITMQ_PASS` | да | `rabbitmq` | пароль `service-user`; сервисы читают тот же `RABBITMQ_PASS` |
| `MINIO_ROOT_PASSWORD` | да | `minio` | пароль root MinIO. Приложение ходит под scoped-юзерами, поэтому менять синхронно с бэкендом нужно только если root используется где-то ещё |
| `USER_MINIO_ACCESS_KEY` / `USER_MINIO_SECRET_KEY` | да | `minio-init` | scoped-юзер `user-service-user`; **равен** одноимённым секретам app-репозитория |
| `BUSINESS_MINIO_ACCESS_KEY` / `BUSINESS_MINIO_SECRET_KEY` | да | `minio-init` | scoped-юзер `business-service-user`; **равен** app-репозиторию |
| `CONTENT_MINIO_ACCESS_KEY` / `CONTENT_MINIO_SECRET_KEY` | да | `minio-init` | scoped-юзер `content-service-user`; **равен** app-репозиторию |
| `GEN_ORCHESTRATION_MINIO_ACCESS_KEY` / `GEN_ORCHESTRATION_MINIO_SECRET_KEY` | да | `minio-init` | scoped-юзер `generative-orchestration-user`; **равен** app-репозиторию |

## Дефолты compose (в CI не передаются)

| Переменная | Дефолт | Комментарий |
|---|---|---|
| `POSTGRES_USER` | `ETA_DBUser` | захардкожен также в `ensure-databases.sh` |
| `POSTGRES_PORT` | `5440` | внутри сети — 5432 |
| `RABBITMQ_AMQP_PORT` | `5680` | |
| `RABBITMQ_MGMT_PORT` | `15673` | UI `/admin/rabbit` |
| `MINIO_ROOT_USER` | `admin` | root-пользователь MinIO; не связан со scoped-юзерами приложения |
| `MINIO_API_PORT` / `MINIO_CONSOLE_PORT` | `9020` / `9021` | |
| `PGADMIN_EMAIL` / `PGADMIN_PASSWORD` | `admin@ucust.ru` / `devpassword123` | ⚠️ слабый дефолт; сервис только по `--profile tools` |
| `PGADMIN_PORT` | `9022` | |
| `DOZZLE_PORT` | `8081` | |

`.env` в `~/projects/ucust/ucust-ops` на сервере **нет** — всё берётся из этих
дефолтов. Меняется деплоем: `docker compose up -d --remove-orphans` +
`scripts/ensure-databases.sh`.

---

# Часть 3. Общее

## Что должно совпадать между репозиториями

| OPS | Бэкенд | Комментарий |
|---|---|---|
| `POSTGRES_PASSWORD` | `POSTGRES_PASSWORD` (бывш. `DB_PASSWORD`) | иначе сервисы не подключатся к БД |
| `MINIO_ROOT_USER` / `MINIO_ROOT_PASSWORD` | — | root нужен только ops и админке: приложение ходит под scoped-юзерами (`MINIO_*`, `USER_MINIO_*`, `BUSINESS_MINIO_*`, `CONTENT_MINIO_*`) |
| `RABBITMQ_USER` / `RABBITMQ_PASS` | `RABBITMQ_USER` / `RABBITMQ_PASS` | имена унифицированы; в prod-YML больше нет хардкода |
| `TS_*`, `SERVER_*` | те же имена | один Tailscale/SSH-доступ |

## Проверить

```powershell
gh secret list   --repo N4d3sh1k4-UCust-Developing/UCust-Backend
gh variable list --repo N4d3sh1k4-UCust-Developing/UCust-Backend
gh secret list   --repo N4d3sh1k4-UCust-Developing/ops
```

Полный список переменных системы (включая серверный `.env`, дефолты compose и
тюнинги приложения) — `docs/env-inventory.md` (файл **локальный**, в git не
хранится: там проставлены реальные значения). Шаблоны для заполнения —
`.env.example` (бэкенд) и `ops/.env.example`.
