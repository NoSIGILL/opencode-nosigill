#!/usr/bin/env python3
"""gen_def_from_pe.py — build a linker .def from a PE file's exports.

Used to create an import library for the win32 @parcel/watcher addon: the
addon calls the napi_* C API, which the embedding process exports (node.exe
and bun.exe export the identical 145 napi symbols — verified with objdump on
both). The module name in the .def is node.exe, matching the upstream
prebuilt's link pattern; the host process that dlopens the addon provides
the symbols at load time.

Usage: gen_def_from_pe.py PEFILE [--module NAME] [--prefix napi_]
Writes the .def to stdout.
"""
import struct
import sys


def rva2off(rva, secs):
    for _n, va, vs, rs, rp in secs:
        if va <= rva < va + max(vs, rs):
            return rp + (rva - va)
    return None


def main():
    pe = sys.argv[1]
    module = "node.exe"
    prefix = "napi_"
    args = sys.argv[2:]
    if "--module" in args:
        module = args[args.index("--module") + 1]
    if "--prefix" in args:
        prefix = args[args.index("--prefix") + 1]

    d = open(pe, "rb").read()
    e = struct.unpack_from("<I", d, 0x3C)[0]
    if d[e:e + 4] != b"PE\x00\x00":
        sys.stderr.write("not a PE file\n")
        return 2
    nsec = struct.unpack_from("<H", d, e + 6)[0]
    optsz = struct.unpack_from("<H", d, e + 20)[0]
    sec_off = e + 24 + optsz
    secs = []
    for i in range(nsec):
        o = sec_off + 40 * i
        name = d[o:o + 8].rstrip(b"\x00").decode("utf-8", "replace")
        va, vs = struct.unpack_from("<II", d, o + 12)
        rs, rp = struct.unpack_from("<II", d, o + 16)
        secs.append((name, va, vs, rs, rp))

    # PE32+ optional header: the export table is data directory 0,
    # which lives at offset 112 from the optional header's start.
    exp_rva = struct.unpack_from("<I", d, e + 24 + 112)[0]
    if not exp_rva:
        sys.stderr.write("no export directory\n")
        return 2
    eo = rva2off(exp_rva, secs)
    if eo is None:
        sys.stderr.write("export directory not mapped\n")
        return 2
    nnames = struct.unpack_from("<I", d, eo + 24)[0]
    names_rva = struct.unpack_from("<I", d, eo + 32)[0]
    no = rva2off(names_rva, secs)
    if no is None:
        sys.stderr.write("export names not mapped\n")
        return 2
    names = []
    for i in range(nnames):
        r = struct.unpack_from("<I", d, no + 4 * i)[0]
        p = rva2off(r, secs)
        if p is None:
            continue
        end = d.index(b"\x00", p)
        names.append(d[p:end].decode("utf-8", "replace"))
    keep = [n for n in names if n.startswith(prefix)]
    if not keep:
        sys.stderr.write(f"no {prefix}* exports found\n")
        return 2
    out = [f"NAME {module}", "EXPORTS"]
    out += sorted(keep)
    sys.stdout.write("\n".join(out) + "\n")
    sys.stderr.write(f"[def] {pe}: {len(keep)} {prefix}* symbols of {nnames} exports\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
