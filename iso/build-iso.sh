#!/bin/bash
# Assemble omnios-<version>-x86_64.iso with xorriso + Limine (BIOS/UEFI).
# Inputs (all produced by earlier stages):
#   work/rootfs            LFS base (lfs/build-base.sh)
#   work/repo/*.omni       packages (packages/build-packages.sh)
#   work/iso-staging/base.squashfs
# Layout on the ISO:
#   /omnios.squashfs        live rootfs (base + Calamares + offline repo)
#   /boot/vmlinuz-*         kernel from the base build
#   /boot/initramfs.img     live initramfs (iso/initramfs-init.sh)
#   /boot/limine/           Limine payload + limine.conf
#   /EFI/BOOT/BOOTX64.EFI   Limine UEFI fallback
# The live rootfs also carries /opt/omnios/repo (offline .omni repo) and
# /opt/omnios/base.squashfs, which Calamares unpackfs + the omnios job
# consume during installation.
set -euo pipefail
HERE="$(cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$HERE/.."
VERSION="$(cat "$ROOT/version")"
OUT=${OUT:-"$HERE/release"}; mkdir -p "$OUT"
ISO="$OUT/omnios-$VERSION-x86_64.iso"
LIVE_DEBUG=${OMNI_LIVE_DEBUG:-0}
ROOTFS=${ROOTFS:-"$ROOT/work/rootfs"}
REPO=${REPO:-"$ROOT/work/repo"}
BASE_SQFS=${BASE_SQFS:-"$ROOT/work/iso-staging/base.squashfs"}
CALAMARES_PREFIX=${CALAMARES_PREFIX:-}
for c in xorriso mksquashfs cc; do
  command -v $c >/dev/null || { echo "missing tool: $c (install xorriso squashfs-tools gcc)" >&2; exit 1; }
done
LIMINE_DIR=$(ls -d "$ROOTFS/usr/share/limine" "$ROOT/work/limine-bin/limine-binary" 2>/dev/null | head -1)
[[ -n $LIMINE_DIR && -f $LIMINE_DIR/limine-bios-cd.bin && -f $LIMINE_DIR/limine-uefi-cd.bin && -f $LIMINE_DIR/BOOTX64.EFI ]] || { echo "missing Limine boot files (build the limine recipe or unpack limine-binary in work/limine-bin)" >&2; exit 1; }
[[ -f $LIMINE_DIR/limine-bios.sys && -f $LIMINE_DIR/limine.c ]] || { echo "missing Limine payload or limine.c in $LIMINE_DIR" >&2; exit 1; }
[[ -d $ROOTFS ]] || { echo "no base rootfs at $ROOTFS; run make lfs-base first" >&2; exit 1; }
[[ -f $BASE_SQFS ]] || { echo "no base.squashfs at $BASE_SQFS; run make lfs-base first" >&2; exit 1; }
[[ -d $REPO && -s $REPO/index.txt ]] || { echo "no package repo index at $REPO; run make dogfood first" >&2; exit 1; }
# Repo closure: every indexed file must exist, and the packages both
# installers require must be present (a stale .omni in the repo must not
# mask a missing recipe).
while IFS= read -r line; do
  line=${line%$'\r'}
  [[ -n $line ]] || continue
  entry=""
  read -r -a _parts <<<"$line"
  for _tok in "${_parts[@]}"; do
    if [[ $_tok == *.omni ]]; then entry=$_tok; break; fi
  done
  [[ -n $entry ]] || { echo "invalid repo index line: $line" >&2; exit 1; }
  [[ -f $REPO/$entry ]] || { echo "repo index lists missing file: $entry" >&2; exit 1; }
done < "$REPO/index.txt"
for need in limine meta-magikos sway foot fish sddm libwacom libgudev pam \
            at-spi2-core cups brave-origin libx11 \
            pipewire wireplumber pulseaudio libsndfile lua; do
  grep -qE "(^|[[:space:]])$need-[^[:space:]]*\.omni$" "$REPO/index.txt" || {
    echo "repo closure missing $need; run make dogfood first" >&2; exit 1
  }
done
# Deterministic kernel choice: the stock LFS kernel wins over optional
# CachyOS kernels (alphabetical head -1 could pick the wrong one).
STOCK_VER=$(sed -n 's/^LINUX_VER=//p' "$ROOT/lfs/versions.env" | head -1)
if [[ -n $STOCK_VER && -f $ROOTFS/boot/vmlinuz-$STOCK_VER ]]; then
  KERNEL_SELECTED=vmlinuz-$STOCK_VER
else
  mapfile -t _cands < <(find "$ROOTFS/boot" -maxdepth 1 -type f -name 'vmlinuz-*' -printf '%f\n' | sort)
  KERNEL_SELECTED=${_cands[0]:-}
