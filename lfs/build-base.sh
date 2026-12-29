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
# Copy the base-system .omni packages into the repo and seed the OmniOS
# package DB with their real versions and file ownership, so `omni update`
# and `omni upgrade` can update base packages like any other package.
BASE_META="$ROOTFS/var/tmp/omnios-base-pkgs"
if [[ -f $BASE_META/index.tsv ]]; then
  as_root mkdir -p "$HERE/../work/repo"
  as_root cp -f "$BASE_META/index.tsv" "$HERE/../work/repo/base-packages.tsv"
  while IFS=$'\t' read -r bname bver bfile bfiles; do
    [[ -n $bname && -n $bfile ]] || continue
    as_root rm -f "$HERE/../work/repo/$bname-"*.omni
    as_root cp -f "$BASE_META/$bfile" "$HERE/../work/repo/$bfile"
  done < "$BASE_META/index.tsv"
fi
# Drop recipe-built packages a base package now shadows or supersedes, so
# stale recipe copies cannot shadow the base .omni in the repo index.
if [[ -x $HERE/../packages/clean-repo.sh ]]; then
  as_root "$HERE/../packages/clean-repo.sh"
fi
as_root mkdir -p "$ROOTFS/var/lib/omni" "$ROOTFS/opt/omnios/repo"
as_root python3 - "$ROOTFS" "$HERE/base-packages.list" "$BASE_META" <<'PY'
import hashlib, json, pathlib, sys
root = pathlib.Path(sys.argv[1])
_namevers = []
for l in pathlib.Path(sys.argv[2]).read_text().splitlines():
    parts = l.split()
    if parts and not l.startswith("#"):
        _namevers.append((parts[0], parts[1] if len(parts) > 1 else ""))
names = [n for n, _v in _namevers]
listed_version = dict(_namevers)
meta = pathlib.Path(sys.argv[3])
db_path = root / "var/lib/omni/installed.json"
db = {}
if db_path.exists():
    try:
        db = json.loads(db_path.read_text())
        if not isinstance(db, dict):
            db = {}
    except Exception:
        db = {}
index = {}
if (meta / "index.tsv").is_file():
    for line in (meta / "index.tsv").read_text().splitlines():
        parts = line.split("\t")
        if len(parts) >= 4:
            index[parts[0]] = (parts[1], parts[3])
entries = {}
for n in names:
    if n in index:
        ver, files_file = index[n]
        files = []
        ff = meta / files_file
        if ff.is_file():
            files = [r.strip() for r in ff.read_text().splitlines() if r.strip()]
        entries[n] = (ver, files)
# A file changed by a later base package belongs to that later package.
owners = {}
for n in names:
    if n in entries:
        for rel in entries[n][1]:
            owners[rel] = n
for n in names:
    if n not in entries:
        # No .omni was packed for this package (skipped/failed step): record
        # its listed version, not the placeholder "base", so it is not stuck
        # at a fictitious version forever.
        db[n] = {"version": listed_version.get(n) or "base", "files": [], "base": True}
        continue
    ver, files = entries[n]
    owned = [rel for rel in files if owners.get(rel) == n
             and ((root / rel).is_file() or (root / rel).is_symlink())]
    hashes = {}
    for rel in owned:
        p = root / rel
        if p.is_symlink() or not p.is_file():
            continue
        try:
            h = hashlib.sha256()
            with open(p, "rb") as fh:
                for chunk in iter(lambda: fh.read(1024 * 1024), b""):
                    h.update(chunk)
            hashes[rel] = h.hexdigest()
        except OSError:
            pass
    db[n] = {"version": ver, "files": owned, "file_hashes": hashes,
             "repo": "base", "base": True}
# Seed OmniPM itself as a base package: 02-base.sh copies it into the
# base rootfs BEFORE the base builds, and make-base-squashfs.sh strips
# every non-base package's files. Without this the install target has
# no /usr/bin/omni and the TUI installer dies with
# "/usr/bin/env /usr/bin/omni: no such file or directory".
if (root / "usr/bin/omni").is_file() and (root / "etc/omni/omnipm-commit").is_file():
    import glob as _glob
    _omni_files = []
    for _p in sorted(_glob.glob(str(root / "usr/lib/python*/site-packages/omni/**/*.py"), recursive=True)):
        _omni_files.append(str(_p.relative_to(root)))
    for _extra in ("usr/lib/python3.13/site-packages/omni",):
        pass
    _omni_files += ["usr/bin/omni", "etc/omni/omnipm-commit"]
    _omni_files = sorted({f for f in _omni_files if (root / f).is_file() or (root / f).is_symlink()})
    _ver = "0.0.0"
    _init = sorted(_glob.glob(str(root / "usr/lib/python*/site-packages/omni/__init__.py")))
    if _init:
        for _line in open(_init[0]):
            if _line.startswith("__version__"):
                _ver = _line.split("=", 1)[1].strip().strip("\"'")
                break
    _prev = db.get("omnipm", {}) if isinstance(db.get("omnipm"), dict) else {}
    db["omnipm"] = {"version": _prev.get("version") or _ver, "files": _omni_files,
                    "file_hashes": _prev.get("file_hashes", {}), "repo": "base", "base": True}
    print(f"seeded omnipm as base ({len(_omni_files)} files, version {db['omnipm']['version']})")
# Do not delete records for installed omni packages.
db_path.parent.mkdir(parents=True, exist_ok=True)
db_path.write_text(json.dumps(db, indent=2, sort_keys=True)+"\n")
seeded = sum(1 for n in names if n in entries)
print(f"seeded omni DB with {len(names)} base packages ({seeded} with .omni files), kept {len(db) - len(names)} extra records")
PY
as_root rm -rf "$BASE_META"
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
