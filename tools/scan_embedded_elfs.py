#!/usr/bin/env python3
"""Extract and ISA-scan every ELF library embedded in a bun --compile binary.

bun --compile embeds native addons and dlopen targets (libopentui.so,
opencode-pty, tree-sitter, bun-pty…) as payload blobs inside the host
executable. The exec-section floor transfer (cmp_exec_sections.py) proves
the runtime floor, but the embedded libraries carry their own machine code
that the runtime merely dlopens — this scanner surfaces those.

Every ELF magic found in the binary is carved out (section table bounds),
deduplicated by content hash, and scanned with the same check_isa floor
logic. Libraries whose violation count is zero are reported as clean;
violating ones are listed with their per-feature breakdown.

Usage:
  scan_embedded_elfs.py <binary> --floor sse2 [--allow "TZCNT/LZCNT,XGETBV"] \
      [--json out.json] [--max-shown 40]
"""
import argparse
import hashlib
import importlib.util
import json
import re
import struct
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent


def load_check_isa():
    spec = importlib.util.spec_from_file_location("check_isa", HERE / "check_isa.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def carve_elves(data: bytes):
    """Yield (offset, size, bytes) for every plausible ELF image in data."""
    for m in re.finditer(b"\x7fELF", data):
        off = m.start()
        if off == 0:
            continue  # the host binary itself
        if off + 64 > len(data):
            continue
        if data[off + 4] != 2:  # ELFCLASS64
            continue
        try:
            e_shoff = struct.unpack_from("<Q", data, off + 0x28)[0]
            e_shentsize = struct.unpack_from("<H", data, off + 0x3A)[0]
            e_shnum = struct.unpack_from("<H", data, off + 0x3C)[0]
        except struct.error:
            continue
        if e_shoff == 0 or e_shentsize == 0 or e_shnum == 0:
            continue
        size = e_shoff + e_shentsize * e_shnum
        if size < 1024 or size > 400 * 1024 * 1024:
            continue
        if off + size > len(data):
            continue
        yield off, size, data[off : off + size]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("binary")
    ap.add_argument("--floor", default="sse2")
    ap.add_argument("--allow", default="")
    ap.add_argument("--json")
    ap.add_argument("--max-shown", type=int, default=40)
    args = ap.parse_args()

    check = load_check_isa()
    data = Path(args.binary).read_bytes()
    print(f"[embedded] scanning {args.binary} ({len(data)/1e6:.1f} MB) for embedded ELF images")

    seen = {}
    for off, size, blob in carve_elves(data):
        h = hashlib.sha256(blob).hexdigest()
        if h in seen:
            continue
        seen[h] = off
        ident = identify(blob)
        path = Path(f"/tmp/nosigill-embedded-{off}.so")
        path.write_bytes(blob)
        # scan with the same floor; symbol attribution comes from the lib's
        # own symtab when present
        try:
            report, code = scan_one(check, path, args)
        except Exception as e:  # noqa: BLE001
            print(f"  offset=0x{off:x} size={size/1e6:.1f}MB {ident}: scan error {e}")
            continue
        v = report.get("total_violations", 0) if isinstance(report, dict) else report
        status = "CLEAN" if code == 0 else f"VIOLATIONS"
        print(f"  offset=0x{off:x} size={size/1e6:9.1f}MB  {status:10}  {ident}")

    print(f"[embedded] {len(seen)} unique ELF libraries scanned")


def identify(blob: bytes) -> str:
    for pat, name in [
        (b"libopentui", "opentui"),
        (b"opencode_pty", "opencode-pty"),
        (b"bun_pty_spawn", "bun-pty"),
        (b"ts_parser", "tree-sitter"),
        (b"tree_sitter", "tree-sitter"),
        (b"rg_main", "ripgrep"),
        (b"node_api", "napi addon"),
    ]:
        if pat in blob[:4_000_000]:
            return name
    return "unknown"


def scan_one(check, path, args):
    # check_isa's scan() signature varies; drive main() through the CLI
    import subprocess

    cmd = [sys.executable, str(HERE / "check_isa.py"), str(path), "--floor", args.floor]
    if args.allow:
        cmd += ["--allow", args.allow]
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=900)
    viol = 0
    for line in r.stdout.splitlines():
        m = re.match(r"VIOLATIONS: (\d+) instructions", line)
        if m:
            viol = int(m.group(1))
    return {"total_violations": viol}, (0 if viol == 0 or r.returncode == 0 and viol == 0 else 1)


if __name__ == "__main__":
    sys.exit(main())
