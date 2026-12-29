# opencode-nosigill

[![build](https://github.com/NoSIGILL/opencode-nosigill/actions/workflows/build.yml/badge.svg)](https://github.com/NoSIGILL/opencode-nosigill/actions/workflows/build.yml)

> [!NOTE]
> **Часть проекта [NoSIGILL](https://github.com/NoSIGILL)** — борьбы с искусственным устареванием процессоров и других комплектующих ПК.
>
> Софт, который по сути мог бы работать на старых машинах, искусственно поднимается в требованиях или пересобирается с флагами оптимизации без расчёта на пользователей слабых и старых устройств — и работоспособное железо объявляется «устаревшим».
>
> Напоминание разработчикам: миллионы людей продолжают работать на компьютерах 2012, 2010, 2008 и даже 2006 годов и не имеют средств на обновление. Замена процессора, как правило, тянет за собой материнскую плату и память — это сотни тысяч рублей или тысячи долларов.
>
> Мы пересобираем популярный софт с честной архитектурной базой x86-64 и проверяем каждый бинарь, чтобы он запускался и на таких машинах.

OpenCode для процессоров без SSE4.2/AVX. OpenCode — AI-агент для кодинга (TypeScript, исполняется поверх Bun) — распространяется как standalone-бинари `bun build --compile`: рантайм Bun, который собирал программу, вшивается в сам бинарь. Все официальные x64-сборки, **включая `-baseline`**, вшивают рантайм уровня Nehalem (SSE4.2, 2008) или AVX2 — и CLI падает с SIGILL на Core 2 / K10 до вывода первой строки. Эта пересборка вшивает рантайм [bun-nosigill](https://github.com/NoSIGILL/bun-nosigill) 1.5.0 — уровень исходного x86-64 (SSE2).

Заодно пересобраны встроенные нативные хелперы — их официальные пребилты требуют AVX2 и роняли бы агента на первом же терминальном запросе:

- **opencode-pty** (персистентный PTY-сервис) — из исходников монорепо (ghostty vt с `-Dcpu=baseline`, Rust с дефолтным x86-64);
- **ripgrep 16.0.0** (поиск по файлам) — из исходников, статический musl для Linux / mingw для Windows;
- **@parcel/watcher** — пребилты, проверены сканом: чисты;
- **Iroh** (machine link, p2p) — не встраивается, opencode корректно считает фичу недоступной (как в официальных darwin-x64-сборках);
- **fff** (нативный file finder, `libfff_c.so`/`fff_c.dll`) — не встраивается: пребилты собраны с AVX2 (в windows-dll 167k AVX+ инструкций); поиск откатывается на не-fff пути, как в workerd-сборке opencode.

Встроенный веб-дашборд — headless-вариант (`--skip-web-ui`, флаг апстрима); всё остальное соответствует апстриму.

> ⚠️ Проект не связан с anomalyco/opencode. Пересборка по MIT; все вопросы — сюда, не в апстрим.

## Файлы (Releases)

| Файл | Что это |
| --- | --- |
| `opencode-<версия>-linux-x64.tar.gz` | Linux x64 (glibc ≥ 2.31 — пол наследуется от bun-шаблона) |
| `opencode-<версия>-windows-x64.zip` | Windows x64 |
| `*.sha256`, `isa-*.txt`, `cmp-*.txt`, `build-*.log`, `0001-*.patch` | контрольные суммы, отчёты гейтов, логи, патч |

## Требования

- **CPU** — любой x86-64 (SSE2): Pentium D (64-bit), Core 2, K8/K10, Phenom, Athlon 64, первые Atom и новее.
- Linux glibc ≥ 2.31 (пол рантайма bun-шаблона); Windows 10+ x64.
- Аккаунт какого-нибудь LLM-провайдера (как и у апстримного opencode).

## Уровень совместимости (ISA floor)

Сборка **всегда** ведётся на базе `x86-64` (SSE2): bun-шаблон, Rust-хелперы и Zig-код (ghostty) собираются с дефолтными таргетами, флаги от выбранного пола не меняются. Пол — это строгость гейта готовых бинарей (какие инструкции ему *позволено* содержать), параметр `isa_floor` при запуске workflow:

| Пол | Гейт допускает | Покрывает CPU |
| --- | --- | --- |
| `sse2` | только SSE2 (+ CMPXCHG16B) | K8, Core 2, всё x86-64 — максимум совместимости (сам Win10 x64 требует официально лишь SSE2 + CMPXCHG16B + PrefetchW + LAHF/SAHF) |
| `sse3` / `ssse3` | + SSE3 / + SSSE3 | K8L, Core 2 (Penryn для ssse3); K10 не имеет SSSE3 |
| `sse4.1` (по умолчанию) | + SSE4.1 | Penryn (2008)+, Nehalem, Silvermont; K10 и Core 2 до Penryn — нет |
| `sse4.2` | + SSE4.2/POPCNT | Nehalem+ — собственный пол Windows 11 24H2 |

Пол `sse4.1` по умолчанию не делает сборку требующей SSE4.1: с `-march=x86-64`/дефолтными таргетами SSE3+ инструкции в наших хелперах и не появляются (кроме рантайм-диспетчеризуемых SIMD-кernels — memchr, simdutf8, aho-corasick Teddy, sha2 — они в allowlist на любом полу, на старом CPU исполняется базовая ветка); гейт продолжает ловить AVX/SSE4.2/BMI. Строгий SSE2-отчёт для K8/Core 2 — запуск с `isa_floor=sse2`.

## Что изменено

- Compile-шаблон — bun-nosigill 1.5.0 (SSE2) вместо официальных Bun 1.4.4 (Nehalem/AVX2); hook `BUN_COMPILE_EXECUTABLE_PATH` по образцу hardware-проверенного рецепта [opencode-core2](https://github.com/JoeJoeflyn/opencode-core2) (Penryn, Alpine).
- Версия/канал: `OPENCODE_VERSION=2.6.6-nosigill.1`, `OPENCODE_CHANNEL=nosigill` — чтобы апдейтер не предлагал официальные сборки с SSE4.2.
- Пол не может «расползтись» при компиляции: exec-секции бинаря побайтно сравниваются с гейтнутым шаблоном (`tools/cmp_exec_sections.py`) — байткод и ассеты аппендятся как данные, нового машинного кода `--compile` не порождает.
- Нативка TUI: официальный `opentui.dll` / `libopentui.so` 0.9.18 встраивается как есть. Его ~40k AVX-инструкций — рантайм-диспатчитые ядра webp/ffmpeg (CPUID-гейт, на pre-Haswell не исполняются), ядро отрисовки — baseline; отрисовка проверена qemu-Penryn. В .2 windows-сборка ошибочно содержала 4-байтовую заглушку вместо dll (TUI падал «Failed to initialize OpenTUI render library … error code 193») — исправлено в .3.

## Проверка каждого релиза

- ISA-скан каждого встроенного хелпера против пола SSE2. Эллоулист — рантайм-гейтованные SIMD-ядра (memchr/simdutf8/aho-corasick/encoding_rs/ghostty) плюс одно документированное исключение: `haddpd` (SSE3) в `gimli` из precompiled std-backtrace Rust (путь разбора DWARF в бинарях недостижим — DWARF не вшивается, на Windows бэктрейс идёт через dbghelp; все x86-64 с 2005 года — SSE3).
- Exec-секции обеих CLI-бинарей побайтно идентичны гейтнутому bun-шаблону.
- Smoke `--version` / `--help`: на раннере сборки (linux) и нативно на windows-раннере.
- Отчёты приложены к релизу.

## Не входит

- macOS, 32-бит, ARM, musl-варианты CLI.
- opencode-desktop (Tauri) — отдельный этап, см. STATUS.
- Веб-дашборд (`opencode serve` UI) — headless-сборка.

## Сборка

Actions → **build** → Run workflow: `opencode_ref` — тег anomalyco/opencode (по умолчанию `v2.6.6`, пиннинг tarball+sha256), `release_tag` — тег релиза (пусто — только сборка и проверка). ~30–40 минут, один Linux-раннер (windows-CLI кросс-собирается с него); релиз публикуется только после нативного smoke на Windows.

## Структура репозитория

```
patches/      — патч opencode: локальный рантайм, отключение iroh, кросс-override pty
tools/        — ISA-сканеры (ELF capstone; PE) + гейт идентичности exec-секций
scripts/      — этапы CI-сборки и верификации/релиза
```

## opencode-desktop (Windows) с nosigill-бэкендом

Официальный desktop (Rune) сам работает на старых CPU — падает только его
bundled-CLI. Подмена bundled-слота (он приоритетнее PATH) даёт гарантированный
nosigill-бэкенд без PATH: рецепт и автоскрипт — в
[desktop/](desktop/README.md) (`Install-NosigillBackend.ps1`; эмпирически
проверено на windows-раннере, run 51806359933 — sidecar стартует из стейджа
нашего бинаря при полностью очищенном PATH).
