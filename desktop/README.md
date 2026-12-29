# opencode-desktop с nosigill-бэкендом (гарантия без PATH)

Проблема: официальный opencode-desktop (v2.6.x, движок Rune) сам по себе
работает на старых CPU, но встроенный CLI-бэкенд (`opencode-cli`, собран
официальным bun) требует SSE4.2 и падает с SIGILL на Core 2 / K10 / Phenom II.

Решение: подменить **bundled-слот** CLI — он в резолвере приложения стоит
ВЫШЕ PATH и любых домашних каталогов, поэтому бэкенд гарантированно наш,
даже если opencode отсутствует в PATH. Сам desktop-инсталлятор не
пересобирается и не распространяется из этого репозитория — используется
официальный, в него подменяется только CLI.

Порядок резолва (исходники v2.6.7,
`apps/desktop/src/workspace/servers/sidecar/cli.rs`):

1. `OPENCODE_DESKTOP_CLI_DEV` (только dev-сборки)
2. **bundled: `<каталог установки>\opencode-cli.exe`** ← подменяем здесь
3. PATH (`opencode.exe` / `opencode.cmd` / `opencode.bat`)
4. `~\.opencode\bin\opencode.exe`, `~\.bun\bin\opencode.exe`, `~\.local\bin\opencode.exe`
5. Стейдж-кэш официального десктопа

Шелл копирует bundled CLI в кэш и запускает оттуда:
`%APPDATA%\rune-opencode.stable\cli\<version>-x64-<sha256-префикс>\opencode-cli.exe serve --service`.
Сигнатура/хэш не проверяются (fingerprint = только имя кэш-каталога);
требуемая версия сессии читается из `opencode-cli.version` рядом с бинарём,
поэтому файл версии кладётся вместе с нашим бинарём.

## Какой nosigill-CLI использовать

* **Рекомендуется: последний релиз из таблицы в корневом README** (сейчас
  `opencode-2.6.6-nosigill.3`). Начиная с .3 в windows-CLI вшит настоящий
  `opentui.dll` — TUI работает на старых CPU. В .2 вместо dll была
  4-байтовая заглушка сборки (бэкенд-режим `serve --service` работал,
  но TUI-пути падали с «Failed to initialize OpenTUI render library …
  error code 193»).
* Автоскрипт [`Install-NosigillBackend.ps1`](Install-NosigillBackend.ps1)
  скачивает указанный релиз сам (по умолчанию .3).

## Windows — portable-комплект (без установщика)

В релизе есть **[opencode-desktop-2.6.7-portable-win-x64.zip](https://github.com/NoSIGILL/opencode-nosigill/releases/download/opencode-2.6.6-nosigill/opencode-desktop-2.6.7-portable-win-x64.zip)**
(~212 MB): распакованный официальный payload 2.6.7 (шелл без изменений)
с уже подменённым bundled-CLI на `2.6.6-nosigill.3` + `opencode-cli.version`
и README. Распаковать весь каталог в `%LOCALAPPDATA%\Programs\opencode`
(или куда угодно) и запустить `opencode-desktop.exe` — резолвер найдёт наш
CLI рядом с собой. Для тех, кто не хочет ставить официальный установщик.

## Windows — автоматически

```powershell
powershell -ExecutionPolicy Bypass -File .\Install-NosigillBackend.ps1
```

Скрипт ([desktop/Install-NosigillBackend.ps1](Install-NosigillBackend.ps1)):
1. Находит установку opencode-desktop (реестр → типовые каталоги).
2. Скачивает nosigill-CLI из релиза этого репозитория.
3. Бэкапит официальный `opencode-cli.exe` → `opencode-cli.exe.official.bak`.
4. Кладёт наш бинарь в bundled-слот + пишет `opencode-cli.version` с нашей
   версией (обязательно: резолвер читает его и требует от сессий).
5. Отключает автообновление CLI (`~/.config/opencode/opencode.json: autoupdate=false`).
6. Чистит кэш стейджинга, чтобы не остался старый стейдж.

После запуска приложения проверить:

```powershell
Get-CimInstance Win32_Process -Filter "Name like 'opencode%'" |
  Select-Object ExecutablePath, CommandLine
# ожидаем: %APPDATA%\rune-opencode.stable\cli\<наша-версия>-x64-<hash>\opencode-cli.exe serve --service
```

## Windows — вручную

1. Установить официальный opencode-desktop (v2.6.7+).
2. Закрыть приложение (полностью, включая трей).
3. В каталоге установки (обычно `%LOCALAPPDATA%\Programs\opencode`):
   - `opencode-cli.exe` ← `opencode.exe` из нашего zip
   - `opencode-cli.version` ← вывод `opencode.exe --version` без префикса,
     например `2.6.6-nosigill.3`
4. Отключить автообновление (см. выше) — иначе приложение вернёт
   официальный CLI.
5. Запустить приложение.

## Linux — вручную

1. `sudo apt install ./opencode-desktop-linux-amd64.deb` (официальный).
2. `sudo rm /usr/share/opencode/opencode-cli`
   (или заменить файлом `opencode` из нашего tar.gz — эквивалент bundled-слота:
   резолвер проверяет `<prefix>/share/opencode/opencode-cli`).
3. Если просто удалили — положить наш бинарь в `/usr/local/bin/opencode`
   (PATH-слот; в Linux это работает так же, но bundled-замена строже).
4. Отключить автообновление, GPU-глюки лечатся `--renderer cpu`.

## Что проверено эмпирически

- **Windows (CI, windows-раннер, run 51806359933, workflow verify-desktop)**:
  официальный payload 2.6.7 распакован, bundled подменён на
  `2.6.6-nosigill.2`, PATH очищен от всех opencode-путей, домашние каталоги
  пусты → приложение запустило sidecar `serve --service` из стейджа
  **нашего** бинаря
  (`rune-opencode.stable\cli\2.6.6-nosigill.2-x64-01100ee3bdaa\`).
  Механика резолва/стейджинга не зависит от версии подменяемого CLI — с .3
  всё то же самое, меняется только строка версии и содержимое `.version`.
- **Linux (QEMU -cpu Penryn)**: шелл v2.6.7 стартует и работает; SIGILL
  даёт только bundled CLI; наш CLI работает в режимах `--version`, TUI,
  `serve`.
- Версионная политика: `matches_version` сравнивает версию сессии с
  версией самого бинаря (никакого захардкоженного 2.6.7 против CLI нет) —
  наша версия принимается как bundled.

## Ограничения

- После обновления САМОГО desktop-приложения подмену нужно повторить
  (обновление перезапишет opencode-cli.exe) — скрипт можно запускать повторно.
- Если включить автообновление CLI, приложение вернёт официальный бинарь.
- Рендер-шелл (Rune) содержит runtime-диспетчеризованные SIMD-пути
  (как в Linux-версии) — на CI/SSE2-хостах работает, но экзотические
  GPU-драйверы лечатся `--renderer cpu`.
