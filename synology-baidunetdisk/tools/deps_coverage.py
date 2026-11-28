#!/usr/bin/env python3
"""Prove that an apt package list covers every shared-library requirement.

Reads the JSON from elf_info.py, collects every DT_NEEDED SONAME, and maps each
one to the Debian package that ships it. Anything left unmapped is reported, so
a missing runtime dependency shows up here instead of as a cryptic
"error while loading shared libraries" on the NAS.

Usage: python deps_coverage.py <elf-report.json> [--apt-list-out <file>]
"""
from __future__ import annotations

import json
import sys

# SONAME -> Debian (bullseye) package. Grouped by why it is needed.
SONAME_TO_PKG = {
    # glibc core + compiler runtime
    "libc.so.6": "libc6", "libm.so.6": "libc6", "libdl.so.2": "libc6",
    "libpthread.so.0": "libc6", "librt.so.1": "libc6", "libutil.so.1": "libc6",
    "ld-linux-x86-64.so.2": "libc6",
    "libgcc_s.so.1": "libgcc-s1", "libstdc++.so.6": "libstdc++6",
    "libatomic.so.1": "libatomic1",
    # glib / gobject
    "libglib-2.0.so.0": "libglib2.0-0", "libgobject-2.0.so.0": "libglib2.0-0",
    "libgio-2.0.so.0": "libglib2.0-0", "libgmodule-2.0.so.0": "libglib2.0-0",
    # NSS / NSPR (Chromium TLS stack)
    "libnss3.so": "libnss3", "libnssutil3.so": "libnss3", "libsmime3.so": "libnss3",
    "libssl3.so": "libnss3", "libnspr4.so": "libnspr4",
    # accessibility
    "libatk-1.0.so.0": "libatk1.0-0", "libatk-bridge-2.0.so.0": "libatk-bridge2.0-0",
    "libatspi.so.0": "libatspi2.0-0",
    # printing / dbus / gpu buffers
    "libcups.so.2": "libcups2", "libdbus-1.so.3": "libdbus-1-3",
    "libdrm.so.2": "libdrm2", "libgbm.so.1": "libgbm1",
    # GTK3 + friends (main Electron window)
    "libgtk-3.so.0": "libgtk-3-0", "libgdk-3.so.0": "libgtk-3-0",
    "libpango-1.0.so.0": "libpango-1.0-0", "libcairo.so.2": "libcairo2",
    "libexpat.so.1": "libexpat1", "libasound.so.2": "libasound2",
    'libfontconfig.so.1': "libfontconfig1", "libfreetype.so.6": "libfreetype6",
    "libgdk_pixbuf-2.0.so.0": "libgdk-pixbuf-2.0-0",
    "libpangoft2-1.0.so.0": "libpangoft2-1.0-0",
    "libpangocairo-1.0.so.0": "libpangocairo-1.0-0",
    # X11 / input / xkb
    "libX11.so.6": "libx11-6", "libX11-xcb.so.1": "libx11-xcb1",
    "libXcomposite.so.1": "libxcomposite1", "libXdamage.so.1": "libxdamage1",
    "libXext.so.6": "libxext6", "libXfixes.so.3": "libxfixes3",
    "libXrandr.so.2": "libxrandr2", "libXrender.so.1": "libxrender1",
    "libXi.so.6": "libxi6", "libXtst.so.6": "libxtst6", "libXss.so.1": "libxss1",
    "libXcursor.so.1": "libxcursor1", "libXinerama.so.1": "libxinerama1",
    "libxcb.so.1": "libxcb1", "libxkbcommon.so.0": "libxkbcommon0",
    "libxkbcommon-x11.so.0": "libxkbcommon-x11-0",
    "libxshmfence.so.1": "libxshmfence1",
    # GTK2 C++ bindings, the reason the deb declares libgtkmm-2.4-1v5
    "libgtkmm-2.4.so.1": "libgtkmm-2.4-1v5", "libgdkmm-2.4.so.1": "libgtkmm-2.4-1v5",
    "libatkmm-1.6.so.1": "libatkmm-1.6-1v5",
    "libglibmm-2.4.so.1": "libglibmm-2.4-1v5", "libgiomm-2.4.so.1": "libglibmm-2.4-1v5",
    "libpangomm-1.4.so.1": "libpangomm-1.4-1v5",
    "libcairomm-1.0.so.1": "libcairomm-1.0-1v5",
    "libsigc-2.0.so.0": "libsigc++-2.0-0v5",
    "libgtk-x11-2.0.so.0": "libgtk2.0-0", "libgdk-x11-2.0.so.0": "libgtk2.0-0",
    # secrets / notifications, dlopen()ed by Electron on demand
    "libsecret-1.so.0": "libsecret-1-0", "libnotify.so.4": "libnotify4",
}

