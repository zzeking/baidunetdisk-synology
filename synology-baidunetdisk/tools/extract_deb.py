#!/usr/bin/env python3
"""Parse a .deb (ar archive) without any external tools.

Extracts the ar members, then unpacks control/data tarballs while recording
every member's type, mode, uid/gid and link target into a JSON manifest.
Windows cannot represent symlinks/hardlinks/setuid bits faithfully, so the
manifest is the source of truth for repackaging later.

Usage: python extract_deb.py <path-to.deb> <work-dir>
"""
from __future__ import annotations

import json
import os
import sys
import tarfile

AR_MAGIC = b"!<arch>\n"
HDR = 60


def iter_ar(path):
    """Yield (name, size) and stream member bytes for a System V ar archive."""
    with open(path, "rb") as fh:
        magic = fh.read(8)
        if magic != AR_MAGIC:
            raise SystemExit(f"not an ar archive: {magic!r}")
        while True:
            hdr = fh.read(HDR)
            if len(hdr) < HDR:
                return
            if hdr[58:60] != b"`\n":
                raise SystemExit(f"bad ar header magic: {hdr[58:60]!r}")
            raw_name = hdr[0:16].decode("ascii", "replace").rstrip()
            if raw_name.endswith("/"):
                raw_name = raw_name[:-1]
            size = int(hdr[48:58].decode("ascii").strip() or 0)
            mode = hdr[40:48].decode("ascii", "replace").strip()
            yield raw_name, size, mode, fh
            pad = size % 2
            if pad:
                fh.seek(pad, os.SEEK_CUR)


def safe_rel(name: str) -> str:
    parts = []
    for seg in name.split("/"):
        if seg in ("", ".", ".."):
            continue
        parts.append(seg)
    return "/".join(parts)


def unpack(tar_path: str, dest: str, label: str):
    entries = []
    dest_abs = os.path.abspath(dest)
    total = 0
    with tarfile.open(tar_path, "r:*") as tf:
        for m in tf:
            rel = safe_rel(m.name)
            if not rel:
                continue
            out = os.path.join(dest_abs, rel.replace("/", os.sep))
            rec = {
                "path": rel,
                "type": "file" if m.isfile() else
                        "dir" if m.isdir() else
                        "symlink" if m.issym() else
                        "hardlink" if m.islnk() else
                        "other",
                "mode": oct(m.mode & 0o7777),
                "uid": m.uid,
                "gid": m.gid,
                "mtime": int(m.mtime),
                "size": m.size,
            }
            if m.issym() or m.islnk():
                rec["linkname"] = m.linkname
            entries.append(rec)

            if m.isdir():
                os.makedirs(out, exist_ok=True)
                continue
            if not m.isfile():
                continue  # char/block/fifo: record only
            os.makedirs(os.path.dirname(out), exist_ok=True)
            src = tf.extractfile(m)
            if src is None:
                continue
            with src, open(out, "wb") as fh:
                while True:
                    chunk = src.read(1 << 20)
                    if not chunk:
                        break
                    fh.write(chunk)
            total += m.size

    manifest = os.path.join(dest_abs, f"..{os.sep}{label}-manifest.json")
    with open(os.path.abspath(manifest), "w", encoding="utf-8") as fh:
        json.dump(entries, fh, indent=1)
    print(f"[{label}] {len(entries)} entries, {total:,} bytes -> {dest_abs}")
    print(f"[{label}] manifest -> {os.path.abspath(manifest)}")
    return entries


def main():
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    deb = os.path.abspath(sys.argv[1])
    work = os.path.abspath(sys.argv[2])
    raw = os.path.join(work, "ar")
    os.makedirs(raw, exist_ok=True)

    members = []
    for name, size, mode, fh in iter_ar(deb):
        target = os.path.join(raw, name)
        with open(target, "wb") as out:
            remaining = size
            while remaining:
                chunk = fh.read(min(1 << 20, remaining))
                if not chunk:
                    break
                out.write(chunk)
                remaining -= len(chunk)
        members.append({"name": name, "size": size, "mode": mode})
        print(f"ar member: {name} ({size:,} bytes, mode {mode})")

    with open(os.path.join(work, "ar-members.json"), "w", encoding="utf-8") as fh:
        json.dump(members, fh, indent=1)

    control_tar = os.path.join(raw, "control.tar.xz")
    data_tar = os.path.join(raw, "data.tar.xz")
    for alt in ("control.tar.gz", "control.tar.bz2", "control.tar", "control.tar.zst"):
        p = os.path.join(raw, alt)
        if os.path.exists(p):
            control_tar = p
    for alt in ("data.tar.gz", "data.tar.bz2", "data.tar", "data.tar.zst"):
        p = os.path.join(raw, alt)
        if os.path.exists(p):
            data_tar = p

    if os.path.exists(control_tar):
        unpack(control_tar, os.path.join(work, "control"), "control")
    if os.path.exists(data_tar):
        unpack(data_tar, os.path.join(work, "root"), "data")


if __name__ == "__main__":
    main()
