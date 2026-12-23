python3 - "$RELEASE_TAG" "$OPENCODE_VERSION" "$OPENCODE_UPSTREAM" "$BUN_NOSIGILL_RELEASE" > "$WORK/release-notes.md" <<'EOF'
import json
import os
import sys
import urllib.request

tag, version, upstream, bun_release = sys.argv[1:5]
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

print(f"release notes: {tag}")
EOF
  log "publish release $RELEASE_TAG (gh, idempotent)"
  export GH_TOKEN="$GITHUB_TOKEN"
  gh release create "$RELEASE_TAG" \
      --repo "$GITHUB_REPOSITORY" --target main \
      --title "$RELEASE_TAG" --notes-file "$WORK/release-notes.md" \
      2>/dev/null || gh release edit "$RELEASE_TAG" --repo "$GITHUB_REPOSITORY" \
      --title "$RELEASE_TAG" --notes-file "$WORK/release-notes.md"
  gh release upload "$RELEASE_TAG" "$ART_DIR"/* \
      --repo "$GITHUB_REPOSITORY" --clobber
  gh release view "$RELEASE_TAG" --repo "$GITHUB_REPOSITORY" --json assets \
      --jq '.assets[].name'
  log "done"
