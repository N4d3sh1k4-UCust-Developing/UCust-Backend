#requires -version 5.1
<#
.SYNOPSIS
  Запуск локального dev-окружения UCust: инфраструктура (ops) и микросервисы.

.DESCRIPTION
  Один скрипт для Windows-разработчика:
    - ops      : PostgreSQL (5440), RabbitMQ (5680/15673), MinIO (9020/9021) + minio-init
                 через корневой docker-compose.local.yml;
    - services : сборка bootJar и запуск Java-сервисов из build/libs в фоне (.dev/logs, .dev/pids);
    - ai       : FastAPI UCust AI Lite (D:\Projects\ai-analytics-circuit), порт 8000;
    - frontend : Next.js фронт (D:\Git Repo\Ucust\Frontend), порт 3000;
    - admin    : Vite-админка (D:\Projects\UcustAdminVibecode), порт 3001 (прокси /api → :8100);
    - up       : всё сразу — ops + services + ai + frontend + admin (можно пропустить -Skip);
    - down     : остановить всё (volumes сохраняются; -Volumes удалит и их);
    - status   : состояние сервисов, приложений и контейнеров ops;
    - logs     : хвост лога сервиса/приложения/контейнера (с -Follow — следить);
    - check    : проверка окружения (Docker, Java 25, Node/npm, Python venv, порты, .env).

.EXAMPLE
  .\scripts\dev.ps1 up
  .\scripts\dev.ps1 up -Skip admin,ai
  .\scripts\dev.ps1 ops up -Tools
  .\scripts\dev.ps1 services up -Only security,user,gateway -NoBuild
  .\scripts\dev.ps1 services logs gateway -Follow
  .\scripts\dev.ps1 frontend up
  .\scripts\dev.ps1 admin logs -Follow
  .\scripts\dev.ps1 ai up
  .\scripts\dev.ps1 status
  .\scripts\dev.ps1 down
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][string]$Command = '',
    [Parameter(Position = 1)][string]$Action = '',
    [Parameter(Position = 2, ValueFromRemainingArguments = $true)][string[]]$Names = @(),
    [Alias('o')][string[]]$Only = @(),
    [Alias('t')][switch]$Tools,
    [Alias('v')][switch]$Volumes,
    [Alias('n')][switch]$NoBuild,
    [Alias('f')][switch]$Follow,
    [switch]$Open,
    [Alias('s')][string[]]$Skip = @(),
    [switch]$NoPause
)

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
$ComposeFile = Join-Path $Root 'docker-compose.local.yml'
$DevDir = Join-Path $Root '.dev'
$LogDir = Join-Path $DevDir 'logs'
$PidDir = Join-Path $DevDir 'pids'
$EnvFile = Join-Path $Root '.env'
$DevJarName = 'bootJar'
$DevJvmOptions = @('-Xms64m', '-Xmx256m', '-XX:MaxMetaspaceSize=256m', '-Dfile.encoding=UTF-8')

# Короткие имена -> модуль Gradle и порт dev-профиля (см. application.yml сервисов).
$ServiceDefs = @(
    [pscustomobject]@{ Name = 'api-gateway';                      Aliases = @('gateway', 'gw');       Port = 8100 }
    [pscustomobject]@{ Name = 'security-service';                 Aliases = @('security', 'sec');     Port = 8101 }
    [pscustomobject]@{ Name = 'user-service';                     Aliases = @('user', 'users');       Port = 8102 }
    [pscustomobject]@{ Name = 'notification-service';             Aliases = @('notification', 'notify'); Port = 8103 }
    [pscustomobject]@{ Name = 'business-service';                 Aliases = @('business', 'biz');     Port = 8104 }
    [pscustomobject]@{ Name = 'billing-service';                  Aliases = @('billing', 'bill');     Port = 8106 }
    [pscustomobject]@{ Name = 'generative-orchestration-service'; Aliases = @('gos', 'gors', 'orchestration', 'gen-ort'); Port = 8107 }
    [pscustomobject]@{ Name = 'content-service';                  Aliases = @('content');             Port = 8108 }
    [pscustomobject]@{ Name = 'audit-log-service';                Aliases = @('audit');               Port = 8109 }
    [pscustomobject]@{ Name = 'social-integration-service';       Aliases = @('sis', 'social');       Port = 8110 }
)

# Внешние dev-приложения (репозитории рядом с бэкендом). Пути/порты можно переопределить env:
# DEV_FRONTEND_DIR, DEV_ADMIN_DIR, DEV_AI_DIR, DEV_FRONTEND_PORT, DEV_ADMIN_PORT, DEV_AI_PORT.
function Get-DevPath([string]$EnvName, [string]$Default) {
    $value = [Environment]::GetEnvironmentVariable($EnvName)
    if ($value) { return $value }
    return $Default
}
function Get-DevPort([string]$EnvName, [int]$Default) {
    $value = [Environment]::GetEnvironmentVariable($EnvName)
    if ($value -and ($value.Trim() -match '^\d+$')) { return [int]$value.Trim() }
    return $Default
}
$FrontendDir = Get-DevPath 'DEV_FRONTEND_DIR' 'D:\Git Repo\Ucust\Frontend'
$AdminDir = Get-DevPath 'DEV_ADMIN_DIR' 'D:\Projects\UcustAdminVibecode'
$AiDir = Get-DevPath 'DEV_AI_DIR' 'D:\Projects\ai-analytics-circuit'
$FrontendPort = Get-DevPort 'DEV_FRONTEND_PORT' 3000
$AdminPort = Get-DevPort 'DEV_ADMIN_PORT' 3001
$AiPort = Get-DevPort 'DEV_AI_PORT' 8000
if (-not $env:NODE_OPTIONS) { $env:NODE_OPTIONS = '--max-old-space-size=1024' }

$AppDefs = @(
    [pscustomobject]@{ Name = 'ai';       Aliases = @('ai-lite', 'ai-service', 'ucust-ai'); Port = $AiPort;       Dir = $AiDir;       Kind = 'python'; Url = "http://localhost:$AiPort/docs" }
    [pscustomobject]@{ Name = 'frontend'; Aliases = @('front', 'web', 'ui');                  Port = $FrontendPort; Dir = $FrontendDir; Kind = 'next';   Url = "http://localhost:$FrontendPort" }
    [pscustomobject]@{ Name = 'admin';    Aliases = @('adm', 'panel', 'admin-panel');        Port = $AdminPort;    Dir = $AdminDir;    Kind = 'vite';   Url = "http://localhost:$AdminPort" }
)

$script:ComposeExe = $null
$script:ComposePrefix = @()

function Write-Step([string]$Message) { Write-Host "==> $Message" -ForegroundColor Cyan }
function Write-Ok([string]$Message) { Write-Host "  [ok] $Message" -ForegroundColor Green }
function Write-Warn2([string]$Message) { Write-Host "  [!] $Message" -ForegroundColor Yellow }
function Write-Err([string]$Message) { Write-Host "  [x] $Message" -ForegroundColor Red }

