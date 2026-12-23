#!/usr/bin/env python3
"""
check_isa.py — NoSIGILL x86-64 ISA floor checker.

Scans an ELF x86-64 executable for instructions that require CPU features
beyond the NoSIGILL floor: x86-64 baseline (MMX/SSE/SSE2) + CMPXCHG16B.
That is exactly what a plain `-march=x86-64` (Godot's x86_64 baseline with
the NoSIGILL patch, same ISA as the x86_32 builds) may emit; anything newer
(SSE3/SSSE3/SSE4.1/SSE4.2/POPCNT/AVX/AVX2/AVX-512/BMI*/AES/PCLMUL/SHA/...)
is reported, attributed to the containing ELF symbol.

The gate for the linux builds: post-SSE2 instructions are allowed only in
symbols listed in allowlist/allowlist-nosigill-x64.txt (runtime-CPUID-gated
SIMD kernels). Sections are scanned in parallel chunks, each aligned to
symbol boundaries.

Usage:
  python3 check_isa.py BINARY [--floor sse2|sse3|ssse3|sse4.1|sse4.2]
                              [--allow F1,F2] [--max-shown N] [--json F] [--jobs N]
Exit codes: 0 = clean, 1 = violations, 2 = tool error.

The --floor knob only relaxes the GATE, never the build flags: the binaries
are compiled at the plain x86-64 (SSE2) baseline regardless, so a floor of
sse4.1 is a compatibility guarantee we publish, not a requirement we add.
SSE3/SSSE3/SSE4.1 stack below the sse4.1 floor: compiled-in uses of them
pass, while SSE4.2 (POPCNT/CRC32), AVX and everything later stay violations.
"""

import argparse
import bisect
import json
import multiprocessing
import re
import sys
from collections import defaultdict

try:
    from capstone import Cs, CS_ARCH_X86, CS_MODE_64
except ImportError as e:  # pragma: no cover
    sys.stderr.write(f"missing dependency: {e}\n  pip install capstone\n")
    sys.exit(2)
# pyelftools is imported lazily in scan(): a PE-only host (the mingw cross
# container) has no use for it and must not die on the import — the godot
# windows gate crashed exactly like that in run 15 (No module named
# 'elftools' while scanning a PE).

# mnemonic → CPU feature it requires (everything past the SSE2 floor)
FEATURES = {
    "SSE3": {"addsubpd", "addsubps", "haddpd", "haddps", "hsubpd", "hsubps",
             "movddup", "movshdup", "movsldup", "lddqu", "monitor", "mwait"},
    "SSSE3": {"pshufb", "phaddw", "phaddd", "phaddsw", "phsubw", "phsubd",
              "phsubsw", "pabsb", "pabsw", "pabsd", "pmaddubsw", "pmulhrsw",
              "palignr", "psignb", "psignw", "psignd"},
    "SSE4.1": {"blendpd", "blendps", "blendvpd", "blendvps", "dppd", "dpps",
               "extractps", "insertps", "movntdqa", "mpsadbw", "packusdw",
               "pblendvb", "pblendw", "pcmpeqq", "pextrb", "pextrd", "pextrq",
               "pinsrb", "pinsrd", "pinsrq", "pmaxsb", "pmaxsd", "pmaxud",
               "pmaxuw", "pminsb", "pminsd", "pminud", "pminuw",
               "pmovsxbw", "pmovsxbd", "pmovsxbq", "pmovsxwd", "pmovsxwq",
               "pmovsxdq", "pmovzxbw", "pmovzxbd", "pmovzxbq", "pmovzxwd",
               "pmovzxwq", "pmovzxdq", "pmuldq", "pmulld", "ptest",
               "roundpd", "roundps", "roundsd", "roundss"},
    "SSE4.2": {"crc32", "pcmpestri", "pcmpestrm", "pcmpistri", "pcmpistrm",
               "pcmpgtq", "popcnt"},
    "AES-NI": {"aesenc", "aesenclast", "aesdec", "aesdeclast", "aesimc",
               "aeskeygenassist"},
    "PCLMULQDQ": {"pclmulqdq"},
    "SHA": {"sha1rnds4", "sha1nexte", "sha1msg1", "sha1msg2", "sha256rnds2",
            "sha256msg1", "sha256msg2"},
    "MOVBE": {"movbe"},
    "RDTSCP": {"rdtscp"},
    "PREFETCHW": {"prefetchw"},
    "XSAVE-family": {"xsave", "xsaveopt", "xsavec", "xsaves", "xrstor",
                     "xrstors", "xsetbv"},
    # XGETBV is how AVX-detection code asks the OS about YMM state; every
    # correct CPUID gate calls it. Reported separately so it can be
    # allow-listed deliberately (Bun's checker whitelists it too).
    "XGETBV": {"xgetbv"},
    # tzcnt/lzcnt are REP-prefixed bsf/bsr: on CPUs without BMI1/LZCNT the
    # prefix is ignored and they execute as bsf/bsr (no SIGILL). LLVM emits
    # them deliberately for cttz/ctlz with undef-zero semantics. Reported
    # separately so they can be allow-listed (--allow TZCNT/LZCNT).
    "TZCNT/LZCNT": {"tzcnt", "lzcnt"},
    "BMI1": {"andn", "bextr", "blsi", "blsmsk", "blsr"},
    "BMI2": {"pdep", "pext", "mulx", "rorx", "sarx", "shlx", "shrx", "bzhi"},
    "TSX": {"xtest", "xbegin", "xabort", "xend"},
}

