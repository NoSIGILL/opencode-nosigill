#!/bin/bash
# NoSIGILL — opencode CLI at the plain x86-64 (SSE2) ISA floor.
#
# opencode (anomalyco/opencode) is a TypeScript AI coding agent that ships
# as `bun build --compile` standalone executables: the bun runtime that
# compiles it becomes the binary's runtime. Official templates target
# Nehalem (SSE4.2) — even the "-baseline" assets — so every official CLI
# build SIGILLs on Core 2 / K10-era hardware.
#
# This job rebuilds opencode v2.6.6 with the bun-nosigill 1.5.0 (SSE2)
# runtime as the compile template, and rebuilds the embedded native
# helpers (opencode-pty, ripgrep) at the same floor — the prebuilt
# @opencode/pty and official ripgrep release binaries both require AVX2.
# The Iroh binding is dropped (same as official darwin-x64 builds).
#
# Gates, in order:
#   1. every helper binary is ISA-scanned against SSE2 (zero violations)
#   2. the compiled CLI's exec sections must be byte-identical to the
#      gated bun template (floor transfer proof)
#   3. the CLI runs headless --version/--help smoke on this host
set -euo pipefail

OPENCODE_REF="${OPENCODE_REF:-v2.6.6}"
OPENCODE_SHA256="fa288235fea6b2f9c3d0dd0247ce2fec169098383017a6c1ef7fb341f4060372"
OPENCODE_VERSION="2.6.6-nosigill.1"
OPENCODE_CHANNEL="nosigill"
RIPGREP_VERSION="16.0.0"
RIPGREP_SHA256="17e7a1a0db80ed9618a0963c7ae4aecb8fce25c70cf7ebed514daf2b38a0d153"
BUN_NOSIGILL_RELEASE="bun-v1.5.0-nosigill.2"
BUN_LINUX_SHA256="c3056c226eaef4236a6a9265c8ef966aed62e7c64956fa317841c75116bc426b"
BUN_WINDOWS_SHA256="0f3d84337d984dea04fbd733931bc26ec06959361e3fb59d2c817433e97df30c"
ZIG_VERSION="0.16.0"
ZIG_SHA256="70e49664a74374b48b51e6f3fdfbf437f6395d42509050588bd49abe52ba3d00"

WORK="${WORK:-$PWD/.nosigill}"
REPO_DIR="${REPO_DIR:-$PWD}"
mkdir -p "$WORK"
log() { printf '\033[1;34m== %s ==\033[0m\n' "$*"; }
die() { printf '\033[1;31mopencode-nosigill: %s\033[0m\n' "$*" >&2; exit 1; }
df_h() { df -h "$PWD" | tail -n 1 | awk '{print "  disk: "$3" used, "$4" free"}'; }

stage_deps() {
  log "install build dependencies"
  export DEBIAN_FRONTEND=noninteractive
  sudo apt-get update -qq >/dev/null
  sudo apt-get install -y -qq --no-install-recommends \
    build-essential curl unzip zip xz-utils git python3-pip python3-venv \
    musl-tools mingw-w64 >/dev/null
  pip3 install --quiet --user --break-system-packages capstone pyelftools pefile

  log "install rust (default x86-64 target = SSE2 floor)"
  curl -fsSL https://sh.rustup.rs | sh -s -- -y --default-toolchain stable --profile minimal >/dev/null
  # shellcheck disable=SC1091
  source "$HOME/.cargo/env"
  rustc --version
  rustup target add x86_64-unknown-linux-musl x86_64-pc-windows-gnu
  # the PTY package pins its own toolchain via rust-toolchain.toml;
  # its targets must be installed too or the cross build dies with E0463
  rustup toolchain install 1.90.0 --profile minimal >/dev/null 2>&1 || true
  rustup target add --toolchain 1.90.0 x86_64-unknown-linux-gnu x86_64-pc-windows-gnu

  log "install zig $ZIG_VERSION (ghostty vt build)"
  curl -fsSL "https://ziglang.org/download/$ZIG_VERSION/zig-x86_64-linux-$ZIG_VERSION.tar.xz" -o "$WORK/zig.tar.xz"
  echo "$ZIG_SHA256  $WORK/zig.tar.xz" | sha256sum --check --quiet || die "zig checksum mismatch"
  mkdir -p "$WORK/zig" && tar -xJf "$WORK/zig.tar.xz" -C "$WORK/zig" --strip-components=1
  "$WORK/zig/zig" version
  df_h
}

