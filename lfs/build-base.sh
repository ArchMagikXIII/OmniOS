#!/bin/bash
# Full LFS base build orchestration: download -> toolchain -> base -> kernel.
# Each stage is resumable; set SKIP_TOOLCHAIN=1 / SKIP_BASE=1 to skip.
set -euo pipefail
HERE="$(cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
"$HERE/download.sh"
[[ ${SKIP_TOOLCHAIN:-0} == 1 ]] || "$HERE/01-toolchain.sh"
# Base build needs root (bind mounts + chroot): pkexec (polkit GUI prompt).
# Run the whole script under pkexec to keep stage ownership consistent:
#   pkexec env SKIP_TOOLCHAIN=1 OMNIOS_PREFIX=$HOME/omnios-tools ./lfs/build-base.sh
# Stages that write into $ROOTFS run as root. pkexec resets the
# environment (HOME becomes /root); pass OMNIOS_PREFIX explicitly.
as_root() {
  if [[ $EUID -eq 0 ]]; then "$@"; else
    # pkexec resets the environment; forward explicit overrides so the
    # root stage uses the same source checkout the user selected.
    local -a env_args=(OMNIOS_PREFIX="${OMNIOS_PREFIX:-$HOME/omnios-tools}")
    [[ -n ${OMNIPM_DIR:-} ]] && env_args+=(OMNIPM_DIR="$OMNIPM_DIR")
    [[ -n ${ROOTFS:-} ]] && env_args+=(ROOTFS="$ROOTFS")
    pkexec env "${env_args[@]}" "$@"
  fi
}
if [[ ${SKIP_BASE:-0} != 1 ]]; then
  as_root "$HERE/02-base.sh"
fi
as_root "$HERE/03-boot.sh"
ROOTFS=${ROOTFS:-"$HERE/../work/rootfs"}
# Seed the OmniOS package DB with the base-system manifest so
# `omni is-installed`-style queries know what the base shipped.
as_root mkdir -p "$ROOTFS/var/lib/omni" "$ROOTFS/opt/omnios/repo"
as_root python3 - "$ROOTFS" "$HERE/base-packages.list" <<'PY'
import json, pathlib, sys
root = pathlib.Path(sys.argv[1])
names = [l.split()[0] for l in pathlib.Path(sys.argv[2]).read_text().splitlines()
         if l.strip() and not l.startswith("#")]
db_path = root / "var/lib/omni/installed.json"
db = {}
if db_path.exists():
    try:
        db = json.loads(db_path.read_text())
        if not isinstance(db, dict):
            db = {}
    except Exception:
        db = {}
# Mark base packages without deleting records for installed omni packages.
for n in names:
    db[n] = {"version": "base", "files": [], "base": True}
db_path.write_text(json.dumps(db, indent=2, sort_keys=True)+"\n")
print(f"seeded omni DB with {len(names)} base packages, kept {len(db) - len(names)} extra records")
PY
# Pack the base rootfs exactly as Calamares unpackfs will consume it.
mkdir -p "$HERE/../work/iso-staging"
if command -v mksquashfs >/dev/null; then
  # -all-root: a rootless build (bwrap) leaves files owned by the builder.
  # The D-Bus launch helper must stay group-executable for messagebus (gid 106)
  # even after -all-root maps every other file to root:root.
  # Pack as root: $ROOTFS is root-owned after pkexec stages, and a
  # previous root-owned base.squashfs/staging dir blocks user writes.
  as_root mksquashfs "$ROOTFS" "$HERE/../work/iso-staging/base.squashfs" -comp zstd -Xcompression-level 19 -b 1M -all-root \
    -pseudo-override -p "usr/libexec/dbus-daemon-launch-helper m 4750 0 106" -noappend -quiet \
    -e tools sources src kbuild
  echo "==> base.squashfs ready: work/iso-staging/base.squashfs"
else
  # Fatal: silently keeping a stale base.squashfs is how mismatched
  # artifacts ship (the ISO would install the old base without kbd etc).
  echo "ERROR: mksquashfs not found (install squashfs-tools); refusing to leave a stale base.squashfs in place" >&2
  exit 1
fi
