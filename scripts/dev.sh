#!/usr/bin/env bash
# Запуск локального dev-окружения UCust (Linux / macOS / Git Bash).
# Аналог scripts/dev.ps1: ops-инфраструктура через docker-compose.local.yml,
# Java-сервисы из build/libs и внешние приложения (frontend, admin, ai) в фоне
# (.dev/logs, .dev/pids).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COMPOSE_FILE="$ROOT/docker-compose.local.yml"
DEV_DIR="$ROOT/.dev"
LOG_DIR="$DEV_DIR/logs"
PID_DIR="$DEV_DIR/pids"
ENV_FILE="$ROOT/.env"

# Пути по умолчанию — относительно корня репозитория на том же диске (D:),
# чтобы работать и в WSL (/mnt/d/...), и в Git Bash (/d/...).
BASE_DIR="${ROOT%%/Projects/*}"
FRONTEND_DIR="${DEV_FRONTEND_DIR:-$BASE_DIR/Git Repo/Ucust/Frontend}"
ADMIN_DIR="${DEV_ADMIN_DIR:-$BASE_DIR/Projects/UcustAdminVibecode}"
AI_DIR="${DEV_AI_DIR:-$BASE_DIR/Projects/ai-analytics-circuit}"
FRONTEND_PORT="${DEV_FRONTEND_PORT:-3000}"
ADMIN_PORT="${DEV_ADMIN_PORT:-3001}"
AI_PORT="${DEV_AI_PORT:-8000}"
APPS=(ai frontend admin)

SERVICES=(
  api-gateway
  security-service
  user-service
  notification-service
  business-service
  billing-service
  generative-orchestration-service
  content-service
  audit-log-service
  social-integration-service
)
JVM_OPTS=(-Xms64m -Xmx256m -XX:MaxMetaspaceSize=256m -Dfile.encoding=UTF-8)
COMPOSE_CMD=()

TOOLS=0
VOLUMES=0
NOBUILD=0
FOLLOW=0
OPEN=0
ONLY_CSV=""
SKIP_CSV=""
SKIP_NORM=""
POS=()
RESOLVED=()
APP_RESOLVED=()

log() { printf '==> %s\n' "$*"; }
ok() { printf '  [ok] %s\n' "$*"; }
warn() { printf '  [!] %s\n' "$*"; }
die() { printf '  [x] %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Использование: ./scripts/dev.sh <команда> [действие] [опции]

Команды:
  up [--skip ops,services,ai,frontend,admin] [--no-build] [--only ...]
                             запустить всё: ops + Java-сервисы + AI + фронт + админку
  down [--volumes]           остановить всё (volumes сохраняются)
  status                     состояние сервисов, приложений и контейнеров ops
  check                      проверка окружения (Docker, Java 25, Node/npm, Python, .env, порты)
  logs [имя] [-f|--follow] [--open]
                             лог сервиса/приложения (gateway, security, sis, ai, frontend, admin...)
                             по умолчанию — последние строки .log + хвост .err.log;
                             -f/--follow — следить в реальном времени (выход Ctrl+C);
                             --open — открыть .log (и непустой .err.log) в системном просмотрщике;
                             без имени — интерактивный выбор лога (`logs-menu`).

  ops up [-t|--tools]        PostgreSQL, RabbitMQ, MinIO + minio-init
                             --tools: ещё dozzle (8080) и pgadmin (9022)
  ops down [-v|--volumes]    остановить ops; --volumes удалит данные
  ops status                 docker compose ps
  ops logs [имя] [-f]        логи контейнера ops (postgres-db, rabbitmq, minio)

  services up [-o|--only a,b] [-n|--no-build] [имена...]
  services down
  services status
  services logs <имя> [-f]

  ai up|down|status|logs     FastAPI UCust AI Lite (D:\Projects\ai-analytics-circuit), :8000
  frontend up|down|status|logs  Next.js фронт (D:\Git Repo\Ucust\Frontend), :3000
  admin up|down|status|logs  Vite-админка (D:\Projects\UcustAdminVibecode), :3001

Примеры:
  ./scripts/dev.sh up
  ./scripts/dev.sh up --skip ai,admin
  ./scripts/dev.sh ops up --tools
  ./scripts/dev.sh services up --only security,user,gateway --no-build
  ./scripts/dev.sh services logs security -f
  ./scripts/dev.sh logs frontend --open
  ./scripts/dev.sh logs ai --follow
  ./scripts/dev.sh logs          # интерактивный выбор лога
  ./scripts/dev.sh frontend logs -f
  ./scripts/dev.sh admin up
  ./scripts/dev.sh ai up
  ./scripts/dev.sh ops logs rabbitmq -f
  ./scripts/dev.sh down --volumes

Порты: AI :8000, фронт :3000, админка :3001 (Vite проксирует /api → :8100).
Пути/порты можно переопределить env: DEV_FRONTEND_DIR, DEV_ADMIN_DIR, DEV_AI_DIR,
DEV_FRONTEND_PORT, DEV_ADMIN_PORT, DEV_AI_PORT.

Сервисы и приложения запускаются в фоне: логи .dev/logs/<имя>.log (+ .err.log),
PID .dev/pids/<имя>.pid. Переменные Java-сервисов берутся из .env; MINIO_ACCESS_KEY и
MINIO_SECRET_KEY из .env игнорируются — каждый сервис использует своего
scoped-пользователя MinIO, созданного minio-init.
EOF
}

trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

import_env() {
  if [ -f "$ENV_FILE" ]; then
    local line key val
    while IFS= read -r line || [ -n "$line" ]; do
      line="${line%$'\r'}"
      line="$(trim "$line")"
      [ -z "$line" ] && continue
      case "$line" in \#*) continue ;; esac
      [[ "$line" == *=* ]] || continue
      key="$(trim "${line%%=*}")"
      val="$(trim "${line#*=}")"
      if [ "${#val}" -ge 2 ]; then
        case "$val" in
          \"*\") val="${val:1:${#val}-2}" ;;
          \'*\') val="${val:1:${#val}-2}" ;;
        esac
      fi
      case "$key" in MINIO_ACCESS_KEY|MINIO_SECRET_KEY) continue ;; esac
      export "$key=$val"
    done < "$ENV_FILE"
  fi
  if [ -z "${POSTGRES_USER:-}" ]; then
    export POSTGRES_USER="${DB_USER:-ETA_DBUser}"
  fi
  if [ -z "${POSTGRES_PASSWORD:-}" ]; then
    export POSTGRES_PASSWORD="${DB_PASSWORD:-devpassword123}"
  fi
  unset SPRING_PROFILES_ACTIVE || true
}

service_port() {
  case "$1" in
    api-gateway) echo 8100 ;;
    security-service) echo 8101 ;;
    user-service) echo 8102 ;;
    notification-service) echo 8103 ;;
    business-service) echo 8104 ;;
    billing-service) echo 8106 ;;
    generative-orchestration-service) echo 8107 ;;
    content-service) echo 8108 ;;
    audit-log-service) echo 8109 ;;
    social-integration-service) echo 8110 ;;
    *) echo "" ;;
  esac
}