stage_bun() {
  log "fetch bun-nosigill $BUN_NOSIGILL_RELEASE (the SSE2 compile templates)"
  local base="https://github.com/NoSIGILL/bun-nosigill/releases/download/$BUN_NOSIGILL_RELEASE"
  curl -fsSL "$base/bun-1.5.0-nosigill-linux-x64-sse2.tar.gz" -o "$WORK/bun-linux.tar.gz"
  curl -fsSL "$base/bun-1.5.0-nosigill-windows-x64.zip" -o "$WORK/bun-windows.zip"
  echo "$BUN_LINUX_SHA256  $WORK/bun-linux.tar.gz" | sha256sum --check --quiet || die "linux bun checksum mismatch"
  echo "$BUN_WINDOWS_SHA256  $WORK/bun-windows.zip" | sha256sum --check --quiet || die "windows bun checksum mismatch"
  mkdir -p "$WORK/bun-linux" "$WORK/bun-windows"
  tar -xzf "$WORK/bun-linux.tar.gz" -C "$WORK/bun-linux"
  python3 -c "import zipfile; zipfile.ZipFile('$WORK/bun-windows.zip').extractall('$WORK/bun-windows')"
  "$WORK/bun-linux/bun" --version
  "$WORK/bun-linux/bun" --version | grep -qx "1.5.0" || die "unexpected bun version"
  df_h
}

stage_helpers() {
  log "build the embedded native helpers at the SSE2 floor (rust default targets)"

  # ripgrep: the official release binaries carry AVX2; build from source
  log "build ripgrep $RIPGREP_VERSION (linux musl-static + windows gnu cross)"
  curl -fsSL "https://github.com/BurntSushi/ripgrep/archive/refs/tags/$RIPGREP_VERSION.tar.gz" -o "$WORK/rg.tar.gz"
  echo "$RIPGREP_SHA256  $WORK/rg.tar.gz" | sha256sum --check --quiet || die "ripgrep source checksum mismatch"
  rm -rf "$WORK/rg" && mkdir -p "$WORK/rg"
  tar -xzf "$WORK/rg.tar.gz" -C "$WORK/rg" --strip-components=1
  # pcre2 is bundled by the pcre2 crate; no system lib needed
  (cd "$WORK/rg" && cargo build --release --locked --features pcre2 \
     --target x86_64-unknown-linux-musl \
     > "$WORK/build-rg-linux.log" 2>&1) || { tail -40 "$WORK/build-rg-linux.log" >&2; die "linux ripgrep build failed"; }
  (cd "$WORK/rg" && cargo build --release --locked --features pcre2 \
     --target x86_64-pc-windows-gnu \
     > "$WORK/build-rg-win.log" 2>&1) || { tail -40 "$WORK/build-rg-win.log" >&2; die "windows ripgrep build failed"; }
  rg_linux="$WORK/rg/target/x86_64-unknown-linux-musl/release/rg"
  rg_win="$WORK/rg/target/x86_64-pc-windows-gnu/release/rg.exe"
  "$rg_linux" --version | head -1

  # opencode-pty (the persistent PTY service): the prebuilt @opencode/pty
  # packages require AVX2. Build from the monorepo source with ghostty's
  # -Dcpu=baseline (their own OPENCODE_ZIG_CPU switch) and default rustc.
  log "build opencode-pty (ghostty vt at -Dcpu=baseline, rust at x86-64)"
  (cd "$WORK/src/packages/process-daemon" && \
     PATH="$WORK/zig:$PATH" OPENCODE_ZIG_CPU=baseline \
     cargo build --release --locked --target x86_64-unknown-linux-gnu \
     > "$WORK/build-pty-linux.log" 2>&1) || { tail -40 "$WORK/build-pty-linux.log" >&2; die "linux pty build failed"; }
  (cd "$WORK/src/packages/process-daemon" && \
     PATH="$WORK/zig:$PATH" OPENCODE_ZIG_CPU=baseline \
     cargo build --release --locked --target x86_64-pc-windows-gnu \
     > "$WORK/build-pty-win.log" 2>&1) || { tail -40 "$WORK/build-pty-win.log" >&2; die "windows pty build failed"; }
  pty_linux="$WORK/src/packages/process-daemon/target/x86_64-unknown-linux-gnu/release/opencode-pty"
  pty_win="$WORK/src/packages/process-daemon/target/x86_64-pc-windows-gnu/release/opencode-pty.exe"
  ls -la "$pty_linux" "$pty_win"
  df_h
}

