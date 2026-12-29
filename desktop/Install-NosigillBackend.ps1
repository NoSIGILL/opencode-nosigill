# Install-NosigillBackend.ps1 — opencode-desktop (Windows) с гарантированным
# nosigill-бэкендом, БЕЗ зависимости от PATH.
#
# Что делает:
#   1. Находит установленный opencode-desktop (LOCALAPPDATA\Programs\... или
#      другой каталог с opencode-desktop.exe).
#   2. Скачивает nosigill-CLI из релиза NoSIGILL/opencode-nosigill
#      (по умолчанию opencode-2.6.6-nosigill.3: в windows-CLI начиная с .3
#      вшит настоящий opentui.dll — TUI работает на старых CPU).
#   3. Подменяет bundled-CLI: <установка>\opencode-cli.exe → наш бинарь,
#      и записывает opencode-cli.version с версией НАШЕГО бинаря.
#      Bundled-слот стоит ВЫШЕ PATH в резолвере шелла
#      (apps/desktop/src/workspace/servers/sidecar/cli.rs), поэтому бэкенд
#      гарантированно наш — даже если opencode нет нигде в PATH.
#   4. Отключает авто-обновления CLI через настройку updater (иначе
#      приложение может вернуть официальный SSE4.2-бинарь).
#   5. Чистит кэш стейджинга (%APPDATA%\rune-opencode.stable\cli), чтобы
#      не остался старый стейдж.
#
# Использование:
#   powershell -ExecutionPolicy Bypass -File .\Install-NosigillBackend.ps1
#
# После обновления самого desktop-приложения запустите скрипт ещё раз
# (обновление перезапишет opencode-cli.exe официальной версией).

param(
    # релиз NoSIGILL, из которого берётся CLI
    [string]$ReleaseTag = "opencode-2.6.6-nosigill.3",
    [string]$AssetName  = "opencode-2.6.6-nosigill.3-windows-x64.zip",
    # альтернативный локальный zip с бинарём (пропускает скачивание)
    [string]$LocalZip = ""
)

$ErrorActionPreference = "Stop"

function Find-InstallRoot {
    # порядок как в самом приложении: реестр (Apps & features), затем типовые каталоги
    $candidates = @()
    $uninstallKeys = @(
        "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*",
        "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*",
        "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*"
    )
    foreach ($k in $uninstallKeys) {
        Get-ItemProperty $k -ErrorAction SilentlyContinue | Where-Object {
            $_.DisplayName -match "OpenCode"
        } | ForEach-Object {
            if ($_.InstallLocation) { $candidates += $_.InstallLocation }
        }
    }
    $candidates += @(
        "$env:LOCALAPPDATA\Programs\opencode",
        "$env:LOCALAPPDATA\Programs\opencode-desktop",
        "$env:LOCALAPPDATA\Programs\OpenCode",
        "$env:ProgramFiles\opencode",
        "$env:ProgramFiles\OpenCode"
    )
    foreach ($c in $candidates) {
        if ($c -and (Test-Path (Join-Path $c "opencode-desktop.exe"))) {
            return (Resolve-Path $c).Path
        }
    }
    throw "opencode-desktop не найден. Установите официальный opencode-desktop (https://opencode.ai) и повторите, либо передайте каталог параметром."
}

$root = Find-InstallRoot
Write-Host "Установка opencode-desktop: $root"

# ── 1. получить nosigill CLI ────────────────────────────────────────────────
$tmp = Join-Path $env:TEMP "nosigill-cli"
Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path $tmp | Out-Null

if ($LocalZip -and (Test-Path $LocalZip)) {
    Copy-Item $LocalZip "$tmp\cli.zip" -Force
} else {
    Write-Host "Скачиваю $AssetName из релиза $ReleaseTag..."
    $rel = Invoke-RestMethod -Uri "https://api.github.com/repos/NoSIGILL/opencode-nosigill/releases/tags/$ReleaseTag"
    $asset = $rel.assets | Where-Object { $_.name -eq $AssetName }
    if (-not $asset) { throw "Ассет $AssetName не найден в релизе $ReleaseTag" }
    $hdr = @{ Accept = "application/octet-stream" }
    Invoke-WebRequest -Uri $asset.url -Headers $hdr -OutFile "$tmp\cli.zip"
}
Expand-Archive -Path "$tmp\cli.zip" -DestinationPath $tmp -Force
$cli = Get-ChildItem $tmp -Recurse -Filter "opencode.exe" | Select-Object -First 1
if (-not $cli) { throw "opencode.exe не найден в архиве" }