resolve_service() {
  local s
  s="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  case "$s" in
    api-gateway|gateway|gw) echo api-gateway ;;
    security-service|security|sec) echo security-service ;;
    user-service|user|users) echo user-service ;;
    notification-service|notification|notify) echo notification-service ;;
    business-service|business|biz) echo business-service ;;
    billing-service|billing|bill) echo billing-service ;;
    generative-orchestration-service|gos|gors|orchestration|gen-ort) echo generative-orchestration-service ;;
    content-service|content) echo content-service ;;
    audit-log-service|audit) echo audit-log-service ;;
    social-integration-service|sis|social) echo social-integration-service ;;
    *) echo "" ;;
  esac
}

resolve_services() {
  RESOLVED=()
  local token part r existing found any=0
  local -a parts
  for token in "$@"; do
    [ -z "$token" ] && continue
    IFS=',' read -r -a parts <<< "$token"
    for part in "${parts[@]}"; do
      part="$(trim "$part")"
      [ -z "$part" ] && continue
      r="$(resolve_service "$part")"
      [ -z "$r" ] && die "Неизвестный сервис '$part'. Доступны: ${SERVICES[*]} (короткие: gateway, security, user, notification, business, billing, gos, content, audit, sis)."
      found=0
      if [ "${#RESOLVED[@]}" -gt 0 ]; then
        for existing in "${RESOLVED[@]}"; do
          [ "$existing" = "$r" ] && found=1 && break
        done
      fi
      [ "$found" -eq 0 ] && RESOLVED+=("$r")
      any=1
    done
  done
  if [ "$any" -eq 0 ]; then
    RESOLVED=("${SERVICES[@]}")
  fi
}

resolve_app() {
  local s
  s="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  case "$s" in
    ai|ai-lite|ai-service|ucust-ai) echo ai ;;
    frontend|front|web|ui) echo frontend ;;
    admin|adm|panel|admin-panel) echo admin ;;
    *) echo "" ;;
  esac
}

resolve_apps() {
  APP_RESOLVED=()
  local token part r existing found any=0
  local -a parts
  for token in "$@"; do
    [ -z "$token" ] && continue
    IFS=',' read -r -a parts <<< "$token"
    for part in "${parts[@]}"; do
      part="$(trim "$part")"
      [ -z "$part" ] && continue
      r="$(resolve_app "$part")"
      [ -z "$r" ] && die "Неизвестное приложение '$part'. Доступны: ai, frontend, admin (алиасы: front/web, admin/adm/panel, ai/ai-service)."
      found=0
      if [ "${#APP_RESOLVED[@]}" -gt 0 ]; then
        for existing in "${APP_RESOLVED[@]}"; do
          [ "$existing" = "$r" ] && found=1 && break
        done
      fi
      [ "$found" -eq 0 ] && APP_RESOLVED+=("$r")
      any=1
    done
  done
  if [ "$any" -eq 0 ]; then
    APP_RESOLVED=("${APPS[@]}")
  fi
}

app_port() {
  case "$1" in
    ai) echo "$AI_PORT" ;;
    frontend) echo "$FRONTEND_PORT" ;;
    admin) echo "$ADMIN_PORT" ;;
    *) echo "" ;;
  esac
}

app_dir() {
  case "$1" in
    ai) echo "$AI_DIR" ;;
    frontend) echo "$FRONTEND_DIR" ;;
    admin) echo "$ADMIN_DIR" ;;
    *) echo "" ;;
  esac
}

app_url() {
  case "$1" in
    ai) echo "http://localhost:$AI_PORT/docs" ;;
    frontend) echo "http://localhost:$FRONTEND_PORT" ;;
    admin) echo "http://localhost:$ADMIN_PORT" ;;
    *) echo "" ;;
  esac
}

app_python() {
  local dir; dir="$(app_dir ai)"
  if [ -n "${DEV_AI_PYTHON:-}" ]; then printf '%s' "$DEV_AI_PYTHON"; return; fi
  if [ -f "$dir/.venv/Scripts/python.exe" ]; then printf '%s' "$dir/.venv/Scripts/python.exe"; return; fi
  printf '%s' "$dir/.venv/bin/python"
}

find_node() {
  command -v node 2>/dev/null && return 0
  command -v node.exe 2>/dev/null && return 0
  return 1
}

find_npm_cli() {
  local node dir candidate
  node="$(find_node || true)"
  [ -n "$node" ] || return 1
  dir="$(cd "$(dirname "$node")" 2>/dev/null && pwd)" || return 1
  candidate="$dir/node_modules/npm/bin/npm-cli.js"
  [ -f "$candidate" ] && printf '%s' "$candidate" && return 0
  return 1
}

have_npm() {
  command -v npm >/dev/null 2>&1 && return 0
  command -v npm.cmd >/dev/null 2>&1 && return 0
  find_npm_cli >/dev/null 2>&1 && return 0
  return 1
}

# npm как функция: в Git Bash/Linux/macOS — обычный npm, в WSL без Linux-node —
# Windows node.exe + npm-cli.js.
run_npm() {
  local node cli
  if command -v npm >/dev/null 2>&1; then
    npm "$@"
    return
  fi
  node="$(find_node || true)"
  cli="$(find_npm_cli || true)"
  if [ -n "$node" ] && [ -n "$cli" ]; then
    "$node" "$cli" "$@"
    return
  fi
  if command -v npm.cmd >/dev/null 2>&1; then
    npm.cmd "$@"
    return
  fi
  die "npm не найден в PATH"
}

