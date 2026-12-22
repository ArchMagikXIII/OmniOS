#!/bin/bash
# Rebuild work/iso-staging/base.squashfs from the current $ROOTFS:
# a pristine base-system image for Calamares unpackfs (no dogfood
# .omni desktop packages, no /tools toolchain copy). Files belonging
# to non-base omni packages are removed using the omni DB file lists
# recorded during dogfood installs; the DB is reset to base-only entries.
# Run as root (pkexec):  pkexec ./tools/make-base-squashfs.sh
set -euo pipefail
HERE="$(cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOTFS=${ROOTFS:-"$HERE/../work/rootfs"}
OUT=${OUT:-"$HERE/../work/iso-staging/base.squashfs"}
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
echo "==> staging copy of $ROOTFS"
mkdir -p "$STAGE/rootfs"
command -v mksquashfs >/dev/null || { echo "missing tool: mksquashfs (install squashfs-tools)" >&2; exit 1; }
tar -C "$ROOTFS" --exclude=./proc --exclude=./sys --exclude=./dev --exclude=./run \
  --exclude=./tmp --exclude=./tools --exclude=./sources --exclude=./src \
  --exclude=./kbuild \
  -cf - . | tar -C "$STAGE/rootfs" -xf -
mkdir -p "$STAGE/rootfs"/{proc,sys,dev,run,tmp}
# Scrub build-machine/user state that must never ship in an install image.
rm -rf "$STAGE/rootfs/root"/* "$STAGE/rootfs/root"/.[!.]* \
       "$STAGE/rootfs/home"/* "$STAGE/rootfs/tmp"/* 2>/dev/null || true
rm -f "$STAGE/rootfs"/etc/ssh/ssh_host_*_key* 2>/dev/null || true
: >"$STAGE/rootfs/etc/machine-id" 2>/dev/null || true
# Installed-system resolv.conf: symlink to the systemd-resolved stub
# (the build-time copy with public DNS servers must not ship).
ln -sfn /run/systemd/resolve/stub-resolv.conf "$STAGE/rootfs/etc/resolv.conf"
python3 - "$STAGE/rootfs" <<'PY'
import json, os, sys
root = sys.argv[1]
db_path = os.path.join(root, "var/lib/omni/installed.json")
db = json.load(open(db_path))
kept, removed = {}, 0
for name, entry in db.items():
    if entry.get("base"):
        kept[name] = entry
        continue
    removed += 1
    for rel in entry.get("files", []):
        p = os.path.join(root, rel)
        try:
            if os.path.isfile(p) or os.path.islink(p):
                os.unlink(p)
        except OSError:
            pass
json.dump(kept, open(db_path, "w"), indent=2, sort_keys=True)
open(db_path, "a").write("\n")
print(f"removed {removed} non-base packages from staging; kept {len(kept)} base entries")
PY
mkdir -p "$(dirname "$OUT")"
echo "==> mksquashfs -> $OUT"
# -all-root is essential: without it the squashfs root directory keeps
# the build host dir's owner (e.g. uid 1000), unpackfs preserves that,
# and systemd-tmpfiles then refuses to create dirs (unsafe ownership
# transition / -> /var), breaking sddm's /var/lib/sddm at first boot.
mksquashfs "$STAGE/rootfs" "$OUT.new" -comp zstd -Xcompression-level 19 -b 1M -all-root \
  -pseudo-override -p "usr/libexec/dbus-daemon-launch-helper m 4750 0 106" -noappend -quiet
mv "$OUT.new" "$OUT"
ls -lh "$OUT"
