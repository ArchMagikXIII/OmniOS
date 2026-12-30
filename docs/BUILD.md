# Building OmniOS

Requirements on the build host: gcc/g++, make, curl, git, tar, xz, zstd,
python3, meson, ninja, cmake, xorriso, squashfs-tools, dosfstools, mtools
(`make check-host` verifies these and exits non-zero if any are missing),
plus cargo/zig (experimental recipes only) and qemu-system-x86_64
(`make test-vm`), ~40 GiB free disk, several hours. The kernel (03-boot.sh) is built inside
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
make dogfood         # builds+installs every recipe inside work/rootfs (root)
make base-squashfs   # pristine base.squashfs (strips dogfood pkgs, root)
make iso             # ROOTFS=work/rootfs REPO=work/repo by default
make test-vm         # QEMU boot of the live ISO
```

Packages must be built *inside* the base rootfs and installed there
(dogfood): the live ISO ships that rootfs, so sway/calamares/foot have
to already be in it. A host `make packages` alone only produces
`work/repo/*.omni` and `make iso` will (correctly) refuse to build.
`make dogfood` runs the chroot build with pkexec; pass `PKGS="mesa llvm"`
to rebuild only selected recipes, and `make lfs-kernel` to rebuild just
the kernel/initramfs after editing `rootfs-overlay/etc/kernel/omnios.fragment`.

Notes:

- `lfs/base-packages.list` drives both download and base builds; add a
  package there plus a case in `lfs/02-base.sh` if it needs special
  handling. Unrecognised build systems are auto-detected
  (configure/meson/cmake) in order.
- Package recipes take upstream tarball URLs; pin `SHA256=` in a recipe
  for release builds. Unpinned downloads use TOFU against the checked-in
  `packages/SHA256SUMS` baseline (plus `work/packages/SHA256SUMS`); first
  observations are copied back into `packages/SHA256SUMS`, and later
  builds fail if an upstream payload's checksum changes. Review new
  entries before committing them.
- `make clean-repo` prunes stale `.omni` files no longer produced by the
  default recipe closure and rebuilds `work/repo/index.txt`, so removed
  or renamed recipes cannot be masked by old indexed packages.
- Recipe dependency sorting warns about `DEPENDS` names that are neither
  a recipe nor in the base-provides allowlist.
- `brave-origin` recipe pulls the pinned upstream `brave-origin-$PKGVER-linux-amd64.zip`
  from GitHub (same payload as the AUR `brave-origin-bin`); its runtime
  dependencies include `at-spi2-core` (libatk/libatspi + `org.a11y.Bus`),
  `cups` (libcups) and the `libX11`/`libXext`/`libXfixes`/`libXcomposite`/
  `libXdamage`/`libXrandr` client libraries, all built as `.omni` recipes.
- Experimental recipes (`EXPERIMENTAL=1`: KDE/GNOME/Xfce metas, Hyprland,
  OXWM) are not built by `make packages` and are not offered by the
  installers - but a supported recipe that *depends* on an experimental
  one still reaches it through the dependency closure, so explicit
  `./packages/build-packages.sh <name>` refuses no-op NO_FETCH stubs
  (see `packages/lib.sh` `stub_fence`). `packages/build-desktop.sh` is
  also experimental.
- builds inside the LFS rootfs: set `OMNIOS_BUILD_CHROOT=$ROOTFS` when
  running `packages/build-packages.sh` so packages compile against the
  OmniOS base instead of the host (each recipe gets its own process in
  this mode; host mode isolates recipes in a subshell per recipe).
- Calamares: build the `calamares` recipe in the dogfood rootfs above.
  `CALAMARES_PREFIX` only overlays Calamares files onto the live copy
  and is not a substitute for the dogfood build.