function Show-Help {
    @'
Использование: .\scripts\dev.ps1 <команда> [действие] [опции]

Команды:
  up [-Skip ai,frontend,admin,services,ops] [-NoBuild] [-Only ...]
                             запустить всё: ops + Java-сервисы + AI + фронт + админку
  down [-Volumes]            остановить всё (volumes БД/MinIO сохраняются)
  status                     состояние сервисов, приложений и контейнеров ops
  check                      проверка окружения (Docker, Java 25, Node/npm, Python, .env, порты)
  logs [имя] [-Follow] [-Open]
                             лог сервиса/приложения (gateway, security, sis, ai, frontend, admin...)
                             по умолчанию — последние строки .log + хвост .err.log;
                             -Follow/-f — следить в реальном времени (выход q/Ctrl+C);
                             -Open — открыть .log (и непустой .err.log) в системном просмотрщике;
                             без имени — интерактивный выбор лога.

  ops up [-Tools]            PostgreSQL, RabbitMQ, MinIO + minio-init
                             -Tools: ещё dozzle (8080) и pgadmin (9022)
  ops down [-Volumes]        остановить ops; -Volumes удалит данные (postgres/minio/rabbit)
  ops status                 docker compose ps
  ops logs [имя] [-Follow]   логи контейнера ops (postgres-db, rabbitmq, minio, minio-init)

  services up [-Only a,b] [-NoBuild] [-Names...]
                             собрать bootJar (кроме -NoBuild) и запустить Java-сервисы в фоне
  services down              остановить Java-сервисы (PID из .dev/pids)
  services status            PID/порт/логи по каждому сервису
  services logs <имя> [-Follow] [-Open]

  ai up|down|status|logs     FastAPI UCust AI Lite (D:\Projects\ai-analytics-circuit), :8000
  frontend up|down|status|logs  Next.js фронт (D:\Git Repo\Ucust\Frontend), :3000
  admin up|down|status|logs  Vite-админка (D:\Projects\UcustAdminVibecode), :3001

  В интерактивном меню (двойной клик / dev.cmd) пункт 10 — логи любого Java-сервиса,
  AI, фронта или админки: показать хвост, следить в реальном времени или открыть в
  системном просмотрщике; также можно открыть папку логов.

Примеры:
  .\scripts\dev.ps1 up                       # всё (ops + 10 Java + AI + фронт + админка)
  .\scripts\dev.ps1 up -Skip ai,admin        # без AI и админки
  .\scripts\dev.ps1 up -Skip ops -Only gateway,security
  .\scripts\dev.ps1 ops up -Tools
  .\scripts\dev.ps1 services up -Only security,user,gateway -NoBuild
  .\scripts\dev.ps1 services logs security -Follow
  .\scripts\dev.ps1 frontend logs -Follow
  .\scripts\dev.ps1 admin up
  .\scripts\dev.ps1 ai up
  .\scripts\dev.ps1 ops logs rabbitmq -Follow
  .\scripts\dev.ps1 down -Volumes

Порты по умолчанию: AI :8000, фронт :3000, админка :3001 (Vite проксирует /api → :8100),
gateway :8100, security :8101, user :8102, notification :8103, business :8104,
billing :8106, GOS :8107, content :8108, audit :8109, SIS :8110.

Пути/порты приложений можно переопределить env: DEV_FRONTEND_DIR, DEV_ADMIN_DIR,
DEV_AI_DIR, DEV_FRONTEND_PORT, DEV_ADMIN_PORT, DEV_AI_PORT.

Сервисы и приложения запускаются в фоне: логи .dev\logs\<имя>.log (+ .err.log),
PID .dev\pids\<имя>.pid. Среда Java-сервисов берётся из .env; MINIO_ACCESS_KEY/
MINIO_SECRET_KEY из .env игнорируются, чтобы каждый сервис использовал своего
scoped-пользователя MinIO из docker-compose.local.yml.
'@ | Write-Host
}

function Import-DevEnv {
    # Загружаем корневой .env в окружение процесса скрипта.
    # MINIO_ACCESS_KEY/MINIO_SECRET_KEY из .env (root admin) намеренно НЕ берём:
    # сервисы в dev-профилях ждут scoped-пользователей, которых создаёт minio-init.
    if (Test-Path $EnvFile) {
        foreach ($line in Get-Content -LiteralPath $EnvFile -ErrorAction SilentlyContinue) {
            $trim = $line.Trim()
            if (-not $trim -or $trim.StartsWith('#')) { continue }
            $idx = $trim.IndexOf('=')
            if ($idx -lt 1) { continue }
            $key = $trim.Substring(0, $idx).Trim()
            $value = $trim.Substring($idx + 1).Trim()
            if ($value.Length -ge 2 -and (($value.StartsWith('"') -and $value.EndsWith('"')) -or ($value.StartsWith("'") -and $value.EndsWith("'")))) {
                $value = $value.Substring(1, $value.Length - 2)
            }
            if ($key -in @('MINIO_ACCESS_KEY', 'MINIO_SECRET_KEY')) { continue }
            [Environment]::SetEnvironmentVariable($key, $value, 'Process')
        }
    }
    if (-not $env:POSTGRES_USER) {
        $env:POSTGRES_USER = if ($env:DB_USER) { $env:DB_USER } else { 'ETA_DBUser' }
    }
    if (-not $env:POSTGRES_PASSWORD) {
        $env:POSTGRES_PASSWORD = if ($env:DB_PASSWORD) { $env:DB_PASSWORD } else { 'devpassword123' }
    }
    # dev-профиль — это просто application.yml; убираем возможный prod из окружения.
    Remove-Item Env:SPRING_PROFILES_ACTIVE -ErrorAction SilentlyContinue
}

function Test-Port {
    param([string]$HostName = '127.0.0.1', [int]$Port, [int]$TimeoutMs = 400)
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $iar = $client.BeginConnect($HostName, $Port, $null, $null)
        if ($iar.AsyncWaitHandle.WaitOne($TimeoutMs, $false)) {
            $client.EndConnect($iar)
            return $true
        }
    } catch { }
    finally {
        try { $client.Close() } catch { }
    }
    return $false
}

function Resolve-ServiceDefs {
    param([string[]]$Tokens)
    $wanted = @()
    foreach ($t in @($Tokens)) {
        if (-not $t) { continue }
        foreach ($part in ($t -split ',')) {
            $p = $part.Trim()
            if ($p) { $wanted += $p }
        }
    }
    if ($wanted.Count -eq 0) { return @($ServiceDefs) }
    $result = @()
    foreach ($w in $wanted) {
        $found = $ServiceDefs | Where-Object {
            $_.Name -ieq $w -or ($_.Aliases -contains $w)
        } | Select-Object -First 1
        if (-not $found) {
            throw "Неизвестный сервис '$w'. Доступны: $((($ServiceDefs | ForEach-Object { $_.Name }) -join ', ')); короткие имена: gateway, security, user, notification, business, billing, gos, content, audit, sis."
        }
        if (-not ($result | Where-Object { $_.Name -eq $found.Name })) { $result += $found }
    }
    return $result
}

function Resolve-AppDefs {
    param([string[]]$Tokens)
    $wanted = @()
    foreach ($t in @($Tokens)) {
        if (-not $t) { continue }
        foreach ($part in ($t -split ',')) {
            $p = $part.Trim()
            if ($p) { $wanted += $p }
        }
    }
    if ($wanted.Count -eq 0) { return @($AppDefs) }
    $result = @()
    foreach ($w in $wanted) {
        $found = $AppDefs | Where-Object {
            $_.Name -ieq $w -or ($_.Aliases -contains $w)
        } | Select-Object -First 1
        if (-not $found) {
            throw "Неизвестное приложение '$w'. Доступны: $(($AppDefs | ForEach-Object { $_.Name }) -join ', ') (алиасы: front/web, admin/adm/panel, ai/ai-service)."
        }
        if (-not ($result | Where-Object { $_.Name -eq $found.Name })) { $result += $found }
    }
    return $result
}

# ---------------------------------------------------------------------------
# Docker / compose
# ---------------------------------------------------------------------------
# Запуск нативного exe, который может писать в stderr (docker info WARNING,
# taskkill и т.п.). При глобальном $ErrorActionPreference='Stop' любой stderr
# с `2>$null`/`*>` в Windows PowerShell 5.1 превращается в terminating error,
# поэтому локально переключаем на Continue. Возвращает ExitCode и stdout.
function Invoke-Native {
    param([string]$FilePath, [string[]]$Arguments = @())
    $prev = $ErrorActionPreference
    $out = @(); $code = 1
    try {
        $ErrorActionPreference = 'Continue'
        $out = @(& $FilePath @Arguments 2>$null)
        $code = $LASTEXITCODE
    } catch { $code = 1 }
    finally { $ErrorActionPreference = $prev }
    return [pscustomobject]@{ ExitCode = $code; Output = $out }
}

function Test-DockerCli {
    return [bool](Get-Command docker -ErrorAction SilentlyContinue)
}

function Test-DockerDaemon {
    if (-not (Test-DockerCli)) { return $false }
    return ((Invoke-Native 'docker' @('info')).ExitCode -eq 0)
}

function Initialize-Compose {
    if ($script:ComposeExe) { return }
    if (-not (Test-DockerCli)) { throw 'Docker CLI не найден в PATH. Установите Docker Desktop.' }
    if ((Invoke-Native 'docker' @('compose', 'version')).ExitCode -eq 0) {
        $script:ComposeExe = 'docker'
        $script:ComposePrefix = @('compose')
        return
    }
    if (Get-Command docker-compose -ErrorAction SilentlyContinue) {
        $script:ComposeExe = 'docker-compose'
        $script:ComposePrefix = @()
        return
    }
    throw 'Не найден `docker compose` (v2) или `docker-compose`.'
}

function Invoke-Compose {
    param([string[]]$ComposeArgs)
    Initialize-Compose
    $all = @($script:ComposePrefix) + @('-f', $ComposeFile) + $ComposeArgs
    $prev = $ErrorActionPreference
    $code = 1
    try {
        # stderr docker compose (warning/прогресс) не должен валить выполнение
        # из-за глобального ErrorActionPreference='Stop'.
        $ErrorActionPreference = 'Continue'
        & $script:ComposeExe @all
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $prev }
    if ($code -ne 0) {
        throw "docker compose $($ComposeArgs -join ' ') завершился с кодом $code"
    }
}

