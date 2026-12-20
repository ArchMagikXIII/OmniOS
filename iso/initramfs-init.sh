#!/bin/sh
# OmniOS live initramfs /init (busybox sh, static busybox from the base).
# Finds the OmniOS live media (LABEL=OMNIOS_LIVE, kernel cmdline
# omnios.live=LABEL=...), mounts its squashfs rootfs, and switch_roots
# into it. Deliberately independent of archiso: the ISO layout is ours
# (omnios.squashfs + kernel/initramfs at the ISO root).
set -u
export PATH=/bin:/sbin:/usr/bin:/usr/sbin
mkdir -p /proc /sys /dev /run/mnt
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev 2>/dev/null || true

LABEL=OMNIOS_LIVE
for arg in $(cat /proc/cmdline); do
  case $arg in omnios.live=*) LABEL=${arg#omnios.live=} ;; esac
done

dev=""
for i in 1 2 3 4 5 6 7 8 9 10 15 20 30; do
  # blkid by LABEL if available, else probe common devices
  if command -v blkid >/dev/null; then
    dev=$(blkid -L "$LABEL" 2>/dev/null || true)
  fi
  [ -n "$dev" ] && break
  for cand in /dev/sr0 /dev/sr1 /dev/sd*/part* /dev/loop*; do
    [ -b "$cand" ] || continue
    mount -t iso9660 -o ro "$cand" /run/mnt 2>/dev/null && \
      [ -f /run/mnt/omnios.squashfs ] && { dev=$cand; break; }
    umount /run/mnt 2>/dev/null || true
  done
  [ -n "$dev" ] && break
  sleep 1
done

if [ -z "$dev" ]; then
  echo "OmniOS live: media (still labelled $LABEL) not found; dropping to shell" >&2
  exec sh
fi
mount -t iso9660 -o ro "$dev" /run/mnt 2>/dev/null || \
  mount -t vfat -o ro "$dev" /run/mnt 2>/dev/null || true
mkdir -p /run/newroot
mount -t squashfs -o loop /run/mnt/omnios.squashfs /run/newroot
exec switch_root /run/newroot /sbin/init
