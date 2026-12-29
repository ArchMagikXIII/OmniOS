#!/bin/bash
# Rebuild work/iso-staging/base.squashfs from the current $ROOTFS:
# a pristine base-system image for omnios-live-tui (no dogfood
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
# Dracut's initrd-release belongs inside the initramfs only; in a real root
# it makes systemd boot in initrd mode and fail at initrd-switch-root.
rm -f "$STAGE/rootfs/etc/initrd-release" "$STAGE/rootfs/usr/lib/initrd-release"
# Same dracut-generation leak: default.target repointed at initrd.target,
# and initrd.target.wants left behind in /etc/systemd/system.
rm -rf "$STAGE/rootfs/etc/systemd/system/initrd.target.wants"
ln -sfn multi-user.target "$STAGE/rootfs/usr/lib/systemd/system/default.target"
# Regenerate the loader cache for the staging root. The cache copied from
# the build rootfs can be stale/incomplete (missing libpython3.13 was
# observed), and a fresh install target runs no ldconfig before the
# installer's chroot python3/omni invocations.
ldconfig -r "$STAGE/rootfs" 2>/dev/null || echo "WARNING: ldconfig -r failed for staging rootfs" >&2
if [[ -L $STAGE/rootfs/usr/lib/os-release ]]; then
  rm -f "$STAGE/rootfs/usr/lib/os-release"
  cp -a "$HERE/../rootfs-overlay/etc/os-release" "$STAGE/rootfs/usr/lib/os-release"
  ln -sfn ../usr/lib/os-release "$STAGE/rootfs/etc/os-release"
fi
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
import glob
removed_dirs = set()
for name, entry in db.items():
    # OmniPM is seeded into the base by 02-base.sh (see build-base.sh DB
    # seeding) and omnios-live-tui runs the TARGET's own /usr/bin/omni
    # via chroot. Never strip it, even if an older DB lacks base=True:
    # without it every fresh install dies with
    # "/usr/bin/env /usr/bin/omni: no such file or directory".
    if entry.get("base") or name == "omnipm":
        if name == "omnipm":
            entry = dict(entry); entry["base"] = True
        kept[name] = entry
        continue
    removed += 1
    for rel in entry.get("files", []):
        p = os.path.join(root, rel)
        try:
            if os.path.isfile(p) or os.path.islink(p):
                os.unlink(p)
                parent = os.path.dirname(p)
                removed_dirs.add(parent)
                if p.endswith(".py"):
                    stem = os.path.basename(p)[:-3]
                    pycache = os.path.join(parent, "__pycache__")
                    if os.path.isdir(pycache):
                        for pyc in glob.glob(os.path.join(pycache, f"{glob.escape(stem)}.*.pyc")):
                            try:
                                os.unlink(pyc)
                            except OSError:
                                pass
                        for pyo in glob.glob(os.path.join(pycache, f"{glob.escape(stem)}.*.pyo")):
                            try:
                                os.unlink(pyo)
                            except OSError:
                                pass
                        removed_dirs.add(pycache)
        except OSError:
            pass
# Prune empty directories left behind by stripped non-base packages (e.g.
# empty site-packages/pipx/ shells that make python3 -m pipx think the module
# exists with no __main__.py).
root_abs = os.path.abspath(root)
for d in sorted(removed_dirs, key=lambda x: len(x), reverse=True):
    cur = d
    while cur.startswith(root_abs + os.sep):
        rel_cur = os.path.relpath(cur, root_abs)
        if rel_cur in ("usr", "usr/bin", "usr/sbin", "usr/lib", "usr/lib64", "usr/share", "etc", "var", "opt"):
            break
        if os.path.basename(cur) == "site-packages":
            break
        try:
            os.rmdir(cur)
        except OSError:
            break
        cur = os.path.dirname(cur)
json.dump(kept, open(db_path, "w"), indent=2, sort_keys=True)
open(db_path, "a").write("\n")
print(f"removed {removed} non-base packages from staging; kept {len(kept)} base entries")
# Hard invariant: the installer runs the target's own omni (chroot
# "$TARGET" ... /usr/bin/omni install). A base image without it is
# un-installable, so fail the build rather than ship a broken ISO.
if not os.path.isfile(os.path.join(root, "usr/bin/omni")):
    raise SystemExit("ERROR: usr/bin/omni missing from staging rootfs after base strip; refusing to build an un-installable base.squashfs")
if not glob.glob(os.path.join(root, "usr/lib/python*/site-packages/omni/__main__.py")):
    raise SystemExit("ERROR: omni python package missing from staging rootfs; refusing to build")
print("omni present in staging rootfs: usr/bin/omni + site-packages/omni")
PY
# Leftover-layout guard: dogfood installs can leave a real directory where
# the shipped package has a symlink (observed: usr/share/X11/xkb as a real
# data dir vs xkeyboard-config's symlink to xkeyboard-config-2). The scrub
# above removes the non-base DB entry and its listed files but cannot
# delete the unlisted real dir, which then blocks the installer's omni
# install ("refusing to overwrite directory"). If the package is not in
# the kept DB, remove the leftover tree so the installer installs it clean.
python3 - "$STAGE/rootfs" <<'PY'
import json, os, shutil, sys
root = sys.argv[1]
db = json.load(open(os.path.join(root, "var/lib/omni/installed.json")))
if "xkeyboard-config" not in db:
    xkb = os.path.join(root, "usr/share/X11/xkb")
    if os.path.isdir(xkb) and not os.path.islink(xkb):
        shutil.rmtree(xkb)
        print("removed leftover usr/share/X11/xkb directory (package not in base DB)")
PY
mkdir -p "$(dirname "$OUT")"
echo "==> mksquashfs -> $OUT"
# Preserve setuid/setgid bits across unprivileged staging (tar without root
# strips them from sudo, su, passwd, pkexec, mount, umount, etc.).
PSEUDO="$STAGE/suid.pseudo"
: >"$PSEUDO"
while IFS=$'\t' read -r mode rel; do
  [[ -e "$STAGE/rootfs/$rel" ]] || continue
  gid=0
  [[ $rel == usr/libexec/dbus-daemon-launch-helper ]] && gid=106
  printf '%s m %s 0 %s\n' "$rel" "$mode" "$gid" >>"$PSEUDO"
done < <(find "$ROOTFS" -xdev -perm /6000 -type f \
  ! -path "$ROOTFS/sources/*" ! -path "$ROOTFS/tools/*" \
  -printf '%m\t%P\n' | sort)
# Always ensure dbus-daemon-launch-helper has messagebus gid 106.
grep -q '^usr/libexec/dbus-daemon-launch-helper ' "$PSEUDO" || \
  printf 'usr/libexec/dbus-daemon-launch-helper m 4750 0 106\n' >>"$PSEUDO"
# -all-root is essential: without it the squashfs root directory keeps
# the build host dir's owner (e.g. uid 1000), unpackfs preserves that,
# and systemd-tmpfiles then refuses to create dirs (unsafe ownership
# transition / -> /var), breaking sddm's /var/lib/sddm at first boot.
mksquashfs "$STAGE/rootfs" "$OUT.new" -comp zstd -Xcompression-level 19 -b 1M -all-root \
  -pseudo-override -pf "$PSEUDO" -noappend -quiet
mv "$OUT.new" "$OUT"
ls -lh "$OUT"
