#!/bin/sh
# OmniOS live initramfs /init (busybox sh, static busybox from the base).
# Finds the OmniOS live media (LABEL=OMNIOS_LIVE, kernel cmdline
# omnios.live=LABEL=...), mounts its squashfs rootfs read-only, puts a
# writable tmpfs overlay on top (live root is RAM-backed, so systemd,
# logind and omnios-live-tui can write), and switch_roots into it.
# Deliberately independent of archiso: the ISO layout is ours
# (omnios.squashfs + kernel/initramfs at the ISO root).
set -u
export PATH=/bin:/sbin:/usr/bin:/usr/sbin
mkdir -p /proc /sys /dev /run/mnt /run/newroot /run/ovl /run/root
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev 2>/dev/null || true

LABEL=OMNIOS_LIVE
for arg in $(cat /proc/cmdline); do
  case $arg in omnios.live=*) LABEL=${arg#omnios.live=} ;; esac
done
# cmdline is omnios.live=LABEL=OMNIOS_LIVE; blkid -L wants the bare label.
BLKID_LABEL=${LABEL#LABEL=}

# USB/NVMe storage may be modules on kernels without them built in
# (the shipped fragment forces them =y); try loading when available.
if command -v modprobe >/dev/null; then
  for m in xhci_pci ehci_pci ohci_pci usb_storage uas sd_mod sr_mod nvme mmc_block sdhci sdhci_pci mpi3mr; do
    modprobe "$m" 2>/dev/null || true
  done
fi

# Try one candidate device: gate on blkid TYPE (iso9660/vfat only --
# blindly mounting iso9660 on every block device spams the console with
# "isofs_fill_super: bread failed" on bare metal), then mount iso9660
# or vfat (a stick with the ISO files copied onto FAT32) and verify the
# live squashfs is actually there. Leaves /run/mnt mounted on success.
try_dev() {
  _d=$1
  [ -b "$_d" ] || return 1
  if command -v blkid >/dev/null; then
    # BusyBox blkid has no -o/-s options in this build; plain output is
    # 'dev: LABEL="..." TYPE="iso9660"'. Gate on substring match.
    _t=$(blkid "$_d" 2>/dev/null || true)
    case $_t in
      *TYPE=\"iso9660\"*|*TYPE=\"vfat\"*|*TYPE=\"exfat\"*) ;;
      *) return 1 ;;
    esac
  fi
  mount -t iso9660 -o ro "$_d" /run/mnt 2>/dev/null && \
    [ -f /run/mnt/omnios.squashfs ] && return 0
  umount /run/mnt 2>/dev/null || true
  mount -t vfat -o ro "$_d" /run/mnt 2>/dev/null && \
    [ -f /run/mnt/omnios.squashfs ] && return 0
  umount /run/mnt 2>/dev/null || true
  mount -t exfat -o ro "$_d" /run/mnt 2>/dev/null && \
    [ -f /run/mnt/omnios.squashfs ] && return 0
  umount /run/mnt 2>/dev/null || true
  return 1
}

dev=""
_tries=0
while [ $_tries -lt 40 ]; do
  _tries=$((_tries + 1))
  # Probe whole devices and partitions: CD (sr*), USB/SATA (sd*),
  # NVMe (nvmeXnY, nvmeXnYpN), MMC (mmcblkN, mmcblkNpN), loop.
  for cand in /dev/sr0 /dev/sr1 /dev/sd* /dev/nvme* /dev/mmcblk* /dev/loop*; do
    if try_dev "$cand"; then
      dev=$cand
      break
    fi
  done
  [ -n "$dev" ] && break
  sleep 1
done

if [ -z "$dev" ]; then
  echo "OmniOS live: media (still labelled $LABEL) not found; dropping to shell" >&2
  exec sh
fi
# try_dev left the media mounted on success; only mount if not already there.
if [ ! -f /run/mnt/omnios.squashfs ]; then
  mount -t iso9660 -o ro "$dev" /run/mnt 2>/dev/null || \
    mount -t vfat -o ro "$dev" /run/mnt 2>/dev/null || \
    mount -t exfat -o ro "$dev" /run/mnt 2>/dev/null || true
fi
mount -t squashfs -o loop /run/mnt/omnios.squashfs /run/newroot || \
  { echo "OmniOS live: failed to mount omnios.squashfs" >&2; exec sh; }

# Writable RAM overlay so the live system behaves like a normal (rw) root.
mount -t tmpfs -o mode=0755,size=4G tmpfs /run/ovl
mkdir -p /run/ovl/upper /run/ovl/work
mount -t overlay overlay \
  -o lowerdir=/run/newroot,upperdir=/run/ovl/upper,workdir=/run/ovl/work \
  /run/root || { echo "OmniOS live: overlay mount failed" >&2; exec sh; }

# Keep backing mounts alive inside the new root before switch_root deletes
# the initramfs root tree.
mkdir -p /run/root/var/lib/omnios-live/lower \
         /run/root/var/lib/omnios-live/overlay \
         /run/root/var/lib/omnios-live/cdrom
mount -o move /run/newroot /run/root/var/lib/omnios-live/lower 2>/dev/null || true
mount -o move /run/ovl /run/root/var/lib/omnios-live/overlay 2>/dev/null || true
mount -o move /run/mnt /run/root/var/lib/omnios-live/cdrom 2>/dev/null || true
mount -o move /dev /run/root/dev 2>/dev/null || true
mount -o move /proc /run/root/proc 2>/dev/null || true
mount -o move /sys /run/root/sys 2>/dev/null || true
exec switch_root /run/root /usr/sbin/init