app_prereq_error() {
  local name="$1" dir py
  dir="$(app_dir "$name")"
  if [ ! -d "$dir" ]; then
    echo "папка не найдена: $dir (переопределяется env DEV_$(printf '%s' "$name" | tr '[:lower:]' '[:upper:]')_DIR)"
    return
  fi
  case "$name" in
    ai)
      py="$(app_python)"
      if [ ! -f "$py" ]; then
        echo "нет venv: $py. Создайте: python -m venv .venv && .venv/bin/python -m pip install -r requirements.txt"
      fi
      ;;
    frontend)
      find_node >/dev/null 2>&1 || { echo "node не найден в PATH"; return; }
      have_npm || { echo "npm не найден в PATH"; return; }
      [ -d "$dir/node_modules/next" ] || echo "нет node_modules (npm ci в $dir)"
      ;;
    admin)
      find_node >/dev/null 2>&1 || { echo "node не найден в PATH"; return; }
      have_npm || { echo "npm не найден в PATH"; return; }
      [ -d "$dir/node_modules/vite" ] || echo "нет node_modules (npm ci в $dir)"
      ;;
  esac
}

parse_skip() {
  SKIP_NORM=""
  local token part p n
  local -a parts
  for token in "$@"; do
    [ -z "$token" ] && continue
    IFS=',' read -r -a parts <<< "$token"
    for part in "${parts[@]}"; do
      p="$(trim "$part" | tr '[:upper:]' '[:lower:]')"
      [ -z "$p" ] && continue
      case "$p" in
        ops|infra) n=ops ;;
        services|backend) n=services ;;
        ai|ai-lite|ai-service) n=ai ;;
        frontend|front|web) n=frontend ;;
        admin|adm|panel) n=admin ;;
        *) die "Неизвестный компонент в --skip: '$p'. Допустимо: ops, services, ai, frontend, admin." ;;
      esac
      SKIP_NORM="${SKIP_NORM}${n},"
    done
  done
}

skip_has() {
  case ",${SKIP_NORM:-}," in
    *",$1,"*) return 0 ;;
    *) return 1 ;;
  esac
}

port_open() {
  local port="$1"
  (exec 3<>"/dev/tcp/127.0.0.1/$port") >/dev/null 2>&1
}

have_docker() { command -v docker >/dev/null 2>&1; }
docker_daemon_ok() { have_docker && docker info >/dev/null 2>&1; }

init_compose() {
  if [ "${#COMPOSE_CMD[@]}" -gt 0 ]; then return; fi
  have_docker || die "Docker CLI не найден в PATH."
  if docker compose version >/dev/null 2>&1; then
    COMPOSE_CMD=(docker compose)
  elif command -v docker-compose >/dev/null 2>&1; then
    COMPOSE_CMD=(docker-compose)
  else
    die "Не найден docker compose (v2) или docker-compose."
  fi
}

compose() {
  init_compose
  "${COMPOSE_CMD[@]}" -f "$COMPOSE_FILE" "$@"
}

compose_or_die() {
  if ! compose "$@"; then
    die "docker compose $* завершился с ошибкой"
  fi
}

ensure_ops_files() {
  local missing=() f
  for f in "$COMPOSE_FILE" "$ROOT/ops/postgres/init.sql" "$ROOT/ops/rabbitmq/definitions.json" "$ROOT/ops/minio/policies"; do
    [ -e "$f" ] || missing+=("$f")
  done
  [ "${#missing[@]}" -eq 0 ] || die "Не найдены файлы локального ops-окружения: ${missing[*]}. Нужен склонированный репозиторий ops рядом с бэкендом."
}

wait_healthy() {
  local deadline=$(( $(date +%s) + 120 )) pending c st
  while :; do
    pending=()
    for c in "$@"; do
      st="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$c" 2>/dev/null | tr -d '\r' || true)"
      [ "$st" = "healthy" ] || pending+=("$c=${st:-absent}")
    done
    [ "${#pending[@]}" -eq 0 ] && return 0
    [ "$(date +%s)" -ge "$deadline" ] && die "Контейнеры не стали healthy за 120 с: ${pending[*]}"
    sleep 1
  done
}

wait_minio_init() {
  local deadline=$(( $(date +%s) + 60 )) line code
  while :; do
    line="$(docker inspect -f '{{.State.Status}} {{.State.ExitCode}}' minio-init 2>/dev/null | tr -d '\r' || true)"
    if [[ "$line" =~ ^exited[[:space:]]+([0-9]+)$ ]]; then
      code="${BASH_REMATCH[1]}"
      if [ "$code" != "0" ]; then
        warn "minio-init завершился с ошибкой, последние строки лога:"
        docker logs --tail 40 minio-init 2>&1 || true
        die "minio-init завершился с кодом $code"
      fi
      return 0
    fi
    [ "$(date +%s)" -ge "$deadline" ] && die "minio-init не завершился за 60 с"
    sleep 0.5
  done
}

ensure_databases() {
  local db_user="${POSTGRES_USER:-ETA_DBUser}"
  local db exists
  local databases=(security_service_db user_service_db business_service_db notification_service_db billing_service_db generative_orchestration_service_db content_service_db audit_log_service_db social_integration_service_db)
  log "Проверяем базы данных PostgreSQL (пользователь $db_user)"
  for db in "${databases[@]}"; do
    if ! exists="$(docker exec postgres-db psql -U "$db_user" -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname='$db'" 2>/dev/null)"; then
      die "Не удалось подключиться к PostgreSQL под пользователем $db_user"
    fi
    exists="$(printf '%s' "$exists" | tr -d '[:space:]')"
    if [ "$exists" = "1" ]; then continue; fi
    printf '  создаём БД %s\n' "$db"
    docker exec postgres-db psql -U "$db_user" -d postgres -v ON_ERROR_STOP=1 -c "CREATE DATABASE $db" >/dev/null \
      || die "Не удалось создать базу $db"
  done
  ok "Базы данных готовы (${#databases[@]} шт.)"
}

ops_start() {
  ensure_ops_files
  if ! have_docker; then die "Docker CLI не найден. Установите Docker."; fi
  if ! docker_daemon_ok; then die "Docker daemon недоступен. Запустите Docker и повторите."; fi
  init_compose
  log "Запускаем ops-окружение (PostgreSQL, RabbitMQ, MinIO)"
  local up_args=(up -d postgres-db rabbitmq minio)
  if [ "$TOOLS" -eq 1 ]; then up_args+=(dozzle pgadmin); fi
  compose_or_die "${up_args[@]}"
  wait_healthy postgres-db rabbitmq minio
  printf '  контейнеры healthy, запускаем minio-init...\n'
  compose_or_die up -d --force-recreate --no-deps minio-init
  wait_minio_init
  ensure_databases
  echo
  ok "PostgreSQL  127.0.0.1:5440"
  ok "RabbitMQ    AMQP 127.0.0.1:5680, UI http://localhost:15673"
  ok "MinIO       S3 http://127.0.0.1:9020, Console http://127.0.0.1:9021"
  if [ "$TOOLS" -eq 1 ]; then
    ok "Dozzle      http://localhost:8080"
    ok "pgAdmin     http://localhost:9022"
  fi
}

