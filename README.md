<div align="center">

<img src=".github/assets/opencode-nosigill.png" alt="opencode-nosigill" width="140"/>

# opencode-nosigill

**OpenCode — AI-агент для кодинга, работающий на CPU без SSE4.2/AVX.**

[![build](https://github.com/NoSIGILL/opencode-nosigill/actions/workflows/build.yml/badge.svg)](https://github.com/NoSIGILL/opencode-nosigill/actions/workflows/build.yml)
[![Latest release](https://img.shields.io/github/v/release/NoSIGILL/opencode-nosigill)](https://github.com/NoSIGILL/opencode-nosigill/releases/latest)
![ISA floor](https://img.shields.io/badge/ISA_floor-SSE2-success)
[![License](https://img.shields.io/github/license/NoSIGILL/opencode-nosigill)](LICENSE)

Неофициальная сборка [anomalyco/opencode](https://github.com/anomalyco/opencode) для CPU без SSE4.2/AVX. Вопросы по сборке — в Issues этого репозитория.

</div>

> [!NOTE]
> **Часть проекта [NoSIGILL](https://github.com/NoSIGILL)** — борьбы с искусственным устареванием процессоров и других комплектующих ПК.
>
> Софт, который по сути мог бы работать на старых машинах, искусственно поднимается в требованиях или пересобирается с флагами оптимизации без расчёта на пользователей слабых и старых устройств — и работоспособное железо объявляется «устаревшим».
>
> Напоминание разработчикам: миллионы людей продолжают работать на компьютерах 2012, 2010, 2008 и даже 2006 годов и не имеют средств на обновление. Замена процессора, как правило, тянет за собой материнскую плату и память — это сотни тысяч рублей или тысячи долларов.
>
> Мы пересобираем популярный софт с честной архитектурной базой x86-64 и проверяем каждый бинарь, чтобы он запускался и на таких машинах.

## Быстрый старт

Скачайте [последний релиз](https://github.com/NoSIGILL/opencode-nosigill/releases/latest): `opencode-2.6.6-nosigill.3-linux-x64.tar.gz` (Linux) или `opencode-2.6.6-nosigill.3-windows-x64.zip` (Windows), распакуйте и запустите `opencode`.

```powershell
# Windows
Expand-Archive opencode-2.6.6-nosigill.3-windows-x64.zip
.\opencode.exe
```

## Требования

- **CPU** — любой x86-64 (SSE2): Pentium D, Core 2, K8/K10, Phenom, Athlon 64, первые Atom и новее.
- **ОС** — Linux x64 с glibc ≥ 2.31 (пол bun-шаблона) или Windows 10+.
- LLM-аккаунт любого провайдера — как у апстримного opencode.

## Отличия от апстрима

| Компонент | Статус | Детали |
| --- | --- | --- |
| Bun-рантайм (compile-шаблон) | заменён | [bun-nosigill 1.5.0](https://github.com/NoSIGILL/bun-nosigill) (SSE2) через hook `BUN_COMPILE_EXECUTABLE_PATH`; официальный — Nehalem/AVX2 даже в `-baseline` |
| `opencode-pty` | пересобран | из исходников монорепо: ghostty vt `-Dcpu=baseline`, Rust — дефолтный x86-64 |
| ripgrep 16.0.0 | пересобран | из исходников: статический musl (Linux) / mingw (Windows) |
| `@parcel/watcher` | без изменений | официальный пребилт, ISA-скан чист |
| opentui 0.9.18 | без изменений | ~40k AVX-инструкций — CPUID-гейтованные ядра webp/ffmpeg; ядро отрисовки baseline (проверено qemu-Penryn) |
| Iroh (machine link) | отключён | не встраивается; CLI считает фичу недоступной, как в darwin-x64 |
| `fff` (file finder) | отключён | пребилты AVX2 (167k инструкций в windows-dll); поиск идёт не-fff путём |
| Веб-дашборд | headless | `--skip-web-ui`, флаг апстрима |
| Версия/канал | заменены | `2.6.6-nosigill.*` / `nosigill` — апдейтер не предлагает официальные SSE4.2-сборки |
| Гейт пола | добавлен | exec-секции CLI побайтно сравниваются с гейтнутым шаблоном (`tools/cmp_exec_sections.py`) |

## ISA floor

Сборка всегда ведётся с базовыми флагами `x86-64` (SSE2); «пол» — параметр `isa_floor` workflow, планка, которую проверяет гейт на готовом бинаре:

| Пол | Гейт допускает | Покрывает CPU |
| --- | --- | --- |
| `sse2` | только SSE2 (+ CMPXCHG16B) | K8, Core 2, всё x86-64 — то, что официально требует сам Windows 10 x64 |
| `sse3` / `ssse3` | + SSE3 / + SSSE3 | K8L; Core 2 (Penryn для SSSE3); K10 не имеет SSSE3 |
| `sse4.1` (по умолчанию) | + SSE4.1 | Penryn (2008)+, Nehalem, Silvermont; K10 и Core 2 до Penryn — нет |
| `sse4.2` | + SSE4.2/POPCNT | Nehalem+ — собственный пол Windows 11 24H2 |

Пол по умолчанию не делает сборку требующей SSE4.1: с дефолтными таргетами SSE3+ в бинаре только рантайм-гейтованные SIMD-ядра (allowlist), гейт продолжает ловить AVX/SSE4.2/BMI. Строгий SSE2-отчёт для K8/Core 2 — запуск с `isa_floor=sse2`.

## Проверка выпуска

- ISA-скан каждого встроенного хелпера против пола (`isa-*.txt`): вне allowlist-ядер одно задокументированное исключение — недостижимый путь `haddpd` (SSE3) в Rust std/gimli.
- Exec-секции обеих CLI-бинарей побайтно идентичны гейтнутому bun-шаблону (`cmp-*.txt`).
- Smoke `--version`/`--help` на Linux-раннере и нативно на Windows-раннере; отчёты приложены к релизу.

## Работа на целевом железе

![opencode 2.6.6-nosigill.3 на Core 2 Duo E8400](.github/assets/opencode_working_proof_screenshot.jpg)
*opencode 2.6.6-nosigill.3 в TUI; справа CPU-Z целевой машины: Core 2 Duo E8400 (SSE4.1, без SSE4.2/POPCNT/AVX).*

<details>
<summary><b>Не входит · Сборка · Структура репозитория</b></summary>

### Не входит

- macOS, 32-бит, ARM, musl-варианты CLI.
- Веб-дашборд (`opencode serve` UI) — headless-сборка.

### opencode-desktop (Windows)

Официальный desktop работает на старых CPU — падает только его bundled-CLI. Рецепт подмены бэкенда и автоскрипт `Install-NosigillBackend.ps1` — в [desktop/README.md](desktop/README.md); portable-сборка desktop — в релизе.

### Сборка

Actions → **build** → Run workflow: `opencode_ref` — тег anomalyco/opencode (по умолчанию `v2.6.6`, пиннинг tarball+sha256), `release_tag` — тег релиза (пусто — только сборка и проверка). ~30–40 минут на одном Linux-раннере (windows-CLI кросс-собирается); релиз публикуется после нативного smoke на Windows.

### Структура

```
allowlist/  — разрешённые скану рантайм-гейтованные SIMD-семейства
desktop/    — рецепт nosigill-бэкенда для opencode-desktop (Windows)
patches/    — патч opencode: локальный рантайм, отключение iroh, кросс-override pty
scripts/    — этапы CI-сборки и верификации/релиза
tools/      — ISA-сканеры (ELF capstone; PE) + гейт идентичности exec-секций
```

</details>
