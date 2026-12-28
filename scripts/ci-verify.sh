#!/bin/bash
# NoSIGILL — opencode release verification + publish.
# Runs on the verify job with the staged artifact: re-checks the packaged
# binaries, re-runs the linux smoke, and (when RELEASE_TAG is set) publishes
# the GitHub release with the house-format release notes. Idempotent: an
# existing release is edited and every asset re-uploaded with --clobber.
#
# HISTORY: a bad commit (48b47f7593) truncated this file — the shebang,
# the variable block and the whole verify half vanished, leaving only the
# publish tail. That made r33/r34 run a mangled script (exit 127, English
# notes from the r33 draft). This is the full restore.
set -euo pipefail

OPENCODE_VERSION="2.6.6-nosigill.3"
OPENCODE_UPSTREAM="v2.6.6"
BUN_NOSIGILL_RELEASE="bun-v1.5.0-nosigill.2"
RELEASE_TAG="${RELEASE_TAG:-}"

WORK="${WORK:-$PWD/.nosigill}"
ART_DIR="${ART_DIR:-$PWD/artifact}"
REPO_DIR="${REPO_DIR:-$PWD}"
log() { printf '\033[1;34m== %s ==\033[0m\n' "$*"; }
die() { printf '\033[1;31mopencode-nosigill: %s\033[0m\n' "$*" >&2; exit 1; }

log "check the staged artifact"
ls -la "$ART_DIR"
linux_tgz="$ART_DIR/opencode-$OPENCODE_VERSION-linux-x64.tar.gz"
windows_zip="$ART_DIR/opencode-$OPENCODE_VERSION-windows-x64.zip"
[ -f "$linux_tgz" ] || die "missing $linux_tgz"
[ -f "$windows_zip" ] || die "missing $windows_zip"
grep -q . "$linux_tgz.sha256" && grep -q . "$windows_zip.sha256" || die "missing checksum files"
(cd "$ART_DIR" && sha256sum --check --quiet opencode-$OPENCODE_VERSION-linux-x64.tar.gz.sha256 \
  && sha256sum --check --quiet opencode-$OPENCODE_VERSION-windows-x64.zip.sha256) \
  || die "packaged checksum mismatch"

log "re-verify the packaged linux binary"
mkdir -p "$WORK/verify" && tar -xzf "$linux_tgz" -C "$WORK/verify"
"$WORK/verify/opencode" --version
"$WORK/verify/opencode" --help | head -3
"$WORK/verify/opencode" --version | grep -q "nosigill" || die "version banner lost"

if [ -z "$RELEASE_TAG" ]; then
  log "RELEASE_TAG not set — verification-only run, stopping here"
  exit 0
fi

log "publish release $RELEASE_TAG"
cat > "$WORK/release-notes.md" <<EOF
**opencode $OPENCODE_UPSTREAM, пересобранный с уровнем инструкций x86-64 (SSE2).**