# Mnemonics that start with 'v' but are NOT VEX-encoded.
V_EXCEPTIONS = {"verr", "verw"}

# ───────────────────────────── floors ─────────────────────────────
# The gate's strictness only — the build flags stay at plain x86-64 (SSE2)
# for every floor (see the module docstring). Each level subsumes the
# previous one; the map is consulted by classify() via FLOOR_SET.
FLOOR_LEVELS = {
    "sse2":   0,   # x86-64 baseline: MMX/SSE/SSE2 (+ CMPXCHG16B, allow-listed)
    "sse3":   1,   # + SSE3
    "ssse3":  2,   # + SSSE3
    "sse4.1": 3,   # + SSE4.1 (Penryn/Nehalem/Silvermont-class; K10 and older
                   #  Core 2 do NOT have it — see README "ISA floors")
    "sse4.2": 4,   # + SSE4.2/POPCNT (Nehalem+; Windows 11 24H2's own floor)
}
FLOOR_FEATURES = {
    "sse3":   {"SSE3"},
    "ssse3":  {"SSE3", "SSSE3"},
    "sse4.1": {"SSE3", "SSSE3", "SSE4.1"},
    "sse4.2": {"SSE3", "SSSE3", "SSE4.1", "SSE4.2"},
}
FLOOR_SET = frozenset()   # features at/below the floor: pass (set in main)
FLOOR_NAME = "sse2"

# GCC's IPA clones (LTO / -O3) and LLVM's pass-ordering clones rename symbols
# with suffixes that stay in the ELF/COFF name: HUF_..._bmi2.lto_priv.0,
# ZSTD_..._bmi2.constprop.0, foo.isra.3, ...teddy_x86_64...new_unchecked.llvm.42.
# The allowlist carries source-level names, so both sides are normalized by
# stripping the clone tags before comparison.
CLONE_RE = re.compile(
    r"\.(?:lto_priv|constprop|isra|part|univ|llvm)\.\d+$"
    r"|\.cold$")


def _base_name(sym):
    return CLONE_RE.sub("", sym)


# allowlist entries given as `substring:<text>`: the symbol matches when the
# text occurs anywhere in its (mangled) name. Used for helper binaries built
# from Rust, where runtime-CPUID-gated SIMD kernels live in whole crates
# (memchr, simdutf8, aho-corasick's Teddy) and exact mangled names carry
# compiler hashes that change between builds.
SUBSTRINGS = frozenset()


def _allowed(name, allowlist):
    if _base_name(name) in allowlist:
        return True
    return any(s in name for s in SUBSTRINGS)

GPR64 = ({f"r{n}" for n in range(8, 16)}
         | {"rax", "rbx", "rcx", "rdx", "rsi", "rdi", "rbp", "rsp"})

