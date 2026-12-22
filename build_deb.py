#!/usr/bin/env python3
import gzip
import io
import os
import subprocess
import tarfile

ROOT = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(ROOT, "src", "chase17fix.m")
OUT_DIR = os.path.join(ROOT, "packages")
BIN = os.path.join(OUT_DIR, "chase17fix")
DEB_PATH = os.path.join(OUT_DIR, "com.shalamand3r.chase17fix_1.0.1_iphoneos-arm64.deb")

CONTROL = """Package: com.shalamand3r.chase17fix
Name: Chase17Fix
Version: 1.0.1
Architecture: iphoneos-arm64
Description: Keep Chase working on iOS 16.0+ (up to 17.3.1)
Icon: https://github.com/shalamand3r/shalamand3r.github.io/blob/main/icons/chase17fix.png?raw=true
SileoDepiction: https://raw.githubusercontent.com/shalamand3r/shalamand3r.github.io/refs/heads/main/depictions/chase17fix.json
Maintainer: shalamand3r
Author: shalamand3r
Section: Utilities
Depends: firmware (>= 16.0), firmware (<< 17.4)
"""

POSTINST = """#!/bin/sh
/var/jb/usr/bin/chase17fix lock || true
exit 0
"""

# Must be prerm: by the time postrm runs, dpkg has already deleted the binary.
PRERM = """#!/bin/sh
case "$1" in
    remove)
        /var/jb/usr/bin/chase17fix unlock || true
        ;;
esac
exit 0
"""


def tar_bytes(entries):
    raw_buf = io.BytesIO()
    with tarfile.open(fileobj=raw_buf, mode="w", format=tarfile.GNU_FORMAT) as tf:
        for arcname, data, mode, uid, gid, uname, gname, is_dir in entries:
            ti = tarfile.TarInfo(name=arcname)
            ti.mode = mode
            ti.uid = uid
            ti.gid = gid
            ti.uname = uname
            ti.gname = gname
            ti.mtime = 0
            if is_dir:
                ti.type = tarfile.DIRTYPE
                ti.size = 0
                tf.addfile(ti)
            else:
                ti.type = tarfile.REGTYPE
                ti.size = len(data)
                tf.addfile(ti, io.BytesIO(data))
    gz_buf = io.BytesIO()
    with gzip.GzipFile(filename="", mode="wb", fileobj=gz_buf, compresslevel=9, mtime=0) as gz:
        gz.write(raw_buf.getvalue())
    return gz_buf.getvalue()


def ar_entry(name, data):
    header = f"{name:<16}{0:<12}0     0     100644  {len(data):<10}`\n".encode("ascii")
    assert len(header) == 60
    pad = b"\n" if (len(data) % 2) == 1 else b""
    return header + data + pad


def main():
    os.makedirs(OUT_DIR, exist_ok=True)

    subprocess.check_call([
        "xcrun", "-sdk", "iphoneos", "clang",
        "-arch", "arm64", "-arch", "arm64e",
        "-mios-version-min=16.0",
        "-fobjc-arc", "-O2",
        "-framework", "Foundation",
        "-o", BIN, SRC,
    ])
    subprocess.check_call(["ldid", "-S", BIN])

    with open(BIN, "rb") as f:
        bin_data = f.read()

    installed_kb = max(1, (len(bin_data) + 1023) // 1024)
    control_full = CONTROL + f"Installed-Size: {installed_kb}\n"

    control_tar = tar_bytes([
        ("./", b"", 0o755, 0, 0, "root", "wheel", True),
        ("./control", control_full.encode("utf-8"), 0o644, 0, 0, "root", "wheel", False),
        ("./postinst", POSTINST.encode("utf-8"), 0o755, 0, 0, "root", "wheel", False),
        ("./prerm", PRERM.encode("utf-8"), 0o755, 0, 0, "root", "wheel", False),
    ])

    data_tar = tar_bytes([
        ("./", b"", 0o755, 0, 0, "root", "wheel", True),
        ("./var/", b"", 0o755, 0, 0, "root", "wheel", True),
        ("./var/jb/", b"", 0o755, 0, 0, "root", "wheel", True),
        ("./var/jb/usr/", b"", 0o755, 0, 0, "root", "wheel", True),
        ("./var/jb/usr/bin/", b"", 0o755, 0, 0, "root", "wheel", True),
        ("./var/jb/usr/bin/chase17fix", bin_data, 0o755, 0, 0, "root", "wheel", False),
    ])

    deb_bytes = (
        b"!<arch>\n"
        + ar_entry("debian-binary", b"2.0\n")
        + ar_entry("control.tar.gz", control_tar)
        + ar_entry("data.tar.gz", data_tar)
    )
    with open(DEB_PATH, "wb") as f:
        f.write(deb_bytes)
    print(f"Built {DEB_PATH} ({len(deb_bytes)} bytes)")


if __name__ == "__main__":
    main()