function VerboseDockerError {
    Write-Warn2 'Docker daemon недоступен. Запустите Docker Desktop и повторите команду.'
}

function Ensure-OpsFiles {
    $required = @(
        $ComposeFile,
        (Join-Path $Root 'ops\postgres\init.sql'),
        (Join-Path $Root 'ops\rabbitmq\definitions.json'),
        (Join-Path $Root 'ops\minio\policies')
    )
    $missing = @($required | Where-Object { -not (Test-Path $_) })
    if ($missing.Count -gt 0) {
        throw "Не найдены файлы локального ops-окружения: $($missing -join ', '). Убедитесь, что рядом с бэкендом склонирован репозиторий ops."
    }
}

function Wait-HealthyContainers {
    param([string[]]$Containers, [int]$TimeoutSec = 120)
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ($true) {
        $pending = @()
        foreach ($c in $Containers) {
            $state = ''
            try { $state = ((& docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' $c 2>$null) -join '').Trim() } catch { }
            if ($state -ne 'healthy') { $pending += "$c=$state" }
        }
        if ($pending.Count -eq 0) { return }
        if ((Get-Date) -ge $deadline) {
            throw "Контейнеры не стали healthy за $TimeoutSec с: $($pending -join ', ')"
        }
        Start-Sleep -Milliseconds 1200
    }
}

function Wait-MinioInit {
    param([int]$TimeoutSec = 60)
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ($true) {
        $line = ''
        try { $line = ((& docker inspect -f '{{.State.Status}} {{.State.ExitCode}}' minio-init 2>$null) -join ' ').Trim() } catch { }
        if ($line -match '^exited\s+(\d+)$') {
            if ($Matches[1] -ne '0') {
                Write-Warn2 'minio-init завершился с ошибкой, последние строки лога:'
                try { & docker logs --tail 40 minio-init } catch { }
                throw "minio-init завершился с кодом $($Matches[1])"
            }
            return
        }
        if ((Get-Date) -ge $deadline) { throw 'minio-init не завершился за отведённое время' }
        Start-Sleep -Milliseconds 500
    }
}

function Ensure-Databases {
    $dbUser = $env:POSTGRES_USER
    $databases = @(
        'security_service_db', 'user_service_db', 'business_service_db',
        'notification_service_db', 'billing_service_db',
        'generative_orchestration_service_db', 'content_service_db',
        'audit_log_service_db', 'social_integration_service_db'
    )
    Write-Step "Проверяем базы данных PostgreSQL (пользователь $dbUser)"
    foreach ($db in $databases) {
        $query = Invoke-Native 'docker' @('exec', 'postgres-db', 'psql', '-U', $dbUser, '-d', 'postgres', '-tAc', "SELECT 1 FROM pg_database WHERE datname='$db'")
        if ($query.ExitCode -ne 0) { throw "Не удалось подключиться к PostgreSQL под пользователем $dbUser" }
        $exists = (($query.Output) -join '').Trim()
        if ($exists -eq '1') { continue }
        Write-Host "  создаём БД $db"
        $created = Invoke-Native 'docker' @('exec', 'postgres-db', 'psql', '-U', $dbUser, '-d', 'postgres', '-v', 'ON_ERROR_STOP=1', '-c', "CREATE DATABASE $db")
        if ($created.ExitCode -ne 0) { throw "Не удалось создать базу $db" }
    }
    Write-Ok "Базы данных готовы ($((($databases | Measure-Object).Count)) шт.)"
}

function Start-Ops {
    Ensure-OpsFiles
    if (-not (Test-DockerCli)) { throw 'Docker CLI не найден. Установите Docker Desktop.' }
    if (-not (Test-DockerDaemon)) { VerboseDockerError; throw 'Docker daemon недоступен' }
    Initialize-Compose
    Write-Step 'Запускаем ops-окружение (PostgreSQL, RabbitMQ, MinIO)'
    $upArgs = @('up', '-d', 'postgres-db', 'rabbitmq', 'minio')
    if ($Tools) { $upArgs += @('dozzle', 'pgadmin') }
    Invoke-Compose $upArgs
    Wait-HealthyContainers -Containers @('postgres-db', 'rabbitmq', 'minio')
    Write-Host '  контейнеры healthy, запускаем minio-init...'
    Invoke-Compose @('up', '-d', '--force-recreate', '--no-deps', 'minio-init')
    Wait-MinioInit
    Ensure-Databases
    Write-Host ''
    Write-Ok 'PostgreSQL  127.0.0.1:5440'
    Write-Ok 'RabbitMQ    AMQP 127.0.0.1:5680, UI http://localhost:15673'
    Write-Ok 'MinIO       S3 http://127.0.0.1:9020, Console http://127.0.0.1:9021'
    if ($Tools) {
        Write-Ok 'Dozzle      http://localhost:8080'
        Write-Ok 'pgAdmin     http://localhost:9022'
    }
}

function Stop-Ops {
    if (-not (Test-DockerDaemon)) {
        Write-Warn2 'Docker daemon недоступен — пропускаем остановку ops.'
        return
    }
    Initialize-Compose
    Write-Step 'Останавливаем ops-окружение'
    $argsDown = @('down')
    if ($Volumes) { $argsDown += '--volumes' }
    Invoke-Compose $argsDown
    Write-Ok 'ops остановлен'
}

function Show-OpsStatus {
    if (-not (Test-DockerCli)) {
        Write-Warn2 'Docker CLI не найден — ops не проверен.'
        return
    }
    if (-not (Test-DockerDaemon)) {
        Write-Warn2 'Docker daemon недоступен — ops не запущен или Docker Desktop не открыт.'
        return
    }
    Initialize-Compose
    Write-Step 'Ops-контейнеры (docker compose ps)'
    $ps = Invoke-Native $script:ComposeExe (@($script:ComposePrefix) + @('-f', $ComposeFile, 'ps'))
    $ps.Output | ForEach-Object { Write-Host $_ }
    if ($ps.ExitCode -ne 0) { Write-Warn2 "docker compose ps завершился с кодом $($ps.ExitCode)" }
}

function Show-OpsLogs {
    param([string]$Name = '', [switch]$Follow2)
    Initialize-Compose
    $argsLogs = @('logs', '--tail=100')
    if ($Follow2) { $argsLogs += '-f' }
    if ($Name) { $argsLogs += $Name }
    Invoke-Compose $argsLogs
}

# ---------------------------------------------------------------------------
# Java / services
# ---------------------------------------------------------------------------
function Get-JavaMajor {
    param([string]$Exe)
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $Exe
        $psi.Arguments = '-version'
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.CreateNoWindow = $true
        $proc = [System.Diagnostics.Process]::Start($psi)
        $errText = $proc.StandardError.ReadToEnd()
        $outText = $proc.StandardOutput.ReadToEnd()
        $proc.WaitForExit(5000) | Out-Null
        $text = "$errText`n$outText"
        if ($text -match 'version "(\d+)') { return [int]$Matches[1] }
    } catch { }
    return 0
}

function Find-Java25 {
    $candidates = New-Object System.Collections.Generic.List[string]
    if ($env:JAVA_HOME) {
        $p = Join-Path $env:JAVA_HOME 'bin\java.exe'
        if (Test-Path $p) { $candidates.Add($p) }
    }
    $cmd = Get-Command java -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source) { $candidates.Add($cmd.Source) }
    $gradleJdks = Join-Path $env:USERPROFILE '.gradle\jdks'
    if (Test-Path $gradleJdks) {
        Get-ChildItem -LiteralPath $gradleJdks -Directory -ErrorAction SilentlyContinue | ForEach-Object {
            $p = Join-Path $_.FullName 'bin\java.exe'
            if (Test-Path $p) { $candidates.Add($p) }
            $mac = Join-Path $_.FullName 'Contents\Home\bin\java.exe'
            if (Test-Path $mac) { $candidates.Add($mac) }
        }
    }
    foreach ($base in @("$env:ProgramFiles\Eclipse Adoptium", "$env:ProgramFiles\Java", "$env:ProgramFiles\Microsoft", "${env:ProgramFiles(x86)}\Java")) {
        if ($base -and (Test-Path $base)) {
            Get-ChildItem -LiteralPath $base -Directory -ErrorAction SilentlyContinue | ForEach-Object {
                $p = Join-Path $_.FullName 'bin\java.exe'
                if (Test-Path $p) { $candidates.Add($p) }
            }
        }
    }
    $best = $null; $bestMajor = 0
    foreach ($cand in ($candidates | Select-Object -Unique)) {
        $major = Get-JavaMajor $cand
        if ($major -ge 25 -and $major -gt $bestMajor) {
            $best = $cand; $bestMajor = $major
        }
    }
    return $best
}

function Get-ModuleVersion {
    param([string]$Module)
    $bg = Join-Path $Root "$Module\build.gradle"
    if (-not (Test-Path $bg)) { return $null }
    $line = Get-Content -LiteralPath $bg -ErrorAction SilentlyContinue | Where-Object { $_ -match '^\s*version\s*=' } | Select-Object -First 1
    if ($line -and $line -match 'version\s*=\s*[''"]([^''"]+)[''"]') { return $Matches[1] }
    return $null
}

function Find-ServiceJar {
    param([string]$Module)
    $libs = Join-Path $Root "$Module\build\libs"
    if (-not (Test-Path $libs)) { return $null }
    $ver = Get-ModuleVersion $Module
    if ($ver) {
        # Только актуальная версия из build.gradle: старые jar в build/libs не подходят.
        $exact = Join-Path $libs "$Module-$ver.jar"
        if (Test-Path $exact) { return $exact }
        return $null
    }
    $jar = Get-ChildItem -LiteralPath $libs -Filter "$Module-*.jar" -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notmatch '(-plain|-original)\.jar$' } |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($jar) { return $jar.FullName }
    return $null
}

