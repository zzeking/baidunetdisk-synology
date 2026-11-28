#!/usr/bin/env python3
"""Report what an ELF binary actually needs to run, on any host OS.

Reads only the ELF program headers and the dynamic string/version tables, so it
works on Windows where ldd/readelf are unavailable.

For each file it prints: class/machine/type, PT_INTERP, DT_NEEDED, RPATH/RUNPATH,
and the highest GLIBC_x.y (and GLIBCXX / CXXABI) symbol version demanded from
its dependencies -- that last number is the one that decides whether a binary
can run against a given distribution's libc.

Usage: python elf_info.py <file-or-dir> [...]  [--json out.json]
"""
from __future__ import annotations

import json
import os
import struct
import sys
import mmap

DT_NULL, DT_NEEDED, DT_STRTAB, DT_STRSZ, DT_RPATH, DT_RUNPATH = 0, 1, 5, 10, 15, 29
DT_VERNEED, DT_VERNEEDNUM, DT_VERDEF = 0x6FFFFFFE, 0x6FFFFFFF, 0x6FFFFFFC

ET = {0: "NONE", 1: "REL", 2: "EXEC", 3: "DYN", 4: "CORE"}


def _cstr(buf, off):
    end = buf.find(b"\x00", off)
    if end < 0:
        end = len(buf)
    return buf[off:end].decode("utf-8", "replace")


def parse(path):
    with open(path, "rb") as fh:
        if fh.read(4) != b"\x7fELF":
            return None
        fh.seek(0)
        buf = mmap.mmap(fh.fileno(), 0, access=mmap.ACCESS_READ)
        try:
            return _parse(buf, path)
        finally:
            buf.close()