MNEMONIC_TO_FEATURE = {}
for _feat, _mnems in FEATURES.items():
    for _m in _mnems:
        MNEMONIC_TO_FEATURE.setdefault(_m, _feat)


def classify(mnemonic, first_operand):
    """Feature required by this instruction, or None if floor-safe."""
    if mnemonic in V_EXCEPTIONS:
        return None
    if mnemonic.startswith("v"):
        # Every VEX/EVEX-encoded mnemonic starts with 'v' (vmovdqa, vpaddd,
        # vzeroupper, vfmadd…). All of them need at least AVX to decode.
        return "AVX/AVX2/AVX-512"
    feat = MNEMONIC_TO_FEATURE.get(mnemonic)
    if feat in FLOOR_SET:
        return None  # at/below the gate floor: allowed by --floor
    if feat is not None:
        return feat
    # pextrw exists in SSE2 (r32 dest); the r64/mem forms are SSE4.1.
    if mnemonic == "pextrw" and first_operand:
        dest = first_operand.strip()
        if dest.startswith(("qword ptr", "word ptr")):
            return "SSE4.1"
        if dest.split("[")[0].strip() in GPR64:
            return "SSE4.1"
    return None


def _build_table(raw):
    """Sorted (addr, end, name) + parallel start list from raw (addr,size,name)
    entries; zero-size symbols borrow the distance to the next start."""
    raw = [t for t in raw if t[1] > 0 or t[0] not in {a for a, sz, n in raw if sz > 0}]
    raw.sort(key=lambda t: (t[0], -t[1]))
    syms, starts = [], []
    for i, (addr, size, name) in enumerate(raw):
        if size == 0:
            nxt = raw[i + 1][0] if i + 1 < len(raw) else 1 << 62
            size = max(nxt - addr, 1)
        syms.append((addr, addr + size, name))
        starts.append(addr)
    return syms, starts


def load_symbols(elf):
    """Sorted (addr, end, name) table from .symtab, falling back to .dynsym."""
    for section_name in (".symtab", ".dynsym"):
        try:
            symtab = elf.get_section_by_name(section_name)
            if symtab is None or not hasattr(symtab, "iter_symbols"):
                continue
            raw = []
            for s in symtab.iter_symbols():
                if s["st_info"]["type"] not in ("STT_FUNC", "STT_NOTYPE"):
                    continue
                if s["st_shndx"] == "SHN_UNDEF" or not s.name:
                    continue
                raw.append((s["st_value"], s["st_size"], s.name))
            if not raw:
                continue
            return _build_table(raw)
        except Exception:
            continue
    return [], []


MAP_LINE_SYSV = re.compile(
    r"^\s*(?:0x)?([0-9a-fA-F]{8,16})\s+([TtWwNn])\s+(\S+)\s*$")
# GNU ld writes "  0xADDRESS  name" for global symbols (no type letter —
# that is nm's format, not ld's; the r19 parser looked for nm-style lines
# and matched nothing). Section lines start with the section name in
# column 1, so the leading-whitespace anchor selects symbol lines only.
MAP_LINE_GNU = re.compile(r"^\s+(?:0x)?([0-9a-fA-F]{8,16})\s+(\S+)\s*$")


def _load_map_symbols(mapfile, image_base):
    """Function RVAs from a GNU ld map (-Wl,-Map). Used when a PE has no
    COFF symbol table (rust/mingw release exes). The map lists absolute
    VAs (image_base + RVA), so the base is subtracted; long section names
    wrap into "address 0xsize" continuation lines, whose "name" is pure
    hex and gets dropped. Stray data/debug symbols are filtered later by
    the executable-section ranges.
    """
    syms = []
    with open(mapfile, errors="replace") as fh:
        for line in fh:
            m = MAP_LINE_SYSV.match(line)
            if m:
                addr = int(m.group(1), 16)
                name = m.group(3)
            else:
                m = MAP_LINE_GNU.match(line)
                if not m:
                    continue
                addr = int(m.group(1), 16)
                name = m.group(2)
                if name.startswith("0x") or name.startswith("*"):
                    continue  # wrapped "address size" or filler line
            if addr >= image_base:
                addr -= image_base
            if 0x1000 <= addr < 0x80000000:
                syms.append((addr, 0, name))
    return syms