function Get-ServicePidFile {
    param([string]$Name)
    return (Join-Path $PidDir "$Name.pid")
}

function Get-RunningPid {
    param([string]$Name, [string]$ProcessPattern)
    $pidFile = Get-ServicePidFile $Name
    if (-not (Test-Path $pidFile)) { return $null }
    $raw = (Get-Content -LiteralPath $pidFile -ErrorAction SilentlyContinue | Select-Object -First 1)
    $procId = 0
    if (-not [int]::TryParse(("$raw").Trim(), [ref]$procId)) {
        Remove-Item -LiteralPath $pidFile -ErrorAction SilentlyContinue
        return $null
    }
    $proc = Get-Process -Id $procId -ErrorAction SilentlyContinue
    if (-not $proc -or ($ProcessPattern -and $proc.ProcessName -notmatch $ProcessPattern)) {
        Remove-Item -LiteralPath $pidFile -ErrorAction SilentlyContinue
        return $null
    }
    return $procId
}

function Get-RunningServicePid {
    param([string]$Name)
    return Get-RunningPid -Name $Name -ProcessPattern '^java'
}

function Get-RunningAppPid {
    param([string]$Name)
    return Get-RunningPid -Name $Name -ProcessPattern '^(cmd|node|npm|python|pythonw|uvicorn)'
}

function Stop-ProcessTree {
    param([int]$ProcId)
    if (Get-Command taskkill.exe -ErrorAction SilentlyContinue) {
        if ((Invoke-Native 'taskkill.exe' @('/PID', "$ProcId", '/T', '/F')).ExitCode -eq 0) { return }
    }
    Stop-Process -Id $ProcId -Force -ErrorAction SilentlyContinue
}

function Build-Services {
    param([object[]]$Defs)
    $tasks = @($Defs | ForEach-Object { ":$($_.Name):$DevJarName" })
    Write-Step "Сборка: $($tasks -join ' ')"
    $gradlew = Join-Path $Root 'gradlew.bat'
    if (-not (Test-Path $gradlew)) { throw "Не найден $gradlew" }
    Push-Location $Root
    try {
        & $gradlew @tasks --console=plain
        if ($LASTEXITCODE -ne 0) { throw "Gradle завершился с кодом $LASTEXITCODE" }
    } finally { Pop-Location }
    Write-Ok 'Сборка завершена'
}

function Start-Services {
    param([object[]]$Defs, [bool]$SkipBuild = $false)
    if ($Defs.Count -eq 0) { Write-Warn2 'Сервисы не выбраны.'; return }
    $java = Find-Java25
    if (-not $java) {
        throw 'Java 25 не найдена. Установите JDK 25 и задайте JAVA_HOME (или дайте Gradle скачать toolchain и перезапустите скрипт).'
    }

    # Проверяем занятые порты заранее: чужой процесс (например, сервис из IntelliJ) не трогаем.
    $busy = @()
    foreach ($def in $Defs) {
        $procId = Get-RunningServicePid $def.Name
        if ($procId) { continue }
        if (Test-Port -Port $def.Port) { $busy += "$($def.Name) (:$($def.Port))" }
    }
    if ($busy.Count -gt 0) {
        throw "Порты уже заняты: $($busy -join ', '). Остановите запущенные вручную сервисы (IntelliJ) или запускайте всё через скрипт."
    }

    if (-not $SkipBuild) {
        Build-Services $Defs
    } else {
        $missing = @($Defs | Where-Object { -not (Find-ServiceJar $_.Name) } | ForEach-Object { $_.Name })
        if ($missing.Count -gt 0) {
            throw "Не найден jar (или сборка устарела?): $($missing -join ', '). Запустите без -NoBuild."
        }
    }

    New-Item -ItemType Directory -Force -Path $LogDir, $PidDir | Out-Null
    $started = @()
    $outLogs = @{}
    $errLogs = @{}
    foreach ($def in $Defs) {
        $already = Get-RunningServicePid $def.Name
        if ($already) {
            Write-Warn2 "$($def.Name) уже запущен (PID $already) — пропускаем"
            continue
        }
        $jar = Find-ServiceJar $def.Name
        if (-not $jar) { Write-Err "$($def.Name): jar не найден"; continue }
        $outLog = Join-Path $LogDir "$($def.Name).log"
        $errLog = Join-Path $LogDir "$($def.Name).err.log"
        $outLogs[$def.Name] = $outLog
        $errLogs[$def.Name] = $errLog
        $argLine = "$($DevJvmOptions -join ' ') -jar `"$jar`""
        $proc = Start-Process -FilePath $java -ArgumentList $argLine -WorkingDirectory $Root `
            -RedirectStandardOutput $outLog -RedirectStandardError $errLog -WindowStyle Hidden -PassThru
        [IO.File]::WriteAllText((Get-ServicePidFile $def.Name), "$($proc.Id)")
        Write-Host "  запущен $($def.Name) (PID $($proc.Id), порт $($def.Port))"
        $started += $def
    }
    if ($started.Count -eq 0) { return }

    Write-Step 'Ожидаем открытия портов сервисов'
    $deadline = (Get-Date).AddSeconds(120)
    $pending = @($started)
    while ($pending.Count -gt 0 -and (Get-Date) -lt $deadline) {
        $still = @()
        foreach ($def in $pending) {
            if (Test-Port -Port $def.Port) {
                Write-Host "  [up] $($def.Name) — http://localhost:$($def.Port)" -ForegroundColor Green
            } else {
                $still += $def
            }
        }
        $pending = $still
        if ($pending.Count -gt 0) { Start-Sleep -Milliseconds 700 }
    }
    if ($pending.Count -gt 0) {
        foreach ($def in $pending) {
            Write-Err "$($def.Name) не поднялся за 120 с. Последние строки $($outLogs[$def.Name]):"
            if (Test-Path $outLogs[$def.Name]) { Get-Content -LiteralPath $outLogs[$def.Name] -Tail 15 -ErrorAction SilentlyContinue | ForEach-Object { Write-Host "      $_" } }
            if ((Test-Path $errLogs[$def.Name]) -and ((Get-Item $errLogs[$def.Name]).Length -gt 0)) {
                Get-Content -LiteralPath $errLogs[$def.Name] -Tail 10 -ErrorAction SilentlyContinue | ForEach-Object { Write-Host "      $_" }
            }
        }
        throw "Не все сервисы поднялись: $(($pending | ForEach-Object { $_.Name }) -join ', ')"
    }
    Write-Ok "Сервисы запущены. Логи: $LogDir"
}

function Stop-Services {
    param([object[]]$Defs)
    $stopped = 0
    foreach ($def in $Defs) {
        $procId = Get-RunningServicePid $def.Name
        if ($procId) {
            Stop-Process -Id $procId -Force -ErrorAction SilentlyContinue
            Write-Host "  остановлен $($def.Name) (PID $procId)"
            $stopped++
        }
        Remove-Item -LiteralPath (Get-ServicePidFile $def.Name) -ErrorAction SilentlyContinue
    }
    if ($stopped -eq 0) { Write-Ok 'Запущенных скриптом сервисов нет' } else { Write-Ok "Остановлено сервисов: $stopped" }
}