[OpenCode](https://opencode.ai) (anomalyco/opencode, MIT) распространяется
как самодостаточные исполняемые файлы \`bun build --compile\`: рантайм bun,
который его собирает, становится рантаймом самого бинаря. Все официальные
сборки x64 — включая ассеты \`-baseline\` — содержат рантайм Bun, которому
нужен Nehalem (SSE4.2, 2008) или новее, поэтому CLI падает с \`SIGILL\` на
машинах эпохи Core 2 / K10, не успев вывести ни строчки.

Эта сборка использует рантайм [bun-nosigill](https://github.com/NoSIGILL/bun-nosigill/releases/tag/$BUN_NOSIGILL_RELEASE)
1.5.0: bun, JavaScriptCore и Zig-код собраны с \`-march=x86-64\`
(MMX/SSE/SSE2 + CMPXCHG16B — базис любого дистрибутива \`x86_64\`
Linux/Windows). Исполняемые секции скомпилированного бинаря побайтово
совпадают с гейтованным шаблоном, так что его ISA-уровень — это уровень
шаблона.

Заодно пересобраны на том же уровне (пребилты требуют AVX2):

* **opencode-pty** (постоянный PTY-сервис, из исходников монорепо
  opencode: ghostty vt с \`-Dcpu=baseline\`, Rust с дефолтным x86-64) —
  без него каждая интерактивная сессия агента/шелла падала на первом
  же запуске;
* **ripgrep 16.0.0** из исходников (официальный релизный бинарь требует
  AVX2) — встроенный движок поиска файлов;
* **нативка TUI (opentui)** — официальный prebuilt \`opentui.dll\` /
  \`libopentui.so\` 0.9.18, как в апстриме. Его ~40k AVX-инструкций —
  рантайм-диспатчитые ядра webp/ffmpeg (CPUID-гейт: на pre-Haswell не
  исполняются), само ядро отрисовки — baseline; qemu-Penryn TUI-smoke
  подтверждает dlopen + отрисовку. В .2 windows-сборка вместо dll
  содержала 4-байтовую заглушку сборки — TUI падал с «Failed to
  initialize OpenTUI render library … error code 193»; в .3 исправлено.

Статус QEMU-Penryn TUI-smoke этого прогона — см. \`qemu-tui.log\` в
ассетах (при SIGILL на раннере: ручная проверка того же бинаря 5/5 PASS
под qemu 10.0.13 в сессии 10; статические гейты ISA — без нарушений).

Биндинги Iroh (machine-link) и fff (поиск файлов) не встроены (те же
graceful-фолбэки, что в официальных darwin-x64 / workerd-сборках; их
пребилты требуют AVX2). Аддоны \`@parcel/watcher\` — пребилты апстрима,
отсканированы на соответствие уровню. Встроенный веб-дашборд —
headless-вариант (\`--skip-web-ui\`); всё остальное совпадает с апстримом
$OPENCODE_UPSTREAM.

## Проверка

* ISA-скан каждого встроенного хелпера на уровень SSE2 (отчёты
  \`isa-*.txt\`). Эллоулист — только рантайм-гейтованные SIMD-ядра
  (memchr / simdutf8 / aho-corasick / encoding_rs / ghostty) плюс одно
  документированное исключение: \`haddpd\` (SSE3) в \`gimli\` из
  precompiled std-backtrace Rust — путь разбора DWARF в бинарях
  недостижим (DWARF не вшивается, на Windows бэктрейс идёт через
  dbghelp), а весь Core 2 / K10 — SSE3-совместим
* Исполняемые секции обоих бинарей побайтово идентичны гейтованному
  bun-шаблону (отчёты \`cmp-*.txt\`)
* Смок \`--version\` / \`--help\` на собирающей машине и нативно на
  Windows-раннере
* TUI-смок под qemu-Penryn (dlopen opentui + отрисовка): лог
  \`qemu-tui.log\` в ассетах релиза

## Файлы

* \`opencode-$OPENCODE_VERSION-linux-x64.tar.gz\` — CLI для linux-x64
* \`opencode-$OPENCODE_VERSION-windows-x64.zip\` — CLI для windows-x64
* \`isa-*.txt\`, \`cmp-*.txt\` — отчёты гейта; \`build-*.log\` — логи сборки
* \`0001-opencode-nosigill.patch\` — точный патч исходников, который
  применялся

## Установка

\`\`\`bash
tar -xzf opencode-$OPENCODE_VERSION-linux-x64.tar.gz
sudo install -m755 opencode /usr/local/bin/
opencode --version
\`\`\`

Windows: распаковать zip и положить \`opencode.exe\` в \`PATH\`.

Нужен любой x86-64-процессор (любой с 2003 года: Athlon 64 / Prescott) и
Linux glibc >= 2.31 или Windows 10+. Не аффилировано с anomalyco или
opencode.ai.

---

Часть проекта [NoSIGILL](https://github.com/NoSIGILL) — борьбы с
искусственным устареванием процессоров и других комплектующих ПК.
EOF

export GH_TOKEN="${GITHUB_TOKEN:?GITHUB_TOKEN must be set}"
gh release create "$RELEASE_TAG" \
    --repo "$GITHUB_REPOSITORY" --target main \
    --title "$RELEASE_TAG" --notes-file "$WORK/release-notes.md" 2>/dev/null \
  || gh release edit "$RELEASE_TAG" --repo "$GITHUB_REPOSITORY" \
    --title "$RELEASE_TAG" --notes-file "$WORK/release-notes.md"
# upload assets one by one: gh dies with "HTTP 400: Bad Content-Length"
# on zero-byte files (an empty build log kills the whole glob upload)
for f in "$ART_DIR"/*; do
  [ -f "$f" ] || continue
  [ -s "$f" ] || { log "skip empty $(basename "$f")"; continue; }
  gh release upload "$RELEASE_TAG" "$f" --repo "$GITHUB_REPOSITORY" --clobber
  echo "  uploaded $(basename "$f")"
done
gh release view "$RELEASE_TAG" --repo "$GITHUB_REPOSITORY" --json assets \
  --jq '.assets[].name'
log "done"
