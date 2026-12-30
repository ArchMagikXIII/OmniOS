#!/bin/bash
# Assemble omnios-<version>-x86_64.iso with xorriso + Limine (BIOS/UEFI).
# Inputs (all produced by earlier stages):
#   work/rootfs            LFS base (lfs/build-base.sh)
#   work/repo/*.omni       packages (packages/build-packages.sh)
#   work/iso-staging/base.squashfs
# Layout on the ISO:
#   /omnios.squashfs        live rootfs (base + TUI installer + offline repo)
#   /boot/vmlinuz-*         kernel from the base build
#   /boot/initramfs.img     live initramfs (iso/initramfs-init.sh)
#   /boot/limine/           Limine payload + limine.conf
#   /EFI/BOOT/BOOTX64.EFI   Limine UEFI fallback
# The live rootfs also carries /opt/omnios/repo (offline .omni repo) and
# /opt/omnios/base.squashfs, which omnios-live-tui consumes during installation.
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
            pipewire wireplumber pulseaudio libsndfile lua mesa nvidia nvidia-utils; do
  grep -qE "(^|[[:space:]])$need-[^[:space:]]*\.omni$" "$REPO/index.txt" || {
    echo "repo closure missing $need; run make dogfood first" >&2; exit 1
  }
done
# Repo-closure gate: every package reachable from meta-magikos must be
# in the signed repo manifest (via a real package or a PROVIDES alias).
# Catches meta deps that were never built (e.g. brightnessctl) before
# they can fail a fresh install.
python3 "$ROOT/tools/verify-boot-hashes.py" --repo-closure "$REPO" meta-magikos || {
  echo "ERROR: repo dependency closure incomplete; refusing to build an ISO whose install will fail" >&2
  exit 1
}
# Deterministic kernel choice: the stock LFS kernel wins over optional
# CachyOS kernels (alphabetical head -1 could pick the wrong one).
STOCK_VER=$(sed -n 's/^LINUX_VER=//p' "$ROOT/lfs/versions.env" | head -1)
# Hard pin: shipped kernel MUST be the LINUX_VER kernel. The old any-vmlinuz
# fallback could silently ship the wrong image under a mismatched name
# (the Blake2b hash mismatch failure). Fail here, before staging.
[[ -n $STOCK_VER ]] || { echo "ERROR: LINUX_VER not set in lfs/versions.env; refusing to guess a kernel" >&2; exit 1; }
[[ -f $ROOTFS/boot/vmlinuz-$STOCK_VER ]] || { echo "ERROR: pinned kernel boot/vmlinuz-$STOCK_VER missing from ROOTFS; run make lfs-base (03-boot.sh) first" >&2; exit 1; }
KERNEL_SELECTED=vmlinuz-$STOCK_VER
python3 "$ROOT/tools/verify-boot-hashes.py" --kernel-image "$ROOTFS/boot/$KERNEL_SELECTED" --expect-kernel-version "$STOCK_VER" || { echo "ERROR: $KERNEL_SELECTED failed kernel image verification; refusing to build a misnamed/mismatched ISO" >&2; exit 1; }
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
# Live-only boot files: TUI installer only.
cp -a "$HERE/live-overlay/." "$STAGE/rootfs-copy/"
mkdir -p "$STAGE/rootfs-copy/usr/share/omnios"
cp "$ROOT/tools/verify-boot-hashes.py" "$STAGE/rootfs-copy/usr/share/omnios/verify-boot-hashes.py"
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
# Preflight: the install target (base.squashfs) MUST carry the target own omni.
# omnios-live-tui chroots into the unpacked base and runs /usr/bin/omni for
# every package install. A base rebuilt by an older make-base-squashfs
# (omnipm stripped as non-base) fails every install with:
#   /usr/bin/env /usr/bin/omni: no such file or directory
if command -v unsquashfs >/dev/null 2>&1; then
  _base_list=$(unsquashfs -l "$BASE_SQFS" 2>/dev/null || true)
  # herestring, not a pipe: grep -q exits on first match and SIGPIPEs
  # printf under 'set -o pipefail', falsely failing this check.
  grep -qE 'usr/bin/omni$' <<<"$_base_list" || {
    echo "ERROR: $BASE_SQFS has no usr/bin/omni; run make base-squashfs (omnipm must be base) first" >&2
    exit 1
  }
  grep -qE 'site-packages/omni/__main__\.py$' <<<"$_base_list" || {
    echo "ERROR: $BASE_SQFS has no omni python package; refusing to build an un-installable ISO" >&2
    exit 1
  }
  echo "==> base.squashfs carries target omni (usr/bin/omni + site-packages/omni)"
