# Building OmniOS

Requirements on the build host: gcc/g++, make, curl, git, tar, xz, zstd,
python3, meson, ninja, cmake, cargo (alacritty), zig (experimental oxwm),
xorriso, squashfs-tools, dosfstools, mtools, qemu-system-x86_64 (VM test),
~40 GiB free disk, several hours. The kernel (03-boot.sh) is built inside
the base rootfs chroot, so bc/flex/bison/perl for the kernel come from
the base build; pkexec is still needed for the chroot and mounts.

`lfs/versions.env` pins the OmniPM commit copied by `lfs/02-base.sh`.
The base build requires a git checkout and verifies its HEAD against
`OMNIPM_COMMIT`; point `OMNIPM_DIR` at another checkout if needed, and
update `OMNIPM_COMMIT` after reviewing an OmniPM change.

Base source downloads are checked against the committed
`lfs/SHA256SUMS` manifest by `lfs/download.sh`. A missing pin or a
checksum mismatch is fatal; the script does not record new hashes.

```bash
make check-host
make download        # lfs/download.sh: kernel, firmware, base tarballs
make lfs-toolchain   # 1-3 h: binutils/glibc/gcc passes -> ~/omnios-tools
make lfs-base        # download (cached) + chroot base build + kernel
make packages        # .omni repo: fish, omp, node, opencode, sway,
                     # terminals, plymouth, sddm, quickshell, flameshot,
                     # brave-origin, Calamares, meta-magikos, …
                     # (experimental recipes are skipped by default)
make iso             # needs work/staging from lfs-base + work/repo
make test-vm         # QEMU boot of the live ISO
```

Notes:

- `lfs/base-packages.list` drives both download and base builds; add a
  package there plus a case in `lfs/02-base.sh` if it needs special
  handling. Unrecognised build systems are auto-detected
  (configure/meson/cmake) in order.
- Package recipes take upstream tarball URLs; pin `SHA256=` in a recipe
  for release builds. An unpinned download is recorded once in
  `work/SHA256SUMS` and later builds fail if its checksum changes.
- Recipe dependency sorting warns about `DEPENDS` names that are neither
  a recipe nor in the base-provides allowlist.
- `brave-origin` recipe needs `BRAVE_ORIGIN_URL` (upstream .deb).
- Experimental recipes (`EXPERIMENTAL=1`: KDE/GNOME/Xfce metas, Hyprland,
  OXWM) are not built by `make packages` and are not offered by the
  installers. `packages/build-desktop.sh` is also experimental.
- builds inside the LFS rootfs: set `OMNIOS_BUILD_CHROOT=$ROOTFS` when
  running `packages/build-packages.sh` so packages compile against the
  OmniOS base instead of the host.
- Calamares: build the `calamares` recipe (or any Calamares 3.3+ Qt6
  build), then `CALAMARES_PREFIX=<prefix> make iso`.