function Show-ServicesStatus {
    Write-Step 'Сервисы (запуск через scripts/dev.ps1)'
    Write-Host ("  {0,-34} {1,-8} {2,-7} {3,-6} {4}" -f 'Сервис', 'Порт', 'Порт↑', 'PID', 'Состояние')
    foreach ($def in $ServiceDefs) {
        $procId = Get-RunningServicePid $def.Name
        $alive = [bool]$procId
        $open = Test-Port -Port $def.Port -TimeoutMs 250
        $state = if ($alive -and $open) { 'running' } elseif ($alive) { 'starting' } elseif ($open) { 'чужой процесс' } else { 'stopped' }
        Write-Host ("  {0,-34} {1,-8} {2,-7} {3,-6} {4}" -f $def.Name, $def.Port, $(if ($open) { 'yes' } else { 'no' }), $(if ($procId) { $procId } else { '-' }), $state)
    }
    Write-Host "  Логи: $LogDir"
}

function Open-LogFile {
    param([string]$Name)
    $out = Join-Path $LogDir "$Name.log"
    $err = Join-Path $LogDir "$Name.err.log"
    if (-not (Test-Path -LiteralPath $out)) {
        throw "Лог $out ещё не создан — сервис/приложение не запускалось через скрипт."
    }
    Invoke-Item -LiteralPath $out
    if ((Test-Path -LiteralPath $err) -and ((Get-Item -LiteralPath $err).Length -gt 0)) {
        Invoke-Item -LiteralPath $err
    }
    Write-Ok "Открыт лог: $out"
}

function Get-LogFileInfo {
    param([string]$Name)
    $out = Join-Path $LogDir "$Name.log"
    $err = Join-Path $LogDir "$Name.err.log"
    $outSize = 0; $errSize = 0
    if (Test-Path -LiteralPath $out) { $outSize = (Get-Item -LiteralPath $out).Length }
    if (Test-Path -LiteralPath $err) { $errSize = (Get-Item -LiteralPath $err).Length }
    return [pscustomobject]@{
        Name = $Name; Out = $out; Err = $err; Exists = (Test-Path -LiteralPath $out)
        OutSize = $outSize; ErrSize = $errSize
    }
}

function Write-LogTail {
    param([string]$Name, [int]$Tail = 80, [int]$ErrTail = 30, [switch]$NoEmptyHint)
    $info = Get-LogFileInfo -Name $Name
    if (-not $info.Exists) {
        throw "Лог $($info.Out) ещё не создан — сервис/приложение не запускалось через скрипт."
    }
    if ($info.OutSize -eq 0) {
        if (-not $NoEmptyHint) { Write-Host "  (лог $Name пуст — компонент ещё ничего не вывел)" -ForegroundColor DarkGray }
    } else {
        Get-Content -LiteralPath $info.Out -Tail $Tail
    }
    if ($info.ErrSize -gt 0) {
        Write-Host '--- stderr ---' -ForegroundColor DarkGray
        Get-Content -LiteralPath $info.Err -Tail $ErrTail
    }
}