fi
# Preflight the proven live stack: TUI installer + omni + desktop runtime.
for b in usr/bin/sway usr/bin/foot usr/bin/omni usr/bin/omnios-live-tui; do
  [[ -x "$STAGE/rootfs-copy/$b" ]] || {
    echo "missing /$b in live rootfs (dogfood-install the desktop packages into ROOTFS first)" >&2
    exit 1
  }
done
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

# Limine hybrid ISO layout (BIOS + UEFI + optional Secure Boot via shim/MOK)
mkdir -p "$STAGE/iso/boot/limine" "$STAGE/iso/EFI/BOOT"
cp "$LIMINE_DIR/limine-bios.sys" "$LIMINE_DIR/limine-bios-cd.bin" "$STAGE/iso/boot/limine/"
cp "$STAGE/initramfs.img" "$STAGE/iso/initramfs.img"
cp "$STAGE/omnios.squashfs" "$STAGE/iso/omnios.squashfs"
cc -O2 -o "$STAGE/limine" "$LIMINE_DIR/limine.c"

# Locate Secure Boot signing tools & Microsoft-signed shim (system or work/secureboot-tools).
SB_ENABLED=0
SBSIGN=$(command -v sbsign 2>/dev/null || ls "$ROOT/work/secureboot-tools/sbsigntools/usr/bin/sbsign" 2>/dev/null | head -1 || true)
SBVERIFY=$(command -v sbverify 2>/dev/null || ls "$ROOT/work/secureboot-tools/sbsigntools/usr/bin/sbverify" 2>/dev/null | head -1 || true)
SHIM_EFI="${OMNI_SB_SHIM:-}"
[[ -n $SHIM_EFI && -f $SHIM_EFI ]] || SHIM_EFI=$(ls /usr/share/shim-signed/shimx64.efi /usr/lib/efi/shim/*/EFI/fedora/shimx64.efi "$ROOT/work/secureboot-tools/shim-signed/usr/share/shim-signed/shimx64.efi" $ROOT/work/secureboot-tools/shim-x64/usr/lib/efi/shim/*/EFI/fedora/shimx64.efi 2>/dev/null | head -1 || true)
MM_EFI="${OMNI_SB_MM:-}"
[[ -n $MM_EFI && -f $MM_EFI ]] || MM_EFI=$(ls /usr/share/shim-signed/mmx64.efi /usr/lib/efi/shim/*/EFI/fedora/mmx64.efi "$ROOT/work/secureboot-tools/shim-signed/usr/share/shim-signed/mmx64.efi" $ROOT/work/secureboot-tools/shim-x64/usr/lib/efi/shim/*/EFI/fedora/mmx64.efi 2>/dev/null | head -1 || true)
SB_KEY="${OMNI_SB_KEY:-$ROOT/work/keys/omnios-sb.key}"
SB_CERT="${OMNI_SB_CERT:-$ROOT/work/keys/omnios-sb.crt}"
SB_DER="${OMNI_SB_DER:-$ROOT/work/keys/omnios-mok.cer}"
if [[ "${OMNI_SECURE_BOOT:-auto}" != "0" && -x "$SBSIGN" && -x "$SBVERIFY" && -f "$SHIM_EFI" && -f "$MM_EFI" && -f "$SB_KEY" && -f "$SB_CERT" && -f "$SB_DER" ]] \
   && command -v mkfs.fat >/dev/null && command -v mmd >/dev/null && command -v mcopy >/dev/null; then
  SB_ENABLED=1
elif [[ "${OMNI_SECURE_BOOT:-auto}" == "1" ]]; then
  echo "OMNI_SECURE_BOOT=1 but sbsign/sbverify/shim/mkfs.fat/mtools or work/keys/omnios-sb.* are missing" >&2
  exit 1
