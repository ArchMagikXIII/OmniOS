#!/bin/bash
# Assemble omnios-<version>-x86_64.iso with xorriso + systemd-boot.
# Inputs (all produced by earlier stages):
#   work/rootfs            LFS base (lfs/build-base.sh)
#   work/repo/*.omni       packages (packages/build-packages.sh)
#   work/iso-staging/base.squashfs
# Layout on the ISO:
#   /omnios.squashfs        live rootfs (base + Calamares + offline repo)
#   /boot/vmlinuz-*         kernel from the base build
#   /boot/initramfs.img     live initramfs (iso/initramfs-init.sh)
#   efiboot.img             FAT ESP image (systemd-boot + loader entries)
#   syslinux/               BIOS boot
# The live rootfs also carries /opt/omnios/repo (offline .omni repo) and
# /opt/omnios/base.squashfs, which Calamares unpackfs + the omnios job
# consume during installation.
set -euo pipefail
HERE="$(cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$HERE/.."
VERSION="$(cat "$ROOT/version")"
OUT="$HERE/release"; mkdir -p "$OUT"
ISO="$OUT/omnios-$VERSION-x86_64.iso"
ROOTFS=${ROOTFS:-"$ROOT/work/rootfs"}
REPO=${REPO:-"$ROOT/work/repo"}
BASE_SQFS=${BASE_SQFS:-"$ROOT/work/iso-staging/base.squashfs"}
CALAMARES_PREFIX=${CALAMARES_PREFIX:-}
for c in xorriso mksquashfs mkfs.vfat mcopy; do
  command -v $c >/dev/null || { echo "missing tool: $c (install xorriso squashfs-tools dosfstools mtools)" >&2; exit 1; }
done
[[ -d $ROOTFS ]] || { echo "no base rootfs at $ROOTFS; run make lfs-base first" >&2; exit 1; }
[[ -f $BASE_SQFS ]] || { echo "no base.squashfs at $BASE_SQFS; run make lfs-base first" >&2; exit 1; }
[[ -d $REPO ]] || { echo "no package repo at $REPO; run make packages first" >&2; exit 1; }

STAGE=$(mktemp -d); trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/rootfs-copy"
cp -a "$ROOTFS"/. "$STAGE/rootfs-copy/"
# Live-only additions: offline repo + installable base image + Calamares config
mkdir -p "$STAGE/rootfs-copy/opt/omnios/repo" "$STAGE/rootfs-copy/etc/calamares"
cp -a "$REPO"/. "$STAGE/rootfs-copy/opt/omnios/repo/"
cp -a "$BASE_SQFS" "$STAGE/rootfs-copy/opt/omnios/base.squashfs"
cp -a "$ROOT/calamares/settings.conf" "$STAGE/rootfs-copy/etc/calamares/settings.conf"
mkdir -p "$STAGE/rootfs-copy/etc/calamares/modules" "$STAGE/rootfs-copy/usr/share/calamares/branding"
for m in partition mount unpackfs bootloader packagechooser omnios; do
  cp -a "$ROOT/calamares/modules/$m" "$STAGE/rootfs-copy/etc/calamares/modules/"
done
cp -a "$ROOT/calamares/branding/omnios" "$STAGE/rootfs-copy/usr/share/calamares/branding/"
if [[ -n $CALAMARES_PREFIX ]]; then
  mkdir -p "$STAGE/rootfs-copy/usr"
  cp -a "$CALAMARES_PREFIX"/. "$STAGE/rootfs-copy/usr/" 2>/dev/null || true
fi
# Live session starts Calamares (autologin handled by live getty/udev rule)
cat > "$STAGE/rootfs-copy/etc/skel/.config/autostart/omnios-calamares.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Install OmniOS
Exec=/usr/bin/calamares
EOF
mkdir -p "$STAGE/rootfs-copy/etc/skel/.config/autostart"

KERNEL=$(basename "$(ls "$ROOTFS"/boot/vmlinuz-* | head -1)")
mksquashfs "$STAGE/rootfs-copy" "$STAGE/omnios.squashfs" \
  -comp zstd -b 1M -quiet
cp "$ROOTFS/boot/$KERNEL" "$STAGE/$KERNEL"
# Live initramfs: static busybox + init script (cpio.gz)
mkdir -p "$STAGE/initramfs/bin" "$STAGE/initramfs/proc" "$STAGE/initramfs/sys" "$STAGE/initramfs/dev" "$STAGE/initramfs/run"
cp "$ROOTFS/usr/bin/busybox" "$STAGE/initramfs/bin/" 2>/dev/null || \
  cp "$ROOTFS/bin/busybox" "$STAGE/initramfs/bin/"
install -m755 "$HERE/initramfs-init.sh" "$STAGE/initramfs/init"
( cd "$STAGE/initramfs" && find . | cpio -o -H newc 2>/dev/null | gzip -9 > "$STAGE/initramfs.img" )

# EFI boot image with systemd-boot
ESP="$STAGE/efiboot.img"; rm -f "$ESP"
dd if=/dev/zero of="$ESP" bs=1M count=64 status=none
mkfs.vfat -F 32 -n OMNIOS_EFI "$ESP" >/dev/null
mkdir -p "$STAGE/esp/EFI/BOOT" "$STAGE/esp/loader/entries"
cp "$ROOTFS/usr/lib/systemd/boot/efi/systemd-bootx64.efi" "$STAGE/esp/EFI/BOOT/BOOTX64.EFI" 2>/dev/null || \
  echo "WARNING: systemd-bootx64.efi not in rootfs; using placeholder" >&2
cp "$STAGE/$KERNEL" "$STAGE/esp/$KERNEL"; cp "$STAGE/initramfs.img" "$STAGE/esp/initramfs.img"
cat > "$STAGE/esp/loader/entries/omnios-live.conf" <<EOF
title   OmniOS Live (Calamares installer)
linux   /$KERNEL
initrd  /initramfs.img
options omnios.live=LABEL=OMNIOS_LIVE quiet splash
EOF
printf "default omnios-live.conf\ntimeout 5\n" > "$STAGE/esp/loader/loader.conf"
mcopy -i "$ESP" -s "$STAGE/esp"/* :: >/dev/null 2>&1 || true

mkdir -p "$STAGE/iso/boot/syslinux"
cp "$STAGE/$KERNEL" "$STAGE/iso/$KERNEL"
cp "$STAGE/initramfs.img" "$STAGE/iso/initramfs.img"
cp "$STAGE/omnios.squashfs" "$STAGE/iso/omnios.squashfs"
cp "$ESP" "$STAGE/iso/efiboot.img"
cat > "$STAGE/iso/syslinux/syslinux.cfg" <<EOF
LABEL omnios
  MENU LABEL OmniOS Live Installer
  LINUX /$KERNEL
  INITRD /initramfs.img
  APPEND omnios.live=LABEL=OMNIOS_LIVE
EOF

xorriso -as mkisofs -iso-level 3 -full-iso9660-filenames \
  -volid OMNIOS_LIVE -J -R \
  -eltorito-alt-boot -e efiboot.img -no-emul-boot -isohybrid-gpt-basdat \
  -isohybrid-mbr /usr/share/syslinux/mbr/mbr.bin \
  -isohybrid-gpt-basdat \
  --protective-msdos-label -partition_offset 16 \
  -append_partition 2 0xef "$STAGE/iso/efiboot.img" \
  -o "$ISO" "$STAGE/iso"
echo "==> built $ISO"
ls -lh "$ISO"