function Watch-ComponentLogs {
    param([string]$Name, [int]$Tail = 80)
    $info = Get-LogFileInfo -Name $Name
    if (-not $info.Exists) {
        throw "Лог $($info.Out) ещё не создан — сервис/приложение не запускалось через скрипт."
    }
    $files = @($info.Out)
    if ($info.ErrSize -gt 0) { $files += $info.Err }
    $multi = ($files.Count -gt 1)
    $state = @{}
    foreach ($f in $files) {
        $isErr = ($f -eq $info.Err)
        $label = if ($isErr) { 'stderr' } else { $Name }
        $size = (Get-Item -LiteralPath $f).Length
        if ($size -gt 0) {
            @(Get-Content -LiteralPath $f -Tail $Tail -ErrorAction SilentlyContinue) | ForEach-Object {
                if ($multi) { Write-Host ("[{0}] {1}" -f $label, $_) } else { Write-Host $_ }
            }
        }
        $state[$f] = [pscustomobject]@{ Label = $label; Pos = $size; Pending = '' }
    }
    Write-Host ''
    Write-Host "  Следим за логами $Name (.dev\logs\$Name.log). Выход — q или Ctrl+C." -ForegroundColor DarkGray
    try {
        while ($true) {
            Start-Sleep -Milliseconds 300
            foreach ($f in $files) {
                if (-not (Test-Path -LiteralPath $f)) { continue }
                $st = $state[$f]
                $len = (Get-Item -LiteralPath $f).Length
                if ($len -lt $st.Pos) { $st.Pos = 0; $st.Pending = '' } # файл пересоздан
                if ($len -gt $st.Pos) {
                    $fs = [IO.File]::Open($f, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
                    try {
                        [void]$fs.Seek($st.Pos, [IO.SeekOrigin]::Begin)
                        $buf = New-Object byte[] ($len - $st.Pos)
                        $read = $fs.Read($buf, 0, $buf.Length)
                        $text = [Text.Encoding]::UTF8.GetString($buf, 0, $read)
                        $st.Pos += $read
                    } finally { $fs.Dispose() }
                    $st.Pending += $text
                    $parts = $st.Pending -split "`r?`n"
                    for ($i = 0; $i -lt ($parts.Count - 1); $i++) {
                        if ($multi) { Write-Host ("[{0}] {1}" -f $st.Label, $parts[$i]) } else { Write-Host $parts[$i] }
                    }
                    $st.Pending = $parts[$parts.Count - 1]
                }
            }
            try {
                if (-not [Console]::IsInputRedirected -and [Console]::KeyAvailable) {
                    $key = [Console]::ReadKey($true)
                    if ($key.Key -eq [ConsoleKey]::Q -or $key.Key -eq [ConsoleKey]::Escape) {
                        Write-Host '  Просмотр остановлен.' -ForegroundColor DarkGray
                        break
                    }
                }
            } catch { }
        }
    } catch [System.Management.Automation.PipelineStoppedException] { }
}

function Show-ServiceLogs {
    param([object]$Def, [switch]$Follow2, [switch]$Open)
    if ($Open) {
        Open-LogFile -Name $Def.Name
        return
    }
    $info = Get-LogFileInfo -Name $Def.Name
    if (-not $info.Exists) { throw "Лог $($info.Out) ещё не создан — сервис не запускался через скрипт." }
    if ($Follow2) { Watch-ComponentLogs -Name $Def.Name; return }
    Write-LogTail -Name $Def.Name
}

function Get-AppPythonExe {
    param([object]$Def)
    if ($env:DEV_AI_PYTHON) { return $env:DEV_AI_PYTHON }
    $win = Join-Path $Def.Dir '.venv\Scripts\python.exe'
    if (Test-Path $win) { return $win }
    $nix = Join-Path $Def.Dir '.venv/bin/python'
    if (Test-Path $nix) { return $nix }
    return $win
}

function Get-AppPrereqError {
    param([object]$Def)
    if (-not (Test-Path -LiteralPath $Def.Dir)) {
        return "папка не найдена: $($Def.Dir) (переопределяется env DEV_$($Def.Name.ToUpper())_DIR)"
    }
    switch ($Def.Kind) {
        'python' {
            $py = Get-AppPythonExe $Def
            if (-not (Test-Path -LiteralPath $py)) {
                return "нет venv: $py. Создайте: python -m venv .venv && .venv\Scripts\python.exe -m pip install -r requirements.txt (в $($Def.Dir))"
            }
        }
        'next' {
            if (-not (Get-Command node -ErrorAction SilentlyContinue)) { return 'node не найден в PATH' }
            if (-not (Get-Command npm.cmd -ErrorAction SilentlyContinue) -and -not (Get-Command npm -ErrorAction SilentlyContinue)) { return 'npm не найден в PATH' }
            if (-not (Test-Path -LiteralPath (Join-Path $Def.Dir 'node_modules\next'))) { return "нет node_modules (npm ci в $($Def.Dir))" }
        }
        'vite' {
            if (-not (Get-Command node -ErrorAction SilentlyContinue)) { return 'node не найден в PATH' }
            if (-not (Get-Command npm.cmd -ErrorAction SilentlyContinue) -and -not (Get-Command npm -ErrorAction SilentlyContinue)) { return 'npm не найден в PATH' }
            if (-not (Test-Path -LiteralPath (Join-Path $Def.Dir 'node_modules\vite'))) { return "нет node_modules (npm ci в $($Def.Dir))" }
        }
    }
    return $null
}

function Assert-PreflightPorts {
    param([object[]]$ServiceDefsToCheck = @(), [object[]]$AppDefsToCheck = @())
    $busy = @()
    foreach ($def in @($ServiceDefsToCheck)) {
        if ($null -eq $def) { continue }
        if (Get-RunningServicePid $def.Name) { continue }
        if (Test-Port -Port $def.Port) { $busy += "$($def.Name) (:$($def.Port))" }
    }
    foreach ($def in @($AppDefsToCheck)) {
        if ($null -eq $def) { continue }
        if (Get-RunningAppPid $def.Name) { continue }
        if (Test-Port -Port $def.Port) { $busy += "$($def.Name) (:$($def.Port))" }
    }
    if ($busy.Count -gt 0) {
        throw "Порты уже заняты: $($busy -join ', '). Остановите запущенные вручную процессы или запускайте всё через скрипт."
    }
}

function Start-Apps {
    param([object[]]$Defs)
    if (-not $Defs -or $Defs.Count -eq 0) { return }
    Assert-PreflightPorts -AppDefsToCheck $Defs
    $errors = @()
    foreach ($def in $Defs) {
        if (Get-RunningAppPid $def.Name) { continue }
        $err = Get-AppPrereqError $def
        if ($err) { $errors += "$($def.Name): $err" }
    }
    if ($errors.Count -gt 0) { throw ($errors -join '; ') }

    if (-not $env:NODE_OPTIONS) { $env:NODE_OPTIONS = '--max-old-space-size=1024' }
    New-Item -ItemType Directory -Force -Path $LogDir, $PidDir | Out-Null
    # Явный stdin (пустой файл) — иначе фоновый процесс держит унаследованный
    # handle родительского пайпа и вызывающий терминал/CI не может завершиться.
    $stdinFile = Join-Path $DevDir 'stdin.nul'
    if (-not (Test-Path -LiteralPath $stdinFile)) { [IO.File]::WriteAllText($stdinFile, '') }
    $started = @(); $outLogs = @{}; $errLogs = @{}
    foreach ($def in $Defs) {
        $already = Get-RunningAppPid $def.Name
        if ($already) {
            Write-Warn2 "$($def.Name) уже запущен (PID $already) — пропускаем"
            continue
        }
        $outLog = Join-Path $LogDir "$($def.Name).log"
        $errLog = Join-Path $LogDir "$($def.Name).err.log"
        $outLogs[$def.Name] = $outLog; $errLogs[$def.Name] = $errLog
        switch ($def.Kind) {
            'python' {
                $exe = Get-AppPythonExe $def
                $argLine = "-m uvicorn app.main:app --host 0.0.0.0 --port $($def.Port) --reload"
                $proc = Start-Process -FilePath $exe -ArgumentList $argLine -WorkingDirectory $def.Dir `
                    -RedirectStandardInput $stdinFile -RedirectStandardOutput $outLog -RedirectStandardError $errLog -WindowStyle Hidden -PassThru
            }
            'next' {
                $cmdLine = "/d /s /c `"npm.cmd run dev -- -p $($def.Port) -H 0.0.0.0`""
                $proc = Start-Process -FilePath 'cmd.exe' -ArgumentList $cmdLine -WorkingDirectory $def.Dir `
                    -RedirectStandardInput $stdinFile -RedirectStandardOutput $outLog -RedirectStandardError $errLog -WindowStyle Hidden -PassThru
            }
            'vite' {
                $cmdLine = "/d /s /c `"npm.cmd run dev -- --port $($def.Port) --strictPort`""
                $proc = Start-Process -FilePath 'cmd.exe' -ArgumentList $cmdLine -WorkingDirectory $def.Dir `
                    -RedirectStandardInput $stdinFile -RedirectStandardOutput $outLog -RedirectStandardError $errLog -WindowStyle Hidden -PassThru
            }
            default { throw "Неизвестный тип приложения $($def.Kind)" }
        }
        [IO.File]::WriteAllText((Get-ServicePidFile $def.Name), "$($proc.Id)")
        Write-Host "  запущен $($def.Name) (PID $($proc.Id), порт $($def.Port), $($def.Dir))"
        $started += $def
    }
    if ($started.Count -eq 0) { return }

    Write-Step 'Ожидаем открытия портов приложений'
    $deadline = (Get-Date).AddSeconds(120)
    $pending = @($started)
    while ($pending.Count -gt 0 -and (Get-Date) -lt $deadline) {
        $still = @()
        foreach ($def in $pending) {
            if (Test-Port -Port $def.Port) {
                Write-Host "  [up] $($def.Name) — $($def.Url)" -ForegroundColor Green
            } else { $still += $def }
        }
        $pending = $still
        if ($pending.Count -gt 0) { Start-Sleep -Milliseconds 700 }
    }
    if ($pending.Count -gt 0) {
        foreach ($def in $pending) {
            Write-Err "$($def.Name) не поднялся за 120 с. Последние строки $($outLogs[$def.Name]):"
            if (Test-Path $outLogs[$def.Name]) { Get-Content -LiteralPath $outLogs[$def.Name] -Tail 20 -ErrorAction SilentlyContinue | ForEach-Object { Write-Host "      $_" } }
            if ((Test-Path $errLogs[$def.Name]) -and ((Get-Item $errLogs[$def.Name]).Length -gt 0)) {
                Get-Content -LiteralPath $errLogs[$def.Name] -Tail 12 -ErrorAction SilentlyContinue | ForEach-Object { Write-Host "      $_" }
            }
        }
        throw "Не все приложения поднялись: $(($pending | ForEach-Object { $_.Name }) -join ', ')"
    }
}

function Stop-Apps {
    param([object[]]$Defs = @($AppDefs))
    $stopped = 0
    foreach ($def in $Defs) {
        $procId = Get-RunningAppPid $def.Name
        if ($procId) {
            Stop-ProcessTree -ProcId $procId
            Write-Host "  остановлен $($def.Name) (PID $procId)"
            $stopped++
        }
        Remove-Item -LiteralPath (Get-ServicePidFile $def.Name) -ErrorAction SilentlyContinue
    }
    if ($stopped -eq 0) { Write-Ok 'Запущенных скриптом приложений нет' } else { Write-Ok "Остановлено приложений: $stopped" }
}

function Show-AppsStatus {
    Write-Step 'Приложения (frontend, admin, ai)'
    Write-Host ("  {0,-10} {1,-5} {2,-6} {3,-7} {4,-10} {5}" -f 'Имя', 'Порт', 'Порт↑', 'PID', 'Состояние', 'URL')
    foreach ($def in $AppDefs) {
        $procId = Get-RunningAppPid $def.Name
        $alive = [bool]$procId
        $open = Test-Port -Port $def.Port -TimeoutMs 250
        $state = if ($alive -and $open) { 'running' } elseif ($alive) { 'starting' } elseif ($open) { 'чужой процесс' } else { 'stopped' }
        Write-Host ("  {0,-10} {1,-5} {2,-6} {3,-7} {4,-10} {5}" -f $def.Name, $def.Port, $(if ($open) { 'yes' } else { 'no' }), $(if ($procId) { $procId } else { '-' }), $state, $def.Url)
    }
    Write-Host "  Логи: $LogDir"
}

function Show-AppLogs {
    param([object]$Def, [switch]$Follow2, [switch]$Open)
    if ($Open) {
        Open-LogFile -Name $Def.Name
        return
    }
    $info = Get-LogFileInfo -Name $Def.Name
    if (-not $info.Exists) { throw "Лог $($info.Out) ещё не создан — приложение не запускалось через скрипт." }
    if ($Follow2) { Watch-ComponentLogs -Name $Def.Name; return }
    Write-LogTail -Name $Def.Name
}

function Show-Check {
    Write-Step 'Проверка окружения'
    Write-Host "  Корень проекта: $Root"
    $dockerCli = Test-DockerCli
    if ($dockerCli) { Write-Ok 'Docker CLI найден' } else { Write-Err 'Docker CLI не найден в PATH' }
    if ($dockerCli) {
        $daemon = Test-DockerDaemon
        if ($daemon) {
            Write-Ok 'Docker daemon запущен'
            Initialize-Compose
            $verRes = Invoke-Native $script:ComposeExe (@($script:ComposePrefix) + @('version'))
            $ver = ($verRes.Output | Select-Object -First 1)
            Write-Ok "Compose: $ver"
        } else {
            Write-Warn2 'Docker daemon не запущен (нужен для ops; для services не обязателен)'
        }
    }
    try {
        $opsFiles = @((Join-Path $Root 'ops\postgres\init.sql'), (Join-Path $Root 'ops\rabbitmq\definitions.json'), (Join-Path $Root 'ops\minio\policies'))
        if (@($opsFiles | Where-Object { -not (Test-Path $_) }).Count -eq 0) { Write-Ok 'Файлы ops/ на месте' } else { Write-Warn2 'Некоторые файлы ops/ отсутствуют' }
    } catch { }
    if (Test-Path $EnvFile) { Write-Ok '.env найден' } else { Write-Warn2 '.env не найден — будут использованы dev-дефолты' }
    $java = Find-Java25
    if ($java) { Write-Ok "Java 25: $java" } else { Write-Err 'Java 25 не найдена (нужна для запуска jar)' }
    $nodeCmd = Get-Command node -ErrorAction SilentlyContinue
    if ($nodeCmd) { Write-Ok "Node: $(((Invoke-Native $nodeCmd.Source @('--version')).Output) -join ' ')" } else { Write-Err 'Node.js не найден в PATH (нужен для frontend и admin)' }
    $npmCmd = Get-Command npm.cmd -ErrorAction SilentlyContinue
    if (-not $npmCmd) { $npmCmd = Get-Command npm -ErrorAction SilentlyContinue }
    if ($npmCmd) { Write-Ok "npm: $(((Invoke-Native $npmCmd.Source @('--version')).Output) -join ' ')" } else { Write-Err 'npm не найден в PATH' }

    Write-Host ''
    Write-Host ("  {0,-34} {1,-6} {2,-7} {3}" -f 'Сервис', 'Порт', 'Порт↑', 'Jar')
    foreach ($def in $ServiceDefs) {
        $open = Test-Port -Port $def.Port -TimeoutMs 200
        $jar = Find-ServiceJar $def.Name
        Write-Host ("  {0,-34} {1,-6} {2,-7} {3}" -f $def.Name, $def.Port, $(if ($open) { 'занят' } else { 'свободен' }), $(if ($jar) { (Split-Path $jar -Leaf) } else { 'нет (соберётся при up)' }))
    }
    Write-Host ''
    Write-Host ("  {0,-10} {1,-5} {2,-7} {3,-7} {4}" -f 'Прилож.', 'Порт', 'Порт↑', 'PID', 'Каталог / проверка')
    foreach ($def in $AppDefs) {
        $open = Test-Port -Port $def.Port -TimeoutMs 200
        $procId = Get-RunningAppPid $def.Name
        $err = Get-AppPrereqError $def
        $statusText = if ($err) { "ОШИБКА: $err" } else { $def.Dir }
        Write-Host ("  {0,-10} {1,-5} {2,-7} {3,-7} {4}" -f $def.Name, $def.Port, $(if ($open) { 'занят' } else { 'свободен' }), $(if ($procId) { $procId } else { '-' }), $statusText)
    }
}

function Show-Status {
    Show-ServicesStatus
    Write-Host ''
    Show-AppsStatus
    Write-Host ''
    Show-OpsStatus
}

function Test-LaunchedFromExplorer {
    try {
        $me = Get-CimInstance Win32_Process -Filter "ProcessId = $PID" -ErrorAction Stop
        if (-not $me) { return $false }
        $parent = Get-CimInstance Win32_Process -Filter "ProcessId = $($me.ParentProcessId)" -ErrorAction SilentlyContinue
        if (-not $parent) { return $false }
        return ($parent.Name -ieq 'explorer.exe')
    } catch { return $false }
}

function Read-StartMenuChoice {
    Write-Host ''
    Write-Host 'Что сделать?' -ForegroundColor Cyan
    Write-Host '  1 — Запустить всё (ops + Java-сервисы + AI + фронт + админка)'
    Write-Host '  2 — Запустить только ops (PostgreSQL, RabbitMQ, MinIO)'
    Write-Host '  3 — Запустить только Java-сервисы (сборка bootJar + запуск)'
    Write-Host '  4 — Запустить только AI-сервис (FastAPI :8000)'
    Write-Host '  5 — Запустить только фронтенд (Next.js :3000)'
    Write-Host '  6 — Запустить только админку (Vite :3001)'
    Write-Host '  7 — Статус сервисов, приложений и ops'
    Write-Host '  8 — Остановить всё (volumes сохраняются)'
    Write-Host '  9 — Проверка окружения'
    Write-Host ' 10 — Логи: посмотреть/следить/открыть (сервисы, AI, фронт, админка)'
    Write-Host '  0 — Выход'
    while ($true) {
        $choice = Read-Host 'Выбор'
        if ($null -eq $choice) { return $null }
        switch ($choice.Trim()) {
            '1' { return @{ Cmd = 'up'; Act = '' } }
            '2' { return @{ Cmd = 'ops'; Act = 'up' } }
            '3' { return @{ Cmd = 'services'; Act = 'up' } }
            '4' { return @{ Cmd = 'ai'; Act = 'up' } }
            '5' { return @{ Cmd = 'frontend'; Act = 'up' } }
            '6' { return @{ Cmd = 'admin'; Act = 'up' } }
            '7' { return @{ Cmd = 'status'; Act = '' } }
            '8' { return @{ Cmd = 'down'; Act = '' } }
            '9' { return @{ Cmd = 'check'; Act = '' } }
            '10' { return @{ Cmd = 'logs-menu'; Act = '' } }
            '0' { return $null }
            default { Write-Host '  Введите число 0-10.' -ForegroundColor Yellow }
        }
    }
}

function Show-OpenLogsMenu {
    $entries = @()
    foreach ($def in $ServiceDefs) {
        $entries += [pscustomobject]@{ Name = $def.Name; Kind = 'service'; Label = "$($def.Name) (Java, :$($def.Port))" }
    }
    foreach ($def in $AppDefs) {
        $entries += [pscustomobject]@{ Name = $def.Name; Kind = 'app'; Label = "$($def.Name) ($($def.Kind), :$($def.Port))" }
    }
    while ($true) {
        Write-Host ''
        Write-Host 'Логи (Java-сервисы, AI, фронт, админка):' -ForegroundColor Cyan
        for ($i = 0; $i -lt $entries.Count; $i++) {
            $info = Get-LogFileInfo -Name $entries[$i].Name
            $meta = if (-not $info.Exists) { 'лога нет' } elseif ($info.OutSize -eq 0 -and $info.ErrSize -eq 0) { 'пуст' } else { "$([math]::Round($info.OutSize / 1KB, 1)) КБ" }
            Write-Host ("  {0,2} — {1,-52} [{2}]" -f ($i + 1), $entries[$i].Label, $meta)
        }
        Write-Host '  номер      — показать последние строки (stderr тоже)'
        Write-Host '  f<номер>   — следить в реальном времени (напр. f5; выход q/Ctrl+C)'
        Write-Host '  o<номер>   — открыть .log (и .err.log) в системном просмотрщике'
        Write-Host '  a          — открыть папку логов'
        Write-Host '  0          — назад'
        $choice = Read-Host 'Выбор'
        if ($null -eq $choice) { return }
        $c = $choice.Trim()
        if ($c -eq '0' -or $c -eq '') { return }
        if ($c -ieq 'a') {
            if (Test-Path -LiteralPath $LogDir) {
                Invoke-Item -LiteralPath $LogDir
            } else {
                Write-Warn2 "Папка логов ещё не создана: $LogDir"
            }
            continue
        }
        $mode = 'show'
        $numText = $c
        if ($c -match '^[fF](\d+)$') { $mode = 'follow'; $numText = $Matches[1] }
        elseif ($c -match '^[oO](\d+)$') { $mode = 'open'; $numText = $Matches[1] }
        $idx = 0
        if (-not ([int]::TryParse($numText, [ref]$idx)) -or $idx -lt 1 -or $idx -gt $entries.Count) {
            Write-Host '  Введите номер из списка, f<номер>, o<номер>, a или 0.' -ForegroundColor Yellow
            continue
        }
        $entry = $entries[$idx - 1]
        $info = Get-LogFileInfo -Name $entry.Name
        if (-not $info.Exists) {
            Write-Warn2 "Лог $($info.Out) ещё не создан — компонент не запускался через скрипт."
            continue
        }
        try {
            if ($mode -eq 'open') {
                Open-LogFile -Name $entry.Name
            } elseif ($mode -eq 'follow') {
                Watch-ComponentLogs -Name $entry.Name
            } else {
                Write-Host ''
                Write-Host "=== $($entry.Label) — последние строки ($($info.Out)) ===" -ForegroundColor Cyan
                Write-LogTail -Name $entry.Name
                Write-Host ''
                $next = Read-Host '  Enter — назад в меню, f — следить в реальном времени, o — открыть в системном просмотрщике'
                if ($null -eq $next) { return }
                switch ($next.Trim().ToLowerInvariant()) {
                    'f' { Watch-ComponentLogs -Name $entry.Name }
                    'o' { Open-LogFile -Name $entry.Name }
                }
            }
        } catch {
            Write-Err $_.Exception.Message
        }
    }
}

function Invoke-AppAction {
    param([string]$AppName, [string]$AppAction, [switch]$Follow2, [switch]$Open2)
    $def = @(Resolve-AppDefs @($AppName))[0]
    switch ($AppAction) {
        'up' { Start-Apps -Defs @($def) }
        'down' { Stop-Apps -Defs @($def) }
        'status' { Show-AppsStatus }
        'logs' { Show-AppLogs -Def $def -Follow2:$Follow2 -Open:$Open2 }
        default { throw "Неизвестное действие ${AppName}: '$AppAction'. Доступно: up, down, status, logs." }
    }
}

# ---------------------------------------------------------------------------
# Dispatch
# ---------------------------------------------------------------------------
$exitCode = 0
$isExplorerLaunch = Test-LaunchedFromExplorer

try {
    Import-DevEnv
    if (-not $Command) {
        # Двойной клик / «Запустить с помощью PowerShell» (родитель — explorer.exe):
        # показываем меню, чтобы окно не закрылось мгновенно. В скриптах с
        # перенаправленным stdin (CI/пайпы) просто печатаем help.
        if ([Environment]::UserInteractive -and -not [Console]::IsInputRedirected) {
            $choice = Read-StartMenuChoice
            if ($null -eq $choice) { $Command = '__exit' }
            else { $Command = $choice.Cmd; $Action = $choice.Act }
        } else {
            $Command = 'help'
        }
    }
    $cmd = $Command.ToLowerInvariant()
    if ($cmd -in @('front', 'web')) { $cmd = 'frontend' }
    if ($cmd -in @('adm', 'panel', 'admin-panel')) { $cmd = 'admin' }
    if ($cmd -in @('ai-lite', 'ai-service')) { $cmd = 'ai' }
    $act = $Action.ToLowerInvariant()
    $allTokens = @()
    if ($Only) { $allTokens += $Only }
    if ($Names) { $allTokens += $Names }

    switch ($cmd) {
        '__exit' { }
        'help' { Show-Help }
        '-h' { Show-Help }
        '--help' { Show-Help }
        'check' { Show-Check }
        'status' { Show-Status }
        'up' {
            if ($act -or $Names.Count -gt 0) { throw "Команда up не принимает позиционных аргументов; выберите Java-сервисы через -Only security,user, а приложения пропустите через -Skip ai,frontend,admin." }
            $skipMap = @{}
            foreach ($s in @($Skip)) {
                if (-not $s) { continue }
                foreach ($part in ($s -split ',')) {
                    $p = $part.Trim().ToLowerInvariant()
                    if (-not $p) { continue }
                    switch ($p) {
                        'ops' { $skipMap['ops'] = $true }
                        'infra' { $skipMap['ops'] = $true }
                        'services' { $skipMap['services'] = $true }
                        'backend' { $skipMap['services'] = $true }
                        'ai' { $skipMap['ai'] = $true }
                        'ai-lite' { $skipMap['ai'] = $true }
                        'ai-service' { $skipMap['ai'] = $true }
                        'frontend' { $skipMap['frontend'] = $true }
                        'front' { $skipMap['frontend'] = $true }
                        'web' { $skipMap['frontend'] = $true }
                        'admin' { $skipMap['admin'] = $true }
                        'adm' { $skipMap['admin'] = $true }
                        'panel' { $skipMap['admin'] = $true }
                        default { throw "Неизвестный компонент в -Skip: '$p'. Допустимо: ops, services, ai, frontend, admin." }
                    }
                }
            }
            $doOps = -not $skipMap.ContainsKey('ops')
            $doServices = -not $skipMap.ContainsKey('services')
            $svcDefs = @()
            if ($doServices) { $svcDefs = @(Resolve-ServiceDefs $allTokens) }
            $appDefsToStart = @()
            foreach ($d in $AppDefs) {
                if (-not $skipMap.ContainsKey($d.Name)) { $appDefsToStart += $d }
            }
            if (-not $doOps -and $svcDefs.Count -eq 0 -and $appDefsToStart.Count -eq 0) {
                throw 'Все компоненты пропущены через -Skip — запускать нечего.'
            }
            Assert-PreflightPorts -ServiceDefsToCheck $svcDefs -AppDefsToCheck $appDefsToStart
            if ($doOps) { Start-Ops }
            if ($svcDefs.Count -gt 0) { Start-Services -Defs $svcDefs -SkipBuild:$NoBuild }
            if ($appDefsToStart.Count -gt 0) { Start-Apps -Defs $appDefsToStart }
        }
        'down' {
            Stop-Services -Defs @($ServiceDefs)
            Stop-Apps -Defs @($AppDefs)
            Stop-Ops
        }
        'logs' {
            $tokens = @()
            if ($Action) { $tokens += $Action }
            if ($Names) { $tokens += $Names }
            if ($tokens.Count -eq 0) {
                Show-OpenLogsMenu
            } elseif ($tokens.Count -ne 1) {
                throw 'Укажите один сервис или приложение: dev.ps1 logs security | ai | frontend | admin (без имени — интерактивный выбор).'
            } else {
                $token = $tokens[0].Trim().ToLowerInvariant()
                $svcDef = $ServiceDefs | Where-Object { $_.Name -ieq $token -or ($_.Aliases -contains $token) } | Select-Object -First 1
                $appDef = $AppDefs | Where-Object { $_.Name -ieq $token -or ($_.Aliases -contains $token) } | Select-Object -First 1
                if ($svcDef) {
                    Show-ServiceLogs -Def $svcDef -Follow2:$Follow -Open:$Open
                } elseif ($appDef) {
                    Show-AppLogs -Def $appDef -Follow2:$Follow -Open:$Open
                } else {
                    throw "Неизвестный сервис/приложение '$token'. Сервисы: $((($ServiceDefs | ForEach-Object { $_.Name }) -join ', ')); приложения: ai, frontend, admin."
                }
            }
        }
        'logs-menu' { Show-OpenLogsMenu }
        'ai' { Invoke-AppAction -AppName 'ai' -AppAction $(if ($act) { $act } else { 'status' }) -Follow2:$Follow -Open2:$Open }
        'frontend' { Invoke-AppAction -AppName 'frontend' -AppAction $(if ($act) { $act } else { 'status' }) -Follow2:$Follow -Open2:$Open }
        'admin' { Invoke-AppAction -AppName 'admin' -AppAction $(if ($act) { $act } else { 'status' }) -Follow2:$Follow -Open2:$Open }
        'ops' {
            switch ($act) {
                'up' { Start-Ops }
                'down' { Stop-Ops }
                'status' { Show-OpsStatus }
                'logs' {
                    $name = ''
                    if ($Names.Count -gt 0) { $name = $Names[0] }
                    Show-OpsLogs -Name $name -Follow2:$Follow
                }
                default { throw "Неизвестное действие ops: '$Action'. Доступно: up, down, status, logs." }
            }
        }
        'services' {
            switch ($act) {
                'up' {
                    $tokens = @()
                    if ($Only) { $tokens += $Only }
                    if ($Names) { $tokens += $Names }
                    Start-Services -Defs @(Resolve-ServiceDefs $tokens) -SkipBuild:$NoBuild
                }
                'down' { Stop-Services -Defs @($ServiceDefs) }
                'status' { Show-ServicesStatus }
                'logs' {
                    $tokens = @()
                    if ($Names) { $tokens += $Names }
                    $defs = @(Resolve-ServiceDefs $tokens)
                    if ($defs.Count -ne 1) { throw 'Укажите один сервис: dev.ps1 services logs security' }
                    Show-ServiceLogs -Def $defs[0] -Follow2:$Follow -Open:$Open
                }
                default { throw "Неизвестное действие services: '$Action'. Доступно: up, down, status, logs." }
            }
        }
        default { Show-Help; $exitCode = 2 }
    }
} catch {
    Write-Host ''
    Write-Err $_.Exception.Message
    $exitCode = 1
} finally {
    # Если окно было запущено двойным кликом (родитель explorer.exe), не даём
    # ему закрыться мгновенно ни при успехе, ни при ошибке.
    if (-not $NoPause -and $isExplorerLaunch -and [Environment]::UserInteractive) {
        Write-Host ''
        try { Read-Host 'Нажмите Enter, чтобы закрыть окно' | Out-Null } catch { }
    }
}
if ($exitCode -ne 0) { exit $exitCode }