def _load_pe(binary):
    """Sections + COFF symbol table of a PE32+ image, in the same shape the
    ELF path produces. Works for MinGW-built exes/dlls whose symbol table
    cargo leaves in the file (COFF entries: value = image RVA)."""
    import struct

    import pefile  # pip install pefile
    pe = pefile.PE(binary, fast_load=True)
    d = open(binary, "rb").read()
    e_lfanew = struct.unpack_from("<I", d, 0x3C)[0]
    sym_off, nsyms = struct.unpack_from("<II", d, e_lfanew + 8)

    raw = []
    # A PE IMAGE usually carries no COFF symbol table (PointerToSymbolTable
    # 0); MinGW/cargo keep one. Guard against truncated/bogus headers:
    # unpacking past EOF here crashed the r13 helper gate with
    # struct.error (bogus 1.7 GB offsets read as COFF records).
    sym_table_end = sym_off + nsyms * 18
    strtab_off = sym_table_end
    if sym_off and nsyms and sym_table_end <= len(d) and strtab_off <= len(d):
        strtab = d[strtab_off:]

        def coff_name(pos):
            rec = d[pos:pos + 18]
            if rec[0:4] != b"\x00\x00\x00\x00":
                return rec[0:8].rstrip(b"\x00").decode("utf-8", "replace")
            off = struct.unpack_from("<I", rec, 4)[0]
            if off >= len(strtab):
                return ""
            end = strtab.find(b"\x00", off)
            if end < 0:
                return ""
            return strtab[off:end].decode("utf-8", "replace")

        i = 0
        while i < nsyms:
            pos = sym_off + i * 18
            if pos + 18 > len(d):
                break
            name = coff_name(pos)
            value, secno, typ, cls, naux = struct.unpack_from("<IhHBB", d, pos + 8)
            if naux < 0 or naux > 20:
                break
            if (typ >> 8) == 2 and secno > 0 and name and cls in (2, 3, 107):
                raw.append((value, 0, name))
            i += 1 + naux
    if not raw:
        mapfile = binary + ".map"
        import os
        if os.path.exists(mapfile):
            # the map's symbol list uses absolute VAs; convert to RVAs by
            # subtracting the PE's own ImageBase
            raw = _load_map_symbols(mapfile, pe.OPTIONAL_HEADER.ImageBase)
            sys.stderr.write(f"[isa] {binary}: {len(raw)} map symbols loaded "
                             f"(base {pe.OPTIONAL_HEADER.ImageBase:#x})\n")
    syms, starts = _build_table(raw)
    sys.stderr.write(f"[isa] {binary}: {len(syms)} COFF/map symbols loaded\n")
    sys.stderr.flush()

    for sec in pe.sections:
        if not (sec.Characteristics & 0x20000000):  # IMAGE_SCN_MEM_EXECUTE
            continue
        size = min(sec.Misc_VirtualSize, sec.SizeOfRawData) or sec.SizeOfRawData
        data = d[sec.PointerToRawData:sec.PointerToRawData + size]
        if data:
            SECTIONS.append({
                "data": data,
                "addr": sec.VirtualAddress,
                "syms": syms,
                "starts": starts,
            })
    if pe.FILE_HEADER.Machine != 0x8664:
        sys.stderr.write("not an x86-64 PE\n")
        return False
    return True


# ───────────────────────── parallel scan ─────────────────────────
# Section data and symbol tables live in module globals so that the forked
# worker processes inherit them without pickling 100+ MB payloads.

SECTIONS = []  # {data, addr, syms, starts}
ALLOW = frozenset()
BATCH = 1 << 20  # inner decode window within a chunk (slicing bound)