ops_stop() {
  if ! docker_daemon_ok; then warn "Docker daemon недоступен — пропускаем остановку ops."; return; fi
  init_compose
  log "Останавливаем ops-окружение"
  local args=(down)
  if [ "$VOLUMES" -eq 1 ]; then args+=(--volumes); fi
  compose_or_die "${args[@]}"
  ok "ops остановлен"
}

ops_status() {
  if ! have_docker; then warn "Docker CLI не найден — ops не проверен."; return; fi
  if ! docker_daemon_ok; then warn "Docker daemon недоступен — ops не запущен или Docker не открыт."; return; fi
  init_compose
  log "Ops-контейнеры (docker compose ps)"
  compose ps 2>/dev/null || true
}

ops_logs() {
  local name="${1:-}"
  init_compose
  local args=(logs --tail=100)
  [ "$FOLLOW" -eq 1 ] && args+=(-f)
  [ -n "$name" ] && args+=("$name")
  compose "${args[@]}" || true
}

java_major() {
  "$1" -version 2>&1 | awk -F'"' '/version/ {split($2,a,"."); print a[1]; exit}'
}

find_java() {
  local candidates=() c m best="" best_major=0
  [ -n "${JAVA_HOME:-}" ] && [ -x "${JAVA_HOME}/bin/java" ] && candidates+=("${JAVA_HOME}/bin/java")
  c="$(command -v java 2>/dev/null || true)"
  [ -n "$c" ] && candidates+=("$c")
  for c in "$HOME"/.gradle/jdks/*/bin/java "$HOME"/.gradle/jdks/*/Contents/Home/bin/java /usr/lib/jvm/*/bin/java /opt/java/*/bin/java; do
    [ -x "$c" ] && candidates+=("$c")
  done
  if [ "${#candidates[@]}" -gt 0 ]; then
    for c in "${candidates[@]}"; do
      m="$(java_major "$c" 2>/dev/null || true)"
      m="${m:-0}"
      if [[ "$m" =~ ^[0-9]+$ ]] && [ "$m" -ge 25 ] && [ "$m" -gt "$best_major" ]; then
        best="$c"; best_major="$m"
      fi
    done
  fi
  printf '%s' "$best"
}

module_version() {
  sed -n "s/^[[:space:]]*version[[:space:]]*=[[:space:]]*['\"]\([^'\"]*\)['\"].*/\1/p" "$ROOT/$1/build.gradle" 2>/dev/null | head -n 1
}

find_jar() {
  local m="$1" ver jar
  ver="$(module_version "$m")"
  [ -n "$ver" ] || return 0
  jar="$ROOT/$m/build/libs/$m-$ver.jar"
  if [ -f "$jar" ]; then printf '%s' "$jar"; fi
}

running_pid() {
  local name="$1" f="$PID_DIR/$1.pid" pid
  [ -f "$f" ] || return 1
  pid="$(cat "$f" 2>/dev/null || true)"
  if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
    # На Linux /proc есть всегда; в Git Bash его может не быть — доверяем kill -0.
    if [ -r "/proc/$pid/comm" ] && ! grep -qiE 'java|node|python|uvicorn|cmd|sh|npm' "/proc/$pid/comm" 2>/dev/null; then
      rm -f "$f"
      return 1
    fi
    printf '%s' "$pid"
    return 0
  fi
  rm -f "$f"
  return 1
}

build_services() {
  local tasks=() s
  for s in "$@"; do tasks+=(":$s:bootJar"); done
  log "Сборка: ${tasks[*]}"
  ( cd "$ROOT" && ./gradlew "${tasks[@]}" --console=plain ) || die "Gradle завершился с ошибкой"
  ok "Сборка завершена"
}

start_services() {
  local skip_build="$1"
  [ "${#RESOLVED[@]}" -gt 0 ] || die "Сервисы не выбраны."
  local java_bin
  java_bin="$(find_java)"
  [ -n "$java_bin" ] || die "Java 25 не найдена. Установите JDK 25 и задайте JAVA_HOME (или дайте Gradle скачать toolchain)."

  local busy=() s pid port
  for s in "${RESOLVED[@]}"; do
    pid="$(running_pid "$s" || true)"
    [ -n "$pid" ] && continue
    port="$(service_port "$s")"
    if port_open "$port"; then busy+=("$s (:$port)"); fi
  done
  if [ "${#busy[@]}" -gt 0 ]; then
    die "Порты уже заняты: ${busy[*]}. Остановите запущенные вручную сервисы (IntelliJ) или запускайте всё через скрипт."
  fi

  if [ "$skip_build" -eq 0 ]; then
    build_services "${RESOLVED[@]}"
  else
    local missing=() jar
    for s in "${RESOLVED[@]}"; do
      jar="$(find_jar "$s")"
      [ -z "$jar" ] && missing+=("$s")
    done
    if [ "${#missing[@]}" -gt 0 ]; then
      die "Нет актуального jar: ${missing[*]}. Запустите без --no-build."
    fi
  fi

  mkdir -p "$LOG_DIR" "$PID_DIR"
  local started=()
  for s in "${RESOLVED[@]}"; do
    pid="$(running_pid "$s" || true)"
    if [ -n "$pid" ]; then warn "$s уже запущен (PID $pid) — пропускаем"; continue; fi
    jar="$(find_jar "$s")"
    if [ -z "$jar" ]; then printf '  [x] %s: jar не найден\n' "$s"; continue; fi
    local out="$LOG_DIR/$s.log" err="$LOG_DIR/$s.err.log"
    (
      cd "$ROOT"
      nohup "$java_bin" "${JVM_OPTS[@]}" -jar "$jar" >"$out" 2>"$err" </dev/null &
      echo $! > "$PID_DIR/$s.pid"
    )
    printf '  запущен %s (PID %s, порт %s)\n' "$s" "$(cat "$PID_DIR/$s.pid")" "$(service_port "$s")"
    started+=("$s")
  done
  [ "${#started[@]}" -gt 0 ] || return 0

  log "Ожидаем открытия портов сервисов"
  local deadline=$(( $(date +%s) + 120 )) pending=("${started[@]}") still p
  while [ "${#pending[@]}" -gt 0 ] && [ "$(date +%s)" -lt "$deadline" ]; do
    still=()
    for s in "${pending[@]}"; do
      p="$(service_port "$s")"
      if port_open "$p"; then
        printf '  [up] %s — http://localhost:%s\n' "$s" "$p"
      else
        still+=("$s")
      fi
    done
    if [ "${#still[@]}" -gt 0 ]; then pending=("${still[@]}"); else pending=(); fi
    [ "${#pending[@]}" -gt 0 ] && sleep 0.7
  done
  if [ "${#pending[@]}" -gt 0 ]; then
    for s in "${pending[@]}"; do
      printf '  [x] %s не поднялся за 120 с. Последние строки %s/%s.log:\n' "$s" "$LOG_DIR" "$s" >&2
      [ -f "$LOG_DIR/$s.log" ] && tail -n 15 "$LOG_DIR/$s.log" 2>/dev/null | sed 's/^/      /' || true
      [ -s "$LOG_DIR/$s.err.log" ] && tail -n 10 "$LOG_DIR/$s.err.log" | sed 's/^/      /' || true
    done
    die "Не все сервисы поднялись: ${pending[*]}"
  fi
  ok "Сервисы запущены. Логи: $LOG_DIR"
}

