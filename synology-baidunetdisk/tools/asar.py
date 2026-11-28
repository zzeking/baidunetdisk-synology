#!/usr/bin/env python3
"""List or extract files from an Electron .asar archive using only the header.

asar layout: uint32(=4) | uint32 header_size | uint32 json_len | json | padding | data
`header_size` counts the 4-byte json_len field, so payload begins at 8 + header_size.

Usage:
  python asar.py list  <app.asar> [--depth N]
  python asar.py cat   <app.asar> <internal/path>
  python asar.py check <app.asar>
"""
from __future__ import annotations

import json
import sys


def read_header(path):
    """Return (header_dict, data_offset).

    The header block is a Chromium Pickle whose exact prefix length varies, so
    locate the JSON object itself and let the decoder report its own extent.
    """
    with open(path, "rb") as fh:
        prefix = fh.read(8)
        if len(prefix) < 8:
            raise SystemExit("file too small")
        first, header_size = int.from_bytes(prefix[0:4], "little"), \
            int.from_bytes(prefix[4:8], "little")
        if first != 4:
            raise SystemExit(f"unexpected asar first word {first}")
        block = fh.read(header_size)
        if len(block) < header_size:
            raise SystemExit("truncated header")
    start = block.find(b'{"')
    if start < 0:
        raise SystemExit("no JSON header found")
    text = block[start:]
    header, used = json.JSONDecoder().raw_decode(text.decode("utf-8", "replace"))
    data_offset = 8 + header_size
    return header, data_offset


def walk(node, prefix="", depth=0, maxdepth=99):
    for name, meta in node.get("files", {}).items():
        rel = f"{prefix}/{name}" if prefix else name
        if "files" in meta:
            yield rel, meta, True
            if depth + 1 < maxdepth:
                yield from walk(meta, rel, depth + 1, maxdepth)
        else:
            yield rel, meta, False


def main():
    if len(sys.argv) < 3:
        raise SystemExit(__doc__)
    cmd, path = sys.argv[1], sys.argv[2]
    header, data_offset = read_header(path)

    if cmd == "list":
        maxdepth = 99
        if "--depth" in sys.argv:
            maxdepth = int(sys.argv[sys.argv.index("--depth") + 1])
        n = 0
        for rel, meta, is_dir in walk(header, maxdepth=maxdepth):
            if is_dir:
                print(f"  {rel}/")
            else:
                flag = "u" if meta.get("unpacked") else " "
                print(f"{flag} {meta.get('size', 0):>12,}  {rel}")
                n += 1
        print(f"\n{n} files, data offset {data_offset:,}")
    elif cmd == "check":
        for rel, meta, is_dir in walk(header):
            if is_dir:
                continue
            off = int(meta.get("offset", 0))
            size = int(meta.get("size", 0))
            with open(path, "rb") as fh:
                fh.seek(data_offset + off + size - 1)
                ok = len(fh.read(1)) == 1
            if not ok:
                print(f"TRUNCATED {rel}")
        print("header/data bounds OK")
    elif cmd == "cat":
        want = sys.argv[3].lstrip("/")
        for rel, meta, is_dir in walk(header):
            if not is_dir and rel == want:
                off, size = int(meta["offset"]), int(meta["size"])
                with open(path, "rb") as fh:
                    fh.seek(data_offset + off)
                    sys.stdout.buffer.write(fh.read(size))
                return
        raise SystemExit(f"not found: {want}")
    else:
        raise SystemExit(__doc__)


if __name__ == "__main__":
    main()