fi
[[ -n $KERNEL_SELECTED ]] || { echo "no kernel image in $ROOTFS/boot; run make lfs-base first" >&2; exit 1; }
if [[ $BASE_SQFS -ot $ROOTFS/boot/$KERNEL_SELECTED ]]; then
  echo "base.squashfs is older than $KERNEL_SELECTED; run make base-squashfs" >&2
  exit 1
fi

# Stage on the work filesystem (not /tmp, which is often a small tmpfs
# too small for a 4+ GiB squashfs + ISO) and skip build-only trees up front
# so we never copy tens of GiB of sources/toolchain just to delete them.
STAGE=$(mktemp -d "${OMNI_ISO_TMP:-"$ROOT/work"}/iso-build.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/rootfs-copy"
# Copy the assembled rootfs, skipping mounted pseudo-filesystems (copying
# /proc would recurse into the host's process tree and never finish).
tar -C "$ROOTFS" --exclude=./proc --exclude=./sys --exclude=./dev --exclude=./run \
  --exclude=./tmp --exclude=./tools --exclude=./sources --exclude=./src --exclude=./kbuild \
  -cf - . | tar -C "$STAGE/rootfs-copy" -xf -
mkdir -p "$STAGE/rootfs-copy"/{proc,sys,dev,run,tmp}
# Live-only additions: offline repo + installable base image.
mkdir -p "$STAGE/rootfs-copy/opt/omnios/repo"
cp -a "$REPO"/. "$STAGE/rootfs-copy/opt/omnios/repo/"
cp -a "$BASE_SQFS" "$STAGE/rootfs-copy/opt/omnios/base.squashfs"
# Calamares (optional GUI installer; TUI is the default). When the source
# tree is present its files must copy completely (fail closed): a partial
# copy ships a dead/misconfigured GUI installer behind a green build.
if [[ -d "$ROOT/calamares" ]]; then
  [[ -f "$ROOT/calamares/settings.conf" ]] || { echo "calamares/settings.conf missing" >&2; exit 1; }
  [[ -d "$ROOT/calamares/modules/omnios" ]] || { echo "calamares/modules/omnios missing" >&2; exit 1; }
  mkdir -p "$STAGE/rootfs-copy/etc/calamares/modules" "$STAGE/rootfs-copy/usr/lib/calamares/modules" "$STAGE/rootfs-copy/usr/share/calamares/branding"
  cp -a "$ROOT/calamares/settings.conf" "$STAGE/rootfs-copy/etc/calamares/settings.conf"
  cp -a "$ROOT/calamares/modules/omnios" "$STAGE/rootfs-copy/usr/lib/calamares/modules/"
  rm -rf "$STAGE/rootfs-copy/usr/lib/calamares/modules/omnios/__pycache__"
  cp -a "$ROOT/calamares/modules"/*/*.conf "$STAGE/rootfs-copy/etc/calamares/modules/"
  cp -a "$ROOT/calamares/branding/omnios" "$STAGE/rootfs-copy/usr/share/calamares/branding/"
fi
if [[ -n $CALAMARES_PREFIX ]]; then
  mkdir -p "$STAGE/rootfs-copy/usr"
  cp -a "$CALAMARES_PREFIX"/. "$STAGE/rootfs-copy/usr/"
fi
# Live-only boot files: start TUI installer by default (GUI Calamares opt-in).
cp -a "$HERE/live-overlay/." "$STAGE/rootfs-copy/"
# Fresh machine-id on each live boot; installed systems get one from the installer.
chmod 644 "$STAGE/rootfs-copy/etc/machine-id" 2>/dev/null || true
: > "$STAGE/rootfs-copy/etc/machine-id"
# Diagnostic serial dump, root serial login and verbose logs are opt-in.
if [[ $LIVE_DEBUG == 1 ]]; then
  sed -i 's/^root:[^:]*:/root::/' "$STAGE/rootfs-copy/etc/shadow"
else
  rm -f "$STAGE/rootfs-copy/usr/bin/omnios-live-debug.sh"
  rm -rf "$STAGE/rootfs-copy/etc/systemd/system/systemd-logind.service.d"
  sed -i '/ExecStartPost=.*omnios-live-debug/d' \
    "$STAGE/rootfs-copy/etc/systemd/system/omnios-live.service"
  sed -i 's/sway --debug/sway/' \
    "$STAGE/rootfs-copy/etc/systemd/system/omnios-live.service" 2>/dev/null || true
  sed -i 's|/usr/bin/calamares -D 8|/usr/bin/calamares|' \
    "$STAGE/rootfs-copy/etc/omnios-live/sway.conf" 2>/dev/null || true
fi
mkdir -p "$STAGE/rootfs-copy/etc/systemd/system/multi-user.target.wants"
ln -sfn /etc/systemd/system/omnios-live.service \
  "$STAGE/rootfs-copy/etc/systemd/system/multi-user.target.wants/omnios-live.service"
# Stop auto-started getty on tty1 so the live session owns the seat.
ln -sfn /dev/null "$STAGE/rootfs-copy/etc/systemd/system/getty@tty1.service"
# systemd-vconsole-setup reloads the keymap/font on /dev/tty0 for every vtcon
# uevent; on graphical/DRM consoles that ioctl path can hang early boot, and
# the live ISO only uses the default "us" keymap anyway.
ln -sfn /dev/null "$STAGE/rootfs-copy/etc/systemd/system/systemd-vconsole-setup.service"
# Preflight the proven live stack: TUI installer + omni + desktop runtime.
for b in usr/bin/sway usr/bin/foot usr/bin/omni usr/bin/omnios-live-tui; do
  [[ -x "$STAGE/rootfs-copy/$b" ]] || {
    echo "missing /$b in live rootfs (dogfood-install the desktop packages into ROOTFS first)" >&2
    exit 1
  }
done
# Calamares is optional (GUI mode). When present, require its D-Bus helper.
if [[ -x "$STAGE/rootfs-copy/usr/bin/calamares" ]]; then
  [[ -f "$STAGE/rootfs-copy/usr/libexec/dbus-daemon-launch-helper" ]] || {
    echo "missing /usr/libexec/dbus-daemon-launch-helper in live rootfs; Calamares cannot detect disks" >&2
    exit 1
  }
fi
_ship_kernel=$KERNEL_SELECTED
_ship_kver=${_ship_kernel#vmlinuz-}
[[ -d "$STAGE/rootfs-copy/usr/lib/modules/$_ship_kver" ]] || {
  echo "kernel/modules mismatch: shipping $_ship_kernel but no /usr/lib/modules/$_ship_kver in rootfs" >&2
  exit 1
}
# The live session owns the seat; a dogfooded rootfs may have SDDM
# enabled, which would race omnios-live for it.
ln -sfn /dev/null "$STAGE/rootfs-copy/etc/systemd/system/sddm.service"
# Scrub build/user state from a dogfooded rootfs before it ships.
rm -rf "$STAGE/rootfs-copy/root"/* "$STAGE/rootfs-copy/root"/.[!.]* \
       "$STAGE/rootfs-copy/home"/* "$STAGE/rootfs-copy/tmp"/* \
       "$STAGE/rootfs-copy/kbuild" "$STAGE/rootfs-copy/src" \
       "$STAGE/rootfs-copy/tools" "$STAGE/rootfs-copy/sources" 2>/dev/null || true
rm -f "$STAGE/rootfs-copy"/etc/ssh/ssh_host_*_key* 2>/dev/null || true
# Dracut's initrd-release must never ship in the live root: systemd would
# boot PID 1 in initrd mode (initrd.target) and initrd-switch-root would
# fail into the emergency shell. Defence in depth alongside 03-boot.sh.
rm -f "$STAGE/rootfs-copy/etc/initrd-release" \
      "$STAGE/rootfs-copy/usr/lib/initrd-release"
if [[ -L $STAGE/rootfs-copy/usr/lib/os-release ]]; then
  rm -f "$STAGE/rootfs-copy/usr/lib/os-release"
  cp -a "$HERE/../rootfs-overlay/etc/os-release" "$STAGE/rootfs-copy/usr/lib/os-release"
  ln -sfn ../usr/lib/os-release "$STAGE/rootfs-copy/etc/os-release"
fi
# A dracut run can also repoint usr/lib default.target at initrd.target in
# the copied rootfs; the live root must boot multi-user.target.
ln -sfn multi-user.target "$STAGE/rootfs-copy/usr/lib/systemd/system/default.target"
# Regenerate the loader cache in the copy (a stale copied cache missing
# e.g. libpython breaks python3 until ldconfig.service runs at boot).
ldconfig -r "$STAGE/rootfs-copy" 2>/dev/null || true

KERNEL=$KERNEL_SELECTED
mksquashfs "$STAGE/rootfs-copy" "$STAGE/omnios.squashfs" -all-root \
  -pseudo-override -p "usr/libexec/dbus-daemon-launch-helper m 4750 0 106" \
  -comp zstd ${OMNI_SQFS_LEVEL:+-Xcompression-level "$OMNI_SQFS_LEVEL"} -b 1M -quiet
cp "$ROOTFS/boot/$KERNEL" "$STAGE/$KERNEL"
# Live initramfs: static busybox + init script (cpio.gz)
mkdir -p "$STAGE/initramfs/bin" "$STAGE/initramfs/proc" "$STAGE/initramfs/sys" "$STAGE/initramfs/dev" "$STAGE/initramfs/run"
BUSYBOX=$( { ls "$ROOTFS/usr/bin/busybox" "$ROOTFS/bin/busybox" 2>/dev/null || true; } | head -1)
[[ -n $BUSYBOX ]] || { echo "missing busybox in $ROOTFS for live initramfs" >&2; exit 1; }
cp "$BUSYBOX" "$STAGE/initramfs/bin/busybox"
for a in sh ash mount umount sleep switch_root mkdir cat ls blkid modprobe dmesg poweroff reboot echo grep sed awk true false; do
  ln -sfn busybox "$STAGE/initramfs/bin/$a"
done
install -m755 "$HERE/initramfs-init.sh" "$STAGE/initramfs/init"
( cd "$STAGE/initramfs" && find . | cpio -o -H newc 2>/dev/null | gzip -9 > "$STAGE/initramfs.img" )

# Limine hybrid ISO layout (BIOS + UEFI)
mkdir -p "$STAGE/iso/boot/limine" "$STAGE/iso/EFI/BOOT"
cp "$LIMINE_DIR/limine-bios.sys" "$LIMINE_DIR/limine-bios-cd.bin" \
   "$LIMINE_DIR/limine-uefi-cd.bin" "$STAGE/iso/boot/limine/"
cp "$LIMINE_DIR/BOOTX64.EFI" "$STAGE/iso/EFI/BOOT/BOOTX64.EFI"
cp "$STAGE/$KERNEL" "$STAGE/iso/$KERNEL"
cp "$STAGE/initramfs.img" "$STAGE/iso/initramfs.img"
cp "$STAGE/omnios.squashfs" "$STAGE/iso/omnios.squashfs"
# Live-boot hardening for real hardware and VMs:
#   plymouth.enable=0            skip plymouthd's DRM/VT handoff (can wedge
#                                plymouth-quit-wait.service forever)
#   nomodeset (default entries)  avoid kernel DRM modeset hangs; KMS variants
#                                remain available in entries 2 and 4
#   systemd.show_status=false    avoid PID 1 blocking on console writes when
#                                a VT/serial console is unresponsive
#   systemd.log_level=warning    cut console log traffic during coldplug
# Graphical entries only when Calamares is actually present in the live
# rootfs; a missing GUI installer must not produce a dead menu entry.
LIVE_GUI_ENTRIES=""
if [[ -x "$STAGE/rootfs-copy/usr/bin/calamares" ]]; then
  LIVE_GUI_ENTRIES="
/OmniOS Live (graphical Calamares installer)
    protocol: linux
    kernel_path: boot():/$KERNEL
    cmdline: plymouth.enable=0 nomodeset systemd.show_status=false systemd.log_level=warning omnios.live=LABEL=OMNIOS_LIVE omnios.live.gui=1 console=tty0 console=ttyS0,115200
    module_path: boot():/initramfs.img

/OmniOS Live (graphical Calamares installer, KMS)
    protocol: linux
    kernel_path: boot():/$KERNEL
    cmdline: plymouth.enable=0 systemd.show_status=false systemd.log_level=warning omnios.live=LABEL=OMNIOS_LIVE omnios.live.gui=1 console=tty0 console=ttyS0,115200
    module_path: boot():/initramfs.img"
fi
cat > "$STAGE/iso/boot/limine/limine.conf" <<EOF
timeout: 5
default_entry: 1

/OmniOS Live (text TUI installer)
    protocol: linux
    kernel_path: boot():/$KERNEL
    cmdline: plymouth.enable=0 nomodeset systemd.show_status=false systemd.log_level=warning omnios.live=LABEL=OMNIOS_LIVE omnios.live.tui=1 console=tty0 console=ttyS0,115200
    module_path: boot():/initramfs.img

/OmniOS Live (text TUI installer, KMS)
    protocol: linux
    kernel_path: boot():/$KERNEL
    cmdline: plymouth.enable=0 systemd.show_status=false systemd.log_level=warning omnios.live=LABEL=OMNIOS_LIVE omnios.live.tui=1 console=tty0 console=ttyS0,115200
    module_path: boot():/initramfs.img
${LIVE_GUI_ENTRIES}
EOF
cc -O2 -o "$STAGE/limine" "$LIMINE_DIR/limine.c"
xorriso -as mkisofs -iso-level 3 -full-iso9660-filenames -R -r -J -volid OMNIOS_LIVE \
  -b boot/limine/limine-bios-cd.bin -no-emul-boot \
  -boot-load-size 4 -boot-info-table \
  --efi-boot boot/limine/limine-uefi-cd.bin -efi-boot-part --efi-boot-image \
  --protective-msdos-label \
  "$STAGE/iso" -o "$ISO"
"$STAGE/limine" bios-install "$ISO"
echo "==> built $ISO"
ls -lh "$ISO"