stop_services() {
  local stopped=0 s pid
  for s in "${SERVICES[@]}"; do
    pid="$(running_pid "$s" || true)"
    if [ -n "$pid" ]; then
      kill "$pid" 2>/dev/null || true
      printf '  остановлен %s (PID %s)\n' "$s" "$pid"
      stopped=$((stopped + 1))
    fi
    rm -f "$PID_DIR/$s.pid"
  done
  if [ "$stopped" -eq 0 ]; then ok "Запущенных скриптом сервисов нет"; else ok "Остановлено сервисов: $stopped"; fi
}

services_status() {
  log "Сервисы (запуск через scripts/dev.sh)"
  printf '  %-34s %-6s %-7s %-7s %s\n' 'Сервис' 'Порт' 'Порт↑' 'PID' 'Состояние'
  local s pid open state port
  for s in "${SERVICES[@]}"; do
    port="$(service_port "$s")"
    pid="$(running_pid "$s" || true)"
    if port_open "$port"; then open="yes"; else open="no"; fi
    if [ -n "$pid" ] && [ "$open" = "yes" ]; then state="running"
    elif [ -n "$pid" ]; then state="starting"
    elif [ "$open" = "yes" ]; then state="чужой процесс"
    else state="stopped"; fi
    printf '  %-34s %-6s %-7s %-7s %s\n' "$s" "$port" "$open" "${pid:--}" "$state"
  done
  printf '  Логи: %s\n' "$LOG_DIR"
}

open_file() {
  local file="$1" winpath
  if command -v cygpath >/dev/null 2>&1 && command -v cmd.exe >/dev/null 2>&1; then
    winpath="$(cygpath -w "$file" 2>/dev/null || printf '%s' "$file")"
    MSYS_NO_PATHCONV=1 cmd.exe //c start "" "$winpath" >/dev/null 2>&1 && return 0
  fi
  if command -v wslpath >/dev/null 2>&1 && command -v cmd.exe >/dev/null 2>&1; then
    winpath="$(wslpath -w "$file" 2>/dev/null || true)"
    if [ -n "$winpath" ]; then
      cmd.exe /c start "" "$winpath" >/dev/null 2>&1 && return 0
    fi
  fi
  if command -v open >/dev/null 2>&1; then
    open "$file" >/dev/null 2>&1 && return 0
  fi
  if command -v xdg-open >/dev/null 2>&1; then
    xdg-open "$file" >/dev/null 2>&1 && return 0
  fi
  return 1
}

show_logs_for() {
  local name="$1" role="$2" mode="${3:-}" out="$LOG_DIR/$1.log" err="$LOG_DIR/$1.err.log"
  [ -f "$out" ] || die "Лог $out ещё не создан — компонент не запускался через скрипт."
  local open="$OPEN" follow="$FOLLOW"
  if [ -n "$mode" ]; then
    open=0; follow=0
    [ "$mode" = "open" ] && open=1
    [ "$mode" = "follow" ] && follow=1
  fi

  if [ "$open" -eq 1 ]; then
    if open_file "$out"; then
      if [ -s "$err" ]; then open_file "$err" || true; fi
      ok "Открыт лог: $out"
      return
    fi
    warn "Не удалось открыть $out — показываю последние строки"
  fi

  if [ "$follow" -eq 1 ]; then
    if [ ! -s "$out" ]; then
      printf '  (лог %s пуст — компонент ещё ничего не вывел)\n' "$name"
    fi
    printf '  Следим за логами %s (%s). Выход — Ctrl+C.\n' "$name" "$out"
    if [ -s "$err" ]; then
      tail -n 80 -f "$out" "$err"
    else
      tail -n 80 -f "$out"
    fi
    return
  fi

  if [ ! -s "$out" ]; then
    printf '  (лог %s пуст — компонент ещё ничего не вывел)\n' "$name"
  else
    tail -n 80 "$out"
  fi
  if [ -s "$err" ]; then
    printf -- '--- stderr ---\n'
    tail -n 30 "$err"
  fi
}

show_service_logs() {
  show_logs_for "$1" "сервис" "${2:-}"
}

show_app_logs() {
  show_logs_for "$1" "приложение" "${2:-}"
}

show_log_by_name() {
  local name="$1" mode="${2:-}" app
  app="$(resolve_app "$name")"
  if [ -n "$app" ]; then
    show_app_logs "$app" "$mode"
  else
    show_service_logs "$name" "$mode"
  fi
}