stage_source() {
  log "fetch opencode $OPENCODE_REF (pinned tarball + sha256)"
  local tgz="$WORK/opencode-$OPENCODE_REF.tar.gz"
  if [ ! -f "$tgz" ]; then
    curl -fsSL --retry 5 -o "$tgz.partial" \
      "https://github.com/anomalyco/opencode/archive/refs/tags/$OPENCODE_REF.tar.gz" \
      || die "opencode source download failed"
    echo "$OPENCODE_SHA256  $tgz.partial" | sha256sum --check --quiet \
      || die "opencode source sha256 mismatch"
    mv "$tgz.partial" "$tgz"
  fi
  rm -rf "$WORK/src" && mkdir -p "$WORK/src"
  tar -xzf "$tgz" -C "$WORK/src" --strip-components=1 || die "extraction failed"

  log "apply the NoSIGILL patch (local runtime hook, iroh opt-out, pty override)"
  for p in ${REPO_DIR}/patches/*.patch; do
    patch -p1 -d "$WORK/src" < "$p" || die "patch $p failed to apply"
  done
  df_h
}

stage_workspace() {
  local src="$WORK/src"
  log "bun install the workspace (with the SSE2 bun on PATH)"
  export PATH="$WORK/bun-linux:$PATH"
  bun --version
  (cd "$src" && bun install > "$WORK/bun-install.log" 2>&1) \
    || { tail -40 "$WORK/bun-install.log" >&2; die "bun install failed"; }
  tail -3 "$WORK/bun-install.log"

  log "pre-place the SSE2 ripgrep into the build cache (resolver uses it as-is)"
  local rgc="$src/packages/cli/.cache/ripgrep/$RIPGREP_VERSION-x86_64-unknown-linux-musl/ripgrep-$RIPGREP_VERSION-x86_64-unknown-linux-musl"
  mkdir -p "$rgc" && cp "$rg_linux" "$rgc/rg"
  local rgw="$src/packages/cli/.cache/ripgrep/$RIPGREP_VERSION-x86_64-pc-windows-msvc/ripgrep-$RIPGREP_VERSION-x86_64-pc-windows-msvc"
  mkdir -p "$rgw" && cp "$rg_win" "$rgw/rg.exe"
  df_h
}

stage_helpers_isa_gate() {
  log "ISA gate: embedded helpers must be SSE2-clean (no allowlist — they are ours)"
  local f
  for f in "$rg_linux" "$rg_win" "$pty_linux" "$pty_win"; do
    case "$f" in
      *.exe) python3 ${REPO_DIR}/tools/scan_pe_isa.py "$f" | tee "$WORK/isa-$(basename "$f").txt" ;;
      *)      python3 ${REPO_DIR}/tools/check_isa.py "$f" --allow "TZCNT/LZCNT,XGETBV" \
                 | tee "$WORK/isa-$(basename "$f").txt" ;;
    esac
  done || die "ISA floor violations in embedded helpers (see .nosigill/isa-*.txt)"

  log "ISA gate: prebuilt @parcel/watcher addons (embedded via bun --compile)"
  python3 ${REPO_DIR}/tools/check_isa.py \
    "$WORK/src/packages/cli/node_modules/@parcel/watcher-linux-x64-glibc/watcher.node" \
    --allow "TZCNT/LZCNT,XGETBV" | tee "$WORK/isa-watcher-linux.txt"
  python3 ${REPO_DIR}/tools/scan_pe_isa.py \
    "$WORK/src/packages/cli/node_modules/@parcel/watcher-win32-x64/watcher.node" \
    | tee "$WORK/isa-watcher-win.txt"
  df_h
}

stage_build() {
  local src="$WORK/src"
  cd "$src/packages/cli"
  export OPENCODE_CHANNEL="$OPENCODE_CHANNEL" OPENCODE_VERSION="$OPENCODE_VERSION"
  export BUN_COMPILE_EXECUTABLE_PATH="$WORK/bun-linux/bun"
  export OPENCODE_NO_IROH=1
  export OPENCODE_NO_FFF=1
  export OPENCODE_PTY_BIN_LINUX_X64="$pty_linux"
  export OPENCODE_PTY_BIN_WINDOWS_X64="$pty_win"
  # unset anything the upstream release pipeline would set
  unset OPENCODE_SIGNED_HELPERS_DIR OPENCODE_WEB_DIR BUN_COMPILE_RELEASE OPENCODE_MODELS_SNAPSHOT || true

  log "build the linux-x64 CLI (template: bun-nosigill 1.5.0 SSE2)"
  OPENCODE_TARGET=linux-x64 bun script/build.ts --skip-web-ui \
    > "$WORK/build-cli-linux.log" 2>&1 \
    || { tail -60 "$WORK/build-cli-linux.log" >&2; die "linux CLI build failed"; }
  tail -4 "$WORK/build-cli-linux.log"

  log "build the windows-x64 CLI (cross; template: bun-nosigill 1.5.0 SSE2)"
  BUN_COMPILE_EXECUTABLE_PATH="$WORK/bun-windows/bun.exe" \
    OPENCODE_TARGET=windows-x64 bun script/build.ts --skip-web-ui \
    > "$WORK/build-cli-windows.log" 2>&1 \
    || { tail -60 "$WORK/build-cli-windows.log" >&2; die "windows CLI build failed"; }
  tail -4 "$WORK/build-cli-windows.log"
  ls -la dist/
  df_h
}

stage_gate_and_smoke() {
  local src="$WORK/src"
  cd "$src/packages/cli"

  log "floor-transfer gate: exec sections must be byte-identical to the gated template"
  python3 ${REPO_DIR}/tools/cmp_exec_sections.py "$WORK/bun-linux/bun" dist/cli-linux-x64/bin/opencode \
    | tee "$WORK/cmp-linux.txt"
  python3 ${REPO_DIR}/tools/cmp_exec_sections.py "$WORK/bun-windows/bun.exe" dist/cli-windows-x64/bin/opencode.exe \
    | tee "$WORK/cmp-windows.txt"

  log "smoke: linux CLI --version + --help (headless)"
  ./dist/cli-linux-x64/bin/opencode --version
  ./dist/cli-linux-x64/bin/opencode --help | head -5
  ./dist/cli-linux-x64/bin/opencode --version | grep -q "nosigill" || die "version banner lost"
  df_h
}

stage_package() {
  local src="$WORK/src"
  local out="$WORK/out"
  rm -rf "$out" && mkdir -p "$out"
  cd "$src/packages/cli"

  (cd dist/cli-linux-x64/bin && tar -czf "$out/opencode-$OPENCODE_VERSION-linux-x64.tar.gz" opencode)
  (cd dist/cli-windows-x64/bin && zip -q "$out/opencode-$OPENCODE_VERSION-windows-x64.zip" opencode.exe)
  for f in "$out"/opencode-*; do sha256sum "$f" > "$f.sha256"; done

  cp "$WORK"/isa-*.txt "$WORK"/cmp-*.txt "$out/" 2>/dev/null || true
  cp "$WORK"/build-*.log "$out/" || true
  cp ${REPO_DIR}/patches/*.patch "$out/" || true
  ls -la "$out"
  df_h
}

main() {
  stage_deps
  stage_bun
  stage_source
  stage_helpers
  stage_workspace
  stage_helpers_isa_gate
  stage_build
  stage_gate_and_smoke
  stage_package
}
main "$@"