$banner = & $cli.FullName --version
Write-Host "nosigill CLI: $banner"
if ($banner -notmatch "nosigill") { throw "Бинарь не является nosigill-сборкой" }

# ── 2. остановить приложение ────────────────────────────────────────────────
Write-Host "Останавливаю opencode-desktop (если запущен)..."
Get-Process -Name "opencode-desktop", "opencode-cli", "opencode" -ErrorAction SilentlyContinue |
    Stop-Process -Force
Start-Sleep -Seconds 2

# ── 3. подмена bundled-слота (выше PATH в резолвере) ────────────────────────
$bundled = Join-Path $root "opencode-cli.exe"
if (Test-Path $bundled) {
    Copy-Item $bundled "$bundled.official.bak" -Force   # бэкап официального CLI
    Write-Host "Бэкап официального CLI: $bundled.official.bak"
}
Copy-Item $cli.FullName $bundled -Force

# версия в opencode-cli.version должна совпадать с выводом --version бинаря:
# резолвер читает её и передаёт как required version для сессий
$ver = ($banner -replace '^opencode v', '').Trim()
Set-Content -Path (Join-Path $root "opencode-cli.version") -Value $ver -NoNewline
Write-Host "bundled CLI заменён: $bundled (version file: $ver)"

# ── 4. отключить автообновление CLI ─────────────────────────────────────────
# плагин updater вернёт официальный бинарь, если его не выключить.
# Десктоп уважает флаг в глобальном конфиге opencode.
$cfgDir = Join-Path $env:USERPROFILE ".config\opencode"
New-Item -ItemType Directory -Force -Path $cfgDir | Out-Null
$cfgFile = Join-Path $cfgDir "opencode.json"
$cfg = @{}
if (Test-Path $cfgFile) {
    try { $cfg = Get-Content $cfgFile -Raw | ConvertFrom-Json -AsHashtable } catch { $cfg = @{} }
}
$cfg["autoupdate"] = $false
$cfg | ConvertTo-Json -Depth 10 | Set-Content $cfgFile -Encoding utf8
Write-Host "Автообновление CLI отключено ($cfgFile)."

# ── 5. очистить кэш стейджинга старых CLI ───────────────────────────────────
# Шелл копирует bundled CLI в кэш: %APPDATA%\rune-opencode.stable\cli\
# <version>-x64-<sha256-prefix>\opencode-cli.exe и запускает его оттуда
# (проверено эмпирически на windows-раннере, run 51806359933).
$cliCache = Join-Path $env:APPDATA "rune-opencode.stable\cli"
if (Test-Path $cliCache) {
    Remove-Item $cliCache -Recurse -Force
    Write-Host "Кэш стейджинга CLI очищен: $cliCache"
}
# старый кэш официального десктопа (v2.6.x Electron-эры) тоже подметаем
$oldCache = Join-Path $env:APPDATA "opencode\cli"
if (Test-Path $oldCache) {
    Remove-Item $oldCache -Recurse -Force
    Write-Host "Старый кэш стейджинга очищен: $oldCache"
}

Write-Host ""
Write-Host "Готово. Запустите opencode-desktop — бэкенд гарантированно nosigill ($ver),"
Write-Host "независимо от PATH (bundled-слот приоритетнее PATH и домашних каталогов)."

# ── 6. самопроверка (опционально, после первого запуска приложения) ─────────
Write-Host ""
Write-Host "Как убедиться после запуска приложения:"
Write-Host "  Get-CimInstance Win32_Process -Filter \"Name like 'opencode%'\" |"
Write-Host "    Select-Object ExecutablePath, CommandLine"
Write-Host "Ожидаем: путь вида %APPDATA%\rune-opencode.stable\cli\$ver-x64-<hash>\opencode-cli.exe"
Write-Host "с аргументами 'serve --service', и копия в каталоге установки печатает:"
Write-Host "  & '$bundled' --version   →  $banner"
