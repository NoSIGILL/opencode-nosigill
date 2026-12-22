#!/usr/bin/env python3
"""cmp_exec_sections.py — floor-transfer gate for bun --compile output.

`bun build --compile` produces the app binary by appending the bundled
module to a copy of the bun executable given via compile.executablePath:
every executable section (.text, .init, .plt, .fini / PE .text) is carried
over byte for byte. That makes the ISA floor of the compiled binary the
floor of the template — but only if the transfer really is byte-exact.

This tool extracts every executable section from the template and from the
compiled output and fails (exit 1) unless they match exactly. The template
itself is gated separately (bun-nosigill's release ran the full ISA scan
with the runtime-dispatch allowlist).

Usage: cmp_exec_sections.py TEMPLATE OUTPUT
Exit codes: 0 = identical, 1 = mismatch, 2 = tool error.
"""
import struct
import sys


def elf_exec_sections(path):
    from elftools.elf.elffile import ELFFile
    out = {}
    with open(path, "rb") as fh:
        elf = ELFFile(fh)
        for section in elf.iter_sections():
            flags = section["sh_flags"]
            if (flags & 0x4) and (flags & 0x2):  # SHF_EXECINSTR + SHF_ALLOC
                data = section.data()
                if data:
                    out[section.name] = data
    return out


def pe_exec_sections(path):
    d = open(path, "rb").read()
    e_lfanew = struct.unpack_from("<I", d, 0x3C)[0]
    if d[e_lfanew:e_lfanew + 4] != b"PE\x00\x00":
        raise ValueError(f"{path}: not a PE file")
    nsec, = struct.unpack_from("<H", d, e_lfanew + 6)
    optsz, = struct.unpack_from("<H", d, e_lfanew + 20)
    sec_off = e_lfanew + 24 + optsz
    out = {}
    for i in range(nsec):
        off = sec_off + 40 * i
        name = d[off:off + 8].rstrip(b"\x00").decode()
        rawsz, rawptr = struct.unpack_from("<II", d, off + 16)
        chars, = struct.unpack_from("<I", d, off + 36)
        if chars & 0x20000000 and rawsz:  # IMAGE_SCN_MEM_EXECUTE
            out[name] = d[rawptr:rawptr + rawsz]
    return out


def main():
    if len(sys.argv) != 3:
        sys.stderr.write(__doc__)
        return 2
    template, output = sys.argv[1], sys.argv[2]

    def sections(path):
        with open(path, "rb") as fh:
            magic = fh.read(2)
        if magic == b"MZ":
            return pe_exec_sections(path)
        return elf_exec_sections(path)

    try:
        t = sections(template)
        o = sections(output)
    except Exception as e:  # noqa: BLE001
        sys.stderr.write(f"error: {e}\n")
        return 2

    print(f"template exec sections: "
          + ", ".join(f"{k} ({len(v)} bytes)" for k, v in sorted(t.items())))
    print(f"output   exec sections: "
          + ", ".join(f"{k} ({len(v)} bytes)" for k, v in sorted(o.items())))

    if set(t) != set(o):
        sys.stderr.write(f"FAIL: exec section sets differ: "
                         f"{sorted(t)} vs {sorted(o)}\n")
        return 1
    for name in sorted(t):
        if t[name] != o[name]:
            n = len(t[name])
            first = next(i for i in range(n) if t[name][i] != o[name][i])
            sys.stderr.write(f"FAIL: exec section {name} differs "
                             f"(first diff at +{first} of {n} bytes)\n")
            return 1
    total = sum(len(v) for v in t.values())
    print(f"OK: all {len(t)} exec sections byte-identical "
          f"({total} bytes) — the template's gated ISA floor carries over")
    return 0


if __name__ == "__main__":
    sys.exit(main())