show_logs_menu() {
  local names=("${SERVICES[@]}" "${APPS[@]}")
  local i name out size meta c mode spec idx choice
  while true; do
    echo
    echo 'Логи (Java-сервисы, AI, фронт, админка):'
    for i in "${!names[@]}"; do
      name="${names[$i]}"
      out="$LOG_DIR/$name.log"
      if [ ! -f "$out" ]; then meta="лога нет"
      elif [ ! -s "$out" ] && [ ! -s "$LOG_DIR/$name.err.log" ]; then meta="пуст"
      else meta="$(wc -c < "$out" | tr -d ' ') байт"; fi
      printf '  %2d — %-38s [%s]\n' "$((i + 1))" "$name" "$meta"
    done
    echo '  номер      — показать последние строки (stderr тоже)'
    echo '  f<номер>   — следить в реальном времени (напр. f11; выход Ctrl+C)'
    echo '  o<номер>   — открыть .log (и .err.log) в системном просмотрщике'
    echo '  a          — открыть папку логов'
    echo '  0          — назад'
    read -r -p 'Выбор: ' c || return 0
    c="$(trim "$c")"
    if [ -z "$c" ] || [ "$c" = "0" ]; then return 0; fi
    if [ "$c" = "a" ] || [ "$c" = "A" ]; then
      if [ -d "$LOG_DIR" ]; then
        open_file "$LOG_DIR" || warn "Не удалось открыть папку $LOG_DIR"
      else
        warn "Папка логов ещё не создана: $LOG_DIR"
      fi
      continue
    fi
    mode="show"; spec="$c"
    if [[ "$c" =~ ^[fF]([0-9]+)$ ]]; then mode="follow"; spec="${BASH_REMATCH[1]}"
    elif [[ "$c" =~ ^[oO]([0-9]+)$ ]]; then mode="open"; spec="${BASH_REMATCH[1]}"
    elif ! [[ "$c" =~ ^[0-9]+$ ]]; then
      echo '  Введите номер из списка, f<номер>, o<номер>, a или 0.'
      continue
    fi
    idx=$((10#$spec))
    if [ "$idx" -lt 1 ] || [ "$idx" -gt "${#names[@]}" ]; then
      echo '  Введите номер из списка, f<номер>, o<номер>, a или 0.'
      continue
    fi
    name="${names[$((idx - 1))]}"
    out="$LOG_DIR/$name.log"
    if [ ! -f "$out" ]; then
      warn "Лог $out ещё не создан — компонент не запускался через скрипт."
      continue
    fi
    case "$mode" in
      open) show_log_by_name "$name" open || true ;;
      follow) show_log_by_name "$name" follow || true ;;
      show)
        echo
        echo "=== $name — последние строки ($out) ==="
        show_log_by_name "$name" show || true
        echo
        read -r -p '  Enter — назад в меню, f — следить в реальном времени, o — открыть в системном просмотрщике: ' choice || return 0
        case "$(trim "$choice")" in
          f|F) show_log_by_name "$name" follow || true ;;
          o|O) show_log_by_name "$name" open || true ;;
        esac
        ;;
    esac
  done
}

kill_tree() {
  local p="$1" child winpid
  if command -v pgrep >/dev/null 2>&1; then
    for child in $(pgrep -P "$p" 2>/dev/null || true); do
      kill_tree "$child"
    done
  fi
  # Git Bash (MSYS): PID bash не совпадает с Windows PID, а npm/cmd/vite — нативные
  # Windows-процессы, поэтому снимаем всё дерево через taskkill по winpid.
  if [ -r "/proc/$p/winpid" ] && command -v taskkill.exe >/dev/null 2>&1; then
    winpid="$(tr -d '[:space:]' < "/proc/$p/winpid" 2>/dev/null || true)"
    if [ -n "$winpid" ]; then
      MSYS_NO_PATHCONV=1 taskkill.exe /PID "$winpid" /T /F >/dev/null 2>&1 || true
      return 0
    fi
  fi
  kill "$p" 2>/dev/null || true
}

is_msys() {
  [ -r "/proc/$$/winpid" ]
}

start_apps() {
  local list=("$@")
  [ "${#list[@]}" -gt 0 ] || return 0

  local a dir port pid busy=() err
  for a in "${list[@]}"; do
    pid="$(running_pid "$a" || true)"
    [ -n "$pid" ] && continue
    port="$(app_port "$a")"
    if port_open "$port"; then busy+=("$a (:$port)"); fi
    err="$(app_prereq_error "$a" || true)"
    [ -n "$err" ] && die "$a: $err"
  done
  [ "${#busy[@]}" -eq 0 ] || die "Порты уже заняты: ${busy[*]}. Остановите запущенные вручную процессы."

  if [ -z "${NODE_OPTIONS:-}" ]; then export NODE_OPTIONS="--max-old-space-size=1024"; fi
  export -f find_node find_npm_cli run_npm die
  mkdir -p "$LOG_DIR" "$PID_DIR"
  local started=()
  for a in "${list[@]}"; do
    pid="$(running_pid "$a" || true)"
    if [ -n "$pid" ]; then warn "$a уже запущен (PID $pid) — пропускаем"; continue; fi
    dir="$(app_dir "$a")"
    port="$(app_port "$a")"
    local out="$LOG_DIR/$a.log" errfile="$LOG_DIR/$a.err.log"
    case "$a" in
      ai)
        local py; py="$(app_python)"
        ( cd "$dir"; nohup "$py" -m uvicorn app.main:app --host 0.0.0.0 --port "$port" --reload >"$out" 2>"$errfile" </dev/null & echo $! > "$PID_DIR/$a.pid" )
        ;;
      frontend)
        if is_msys; then
          ( cd "$dir"; nohup cmd.exe //d //s //c "npm.cmd run dev -- -p $port -H 0.0.0.0" >"$out" 2>"$errfile" </dev/null & echo $! > "$PID_DIR/$a.pid" )
        else
          ( cd "$dir"; nohup bash -c "run_npm run dev -- -p $port -H 0.0.0.0" >"$out" 2>"$errfile" </dev/null & echo $! > "$PID_DIR/$a.pid" )
        fi
        ;;
      admin)
        if is_msys; then
          ( cd "$dir"; nohup cmd.exe //d //s //c "npm.cmd run dev -- --port $port --strictPort" >"$out" 2>"$errfile" </dev/null & echo $! > "$PID_DIR/$a.pid" )
        else
          ( cd "$dir"; nohup bash -c "run_npm run dev -- --port $port --strictPort" >"$out" 2>"$errfile" </dev/null & echo $! > "$PID_DIR/$a.pid" )
        fi
        ;;
    esac
    printf '  запущен %s (PID %s, порт %s, %s)\n' "$a" "$(cat "$PID_DIR/$a.pid")" "$port" "$dir"
    started+=("$a")
  done
  [ "${#started[@]}" -gt 0 ] || return 0

  log "Ожидаем открытия портов приложений"
  local deadline=$(( $(date +%s) + 120 )) pending=("${started[@]}") still
  while [ "${#pending[@]}" -gt 0 ] && [ "$(date +%s)" -lt "$deadline" ]; do
    still=()
    for a in "${pending[@]}"; do
      port="$(app_port "$a")"
      if port_open "$port"; then
        printf '  [up] %s — %s\n' "$a" "$(app_url "$a")"
      else
        still+=("$a")
      fi
    done
    if [ "${#still[@]}" -gt 0 ]; then pending=("${still[@]}"); else pending=(); fi
    [ "${#pending[@]}" -gt 0 ] && sleep 0.7
  done
  if [ "${#pending[@]}" -gt 0 ]; then
    for a in "${pending[@]}"; do
      printf '  [x] %s не поднялся за 120 с. Последние строки %s/%s.log:\n' "$a" "$LOG_DIR" "$a" >&2
      [ -f "$LOG_DIR/$a.log" ] && tail -n 20 "$LOG_DIR/$a.log" 2>/dev/null | sed 's/^/      /' || true
      [ -s "$LOG_DIR/$a.err.log" ] && tail -n 12 "$LOG_DIR/$a.err.log" | sed 's/^/      /' || true
    done
    die "Не все приложения поднялись: ${pending[*]}"
  fi
}

