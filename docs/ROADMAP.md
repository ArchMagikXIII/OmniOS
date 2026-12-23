# OmniOS roadmap / status

## Done (scaffold, validated 2026-12-19)

- [x] OmniPM native OmniOS backend (`omni/omnios.py`): `.omni` repos,
      deps, install/remove, DB; detect as `omnios`/`omni`; CLI `--root`.
      Tests: `../OmniPM/tests/test_omnios.py` (4 passing, full suite 157).
- [x] OmniOS repo scaffold: LFS scripts (download/toolchain/base/kernel),
      package recipes for all requested components, Calamares config
      (GPT+1G EFI+Btrfs+optional swap, 3 choice screens, omnios job),
      ISO builder, borrowed MagikOS configs (live Sway, Fish+OMP
      Night Owl, Quickshell shell+bin, wallpapers, Plymouth, SDDM).

## Phase 1 — first bootable base (no desktop yet)

- [ ] Run `make download lfs-base` on a build host; fix per-package
      build failures in `lfs/02-base.sh` (expect several iterations:
      versions/URLs in `base-packages.list` drift upstream).
      Progress 2026-12-19: `download.sh` unbound-variable bug fixed;
      `base-packages.list` reordered by real dependencies and completed
      with bc/flex/gperf/readline/libxcrypt/pkgconf/procps-ng/psmisc
      (release tarballs with `configure`); `02-base.sh` gained explicit
      build cases (openssl/python/perl/ncurses/shadow util-linux kmod
      systemd dbus polkit NetworkManager wpa_supplicant gptfdisk ...);
      `03-boot.sh` builds the kernel inside the base chroot (no host bc).
      All sources fetch OK (86 files); the chroot rebuild itself still
      needs a run under pkexec.
      Progress (round 2): inspected tarballs and fixed the next batch of
      breaks: host source extraction no longer treats `linux-*.tar.sign`
      as an archive and uses each tarball's top-level dir; added
      autoconf/automake/libtool/autoconf-archive (libxcrypt needs
      autoreconf), pcre2+glib (polkit and NetworkManager need gio), duktape
      (polkit JS engine, built with `authfw=shadow`), libndp (required by
      NetworkManager); meson installs without setuptools (Python 3.13
      ensurepip has none); corrected dbus/polkit/NetworkManager meson
      options to names that exist in those releases; wpa_supplicant builds
      without libnl; busybox uses `olddefconfig` (no `yes|make` pipefail).
      Sources now 90 files; all fetch OK.
      Progress (round 3): checked remaining package options against the
      tarballs: `build_one` now finds versionless source dirs (`icu/`);
      btrfs-progs builds without libudev/lzo/convert/python; kmod builds
      without manpages (no xsltproc); systemd builds with
      `-Dtranslations=false` (no gettext); removed invalid procps-ng and
      iwd options. Still needs a pkexec chroot run.
      Progress (round 4): fixed boot/base issues found against tarballs:
      kernel fragment used invalid symbols (`CONFIG_BLUETOOTH`,
      `CONFIG_PLYMOUTH`) -> `CONFIG_BT`, dropped plymouth; 03-boot dracut
      config no longer installs missing `/etc/fstab` and adds the plymouth
      module only when plymouth exists; openssh no longer gets
      `--with-ssl-dir=/etc/ssl` (wrong for OpenSSL headers); wpa_supplicant
      also disables `CONFIG_MACSEC` (no libnl); libcap builds with
      `PAM_CAP=no GOLANG=no`; pkgconf creates a `pkg-config` alias when
      missing; host extraction reads tarballs from `work/sources` and does
      not copy them into the rootfs.
      Progress (round 5): checked the rest of the package list against the
      tarballs. systemd needs python3 with jinja2+markupsafe (pure-Python
      copy, no setuptools); added both plus GNU cpio (dracut calls `cpio -o
      --null` for the initramfs). BusyBox has no `olddefconfig` target and
      its applet-install choice is `CONFIG_INSTALL_APPLET_DONT`; ncurses now
      enables .pc files and creates the non-wide lib aliases readline/procps
      expect; iwd builds with `--disable-manual-pages`; removed systemd
      options that do not exist in 257 (`sysvcompat`, `split-usr`), set
      `bpf-framework=false`, cleaned the glibc objdir and dropped the bogus
      `libc_cv_ssp=strong` cache value.
      Progress (round 6): traced the printouts from the last real chroot
      run and fixed the root causes. The cross toolchain's sysroot only
      looked in `/tools/usr/{include,lib64}`, so stage-1 packages could not
      see headers/libs installed into `/usr` (this caused the missing
      zlib/ncurses/readline/openssl in python, util-linux, iwd, elfutils).
      The prep step now points `/tools/usr/{include,lib,lib64}` at
      `/usr/{include,lib,lib64}`, sets `LD_LIBRARY_PATH` to include
      `/usr/lib:/usr/lib64`, writes `/etc/ld.so.conf`, and runs `ldconfig`
      after every package (this fixes the `/usr/bin/file: libmagic.so.1 not
      found` that broke gcc/config.guess). Removed the stale `/sources`
      before re-extracting. bzip2 now installs its shared library (for
      systemd/python `_bz2`); wpa_supplicant uses `wpa_supplicant/defconfig`
      (the tarball has no top-level defconfig); removed `libc_cv_ssp=strong`
      from the toolchain glibc build as well. Confirmed against tarballs:
      all meson/configure options for systemd, NetworkManager, polkit,
      dbus, dracut, iwd, kmod, btrfs-progs, rsync, libcap are valid, and
      systemd/NM required deps are built earlier in the list.