def _scan_chunk(job):
    """Scan one [lo, hi) byte range of SECTIONS[job[0]] and return counts."""
    idx, lo, hi, jn, njobs = job
    sec = SECTIONS[idx]
    data, sec_addr = sec["data"], sec["addr"]
    starts_all = sec["starts"]

    # symbols strictly inside the chunk, for straddle resync + attribution.
    # Walked with a lockstep pointer: both the instruction stream and this
    # list are sorted by address, so each entry is visited once per chunk
    # instead of bisecting the whole list per instruction (run 7 hung for
    # 2h44m in a bisect-per-instruction path on the 159 MB editor).
    a0 = sec_addr + lo
    a1 = sec_addr + hi
    i = bisect.bisect_right(starts_all, a0)
    inner = []
    while i < len(starts_all) and starts_all[i] < a1:
        inner.append(starts_all[i])
        i += 1
    k = 0
    next_sym = inner[0] if inner else (1 << 62)

    syms = sec["syms"]
    sym_starts = starts_all

    def symbol_for(addr):
        j = bisect.bisect_right(sym_starts, addr)
        if j == 0:
            return None
        a, end, name = syms[j - 1]
        return name if a <= addr < end else None

    md = Cs(CS_ARCH_X86, CS_MODE_64)
    allow = ALLOW
    hits = defaultdict(lambda: defaultdict(int))
    notes = defaultdict(lambda: defaultdict(int))
    total = 0

    # memoryview: window[w:] on resyncs is O(1), never a 1 MB memcpy
    mview = memoryview(data)
    pos = lo
    while pos < hi:
        base = pos
        top = min(hi, base + BATCH)
        window = mview[base:top]
        w = 0
        while w < len(window):
            if len(window) - w < 16 and top < hi:
                break  # too close to the window edge: continue in next window
            stop = w
            for addr, size, mnem, opstr in md.disasm_lite(
                    window[w:], sec_addr + base + w):
                end = addr + size
                while next_sym <= addr:
                    k += 1
                    next_sym = inner[k] if k < len(inner) else (1 << 62)
                if next_sym < end:
                    # an instruction straddling a symbol start is mis-decoded
                    # data: resync decoding at the symbol
                    stop = next_sym - sec_addr - base
                    break
                stop = end - sec_addr - base
                total += 1
                feat = classify(mnem, opstr.split(",")[0] if opstr else "")
                if feat is not None:
                    sym = symbol_for(addr) or f"<no-symbol@{addr:#x}>"
                    (notes if feat in allow else hits)[feat][sym] += 1
            if stop > w:
                w = stop
                continue
            # capstone stopped on an undecodable byte: single-shot decode
            # (disasm_lite returns a generator — materialize it)
            one = list(md.disasm_lite(window[w:w + 16],
                                      sec_addr + base + w, count=1))
            if one:
                addr, size, mnem, opstr = one[0]
                total += 1
                feat = classify(mnem, opstr.split(",")[0] if opstr else "")
                if feat is not None:
                    sym = symbol_for(addr) or f"<no-symbol@{addr:#x}>"
                    (notes if feat in allow else hits)[feat][sym] += 1
                w += size
            else:
                w += 1
        pos = base + w
    sys.stderr.write(f"[isa] chunk {jn}/{njobs} of {sec_addr:#x}: "
                     f"{total} insns, {sum(sum(b.values()) for b in hits.values())} hits\n")
    sys.stderr.flush()
    # plain dicts: defaultdict's lambda factory is not picklable
    return (total,
            {feat: dict(bysym) for feat, bysym in hits.items()},
            {feat: dict(bysym) for feat, bysym in notes.items()})


def make_jobs(chunk_target=6 << 20):
    """Chunk every executable section at ~chunk_target bytes, snapped to the
    next symbol start so chunks never split an instruction."""
    jobs = []
    for idx, sec in enumerate(SECTIONS):
        n = len(sec["data"])
        starts = sec["starts"]
        lo = 0
        while lo < n:
            target = sec["addr"] + lo + chunk_target
            j = bisect.bisect_left(starts, target)
            hi = starts[j] - sec["addr"] if j < len(starts) else n
            if hi > n:
                # the symbol table reaches past this section (the next hit
                # lives in a later section): clamp to the data. Without
                # this, tiny sections (.init/.plt/.fini, 27-96 bytes) get
                # multi-MB chunks, every window slice comes back empty,
                # pos never advances and the chunk spins forever — run 7
                # hung for 2h44m exactly like this, on all 4 workers at
                # once (.init/.plt/.plt.sec/.fini each held one hostage).
                hi = n
            if hi <= lo or hi - lo < 1 << 16:  # tiny tail: fold in
                hi = n
            jobs.append((idx, lo, hi))
            lo = hi
    return [(idx, lo, hi, jn, len(jobs)) for jn, (idx, lo, hi) in enumerate(jobs)]


