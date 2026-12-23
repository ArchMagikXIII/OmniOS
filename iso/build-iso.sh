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
[[ -d $REPO ]] || { echo "no package repo at $REPO; run make packages first" >&2; exit 1; }

STAGE=$(mktemp -d); trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/rootfs-copy"
# Copy the assembled rootfs, skipping mounted pseudo-filesystems (copying
# /proc would recurse into the host's process tree and never finish).
tar -C "$ROOTFS" --exclude=./proc --exclude=./sys --exclude=./dev --exclude=./run \
  -cf - . | tar -C "$STAGE/rootfs-copy" -xf -
mkdir -p "$STAGE/rootfs-copy"/{proc,sys,dev,run,tmp}
# Live-only additions: offline repo + installable base image + Calamares config
mkdir -p "$STAGE/rootfs-copy/opt/omnios/repo" "$STAGE/rootfs-copy/etc/calamares"
cp -a "$REPO"/. "$STAGE/rootfs-copy/opt/omnios/repo/"
cp -a "$BASE_SQFS" "$STAGE/rootfs-copy/opt/omnios/base.squashfs"
cp -a "$ROOT/calamares/settings.conf" "$STAGE/rootfs-copy/etc/calamares/settings.conf"
mkdir -p "$STAGE/rootfs-copy/etc/calamares/modules" "$STAGE/rootfs-copy/usr/lib/calamares/modules" "$STAGE/rootfs-copy/usr/share/calamares/branding"
# Custom module code goes to Calamares' local module path.
cp -a "$ROOT/calamares/modules/omnios" "$STAGE/rootfs-copy/usr/lib/calamares/modules/"
rm -rf "$STAGE/rootfs-copy/usr/lib/calamares/modules/omnios/__pycache__"
# Module configuration files are read flat from /etc/calamares/modules.
cp -a "$ROOT/calamares/modules"/*/*.conf "$STAGE/rootfs-copy/etc/calamares/modules/"
cp -a "$ROOT/calamares/branding/omnios" "$STAGE/rootfs-copy/usr/share/calamares/branding/"
if [[ -n $CALAMARES_PREFIX ]]; then
  mkdir -p "$STAGE/rootfs-copy/usr"
  cp -a "$CALAMARES_PREFIX"/. "$STAGE/rootfs-copy/usr/" 2>/dev/null || true
fi
# Live-only boot files: start Sway + Calamares as a logind session on tty1.
cp -a "$HERE/live-overlay/." "$STAGE/rootfs-copy/"
# Fresh machine-id on each live boot; installed systems get one from Calamares.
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
    "$STAGE/rootfs-copy/etc/systemd/system/omnios-live.service"
  sed -i 's|/usr/bin/calamares -D 8|/usr/bin/calamares|' \
    "$STAGE/rootfs-copy/etc/omnios-live/sway.conf"
fi
mkdir -p "$STAGE/rootfs-copy/etc/systemd/system/multi-user.target.wants"
ln -sfn /etc/systemd/system/omnios-live.service \
  "$STAGE/rootfs-copy/etc/systemd/system/multi-user.target.wants/omnios-live.service"
# Stop auto-started getty on tty1 so the live session owns the seat.
ln -sfn /dev/null "$STAGE/rootfs-copy/etc/systemd/system/getty@tty1.service"
# The live Sway config launches Calamares directly (no autostart duplicate);
# fail early instead of
# booting to a desktop that cannot start the installer.
[[ -x "$STAGE/rootfs-copy/usr/bin/calamares" ]] || {
  echo "missing /usr/bin/calamares in live rootfs (install the calamares package or set CALAMARES_PREFIX)" >&2
  exit 1
}
# Calamares/KPMcore runs privileged partition helpers through the D-Bus
# system bus, which needs the setuid launch helper to run a root service.
[[ -f "$STAGE/rootfs-copy/usr/libexec/dbus-daemon-launch-helper" ]] || {
  echo "missing /usr/libexec/dbus-daemon-launch-helper in live rootfs; Calamares cannot detect disks" >&2
  exit 1
}
# Preflight the proven live stack instead of booting to a broken desktop:
# Sway + foot + omni must be in the rootfs, Calamares modules present,
# and the kernel's modules must match the kernel image being shipped.
for b in usr/bin/sway usr/bin/foot usr/bin/omni; do
  [[ -x "$STAGE/rootfs-copy/$b" ]] || {
    echo "missing /$b in live rootfs (dogfood-install the desktop packages into ROOTFS first)" >&2
    exit 1
  }
done
[[ -d "$STAGE/rootfs-copy/usr/lib/calamares/modules" ]] || {
  echo "missing Calamares modules in live rootfs" >&2
  exit 1
}
_ship_kernel=$(basename "$(ls "$ROOTFS"/boot/vmlinuz-* | head -1)")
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

KERNEL=$(basename "$(ls "$ROOTFS"/boot/vmlinuz-* | head -1)")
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
cat > "$STAGE/iso/boot/limine/limine.conf" <<EOF
timeout: 5
default_entry: 1

/OmniOS Live (Calamares installer)
    protocol: linux
    kernel_path: boot():/$KERNEL
    cmdline: omnios.live=LABEL=OMNIOS_LIVE console=tty0 console=ttyS0,115200
    module_path: boot():/initramfs.img

/OmniOS Live (text TUI installer, no Sway)
    protocol: linux
    kernel_path: boot():/$KERNEL
    cmdline: omnios.live=LABEL=OMNIOS_LIVE omnios.live.tui=1 console=tty0 console=ttyS0,115200
    module_path: boot():/initramfs.img

/OmniOS Live (nomodeset, if display hangs)
    protocol: linux
    kernel_path: boot():/$KERNEL
    cmdline: omnios.live=LABEL=OMNIOS_LIVE nomodeset console=tty0 console=ttyS0,115200
    module_path: boot():/initramfs.img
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