stop_apps() {
  local list=("$@")
  [ "${#list[@]}" -gt 0 ] || list=("${APPS[@]}")
  local stopped=0 a pid
  for a in "${list[@]}"; do
    pid="$(running_pid "$a" || true)"
    if [ -n "$pid" ]; then
      kill_tree "$pid"
      printf '  остановлен %s (PID %s)\n' "$a" "$pid"
      stopped=$((stopped + 1))
    fi
    rm -f "$PID_DIR/$a.pid"
  done
  if [ "$stopped" -eq 0 ]; then ok "Запущенных скриптом приложений нет"; else ok "Остановлено приложений: $stopped"; fi
}

apps_status() {
  log "Приложения (frontend, admin, ai)"
  printf '  %-10s %-5s %-6s %-7s %-10s %s\n' 'Имя' 'Порт' 'Порт↑' 'PID' 'Состояние' 'URL'
  local a pid open state port
  for a in "${APPS[@]}"; do
    port="$(app_port "$a")"
    pid="$(running_pid "$a" || true)"
    if port_open "$port"; then open="yes"; else open="no"; fi
    if [ -n "$pid" ] && [ "$open" = "yes" ]; then state="running"
    elif [ -n "$pid" ]; then state="starting"
    elif [ "$open" = "yes" ]; then state="чужой процесс"
    else state="stopped"; fi
    printf '  %-10s %-5s %-6s %-7s %-10s %s\n' "$a" "$port" "$open" "${pid:--}" "$state" "$(app_url "$a")"
  done
  printf '  Логи: %s\n' "$LOG_DIR"
}

show_check() {
  log "Проверка окружения"
  printf '  Корень проекта: %s\n' "$ROOT"
  if have_docker; then ok "Docker CLI найден"; else printf '  [x] Docker CLI не найден в PATH\n'; fi
  if have_docker; then
    if docker_daemon_ok; then
      ok "Docker daemon запущен"
      init_compose
      ok "Compose: ${COMPOSE_CMD[*]}"
    else
      warn "Docker daemon не запущен (нужен для ops; для services не обязателен)"
    fi
  fi
  local f missing_ops=0
  for f in "$ROOT/ops/postgres/init.sql" "$ROOT/ops/rabbitmq/definitions.json" "$ROOT/ops/minio/policies"; do
    [ -e "$f" ] || missing_ops=1
  done
  if [ "$missing_ops" -eq 0 ]; then ok "Файлы ops/ на месте"; else warn "Некоторые файлы ops/ отсутствуют"; fi
  if [ -f "$ENV_FILE" ]; then ok ".env найден"; else warn ".env не найден — будут использованы dev-дефолты"; fi
  local java_bin; java_bin="$(find_java)"
  if [ -n "$java_bin" ]; then ok "Java 25: $java_bin"; else printf '  [x] Java 25 не найдена (нужна для запуска jar)\n'; fi
  local node_bin; node_bin="$(find_node || true)"
  if [ -n "$node_bin" ]; then ok "Node: $("$node_bin" --version 2>/dev/null || true)"; else printf '  [x] Node.js не найден в PATH\n'; fi
  if have_npm; then ok "npm: $(run_npm --version 2>/dev/null || true)"; else printf '  [x] npm не найден в PATH\n'; fi
  echo
  printf '  %-34s %-6s %-7s %s\n' 'Сервис' 'Порт' 'Порт↑' 'Jar'
  local s port state jar
  for s in "${SERVICES[@]}"; do
    port="$(service_port "$s")"
    if port_open "$port"; then state="занят"; else state="свободен"; fi
    jar="$(find_jar "$s")"
    if [ -n "$jar" ]; then jar="$(basename "$jar")"; else jar="нет (соберётся при up)"; fi
    printf '  %-34s %-6s %-7s %s\n' "$s" "$port" "$state" "$jar"
  done
  echo
  printf '  %-10s %-5s %-7s %-7s %s\n' 'Прилож.' 'Порт' 'Порт↑' 'PID' 'Каталог / проверка'
  local a pid err
  for a in "${APPS[@]}"; do
    port="$(app_port "$a")"
    if port_open "$port"; then state="занят"; else state="свободен"; fi
    pid="$(running_pid "$a" || true)"
    err="$(app_prereq_error "$a" || true)"
    if [ -n "$err" ]; then err="ОШИБКА: $err"; else err="$(app_dir "$a")"; fi
    printf '  %-10s %-5s %-7s %-7s %s\n' "$a" "$port" "$state" "${pid:--}" "$err"
  done
}

parse_flags() {
  ONLY_CSV=""
  SKIP_CSV=""
  POS=()
  while [ $# -gt 0 ]; do
    case "$1" in
      -t|--tools) TOOLS=1 ;;
      -v|--volumes) VOLUMES=1 ;;
      -n|--no-build|--nobuild) NOBUILD=1 ;;
      -f|--follow) FOLLOW=1 ;;
      --open) OPEN=1 ;;
      -s|--skip)
        [ $# -ge 2 ] || die "Опция $1 требует значение"
        shift
        if [ -n "$SKIP_CSV" ]; then SKIP_CSV="$SKIP_CSV,$1"; else SKIP_CSV="$1"; fi
        ;;
      --skip=*)
        local sv="${1#--skip=}"
        if [ -n "$SKIP_CSV" ]; then SKIP_CSV="$SKIP_CSV,$sv"; else SKIP_CSV="$sv"; fi
        ;;
      -h|--help) usage; exit 0 ;;
      -o|--only)
        [ $# -ge 2 ] || die "Опция $1 требует значение"
        shift
        if [ -n "$ONLY_CSV" ]; then ONLY_CSV="$ONLY_CSV,$1"; else ONLY_CSV="$1"; fi
        ;;
      --only=*)
        local v="${1#--only=}"
        if [ -n "$ONLY_CSV" ]; then ONLY_CSV="$ONLY_CSV,$v"; else ONLY_CSV="$v"; fi
        ;;
      --) shift; while [ $# -gt 0 ]; do POS+=("$1"); shift; done; break ;;
      -*) die "Неизвестная опция: $1" ;;
      *) POS+=("$1") ;;
    esac
    shift
  done
}

