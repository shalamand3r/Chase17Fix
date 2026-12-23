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
VERSION = "1.0.2"
DEB_PATH = os.path.join(OUT_DIR, f"com.shalamand3r.chase17fix_{VERSION}_iphoneos-arm64.deb")

CONTROL = f"""Package: com.shalamand3r.chase17fix
Name: Chase17Fix
Version: {VERSION}
Architecture: iphoneos-arm64
Description: Keep Chase working on iOS 16.0+ (up to 17.3.1)
Icon: https://github.com/shalamand3r/shalamand3r.github.io/blob/main/icons/chase17fix.png?raw=true
SileoDepiction: https://raw.githubusercontent.com/shalamand3r/shalamand3r.github.io/refs/heads/main/depictions/chase17fix.json
Maintainer: shalamand3r
Author: shalamand3r
Section: Utilities
Depends: firmware (>= 16.0), firmware (<< 17.4)
"""

# Failing here stops dpkg before it unpacks anything, so the package is never
# marked installed. A refused upgrade or reinstall keeps the version already there.
PREINST = r"""#!/bin/sh
PATH=/var/jb/usr/bin:/var/jb/bin:/usr/bin:/bin:/usr/sbin:/sbin
APPS=/var/mobile/Containers/Data/Application

fail() {
    # Sileo and Zebra show lines starting with "W:" as warnings.
    echo "W: Chase17Fix was NOT installed: $1" >&2
    exit 1
}

case "$1" in
    install|upgrade) ;;
    *) exit 0 ;;
esac

# One grep for every app: running it once per app took seconds. "Y" is the binary
# plist marker for a 9-character string, so this only matches com.chase itself.
# ">" and "<" cover XML plists.
meta=$(LC_ALL=C grep -alE 'Ycom\.chase|>com\.chase<' \
    "$APPS"/*/.com.apple.mobile_container_manager.metadata.plist 2>/dev/null | head -n 1)
chase=${meta%/*}
[ -n "$chase" ] || fail "Chase is not installed. Install Chase v4.750, open it once, then try again."

config="$chase/Library/Caches/MON/mobileConfig_Chase_Prod.json"
[ -f "$config" ] || fail "Chase has not saved its settings yet. Open Chase once, close it, then try again."
grep -q '"dict"' "$config" || fail "Chase's settings file is not in a format this version supports."
exit 0
"""

# A non-zero exit makes dpkg report the package as failed, not installed.
POSTINST = """#!/bin/sh
PATH=/var/jb/usr/bin:/var/jb/bin:/usr/bin:/bin:/usr/sbin:/sbin

[ "$1" = configure ] || exit 0

if ! chase17fix lock; then
    echo "Chase17Fix FAILED: Chase could not be patched. Open Chase once, close it, then reinstall Chase17Fix, or remove it." >&2
    exit 1
fi

# Sileo and Zebra pass "<fd> <version>" in $CYDIA. This makes their finish button
# say "Restart SpringBoard". Failed installs exit above, so they never ask for it.
if [ -n "$CYDIA" ]; then
    fd=${CYDIA%% *}
    { echo "finish:restart" >&"$fd"; } 2>/dev/null
fi
exit 0
"""

# Must be prerm: by the time postrm runs, dpkg has already deleted the binary.
PRERM = """#!/bin/sh
PATH=/var/jb/usr/bin:/var/jb/bin:/usr/bin:/bin:/usr/sbin:/sbin
case "$1" in
    remove)
        chase17fix unlock || echo "Chase17Fix: some files could not be restored. Reinstalling Chase clears them."
        ;;
esac
exit 0
"""


def tar_bytes(entries):
    raw_buf = io.BytesIO()
    with tarfile.open(fileobj=raw_buf, mode="w", format=tarfile.GNU_FORMAT) as tf:
        for name, data, mode in entries:
            ti = tarfile.TarInfo(name)
            ti.mode = mode
            ti.uname = "root"
            ti.gname = "wheel"
            if name.endswith("/"):
                ti.type = tarfile.DIRTYPE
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
        ("./", b"", 0o755),
        ("./control", control_full.encode("utf-8"), 0o644),
        ("./preinst", PREINST.encode("utf-8"), 0o755),
        ("./postinst", POSTINST.encode("utf-8"), 0o755),
        ("./prerm", PRERM.encode("utf-8"), 0o755),
    ])

    data_tar = tar_bytes([
        ("./", b"", 0o755),
        ("./var/", b"", 0o755),
        ("./var/jb/", b"", 0o755),
        ("./var/jb/usr/", b"", 0o755),
        ("./var/jb/usr/bin/", b"", 0o755),
        ("./var/jb/usr/bin/chase17fix", bin_data, 0o755),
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