def scan(binary, allow, allowlist, max_shown, jobs_n):
    with open(binary, "rb") as fh:
        magic = fh.read(2)
    if magic == b"MZ":
        if not _load_pe(binary):
            return None, 2
    else:
        # imported here, not at module top: PE-only hosts (mingw cross
        # containers) must be able to run the gate without pyelftools
        from elftools.elf.elffile import ELFFile
        with open(binary, "rb") as fh:
            elf = ELFFile(fh)
            if elf.header["e_machine"] != "EM_X86_64":
                sys.stderr.write("not an x86-64 ELF\n")
                return None, 2
            # once, not per section: a 159 MB editor carries ~800k symbols and
            # pyelftools parses them at ~25 us each — per-section reloads alone
            # cost minutes
            syms, starts = load_symbols(elf)
            sys.stderr.write(f"[isa] {binary}: {len(syms)} symbols loaded\n")
            sys.stderr.flush()
            for section in elf.iter_sections():
                if not (section["sh_flags"] & 0x4) or not (section["sh_flags"] & 0x2):
                    continue  # need SHF_EXECINSTR + SHF_ALLOC
                data = section.data()
                if not data:
                    continue
                SECTIONS.append({
                    "data": data,
                    "addr": section["sh_addr"],
                    "syms": syms,
                    "starts": starts,
                })

    global ALLOW
    ALLOW = frozenset(allow)
    jobs = make_jobs()
    total = 0
    hits = defaultdict(lambda: defaultdict(int))
    notes = defaultdict(lambda: defaultdict(int))
    if not jobs:
        return _report(binary, SECTIONS, 0, {}, {}, max_shown), 0

    workers = min(jobs_n or multiprocessing.cpu_count(), len(jobs), 16)
    if workers <= 1:
        results = list(map(_scan_chunk, jobs))
    else:
        with multiprocessing.Pool(workers) as pool:
            # collect inside the with: __exit__ terminates the pool
            results = list(pool.imap_unordered(_scan_chunk, jobs, chunksize=1))

    for t, h, n in results:
        total += t
        for feat, bysym in h.items():
            for sym, c in bysym.items():
                hits[feat][sym] += c
        for feat, bysym in n.items():
            for sym, c in bysym.items():
                notes[feat][sym] += c

    # NoSIGILL: allowlisted symbols (runtime-gated code paths, reviewed in
    # the overlay) move from violations to notes. ICF folds identical
    # functions (e.g. simdutf's convert_valid_* onto convert_*): the ELF
    # keeps every name pointing at the same bytes. If ANY folded twin is
    # allowlisted, the whole group is.
    if allowlist or SUBSTRINGS:
        by_name, twins = {}, defaultdict(list)
        for sec in SECTIONS:
            for addr, end, name in sec["syms"]:
                by_name[name] = (addr, end)
                twins[(addr, end)].append(name)
        for feat in list(hits):
            for sym in list(hits[feat]):
                rng = by_name.get(sym)
                group = twins.get(rng, [sym]) if rng else [sym]
                # clone suffixes (foo.lto_priv.0) and ICF twins both resolve
                # to source-level names for the allowlist lookup
                if any(_allowed(n, allowlist) for n in group):
                    notes[feat][sym] += hits[feat].pop(sym)
            if not hits[feat]:
                del hits[feat]  # empty feature buckets must not count as violations

    return _report(binary, SECTIONS, total, hits, notes, max_shown), \
        (1 if hits else 0)