def _parse(buf, path):
    ei_class, ei_data = buf[4], buf[5]
    is64 = ei_class == 2
    end = "<" if ei_data == 1 else ">"
    if is64:
        e_type, e_machine = struct.unpack_from(end + "HH", buf, 16)
        e_phoff, = struct.unpack_from(end + "Q", buf, 32)
        e_phentsize, e_phnum = struct.unpack_from(end + "HH", buf, 54)
    else:
        e_type, e_machine = struct.unpack_from(end + "HH", buf, 16)
        e_phoff, = struct.unpack_from(end + "I", buf, 28)
        e_phentsize, e_phnum = struct.unpack_from(end + "HH", buf, 42)

    MACH = {3: "i386", 62: "x86-64", 40: "arm", 183: "aarch64", 243: "riscv"}
    loads, interp = [], None
    for i in range(e_phnum):
        off = e_phoff + i * e_phentsize
        if is64:
            p_type, _, p_offset, p_vaddr, _, p_filesz, _, _ = struct.unpack_from(
                end + "IIQQQQQQ", buf, off)
        else:
            p_type, p_offset, p_vaddr, _, p_filesz, _, _, _ = struct.unpack_from(
                end + "IIIIIIII", buf, off)
        if p_type == 1:  # PT_LOAD
            loads.append((p_vaddr, p_offset, p_filesz))
        elif p_type == 3:  # PT_INTERP
            interp = _cstr(buf, p_offset)

    def v2o(vaddr):
        for p_vaddr, p_offset, p_filesz in loads:
            if p_vaddr <= vaddr < p_vaddr + p_filesz:
                return p_offset + (vaddr - p_vaddr)
        return None

    info = {
        "file": os.path.basename(path),
        "bits": 64 if is64 else 32,
        "machine": MACH.get(e_machine, f"em{e_machine}"),
        "type": ET.get(e_type, str(e_type)),
        "interp": interp,
        "needed": [],
        "rpath": [],
        "runpath": [],
        "glibc_min": None,
        "libcxxabi_min": None,
        "needs_versions": {},
    }

    # Locate the dynamic array through PT_DYNAMIC (p_type 2) to stay simple.
    dyn = None
    for i in range(e_phnum):
        off = e_phoff + i * e_phentsize
        if is64:
            p_type, _, p_offset, p_vaddr, _, p_filesz, _, _ = struct.unpack_from(
                end + "IIQQQQQQ", buf, off)
        else:
            p_type, p_offset, p_vaddr, _, p_filesz, _, _, _ = struct.unpack_from(
                end + "IIIIIIII", buf, off)
        if p_type == 2:
            dyn = (p_offset, p_filesz)
            break
    if not dyn:
        return info

    fmt, sz = (end + "qQ", 16) if is64 else (end + "iI", 8)
    entries = []
    for off in range(dyn[0], dyn[0] + dyn[1], sz):
        tag, val = struct.unpack_from(fmt, buf, off)
        entries.append((tag, val))
        if tag == DT_NULL:
            break

    strtab = None
    for tag, val in entries:
        if tag == DT_STRTAB:
            strtab = v2o(val)
    if strtab is None:
        strtab = 0

    verneed_num = 0
    verneed_off = None
    for tag, val in entries:
        if tag == DT_NEEDED and strtab:
            name = _cstr(buf, strtab + val)
            if name not in info["needed"]:
                info["needed"].append(name)
        elif tag == DT_RPATH and strtab:
            info["rpath"] = _cstr(buf, strtab + val).split(":")
        elif tag == DT_RUNPATH and strtab:
            info["runpath"] = _cstr(buf, strtab + val).split(":")
        elif tag == DT_VERNEED:
            verneed_off = v2o(val)
        elif tag == DT_VERNEEDNUM:
            verneed_num = val

    # .gnu.version_r -> Verneed { vn_file, vn_cnt, vn_aux } -> Vernaux { vna_name }
    best = {}
    if verneed_off:
        off = verneed_off
        for _ in range(verneed_num):
            _, vn_cnt, vn_file, vn_aux, vn_next = struct.unpack_from(
                end + "HHIII", buf, off)
            lib = _cstr(buf, strtab + vn_file)
            aux = off + vn_aux
            names = info["needs_versions"].setdefault(lib, [])
            for _ in range(vn_cnt):
                # Vernaux: hash(4) flags(2) other(2) name(4) next(4)
                vna_name, vna_next = struct.unpack_from(end + "II", buf, aux + 8)
                names.append(_cstr(buf, strtab + vna_name))
                if vna_next == 0:
                    break
                aux += vna_next
            if vn_next == 0:
                break
            off += vn_next

    def highest(prefix, libs):
        top = None
        for lib, names in info["needs_versions"].items():
            if libs and lib not in libs:
                continue
            for n in names:
                if not n.startswith(prefix):
                    continue
                try:
                    ver = tuple(int(x) for x in n[len(prefix):].split("."))
                except ValueError:
                    continue
                if top is None or ver > top:
                    top = ver
        return ".".join(map(str, top)) if top else None

    info["glibc_min"] = highest("GLIBC_", {"libc.so.6"})
    info["libcxxabi_min"] = highest("GLIBCXX_", None) or highest("CXXABI_", None)
    return info


def walk(targets):
    for t in targets:
        if os.path.isdir(t):
            for root, _, files in os.walk(t):
                for f in sorted(files):
                    yield os.path.join(root, f)
        else:
            yield t


def main():
    out = None
    rest = []
    it = iter(sys.argv[1:])
    for a in it:
        if a == "--json":
            out = next(it, None)
        elif a.startswith("--"):
            continue
        else:
            rest.append(a)
    rows = []
    for p in walk(rest):
        try:
            info = parse(p)
        except Exception as exc:  # noqa: BLE001 - report and keep scanning
            print(f"!! {p}: {exc}")
            continue
        if info:
            info["rel"] = info.pop("file")
            rows.append(info)

    for r in rows:
        print(f"\n### {r['rel']}")
        print(f"    {r['machine']} {r['bits']}-bit {r['type']}  interp={r['interp']}")
        if r["rpath"] or r["runpath"]:
            print(f"    RPATH={r['rpath']} RUNPATH={r['runpath']}")
        print(f"    glibc>={r['glibc_min']}  libstdcxx>={r['libcxxabi_min']}")
        print(f"    NEEDED({len(r['needed'])}): {', '.join(r['needed'])}")

    if out:
        with open(out, "w", encoding="utf-8") as fh:
            json.dump(rows, fh, indent=1)
        print(f"\n-> {out}")


if __name__ == "__main__":
    main()