cmd="${1:-help}"
[ $# -gt 0 ] && shift
cmd_norm="$(printf '%s' "$cmd" | tr '[:upper:]' '[:lower:]')"
case "$cmd_norm" in
  front|web) cmd_norm=frontend ;;
  adm|panel|admin-panel) cmd_norm=admin ;;
  ai-lite|ai-service) cmd_norm=ai ;;
esac

case "$cmd_norm" in
  help|-h|--help) usage ;;
  check)
    parse_flags "$@"
    show_check
    ;;
  status)
    parse_flags "$@"
    services_status
    echo
    apps_status
    echo
    ops_status
    ;;
  up)
    parse_flags "$@"
    if [ "${#POS[@]}" -gt 0 ]; then die "Команда up не принимает позиционные аргументы; выберите Java-сервисы через --only security,user, а приложения пропустите через --skip ai,frontend,admin."; fi
    import_env
    parse_skip "$SKIP_CSV"
    do_ops=1
    if skip_has ops; then do_ops=0; fi
    apps_to_start=()
    for a in "${APPS[@]}"; do
      if ! skip_has "$a"; then apps_to_start+=("$a"); fi
    done
    if skip_has services; then
      RESOLVED=()
    elif [ -n "$ONLY_CSV" ]; then
      resolve_services "$ONLY_CSV"
    else
      resolve_services
    fi
    if [ "${#RESOLVED[@]}" -eq 0 ] && [ "${#apps_to_start[@]}" -eq 0 ] && [ "$do_ops" -eq 0 ]; then
      die "Все компоненты пропущены через --skip — запускать нечего."
    fi
    busy=()
    for s in "${RESOLVED[@]:-}"; do
      [ -z "$s" ] && continue
      pid="$(running_pid "$s" || true)"
      [ -n "$pid" ] && continue
      port="$(service_port "$s")"
      if port_open "$port"; then busy+=("$s (:$port)"); fi
    done
    for a in "${apps_to_start[@]:-}"; do
      [ -z "$a" ] && continue
      pid="$(running_pid "$a" || true)"
      [ -n "$pid" ] && continue
      port="$(app_port "$a")"
      if port_open "$port"; then busy+=("$a (:$port)"); fi
    done
    if [ "${#busy[@]}" -gt 0 ]; then
      die "Порты уже заняты: ${busy[*]}. Остановите запущенные вручную процессы или запускайте всё через скрипт."
    fi
    if [ "$do_ops" -eq 1 ]; then ops_start; fi
    if [ "${#RESOLVED[@]}" -gt 0 ]; then start_services "$NOBUILD"; fi
    if [ "${#apps_to_start[@]}" -gt 0 ]; then start_apps "${apps_to_start[@]}"; fi
    ;;
  down)
    parse_flags "$@"
    import_env
    stop_services
    stop_apps "${APPS[@]}"
    ops_stop
    ;;
  logs)
    parse_flags "$@"
    if [ "${#POS[@]}" -eq 0 ]; then
      show_logs_menu
      exit 0
    fi
    token="$(printf '%s' "${POS[0]}" | tr '[:upper:]' '[:lower:]')"
    svc="$(resolve_service "$token")"
    app="$(resolve_app "$token")"
    if [ -n "$svc" ]; then
      show_service_logs "$svc"
    elif [ -n "$app" ]; then
      show_app_logs "$app"
    else
      die "Неизвестный сервис/приложение '$token'. Сервисы: ${SERVICES[*]}; приложения: ai, frontend, admin."
    fi
    ;;
  logs-menu|logs_menu)
    parse_flags "$@"
    show_logs_menu
    ;;
  ai|frontend|admin)
    action="${1:-status}"; [ $# -gt 0 ] && shift || true
    parse_flags "$@"
    import_env
    app="$(resolve_app "$cmd_norm")"
    case "$(printf '%s' "$action" | tr '[:upper:]' '[:lower:]')" in
      up) start_apps "$app" ;;
      down) stop_apps "$app" ;;
      status) apps_status ;;
      logs) show_app_logs "$app" ;;
      *) die "Неизвестное действие ${cmd_norm}: '$action'. Доступно: up, down, status, logs." ;;
    esac
    ;;
  ops)
    action="${1:-}"; [ $# -gt 0 ] && shift || true
    parse_flags "$@"
    import_env
    case "$(printf '%s' "$action" | tr '[:upper:]' '[:lower:]')" in
      up) ops_start ;;
      down) ops_stop ;;
      status) ops_status ;;
      logs) ops_logs "${POS[0]:-}" ;;
      *) die "Неизвестное действие ops: '$action'. Доступно: up, down, status, logs." ;;
    esac
    ;;
  services)
    action="${1:-}"; [ $# -gt 0 ] && shift || true
    parse_flags "$@"
    import_env
    case "$(printf '%s' "$action" | tr '[:upper:]' '[:lower:]')" in
      up)
        tokens=()
        if [ -n "$ONLY_CSV" ]; then tokens+=("$ONLY_CSV"); fi
        if [ "${#POS[@]}" -gt 0 ]; then tokens+=("${POS[@]}"); fi
        if [ "${#tokens[@]}" -gt 0 ]; then resolve_services "${tokens[@]}"; else resolve_services; fi
        start_services "$NOBUILD"
        ;;
      down) stop_services ;;
      status) services_status ;;
      logs)
        [ "${#POS[@]}" -ge 1 ] || die "Укажите сервис: ./scripts/dev.sh services logs security"
        resolve_services "${POS[0]}"
        [ "${#RESOLVED[@]}" -eq 1 ] || die "Укажите один сервис"
        show_service_logs "${RESOLVED[0]}"
        ;;
      *) die "Неизвестное действие services: '$action'. Доступно: up, down, status, logs." ;;
    esac
    ;;
  *)
    usage
    exit 2
    ;;
esac