- [ ] Boot base rootfs in QEMU (serial console), verify systemd,
      getty login, `omni detect` reports omnios.

## Phase 2 — default MagikOS desktop ISO

- [ ] `make packages` for foot/sway/quickshell/plymouth/sddm/fish/
      oh-my-posh/nodejs/opencode/flameshot/brave-origin (pin
      `BRAVE_ORIGIN_URL`+SHA256; debug Qt6/meson deps in chroot build).
- [ ] Calamares VM install: verify packagechooser globalstorage keys,
      Limine ESP install/`root=` UUID, Btrfs swapfile, SDDM autologin
      into Sway+Quickshell, Fish prompt, `omni install` on target.
      Progress 2026-12-20: test ISO boots live (Sway + Calamares) and
      the TUI installer completes a minimal install. UEFI (OVMF) and BIOS
      (SeaBIOS) boot the installed system to systemd. Calamares GUI
      install with the new BIOS boot partition layout is not re-run yet.
      Latest test ISO still uses an older `base.squashfs` without `kbd`.
      See `docs/PROOF.md`.
      Progress 2026-12-20 (round 2): Calamares GUI install on the new
      layout completed to Finish; installed disk boots UEFI to SDDM and
      manual `omni`/`omnios` login starts Sway + Quickshell bar + foot/fish.
      Fixed KPMcore C-locale FS names, mount subvolumes, libinput ->
      libwacom -> libgudev deps, SDDM theme fresh-install user fallback,
      home ownership/wallpaper seeding, and Sway `app_id` criteria.
      Still open: rebuild base with `kbd`/`tzdata` (vconsole failure),
      rebuild Quickshell for full plugins/background, SDDM autologin,
      and rebuild the root-owned `work/repo` packages.

## Phase 3 — KDE / GNOME / Xfce + Hyprland / OXWM (experimental)

These recipes are marked `EXPERIMENTAL=1` and are not offered by the
installers until they build and boot.

- [ ] Xfce component list in `build-desktop.sh` (already enumerated —
      needs a successful compile run + dep fixes).
- [ ] KDE Plasma and GNOME component lists (long builds; pin tarballs).
- [ ] Hyprland subproject deps (hyprutils/hyprcursor/hyprgraphics);
      OXWM build with `zig` recipe on build host.

## Phase 4 — polish

- [ ] Automatic snapshots (snapper config borrowed from MagikOS
      `default/snapper`), `omni update` native-repo path, release
      signing for `.omni` packages, unattended-install config,
      aarch64 (versions.env TARGET is already parameterised).
- [ ] Broader kernel config: replace bare x86_64_defconfig + fragment
      with a curated distro-style config (near-everything =m, storage/
      USB/SDHCI/UAS =y already added, simpledrm guaranteed for early
      display). Regular distros avoid per-machine boot failures via
      wide configs + udev modalias autoloading + on-target initramfs
      regeneration with a generic fallback image (fallback entry and
      forced GPU modules in initramfs landed first; config curation
      is the remaining piece).