fi

b2hash() {
  python3 -c 'import hashlib, sys; print(hashlib.blake2b(open(sys.argv[1], "rb").read()).hexdigest())' "$1"
}

if [[ $SB_ENABLED == 1 ]]; then
  echo "==> Signing kernel for UEFI Secure Boot"
  "$SBSIGN" --key "$SB_KEY" --cert "$SB_CERT" --output "$STAGE/iso/$KERNEL" "$STAGE/$KERNEL"
  "$SBVERIFY" --cert "$SB_CERT" "$STAGE/iso/$KERNEL"
  KERNEL_B2="#$(b2hash "$STAGE/iso/$KERNEL")"
  INITRD_B2="#$(b2hash "$STAGE/iso/initramfs.img")"
else
  cp "$STAGE/$KERNEL" "$STAGE/iso/$KERNEL"
  KERNEL_B2=""
  INITRD_B2=""
fi

# Live-boot hardening for real hardware and VMs:
#   plymouth.enable=0            skip plymouthd's DRM/VT handoff (can wedge
#                                plymouth-quit-wait.service forever)
#   nomodeset (default entries)  avoid kernel DRM modeset hangs; KMS variants
#                                remain available in entries 2 and 4
#   systemd.show_status=false    avoid PID 1 blocking on console writes when
#                                a VT/serial console is unresponsive
#   systemd.log_level=warning    cut console log traffic during coldplug
cat > "$STAGE/iso/boot/limine/limine.conf" <<EOF
timeout: 3
default_entry: 1

/OmniOS Live (text TUI installer)
    protocol: linux
    kernel_path: boot():/$KERNEL${KERNEL_B2}
    cmdline: plymouth.enable=0 nomodeset systemd.show_status=false systemd.log_level=warning omnios.live=LABEL=OMNIOS_LIVE omnios.live.tui=1 console=tty0 console=ttyS0,115200
    module_path: boot():/initramfs.img${INITRD_B2}

/OmniOS Live (text TUI installer, KMS)
    protocol: linux
    kernel_path: boot():/$KERNEL${KERNEL_B2}
    cmdline: plymouth.enable=0 systemd.show_status=false systemd.log_level=warning omnios.live=LABEL=OMNIOS_LIVE omnios.live.tui=1 console=tty0 console=ttyS0,115200
    module_path: boot():/initramfs.img${INITRD_B2}
EOF

if [[ $SB_ENABLED == 1 ]]; then
  echo "==> Enrolling limine.conf BLAKE2b checksum & signing Limine"
  CONF_B2=$(b2hash "$STAGE/iso/boot/limine/limine.conf")
  cp "$LIMINE_DIR/BOOTX64.EFI" "$STAGE/limine-unsigned.efi"
  "$STAGE/limine" enroll-config "$STAGE/limine-unsigned.efi" "$CONF_B2"
  "$SBSIGN" --key "$SB_KEY" --cert "$SB_CERT" --output "$STAGE/grubx64.efi" "$STAGE/limine-unsigned.efi"
  "$SBVERIFY" --cert "$SB_CERT" "$STAGE/grubx64.efi"

  cp "$SHIM_EFI" "$STAGE/iso/EFI/BOOT/BOOTX64.EFI"
  cp "$MM_EFI" "$STAGE/iso/EFI/BOOT/mmx64.efi"
  cp "$STAGE/grubx64.efi" "$STAGE/iso/EFI/BOOT/grubx64.efi"
  cp "$SB_DER" "$STAGE/iso/omnios-mok.cer"

  # Build a fresh El Torito FAT16 EFI System Partition containing shim + MokManager + signed Limine.
  EFI_IMG="$STAGE/iso/boot/limine/efi.img"
  truncate -s 16M "$EFI_IMG"
  mkfs.fat -F 16 -n OMNIOS_EFI "$EFI_IMG" >/dev/null
  mmd -i "$EFI_IMG" ::/EFI ::/EFI/BOOT
  mcopy -i "$EFI_IMG" "$STAGE/iso/EFI/BOOT/BOOTX64.EFI" ::/EFI/BOOT/BOOTX64.EFI
  mcopy -i "$EFI_IMG" "$STAGE/iso/EFI/BOOT/mmx64.efi" ::/EFI/BOOT/mmx64.efi
  mcopy -i "$EFI_IMG" "$STAGE/iso/EFI/BOOT/grubx64.efi" ::/EFI/BOOT/grubx64.efi
  mcopy -i "$EFI_IMG" "$SB_DER" ::/omnios-mok.cer
  EFI_BOOT_PATH="boot/limine/efi.img"
  echo "==> UEFI Secure Boot enabled (shim + MokManager + signed Limine + signed kernel)"