def _report(binary, sections, total, hits, notes, max_shown):
    n_syms = sum(len(s["syms"]) for s in sections)
    base = {"sse2": "x86-64 baseline (MMX/SSE/SSE2) + CMPXCHG16B",
            "sse3": "x86-64 + SSE3",
            "ssse3": "x86-64 + SSE3 + SSSE3",
            "sse4.1": "x86-64 + SSE3 + SSSE3 + SSE4.1",
            "sse4.2": "x86-64 + SSE3 + SSSE3 + SSE4.1 + SSE4.2 (POPCNT)"}
    return {
        "binary": binary,
        "floor": base.get(FLOOR_NAME, base["sse2"]),
        "instructions_decoded": total,
        "symbols": n_syms,
        "violations": {
            feat: {"instructions": sum(c.values()), "symbols": len(c),
                   "top": sorted(c.items(), key=lambda kv: -kv[1])[:max_shown]}
            for feat, c in hits.items()},
        "notes": {
            feat: {"instructions": sum(c.values()), "symbols": len(c),
                   "top": sorted(c.items(), key=lambda kv: -kv[1])[:max_shown]}
            for feat, c in notes.items()},
    }


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("binary")
    ap.add_argument("--floor", default="sse2", choices=sorted(FLOOR_LEVELS),
                    help="gate strictness: features at/below the floor pass. "
                         "The build flags stay at the x86-64 (SSE2) baseline "
                         "regardless — this only relaxes the check")
    ap.add_argument("--allow", default="",
                    help="comma-separated features to report as notes, not violations")
    ap.add_argument("--allowlist", default="",
                    help="file of allowlisted symbol names (one per line, '#' comments); "
                         "their findings are reported as notes, not violations")
    ap.add_argument("--max-shown", type=int, default=40)
    ap.add_argument("--json", help="write the full report to this file")
    ap.add_argument("--jobs", type=int, default=0,
                    help="worker processes (default: all cores)")
    args = ap.parse_args()
    allow = {f.strip() for f in args.allow.split(",") if f.strip()}
    allowlist, subs = set(), set()
    if args.allowlist:
        with open(args.allowlist) as fh:
            for line in fh:
                line = line.split("#", 1)[0].strip()
                if not line:
                    continue
                entry = line.split()[0]
                if entry.startswith("substring:"):
                    subs.add(entry[len("substring:"):])
                else:
                    allowlist.add(_base_name(entry))
    global SUBSTRINGS
    SUBSTRINGS = frozenset(subs)

    if args.floor not in FLOOR_LEVELS:
        ap.error(f"unknown floor {args.floor!r}")
    global FLOOR_SET, FLOOR_NAME
    FLOOR_NAME = args.floor
    # classify() runs in forked workers: set the module global BEFORE the
    # pool forks so the floor applies there too
    FLOOR_SET = frozenset(FLOOR_FEATURES.get(args.floor, set()))
    if allowlist or subs:
        sys.stderr.write(f"[isa] allowlist: {len(allowlist)} exact + "
                         f"{len(subs)} substring entries: {sorted(subs)}\n")
        sys.stderr.flush()

    report, code = scan(args.binary, allow, allowlist, args.max_shown, args.jobs)
    if report is None:
        return code
    v_total = sum(v["instructions"] for v in report["violations"].values())
    n_total = sum(v["instructions"] for v in report["notes"].values())
    print(f"scanned {args.binary}: {report['instructions_decoded']} instructions, "
          f"{report['symbols']} symbols")
    print(f"floor: {report['floor']}")
    if report["violations"]:
        print(f"\nVIOLATIONS: {v_total} instructions in "
              f"{sum(v['symbols'] for v in report['violations'].values())} symbols")
        for feat, v in sorted(report["violations"].items()):
            print(f"  {feat:14} {v['instructions']:6} insns / {v['symbols']:4} symbols")
            for sym, count in v["top"][:10]:
                print(f"      {count:6}  {sym}")
            if len(v["top"]) > 10:
                print(f"      ... {len(v['top']) - 10} more symbols")
    else:
        print("\nVIOLATIONS: none")
    if report["notes"]:
        print(f"\nNOTES (allow-listed features): {n_total} instructions")
        for feat, v in sorted(report["notes"].items()):
            print(f"  {feat:14} {v['instructions']:6} insns / {v['symbols']:4} symbols")
    sys.stdout.flush()
    if args.json:
        with open(args.json, "w") as out:
            json.dump(report, out, indent=1)
    return code


if __name__ == "__main__":
    multiprocessing.set_start_method("fork", force=True)
    sys.exit(main())