# Resolved by the payload itself (RPATH $ORIGIN) or never loaded on Linux.
KNOWN_IRRELEVANT = {
    "libffmpeg.so": "shipped inside /opt/baidunetdisk (RPATH $ORIGIN)",
    "libpython3.6m.so.1.0": "only the bundled node_gyp_bins/python3 build stub; "
                            "windows-quiet-hours is a Windows-only module",
}

# Not in DT_NEEDED anywhere but loaded at runtime by Chromium/Electron or the app.
EXTRA_GUARANTEED = {
    "libxtst6": "uiohook-napi global input hooks (XTest)",
    "libsecret-1-0": "Electron safeStorage / keyring",
    "libnotify4": "Electron desktop notifications",
    "libxss1": "X screensaver extension probed by Chromium",
    "libxkbcommon-x11-0": "Chromium X11 keymap via xkbcommon",
    "libxshmfence1": "Chromium shared-memory fences",
    "libx11-xcb1": "Chromium XCB glue",
    "libxinerama1": "Xinerama query in uiohook/Chromium",
}


def main():
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    with open(sys.argv[1], encoding="utf-8") as fh:
        report = json.load(fh)

    needed = {}
    for entry in report:
        for soname in entry.get("needed", []):
            needed.setdefault(soname, set()).add(entry["rel"])

    pkg_to_sonames: dict[str, set[str]] = {}
    unmapped = []
    for soname in sorted(needed):
        pkg = SONAME_TO_PKG.get(soname)
        if pkg:
            pkg_to_sonames.setdefault(pkg, set()).add(soname)
        elif soname in KNOWN_IRRELEVANT:
            continue
        else:
            unmapped.append(soname)

    print("== SONAME coverage ==")
    print(f"distinct SONAMEs required : {len(needed)}")
    print(f"mapped to a package      : {sum(len(v) for v in pkg_to_sonames.values())}")
    print(f"intentionally ignored    : "
          f"{sum(1 for s in needed if s in KNOWN_IRRELEVANT)}")
    print(f"UNMAPPED                 : {len(unmapped)}")
    for soname in unmapped:
        users = ", ".join(sorted(needed[soname])[:3])
        print(f"  !! {soname}   <- {users}")

    print("\n== packages implied by SONAMEs ==")
    for pkg in sorted(pkg_to_sonames):
        print(f"  {pkg:<24} <- {', '.join(sorted(pkg_to_sonames[pkg]))}")

    print("\n== extra packages not implied by DT_NEEDED ==")
    for pkg, why in sorted(EXTRA_GUARANTEED.items()):
        print(f"  {pkg:<24} <- {why}")

    apt = sorted(set(pkg_to_sonames) | set(EXTRA_GUARANTEED))
    print(f"\n== apt list ({len(apt)} packages) ==")
    print(" ".join(apt))

    if "--apt-list-out" in sys.argv:
        out = sys.argv[sys.argv.index("--apt-list-out") + 1]
        with open(out, "w", encoding="utf-8") as fh:
            fh.write(" ".join(apt) + "\n")
        print(f"\n-> {out}")

    return 1 if unmapped else 0


if __name__ == "__main__":
    sys.exit(main())