else
  cp "$LIMINE_DIR/limine-uefi-cd.bin" "$STAGE/iso/boot/limine/"
  cp "$LIMINE_DIR/BOOTX64.EFI" "$STAGE/iso/EFI/BOOT/BOOTX64.EFI"
  EFI_BOOT_PATH="boot/limine/limine-uefi-cd.bin"
  echo "==> UEFI Secure Boot disabled (unsigned Limine)"
fi

echo "==> Verifying Limine boot hashes (staging tree)"
_vargs=(--conf "$STAGE/iso/boot/limine/limine.conf" --root "$STAGE/iso" --expect-kernel-version "$STOCK_VER")
if [[ $SB_ENABLED == 1 ]]; then _vargs+=(--require-hashes --require-enrolled --efi "$STAGE/grubx64.efi"); fi
python3 "$ROOT/tools/verify-boot-hashes.py" "${_vargs[@]}" || { echo "ERROR: Limine boot hash verification FAILED on the staging tree; refusing to build the ISO" >&2; exit 1; }

xorriso -as mkisofs -iso-level 3 -full-iso9660-filenames -R -r -J -volid OMNIOS_LIVE \
  -b boot/limine/limine-bios-cd.bin -no-emul-boot \
  -boot-load-size 4 -boot-info-table \
  --efi-boot "$EFI_BOOT_PATH" -efi-boot-part --efi-boot-image \
  --protective-msdos-label \
  "$STAGE/iso" -o "$ISO"
"$STAGE/limine" bios-install "$ISO"
echo "==> built $ISO"
ls -lh "$ISO"
echo "==> Verifying Limine boot hashes (finished ISO)"
_verify_dir=$(mktemp -d "${OMNI_ISO_TMP:-$ROOT/work}/iso-verify.XXXXXX")
xorriso -osirrox on -indev "$ISO" -extract /boot/limine/limine.conf "$_verify_dir/limine.conf" -extract "/$KERNEL" "$_verify_dir/$KERNEL" -extract /initramfs.img "$_verify_dir/initramfs.img" >/dev/null 2>&1 || { echo "ERROR: cannot extract boot files from finished ISO for verification" >&2; rm -rf "$_verify_dir"; rm -f "$ISO"; exit 1; }
_vargs=(--conf "$_verify_dir/limine.conf" --root "$_verify_dir" --expect-kernel-version "$STOCK_VER")
if [[ $SB_ENABLED == 1 ]]; then
  xorriso -osirrox on -indev "$ISO" -extract /boot/limine/efi.img "$_verify_dir/efi.img" >/dev/null 2>&1 || { echo "ERROR: finished ISO has no EFI boot image" >&2; rm -rf "$_verify_dir"; rm -f "$ISO"; exit 1; }
  mcopy -i "$_verify_dir/efi.img" ::/EFI/BOOT/grubx64.efi "$_verify_dir/grubx64.efi" >/dev/null 2>&1 || { echo "ERROR: finished ISO EFI image has no grubx64.efi" >&2; rm -rf "$_verify_dir"; rm -f "$ISO"; exit 1; }
  _vargs+=(--require-hashes --require-enrolled --efi "$_verify_dir/grubx64.efi")
fi
if ! python3 "$ROOT/tools/verify-boot-hashes.py" "${_vargs[@]}"; then echo "ERROR: finished ISO failed Limine boot hash verification; deleting it instead of shipping a broken ISO" >&2; rm -rf "$_verify_dir"; rm -f "$ISO"; exit 1; fi
rm -rf "$_verify_dir"
echo "==> Limine boot hashes verified on the finished ISO"
