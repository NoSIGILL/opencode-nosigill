#!/bin/bash
# NoSIGILL — opencode release verification + publish.
# Runs on the verify job with the staged artifact: re-checks the packaged
# binaries, re-runs the linux smoke, and (when RELEASE_TAG is set) publishes
# the GitHub release with the house-format release notes.
set -euo pipefail

OPENCODE_VERSION="2.6.6-nosigill.1"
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
python3 - "$RELEASE_TAG" "$ART_DIR" "$OPENCODE_VERSION" "$OPENCODE_UPSTREAM" "$BUN_NOSIGILL_RELEASE" <<'EOF'
import json
import os
import sys
import urllib.request

tag, art_dir, version, upstream, bun_release = sys.argv[1:6]
repo = os.environ.get("GITHUB_REPOSITORY", "NoSIGILL/opencode-nosigill")
token = os.environ["GITHUB_TOKEN"]

body = f"""**opencode {upstream}, rebuilt at the plain x86-64 (SSE2) ISA floor.**

[OpenCode](https://opencode.ai) (anomalyco/opencode, MIT) ships as
`bun build --compile` standalone executables: the bun runtime that
compiles it *is* the binary's runtime. Every official x64 build —
including the `-baseline` assets — embeds a Bun runtime that requires
Nehalem (SSE4.2, 2008) or newer, so the CLI dies with `SIGILL` on
Core 2 / K10-era machines before it prints a single line.

This release embeds the [bun-nosigill](https://github.com/NoSIGILL/bun-nosigill/releases/tag/{bun_release})
1.5.0 runtime instead: bun, JavaScriptCore and Zig code all built at
`-march=x86-64` (MMX/SSE/SSE2 + CMPXCHG16B — the floor of every
`x86_64` Linux/Windows distribution). The compiled binary's executable
sections are byte-identical to that gated template, so its ISA floor is
the template's floor.

Also rebuilt at the same floor (the shipped prebuilts need AVX2):

* **opencode-pty** (the persistent PTY service, from the opencode
  monorepo source: ghostty vt at `-Dcpu=baseline`, Rust at default
  x86-64) — without this, every interactive agent/shell session would
  crash on the first spawn;
* **ripgrep 16.0.0** from source (the official release binary requires
  AVX2) — the embedded file-search backend.

The Iroh machine-link binding and the fff file-finder native are not
embedded (same graceful fallbacks the official darwin-x64 / workerd
builds use; their prebuilts require AVX2). `@parcel/watcher` addons are
the upstream prebuilts — scanned clean against the floor.
The embedded web dashboard bundle is the headless variant
(`--skip-web-ui`); everything else matches upstream {upstream}.

## Verification

* ISA scan of every embedded helper against the SSE2 floor: zero
  violations (see `isa-*.txt` assets) — no allowlist needed, none used
* Executable sections of both binaries byte-identical to the gated
  bun template (`cmp-*.txt` assets)
* `--version` / `--help` smoke on the building host and natively on a
  Windows runner

## Assets

* `opencode-{version}-linux-x64.tar.gz` — the linux-x64 CLI
* `opencode-{version}-windows-x64.zip` — the windows-x64 CLI
* `isa-*.txt`, `cmp-*.txt` — gate reports; `build-*.log` — build logs
* `0001-opencode-nosigill.patch` — the exact source patch applied

## Install

```bash
tar -xzf opencode-{version}-linux-x64.tar.gz
sudo install -m755 opencode /usr/local/bin/
opencode --version
```

Windows: unzip, put `opencode.exe` on `PATH`.

Requires an x86-64 CPU (any since 2003's Athlon 64 / Prescott) and
Linux glibc >= 2.31 or Windows 10+. Not affiliated with anomalyco or
opencode.ai. If it breaks, you get to keep both pieces — but the ISA
floor won't be the reason.
"""

req = urllib.request.Request(
    f"https://api.github.com/repos/{repo}/releases",
    data=json.dumps({"tag_name": tag, "target_commitish": "main",
                     "name": tag, "body": body,
                     "draft": False, "prerelease": False}).encode(),
    headers={"Authorization": f"token {token}",
             "Accept": "application/vnd.github+json"},
    method="POST")
with urllib.request.urlopen(req) as r:
    rel = json.load(r)
print("release created:", rel["html_url"])

def upload(asset):
    name = os.path.basename(asset)
    url = f"https://uploads.github.com/repos/{repo}/releases/{rel['id']}/assets?name={name}"
    data = open(asset, "rb").read()
    req = urllib.request.Request(
        url, data=data, method="POST",
        headers={"Authorization": f"token {token}",
                 "Content-Type": "application/octet-stream"})
    with urllib.request.urlopen(req) as r:
        print("  uploaded:", name, r.status)

for name in sorted(os.listdir(art_dir)):
    if not name.startswith("opencode-2") and not name.endswith((".txt", ".log", ".patch")):
        continue
    upload(os.path.join(art_dir, name))
EOF
log "done"
