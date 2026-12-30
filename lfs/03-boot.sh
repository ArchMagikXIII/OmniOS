#!/bin/bash
# Kernel + firmware + initramfs for the OmniOS rootfs.
# Merges rootfs-overlay/etc/kernel/omnios.fragment onto defconfig,
# builds the kernel with the rootfs's own native toolchain (chroot),
# installs kernel/modules/firmware into $ROOTFS, and generates the
# initramfs with dracut (plymouth + btrfs modules; matches the
# Plymouth->SDDM setup borrowed from MagikOS).
# Build host only needs the pseudo-fs mount privileges; bc/flex/bison/
# perl/openssl/gcc/make all come from the OmniOS base build.
set -euo pipefail
HERE="$(cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/versions.env"
ROOTFS=${ROOTFS:-"$HERE/../work/rootfs"}
SRC_DIR=${SRC_DIR:-"$HERE/../work/sources"}
FRAGMENT=${KERNEL_CONFIG_FRAGMENT:-"$HERE/../rootfs-overlay/etc/kernel/omnios.fragment"}
case $FRAGMENT in /*) ;; *) FRAGMENT="$HERE/$FRAGMENT" ;; esac
FRAGMENT=$(cd "$(dirname "$FRAGMENT")" && pwd)/$(basename "$FRAGMENT")
if [[ ! -d $ROOTFS/sources/linux-$LINUX_VER ]]; then
  mkdir -p "$ROOTFS/sources"
  tar --no-same-owner -xf "$SRC_DIR/linux-$LINUX_VER.tar.xz" -C "$ROOTFS/sources"
fi
[[ -x $ROOTFS/usr/bin/gcc && -x $ROOTFS/usr/bin/bc ]] || {
  echo "kernel build needs gcc and bc in $ROOTFS (run lfs/build-base.sh first)" >&2
  exit 1
}

# Run a command inside the rootfs. Real root: chroot with pseudo-fs mounts.
# Unprivileged: bubblewrap with its own working /dev.
if [[ $EUID -eq 0 ]]; then
  mount -t proc proc "$ROOTFS/proc" 2>/dev/null || true
  mount -t sysfs sysfs "$ROOTFS/sys" 2>/dev/null || true
  if mount -t tmpfs tmpfs "$ROOTFS/dev" 2>/dev/null; then
    mkdir -p "$ROOTFS/dev/pts" "$ROOTFS/dev/shm"
    mount -t devpts devpts "$ROOTFS/dev/pts" 2>/dev/null || true
    for d in null zero full random urandom tty; do
      touch "$ROOTFS/dev/$d"; mount --bind "/dev/$d" "$ROOTFS/dev/$d" 2>/dev/null || true
    done
  fi
  run_root() { chroot "$ROOTFS" "$@"; }
else
  command -v bwrap >/dev/null || { echo "need root or bubblewrap" >&2; exit 1; }
  run_root() {
    # CAP_DAC_OVERRIDE lets dracut's root-only 000-mode files (etc/shadow)
    # be read by cpio inside the user namespace.
    bwrap --unshare-user --uid 0 --gid 0 --cap-add CAP_DAC_OVERRIDE \
      --bind "$ROOTFS" / --dev /dev --proc /proc --ro-bind /sys /sys \
      --tmpfs /tmp --tmpfs /run "$@"
  }
fi
cp "$FRAGMENT" "$ROOTFS/root/omnios.fragment"
cat > "$ROOTFS/root/kernel-build.sh" <<'EOF'
#!/bin/bash
set -euo pipefail
VER=$(cat /root/versions.env | sed -n 's/^LINUX_VER=//p' | head -1)
KSRC="/sources/linux-$VER"
export LC_ALL=C FORCE_UNSAFE_CONFIGURE=1
export MAKEFLAGS=${MAKEFLAGS:--j"$(nproc)"}
cd "$KSRC"
make mrproper
make defconfig
./scripts/kconfig/merge_config.sh -m .config /root/omnios.fragment
make olddefconfig
make bzImage modules
make modules_install INSTALL_MOD_PATH=/
install -Dm644 arch/x86/boot/bzImage "/boot/vmlinuz-$VER"
echo "==> kernel $VER built and installed"
ls -l /boot
EOF
chmod +x "$ROOTFS/root/kernel-build.sh"
cp "$HERE/versions.env" "$ROOTFS/root/versions.env"
run_root /usr/bin/env -i HOME=/root TERM="${TERM:-xterm}" \
  PATH=/usr/bin:/usr/sbin MAKEFLAGS="-j$(nproc)" \
  /usr/bin/bash /root/kernel-build.sh

# Firmware (optional but strongly recommended)
FW="$HERE/../work/linux-firmware-$LINUX_FIRMWARE_VER"
if [[ -s $SRC_DIR/linux-firmware-$LINUX_FIRMWARE_VER.tar.xz ]]; then
  [[ -d $FW ]] || tar -xf "$SRC_DIR/linux-firmware-$LINUX_FIRMWARE_VER.tar.xz" -C "$HERE/../work"
  mkdir -p "$ROOTFS/usr/lib/firmware"
  cp -a "$FW"/. "$ROOTFS/usr/lib/firmware/" 2>/dev/null || true
fi

# Initramfs with dracut inside the rootfs chroot
mkdir -p "$ROOTFS/etc/dracut.conf.d" "$ROOTFS/var/tmp"
chmod 1777 "$ROOTFS/var/tmp"
cat > "$ROOTFS/etc/dracut.conf.d/omnios.conf" <<'EOF'
hostonly="no"
add_drivers+=" btrfs "
# Nouveau's GSP firmware alone is 62 MiB and early probing on hybrid
# NVIDIA/Intel laptops is a black-screen class; it stays a loadable
# module on the installed rootfs for udev to load when needed.
omit_drivers+=" nouveau "
persistent_policy="by-uuid"
compress="zstd"
# Bulk firmware (amdgpu/nvidia/i915 blobs) bloats the initramfs from
# ~45M to ~116M and slows decompress + dracut-pre-udev. Early-KMS
# drivers are built-in (=y) per the kernel fragment, so firmware
# loads from the rootfs after switch-root instead. (Keep in sync
# with rootfs-overlay/etc/dracut.conf.d/omnios.conf.)
omit_dracutmodules+=" firmware "
EOF
# Plymouth is a Phase-2 desktop package; add its dracut module only when
# it is installed (the base rootfs has no plymouth or plymouthd).
if [[ -x $ROOTFS/usr/lib/plymouth/plymouth-populate-initrd && \
      -f $ROOTFS/usr/share/plymouth/themes/omnios/omnios.plymouth ]]; then
  cat >> "$ROOTFS/etc/dracut.conf.d/omnios.conf" <<'EOF'
add_dracutmodules+=" plymouth "
install_items+=" /usr/share/plymouth/themes/omnios/omnios.plymouth "
EOF
fi
if run_root /usr/bin/bash -c 'command -v dracut >/dev/null'; then
  run_root /usr/bin/env -i PATH=/usr/bin:/usr/sbin HOME=/root DRACUT_NO_XATTR=1 \
    dracut --force --kver "$LINUX_VER" "/boot/initramfs-$LINUX_VER.img"
else
  echo "WARNING: dracut not in rootfs; run lfs/build-base.sh first, then re-run 03-boot.sh" >&2
fi
# Dracut generation drops /usr/lib/initrd-release (and an /etc/initrd-release
# symlink) into the target root and repoints os-release at it. Those belong
# inside the initramfs only: systemd treats any root containing
# /etc/initrd-release as initrd mode, boots initrd.target, and
# initrd-switch-root fails -> emergency shell.
rm -f "$ROOTFS/etc/initrd-release" "$ROOTFS/usr/lib/initrd-release"
if [[ -L $ROOTFS/usr/lib/os-release ]]; then
  rm -f "$ROOTFS/usr/lib/os-release"
  install -m644 "$HERE/../rootfs-overlay/etc/os-release" "$ROOTFS/usr/lib/os-release"
  ln -sfn ../usr/lib/os-release "$ROOTFS/etc/os-release"
fi
# Same leak class: dracut generation repoints the sysroot default target at
# initrd.target. The installed/live root must boot multi-user.target.
ln -sfn multi-user.target "$ROOTFS/usr/lib/systemd/system/default.target"
# Regenerate the loader cache in the sysroot: a cache generated mid-build
# can be stale/incomplete (observed missing libpython3.13), which leaves a
# fresh target unable to exec python3 until first-boot ldconfig.service.
run_root /sbin/ldconfig 2>/dev/null || true
if [[ $EUID -eq 0 ]]; then
  umount -R "$ROOTFS/dev" 2>/dev/null || true
  umount -R "$ROOTFS/sys" 2>/dev/null || true
  umount -R "$ROOTFS/proc" 2>/dev/null || true
fi
echo "==> kernel $LINUX_VER installed to $ROOTFS/boot"
ls -l "$ROOTFS/boot" || true
