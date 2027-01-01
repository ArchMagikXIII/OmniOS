# Proof log

## 2026-12-20 — live ISO boot and TUI install

- **Code:** commit `9b71cdc49dadee2c965e2d3aaf17600e90bdc9c0` plus
  uncommitted working-tree changes.
- **Image:** `work/iso-test/omnios-0.1.0-x86_64.iso` (4.0 GiB, ignored
  test build)
- **SHA256:** `610ca48fb1e85291b54a663b0f8f937dfd3da2b935201bb3144e0d8805c2aad1`
- **Build command:**
  `OMNI_LIVE_DEBUG=0 ROOTFS=$PWD/work/rootfs-user OUT=$PWD/work/iso-test ./iso/build-iso.sh`

### What booted

- The ISO booted in QEMU both through OVMF (UEFI) and SeaBIOS (BIOS)
  with Limine.
- The live Calamares/Sway entry started Sway and Calamares. Serial
  console showed `systemd-vconsole-setup.service` as `OK`.
- The second Limine entry (`omnios.live.tui=1`) started the text TUI
  installer without Sway.

### What installed

- A minimal TUI install (base only, no desktop, stock kernel) completed
  with no warnings.
- The installed system reached systemd boot in both UEFI (OVMF) and BIOS
  (SeaBIOS) tests.

### Known limits at this run

- The test ISO used the prebuilt `work/iso-staging/base.squashfs` from
  the earlier base build, which lacked `kbd`. The installed system
  therefore still reported `systemd-vconsole-setup.service` failing.
  The current `lfs/base-packages.list` and `lfs/02-base.sh` add `kbd`
  (and `tzdata`), but a fresh `make lfs-base` was not run for this test.
- The Calamares GUI install path with the new BIOS boot partition layout
  was not re-run. Installed-system SDDM/Sway login was not verified.
-   The ISO was rebuilt after the later audit edits (removed experimental
  installer choices, docs, and base packaging changes), but that final
  rebuild was only build-checked, not boot-tested.

## 2026-12-20 — Calamares GUI install and SDDM/Sway login

- **Code:** commit `392c66380511e37c57f8d773ee0e3451bfeac3f6` plus
  uncommitted working-tree changes.
- **Image:** `work/iso-test/omnios-0.1.0-x86_64.iso` (4.0 GiB, ignored
  test build)
- **SHA256:** `34fd56bad659d060108e6c5a4f87fd567b9b11c29398def5432815f9e603afe5`
- **Build command:**
  `OMNI_LIVE_DEBUG=0 ROOTFS=$PWD/work/rootfs-user OUT=$PWD/work/iso-test REPO=$PWD/work/test-repo ./iso/build-iso.sh`
  (`work/test-repo` is a writable copy of the root-owned `work/repo`
  with the rebuilt `sddm` and `omnios-magikos-config` payloads and the
  updated `libinput`/`libwacom` dependency metadata. The recipes in the
  tree are fixed so a normal `make packages` produces the same result.)

### What installed

- The ISO booted through OVMF (UEFI) to live Sway + Calamares.
- The GUI installer completed to the Finish page on a fresh 25 GiB
  disk: erase disk, GPT, automatic layout with 1 GiB FAT32 ESP, 1 MiB
  BIOS boot, 512 MiB FAT32 `/boot`, ~23.5 GiB Btrfs root. The summary
  page showed lowercase `Btrfs` and all four partitions.
- Users page: `omni` (full name `Omni User`), hostname `omnios-test`,
  password `omnios`; root password `omnios`. Stock kernel was selected
  for this run (the earlier run selected CachyOS and also booted).
- The installed disk booted without the ISO in QEMU/OVMF. SDDM showed
  the OmniOS theme. Typing `omnios` at the password box logged in as
  `omni`.
- Sway started with the Quickshell bar (clock and indicators) and no
  Sway config error bar. Super+Return opened foot with a Fish prompt.
  `/home/omni/.config`, its Sway files and `~/Pictures/Wallpapers` are
  owned by `omni:omni`; `/etc/hostname` is `omnios-test`.

### Bugs fixed during this run

- KPMcore ignored the C locale in `nameForType`/`typeForName`, so
  Calamares saw `Btrfs` and emitted an incomplete fstab. The recipe
  patch is applied; the test lib is in `work/rootfs-user`.
- `mount.conf` needed leading `/` on subvolume names and must not list
  `/swap` (Calamares appends `/@swap` itself).
- `settings.conf` needed the final `finished` show page and
  `quit-at-end: false`.
- `libinput` now depends on `libwacom`, and `libwacom` depends on
  `libgudev`; the Calamares job also lists the last two explicitly for
  prebuilt repos. Without them Sway/SDDM greeter failed with missing
  `libwacom.so.9` / `libgudev-1.0.so.0`.
- The SDDM theme used `userModel.lastUser` with no fallback. On a fresh
  install it tried to log in with an empty username. It now falls back
  to the first user from `SDDM::UserModel::NameRole`.
- Calamares copied user config as root and did not seed wallpapers; the
  job now seeds `~/Pictures/Wallpapers` and chowns the home tree using
  the target `/etc/passwd` UID/GID.
- Sway 1.10.1 rejected `class=` window criteria; changed to `app_id=`.
  Removed the nonexistent `usb-auto-mount.sh` exec and the `output ...
  bg` line that required unshipped `swaybg`.

### Known limits at this run

- The test ISO still uses the older `work/iso-staging/base.squashfs`
  without `kbd`/`tzdata`; `systemd-vconsole-setup.service` still fails
  on the installed system. A fresh `make lfs-base` was not run.
- Quickshell 0.2.1 starts the bar and clock, but some shell plugins and
  the background service need newer Quickshell features/modules
  (`updatesEnabled`, PipeWire/Bluetooth services are off in the 0.2.1
  recipe). The desktop background is black and plugin warnings remain
  in `~/.local/state/magikos/quickshell.log`.
- SDDM login is manual; autologin was not configured or tested.
- The KPMcore patch is in the recipe and the test rootfs; the
  root-owned `work/repo/kpmcore-26.12.0.omni` was not rebuilt.

## 2026-12-21 — Track B audit fixes, re-proven GUI install (tonight ISO)

- **Code:** `92c1913` plus the Track B fix commit (recipe subshell
  isolation, DEPENDS honesty, stock-kernel default, fail-closed
  Calamares job, admin/network enablement, USB live-boot probing,
  desktop finish).
- **Image:** `work/iso-tonight/omnios-0.1.0-x86_64.iso`
- **SHA256:** `fd60485cfcf93052ee57edcc4a1f96b014790604e23c4fbc94dad2ca4b5f3387`
- **Build:** proven artifacts (`work/rootfs-user` + `work/test-repo` +
  old `work/iso-staging/base.squashfs`) with the fixed tree; the
  `omnios-magikos-config` package was rebuilt on the host and
  installed into both. The earlier proof ISO
  (`34fd56ba…`, `work/iso-test`) is untouched.

### What was verified this run (QEMU/UEFI, fresh 25 GiB disk)

- Defaults are now the proven path, preselected without input:
  erase disk, GPT, swap=file, **stock kernel**, foot terminal.
- GUI install completed to the Finish page with the fail-closed
  omnios job passing every check (repo/user/usermod/sudoers visudo/
  unit enables/depmod/dracut/kernel+initramfs/Limine incl. explicit
  BIOS-boot partition index). Two real bugs were caught by the new
  checks during development and fixed: a comment-only `crypttab`
  false-triggering the LUKS guard, and `limine bios-install`
  autodetect missing the KPMcore-written BIOS boot partition.
- Installed system booted without the ISO: SDDM MagikOS theme,
  login as `omni`, Sway + Quickshell bar/clock, **wallpaper renders**
  (jpg seeding; webp is unsupported by QS 0.2.1), Super+Return opens
  foot/fish.
- On the installed system: `id` shows wheel/render/seat/network;
  `sudo id` → root; `systemctl is-enabled` reports enabled for
  sddm, NetworkManager, iwd, systemd-resolved, dbus.socket;
  GIDs repaired (video=115, audio=116).

### Known limits (unchanged)

- `systemd-vconsole-setup.service` still fails: the install base is
  the old squashfs without kbd/tzdata. A fresh `make lfs-base` +
  `tools/make-base-squashfs.sh` is still pending.
- `iwd.service` fails in QEMU (no wireless hardware there).
- Quickshell logs warnings for network/bluetooth/audio panels
  (services not built into QS 0.2.1); bluetooth/power bar widgets
  were trimmed from the default layout.
- USB-stick live boot fixed in the initramfs (LABEL parsing +
  sd*/nvme/mmcblk probing + storage `=y` fragment) but not yet
  tested on physical USB hardware.

## 2026-12-22 — clean-tree rebuild and re-proof

- **Code:** commits after `24f691f` (alacritty choice removal + OmniPM
  pin `d98b4d1`, base build fixes, dogfood fixes, duplicate-ownership
  fixes, PAM-in-base, squashfs root ownership + sddm home).
- **Image:** `work/iso-clean/omnios-0.1.0-x86_64.iso` (also copied to
  `~/Downloads/omnios-clean-0.1.0-x86_64.iso`)
- **SHA256:** `6575bc97ff9b7364cdd996576d6b092ae5003e81b43d7a9a90b914793b71cb3f`
- **Build:** fresh `work/rootfs` (old moved to `work/rootfs-pre-clean`)
  → `make download` (all hashes verify) → `SKIP_TOOLCHAIN=1 make
  lfs-base` (86/86 base packages, kernel 6.12.8) → dogfood
  `OMNIOS_BUILD_CHROOT=$ROOTFS packages/build-packages.sh` into a fresh
  empty `work/repo` (83 `.omni`) → `tools/make-base-squashfs.sh`
  (91 base entries kept) → `iso/build-iso.sh` via pkexec.

### Clean-build bugs found and fixed along the way

- systemd 257.2: removed `-Dlibsystemd=true` meson option (had
  cascaded to dbus/polkit/NetworkManager/iwd/wpa_supplicant failures).
- tzdata: glibc 2.40 no longer installs `c99`; wrapper added (this is
  why tzdata silently failed in every previous base).
- perl: locale pre-step used `/tools` localedef (wrong sysroot);
  now `/usr/bin/localedef` + C.UTF-8.
- busybox: `tc` applet vs kernel 6.12 headers (disabled post-oldconfig),
  `CONFIG_STATIC` forced post-oldconfig (dynamic busybox made the live
  initramfs fail to exec `/init`), case-end existence test (build_one
  runs with `set -e` suppressed, masking mid-case failures).
- `mksquashfs -exclude` → trailing `-e list`; missing mksquashfs fatal.
- Dogfood chroot: `/dev/fd` symlinks for bash process substitution;
  TOFU manifest creation (silent pipefail death on first fetch).
- DEPENDS honesty round 2: wayland-protocols→wayland (scanner),
  libxau→xproto, flameshot→qt6-tools, qt6-declarative→qt6-shadertools
  (qsb; without it QtQuick is silently skipped), kpmcore→kwidgetsaddons.
- Duplicate file ownership (caught by new OmniPM clobber check):
  freetype's meson bundled-libpng subproject (now `DEPENDS=libpng`),
  plymouth theme shipped by both plymouth and omnios-magikos-config
  (dropped from the latter). Repo-wide duplicate scan now clean.
- Linux-PAM added to base before systemd (`-Dpam=enabled`): clean
  systemd previously built `HAVE_PAM=0` — no `pam_systemd.so`, logind
  hung in the live session.
- Squashfs root ownership: pristine pack now `-all-root` (host uid was
  leaking into the subvolume root, making tmpfiles refuse to create
  `/var/lib/sddm` → SDDM greeter death → black screen). Installers also
  chown target `/` to root, run `systemd-sysusers`, and create
  `/var/lib/sddm` owned by the sddm user.
- OmniPM pin bumped to `d98b4d1` (v0.55.32): first OmniPM with native
  OmniOS `.omni` install support (`/var/lib/omni`, clobber checks,
  rollback). Calamares installs packages with it unchanged.

### What was verified (QEMU/UEFI, fresh 25 GiB disk)

- Defaults install (stock kernel preselected) completed to Finish;
  installed system booted twice: SDDM MagikOS greeter renders, login,
  Sway + Quickshell bar, wallpaper, Super+Return foot/fish.
- `systemctl --failed`: only `iwd.service` (no wireless hardware in
  QEMU) — vconsole passes now (kbd in fresh base).
  sddm/NetworkManager/iwd/systemd-resolved/dbus.socket all enabled.
- Network functions: NetworkManager CONNECTED (DHCP), DNS resolves
  (`getent hosts example.com`).
- `sudo id` → root; `omni --version` → 0.55.32;
  `/etc/omni/omnipm-commit` → `d98b4d1…`; `/var/lib/omni/installed.json`
  readable with base + package entries.

### Known limits

- `omni list` hangs (>40s, no output) on the installed system —
  suspect native-manager probing; installs (used by Calamares in this
  very run) work. Upstream OmniPM issue to file.
- `ip` command absent (iproute2 not in base; NetworkManager works
  without it).
- QS warnings for network/bluetooth/audio panels remain (QS 0.2.1).
- BIOS GUI install and physical USB boot still untested; kernel
  storage fragment untested on hardware.

## 2026-12-22 — leftover cleanup (ISO d3428115)

- **Image:** `work/iso-clean/omnios-0.1.0-x86_64.iso` (also
  `~/Downloads/omnios-clean-0.1.0-x86_64.iso`)
- **SHA256:** `d3428115e39671a6ed749aa2b40baf82e950723fdc350575068dcd8d9d0ed1be`
- **`omni list` fixed** (OmniPM `9a95770`, v0.55.33, pin bumped): bare
  `omni list` on an OmniOS host now lists installed packages from
  `/var/lib/omni/installed.json` instead of aliasing to the cross-distro
  `versions` query and prompting for a package name. Verified on the
  installed system (lists base + packages). `pip` exists in base
  (ensurepip); `pipx` does not — OmniPM guards pipx probes with
  `shutil.which`, and omni itself is stdlib-only.
- **iproute2 in base**: `ip`/`ss` now present (`/usr/sbin/ip`,
  6.12.0 pinned `bbd141ef…`); user PATH now includes sbin via
  `/etc/fish/conf.d/omnios-path.fish` + `/etc/profile.d/omnios-path.sh`.
  Verified: `ip route` shows DHCP default route.
- **QS warnings**: bluetooth/network/audio/power panel plugins dropped
  from the `omnios-magikos-config` payload (their QS 0.2.1 services are
  absent; `disabledPlugins` in shell.json is stripped by upstream
  config canonicalization, so removal is the durable fix). Live sway
  log: 0 WARN lines, no bluetooth/network failures.
- **BIOS GUI install proven**: SeaBIOS → Limine BIOS → Calamares
  defaults → Finish → BIOS boot (explicit bios-install partition
  index) → SDDM greeter → login → desktop.
- **USB live boot proven (QEMU)**: ISO written to a raw USB image,
  booted via OVMF + usb-storage; initramfs probing finds the media on
  the sd* device and the live installer starts. Physical hardware
  still untested.
- Base rebuild for iproute2: 87/87 packages; pack step now runs as root
  in `build-base.sh` (root-owned staging dirs).

## 2026-12-22 — libyyjson0 fix (ISO b498563a)

- **Image:** `work/iso-clean/omnios-0.1.0-x86_64.iso` (also
  `~/Downloads/omnios-clean-0.1.0-x86_64.iso`)
- **SHA256:** `b498563a1e3c8cc587f335047b3b6b494f3486f9644712413db88616f2ece3c7`
- **Problem:** programs downloaded/converted with Omni failed at
  runtime with missing `libyyjson.so.0`: Debian `libyyjson0` had no
  converter mapping (Arch name is `yyjson`), so the dependency was
  dropped, and OmniOS had no yyjson package.
- **Fix:** OmniPM `913f8ca` (v0.55.34) maps `libyyjson0`/`libyyjson-dev`
  → `yyjson` plus a generic lib-strip fallback in soname mapping;
  OmniOS gains a pinned `yyjson` 0.13.0 recipe (SHA256 `34e0f62a…`)
  providing `libyyjson.so.0`; pin bumped to `913f8ca`.
- **Verified in live:** `omni --version` → 0.55.34; `omni list` shows
  `yyjson 0.13.0`; `/usr/lib64/libyyjson.so.0` present.

### Bare-metal USB boot fix (ISO 5247e2b6)

- **Image:** `work/iso-clean/omnios-0.1.0-x86_64.iso` (also
  `~/Downloads/omnios-clean-0.1.0-x86_64.iso`)
- **SHA256:** `5247e2b69530c80e708b42b4f8d41712a39b8488ccd59d63beb7bf217c4156ce`
  (supersedes intermediate `783ff297…`, which had the blkid gate fix
  but not the exFAT kernel; verified by extracting its initramfs)
- **Problem:** on bare metal, boot spammed `isofs_fill_super: bread
  failed` and dropped out: the initramfs blindly tried ISO9660 mounts
  on every block device, and the kernel lacked UAS/SDHCI drivers for
  real USB/SD hardware (QEMU's ehci/BOT path masked both).
- **Fix:** initramfs probing gated by blkid TYPE (iso9660/vfat/exfat
  only, substring match — BusyBox blkid has no `-o/-s/-L` options in
  this build), candidate verified by `omnios.squashfs` presence;
  kernel fragment adds `CONFIG_USB_UAS=y`, `CONFIG_MMC_SDHCI=y`,
  `CONFIG_MMC_SDHCI_PCI=y`, `CONFIG_EXFAT_FS=y`.
- **Verified in QEMU:** dd-to-USB-image boot under OVMF reaches live
  Calamares with zero `isofs_fill_super` lines. Copied-files exFAT
  stick does not boot under this OVMF (firmware has no exFAT driver;
  FAT32 cannot hold the 4.4G squashfs) — dd-writing the ISO remains
  the supported method. Physical hardware retest pending on user side.

### Bare-metal USB confirmation (2026-12-22, user report)

- ISO `5247e2b6…` written raw to a fresh USB stick with BalenaEtcher
  booted successfully on physical hardware (UEFI: USB) — the earlier
  failures were the Ventoy copy method, not the ISO or the stick.
  Raw-dd writing is the supported method; Ventoy's CD emulation +
  initramfs injection conflicts with the custom live initramfs.

### Final ISO with hardware drivers + iwd policy fix (ISO 62b923c9)

- **Image:** `work/iso-clean/omnios-0.1.0-x86_64.iso` (also
  `~/Downloads/omnios-clean-0.1.0-x86_64.iso`)
- **SHA256:** `62b923c9cf354b92628033b38a558e92791d687e36498f90ffa4729cd0e6b360`
- Base rebuilt 88/88 (pciutils added; lspci verified working live).
- Mesa rebuilt with LLVM 19.1.7: gallium drivers radeonsi, crocus,
  nouveau, llvmpipe, softpipe, virgl (50MB libgallium; iris awaits
  clang+libclc follow-up). SDDM greeter black-VT loop on bare metal
  was softpipe-only Mesa missing hardware EGL/GBM drivers.
- iwd D-Bus policy path fixed (`--with-dbus-datadir` override removed;
  policy also shipped via rootfs-overlay): iwd previously died every
  boot with "name request failed" and NM reported WIFI-HW missing.
  Verified policy present at `/usr/share/dbus-1/system.d/iwd-dbus.conf`
  in the pristine squashfs; on the previously installed bare-metal
  system, dropping the policy file + restarting iwd restores Wi-Fi.
- Bare-metal USB boot confirmed by user with the previous ISO
  (`5247e2b6…`, same initramfs/kernel fixes) written raw via
  BalenaEtcher; Ventoy copy method does not boot (see README).

### nomodeset rescue entry (ISO 222a787b)

- **SHA256:** `222a787b70daa9618e81701c66a61d78e8db927d76ba90612fc100b5f622bd42`
- Live ISO and both installers now add a third Limine entry with
  `nomodeset` appended. Confirmed on HP x360 (Intel): installed system
  boots straight to the desktop with nomodeset (DRM modeset hang
  bypassed via firmware framebuffer). Pavilion Gaming (AMD/NVIDIA)
  and Chromebook black-screens after Limine selection are under
  investigation with the same test.

## 2026-12-23 — kernel GPU built-ins, OmniPM 0.55.41, 1 GiB /boot, Brave Origin deps

- **Code:** working tree after `42ce656` (uncommitted at time of proof).
- **Image:** `iso/release/omnios-0.1.0-x86_64.iso`
- **SHA256:** `2426232715fff57482d41d567eee2b8a287ae0bcbe028fc94eecb6baca9d14c4`
  (serial-driven install proof uses the same tree built with
  `OMNI_LIVE_DEBUG=1` to enable empty-password serial root login;
  earlier pre-hardening builds of this tree:
  `93e4206c8abb758d7772b0ed8b7097d4c4a5d695835283b3aa9b3948ee9e9e74`,
  `10ec4727f0f1d1c1c8523277811957cddf38427e91b45422e6ed32c1570c3779`)
- **OmniPM update:** pin `dd04446` → `89218adc73738744cbb4e75733af715d4178bad3`
  (v0.55.41). Full OmniPM suite: 302 tests, OK. End-to-end `omni update`
  proved in an OmniOS chroot with `work/repo`: `--plan` listed
  `glib 2.80.4`, `pam 1.6.1`, `pcre2 10.44`; `omni update -y` upgraded
  all three; second run reported 93 current, 0 upgrades.
- **Kernel:** `rootfs-overlay/etc/kernel/omnios.fragment` now pins
  `SYSFB_SIMPLEFB`, `DRM_SIMPLEDRM`, `DRM_I915`, `DRM_AMDGPU`, `FB_EFI`,
  `FB_VESA` `=y` and `DRM_NOUVEAU=m`. `nomodeset` is no longer required
  for framebuffer fallback. `nouveau` is omitted from the initramfs
  (`omit_drivers+=" nouveau "`) to avoid 62 MiB of GSP firmware bloat
  and hybrid NVIDIA/Intel black screens; initramfs dropped from 56 MiB
  to 14 MiB. QEMU/OVMF live boot log shows `[drm] Initialized simpledrm
  1.0.0` and `[drm] amdgpu kernel modesetting enabled`, clean boot to
  `Welcome to OmniOS 0.1.0!`.
- **Installer boot layout:** `/boot` raised 512 MiB → 1 GiB in both
  Calamares and the text TUI; `/boot` headroom checks and fatal
  boot-tree copy handling added; default boot menu gains a
  `nomodeset + text TUI installer` entry. README documents permanent
  nomodeset (`default_entry: 3`) plus Secure Boot/NVRAM (`efibootmgr`).
- **Brave Origin runtime closure:** `at-spi2-core` 2.56.8 (provides
  `libatk-1.0.so.0`, `libatk-bridge-2.0.so.0`, `libatspi.so.0`,
  `org.a11y.Bus.service`, `at-spi-bus-launcher`, `at-spi2-registryd`),
  `cups` 2.4.21 (`libcups.so.2`) and `libX11`/`libXext`/`libXfixes`/
  `libXcomposite`/`libXdamage`/`libXrandr` (+ `util-macros`/`xtrans`/
  `libxrender`/`util-macros`/`xtrans` build deps) added as recipes;
  `brave-origin` `DEPENDS` updated. `ldd /opt/brave-origin/brave` in the
  dogfood rootfs resolves every library and `brave-origin --version`
  prints `Brave Origin 159.1.101.67 unknown`. Repo now has 96 `.omni`
  packages, all indexed and shipped on the ISO.
- **Build-system hardening:** `Makefile` gains `check-host` failure,
  `lfs-kernel`, `dogfood`, `base-squashfs` targets with absolute paths
  (pkexec resets cwd); `iso/build-iso.sh` stages on the work filesystem
  instead of 20 GiB `/tmp`, enforces repo index/closure, kernel/base
  freshness and deterministic stock-kernel selection; `lfs/02-base.sh`
  refuses a dirty OmniPM checkout and keys `base-done` by name+version;
  `lfs/build-base.sh` forwards `OMNIPM_DIR`/`ROOTFS` through pkexec;
  four python recipes derive site-packages from `versions.env`.
- **Fail-closed installers / TOFU / repo hygiene:** `_root_cmdline` no longer
  guesses `root=LABEL=omnios`; `/boot` and ESP must be FAT for Limine;
  Limine payload copies are size-verified and missing payloads are fatal in
  both Calamares and the TUI; `visudo -cf` checks the sudoers drop-in.
  `packages/SHA256SUMS` (103 verified source hashes) is a checked-in TOFU
  baseline enforced and copied back on first observed unpinned download;
  `make clean-repo` prunes stale `.omni` files and rebuilds `index.txt`;
  dogfood copy-back runs the same prune so removed recipes cannot
  reappear from the chroot's `/tmp/omnios-packages/repo`.
  End-to-end install proof caught duplicate X11 proto header ownership
  between `xproto 2024.1` (xorgproto, which already ships every extension
  header and `.pc` file) and standalone `xextproto`/`renderproto`; those
  two redundant recipes were removed and `libx11`/`libxrender` DEPENDS
  fixed. Repo-wide duplicate scan is now clean (96 packages, 0 duplicates).
- **Remaining audit closures:** `_swap_is_none()` now reads Calamares'
  structured `partitionChoices['swap']` (with legacy key fallback) so
  choosing "no swap" reliably disables the Btrfs swapfile; `netdev` (iwd
  D-Bus) added to both TUI and Calamares default user groups; the dead
  `calamares/modules/bootloader/bootloader.conf` systemd-boot config removed
  (the omnios job installs Limine). On a fresh TUI install, the target has
  `netdev:x:117:omni`, `wifi.backend=iwd`,
  `/usr/share/dbus-1/system.d/iwd-dbus.conf`, and `iwd.service`,
  `NetworkManager.service`, `systemd-resolved.service` and `dbus.socket`
  enabled, plus full `linux-firmware`. QEMU has no wireless NIC (so
  `iwd.service` fails there as expected); association against a real AP
  after a fresh install remains to be tested on bare metal.

### End-to-end QEMU install proof (final ISO `24262327`)

- TUI install on a fresh 25 GiB virtio disk (UEFI/OVMF, Limine entry 2):
  GPT p1 1 MiB BIOS boot, p2 1 GiB FAT32 ESP (`/boot/efi`),
  p3 1 GiB FAT32 `/boot` (`1022M`, 94M used, 929M free), p4 23 GiB
  Btrfs with `@`, `@home`, `@var_log`, `@var_cache`, `@swap` and a 2G
  `/swap/swapfile`; `/etc/fstab` uses `UUID=` for root and both FAT
  volumes. All 96 `.omni` packages install with no file-overwrite
  conflicts; `Installation complete` reached.
- Installed Limine tree verified on both `/boot` and `/boot/efi`
  (`limine.conf`, `limine/vmlinuz`, `limine/initramfs.img`,
  `limine/initramfs-fallback.img`, `limine/limine-bios.sys`,
  `EFI/BOOT/BOOTX64.EFI`) with 3 entries: default, fallback initramfs,
  `nomodeset`. All three boot to `omnios login:` (serial console appended
  to the test disk image's `limine.conf` only; shipped cmdlines keep
  `quiet splash`).
- Installed system checks: `Linux omnios 6.12.8`,
  `omni 0.55.41`, `sudo omni update --plan` → `171 package(s) already
  current, 0 upgrade(s)`, `getent hosts download.gnome.org` resolves via
  `systemd-resolved` stub `127.0.0.53` (DHCP uplink `10.0.2.3`; the
  earlier `DNS_FAIL` was the proof command running before NM handed DNS
  to resolved), `/opt/brave-origin/brave --version` → `Brave Origin
  159.1.101.67 unknown`, AT-SPI libs and `at-spi-bus-launcher` present,
  `id -nG omni` includes `netdev`, iwd D-Bus policy present.
- Known non-issues in QEMU: `iwd.service` fails with no wireless NIC;
  `/boot/efi` uses `umask=0077`, so non-root `df -h /boot/efi` reports
  permission denied (root can read it, and UEFI firmware reads FAT
  directly).

## 2026-12-25 — Quickshell 0.3.2 desktop rebuild, live boot check

- **Image:** `iso/release/omnios-0.1.0-x86_64.iso`
- **SHA256:** `6bf55d9aa1b7921337b22df0111a7d566b7db5de9de065b04e40d3d8e0aac416`
- **Build:** existing in-progress build resumed from its working-tree
  stash; repo rebuilt with `quickshell` 0.3.2, `wayland-protocols` 1.48,
  `vulkan-headers` 1.4.370.0, `opencode` 2.6.7, the MagikOS shell
  `Colors` singleton rename, and the `magikos.agents` bar widget.
  `work/repo/index.txt` lists 97 packages; the 1.4 GiB
  `work/iso-staging/base.squashfs` and the 4.6 GiB ISO are newer than
  the installed rootfs.
- **Boot check (QEMU, OVMF/UEFI, 4 GiB RAM, fresh vars):** the default
  Limine entry booted with
  `omnios.live=LABEL=OMNIOS_LIVE omnios.live.tui=1 console=tty0 console=ttyS0,115200`,
  printed `Welcome to OmniOS 0.1.0!`, started `omnios-live.service`, and
  reached the serial `OmniOS 0.1.0` / `omnios login:` prompt.
- **Not yet re-run:** full TUI/Calamares install from this ISO, and the
  ON-screen TUI installer (verified only by the boot log, not by
  driving the text UI).

## 2026-12-27 — audit fixes (OmniPM 0.55.60), dracut sysroot pollution, emergency-mode fix

- **Image:** `iso/release/omnios-0.1.0-x86_64.iso`
- **SHA256:** `e1be0057bd0b15d03d108f561c86043b539f53512b95e12f61d467d2f3984df8`
- **Code:** OmniOS working tree on HEAD `d45e664` (uncommitted at time of
  proof; re-run `make release-manifest` after committing). OmniPM pin
  `OMNIPM_COMMIT=c01849cd0404bfbdb8dc27c42e43ce5f57e8a44b` (v0.55.60,
  pushed to OmniPM main). Repo generation 9 (188 packages, 88 flagged
  base), `min_omnipm_version=0.55.60`, kernel 6.12.8 recorded;
  `make-release-manifest --check` passes.
- **Audit (2026-12-25 review) applied:** generation upgrades are now
  generation *sets*, not catalog installs (explicit manifest
  `install`/`remove`, replay/chain/downgrade refused in the plan,
  preflight before touching `/`, per-package base rights, protected
  `etc/omni/keys/*` paths, honest snapshot-file rollback, private-key
  refusal, required `--key` file, adoption gating, cache metadata bound
  to the signed index). OmniOS side: manifest kernel/min/base fields,
  publish uploads packages first and manifest last and keeps old
  generation assets, pipx wheels pinned to real PyPI URLs + baseline
  hashes (verified: download hashes match, `pipx 1.22.0` runs, payload
  under `usr/lib/python3.13/site-packages`), TOFU baseline priority and
  no chroot copy-back merge, `make clean` keeps `work/keys/`,
  clean-repo shadow detection by package name, base-pkg
  deletion/steal finalization, installers record the shipped
  generation in `/etc/omni/generation.json` and fail closed on missing
  ESP copies; GUI Limine entries only when Calamares is present.
- **Emergency-mode regression (intermediate ISO `91a56296…`) diagnosed
  and fixed:** a dracut run in the sysroot had polluted the built rootfs
  with `/etc/initrd-release`, `os-release -> initrd-release`, and
  `default.target -> initrd.target`, so PID 1 booted `initrd.target`
  and dropped to the maintenance shell. `lfs/03-boot.sh`,
  `tools/make-base-squashfs.sh`, `iso/build-iso.sh`, and both installers
  now scrub/restore all three after every dracut generation; verified
  absent/correct in both `omnios.squashfs` and the embedded
  `base.squashfs`.
- **Boot checks (QEMU/KVM, 4 GiB, USB tablet + virtio-net):** default
  Limine entry reached `omnios login:` under both OVMF/UEFI and SeaBIOS
  with no emergency mode and no `agetty` segfault; intermediate ISO
  reproduced the emergency loop (`initrd-switch-root` failure) before
  the fix.
- **Not yet re-run:** x360 bare-metal install/upgrade proof (adopt,
  signed upgrade, tamper refusal) and a full TUI/Calamares install from
  this ISO. Do not run `omni upgrade` on bare metal until that proof is
  recorded; `omni update` against the signed index remains the safer
  path.

## 2026-12-30 — deep audit application (LIVE-FIXES sec.24), no new generation proof

- Static audit applied: NO_FETCH stub fences in `packages/lib.sh` /
  `build-packages.sh`, `make clean` preserves `work/canonical-repo`,
  publish integrity gate, full-length `OMNIPM_COMMIT` pin restored,
  manifest kernel `sha256` now a real digest (and `--check` validates
  it), MOK password scrubbed from `AGENT.md` (rotation still required -
  history rewrite is the owner's call).
- Live x360 remains on the rolling update path (`omni update` to gen11/
  773 canonical packages, commit `9f866dc`); a bare-metal generation
  proof (`omni upgrade --manifest` adopt + tamper refusal) is still
  **not recorded** - do not claim one. Plain `omni upgrade` is rolling
  blanket-replace, not a generation move.

## 2026-12-30 (evening) — main desktop install (no generation-move proof yet)

- **Machine:** MSI MS-7C91 desktop (this install), hostname `omnios`,
  OmniOS 0.1.0. Not the x360 - the x360 entries below are historical.
- **Boot today:** Linux 7.4.0-rc5-2-cachyos-rc (kernel-cachyos-rc from
  the canonical repo), i915 active, dual AMD VGA (RX 470 Ellesmere +
  RX 6700 XT Navi 22), enp42s0 up on 192.168.1.76 with IPv6.
- **Generation state:** `/etc/omni/generation.json` records generation
  24 (kernel 6.12.8 LFS pin, omnios_commit 1b7c644, installed
  2026-12-30T04:24Z) - written by the installer, i.e. the shipped-gen
  marker works. NOTE the recorded kernel is the LFS pin label, not the
  booting cachyos-rc kernel (see sec.25 manifest kernel fix).
- **Generation upgrade:** NOT proven. `omni upgrade --manifest --plan`
  against the published gen12 manifest refuses cleanly ("refusing
  generation downgrade from 24 to 12") - the downgrade guard works,
  but no adopt/apply/reboot/tamper cycle has been run. Do not treat
  gen24-as-shipped as a generation-move proof.
- **ISO hash:** not recorded (no iso/release/*.iso on this machine;
  install predates this proof entry). Record it next ISO build.
- Daily path remains `omni update` on the signed index (gen12/773).

## 2027-01-01 — virt-manager launch fix + audit follow-ups (still no generation-move proof)

- **Virt-manager launch fixed and verified:** source-built
  `python3-libxml2-2.13.4.omni` and `virt-manager-5.1.0.omni` (with
  `glib-compile-schemas` scriptlet) installed live; `virt-manager
  --version` reports 5.1.0 and a "Virtual Machine Manager" window appears
  in the sway tree with a clean log (see LIVE-FIXES sec.33).
- **Audit changes applied** (LIVE-FIXES sec.34): build ordering now
  resolves 363 recipes, fence test passes, `make validate` passes, live
  ffmpeg/wf-recorder/lock scripts synced. Follow-ups in sec.35:
  audit dependency closure now zero `DEP_MISSING`; unibilium 2.1.4
  recipe built; `wf-recorder` 3 s 1920x1080 H.264 capture verified
  against the rebuilt minimal ffmpeg.
- **Generation state:** live is generation 24 (matching the local
  `/opt/omnios/repo` manifest, commit `1b7c644`), while the published
  GitHub `repo` release is generation 23 (commit `99bfd34`); `omni
  upgrade --manifest --plan` correctly refuses 24 -> 23. No generation
  adopt/apply/reboot/tamper proof has been run, and the rebuilt packages
  have not been published as generation 25. Do not claim a
  generation-move proof.
- **Clean-room iris:** still blocked on a clang 19 + spirv-llvm-
  translator (LLVM 19) + libclc 19 recipe chain; the prior build used
  staged `/tmp/opencode/rootfs-clc` artifacts that no longer exist.

## 2027-01-01 (later) — generation 27/28 applied on desktop; reboot pending

- Published generation 27 (commit `a6be0de`, manifest sha256
  `d9e455eaa27800e9ade40c00a358731b91080dbfb967d8d6cd648c44a3b4d80f`)
  and generation 28 (prev 27, manifest sha256
  `4752042b6c768bc7967bf57938dc5f6c0fb527bdb72a00b88e9ca2f9f9a6edb9`,
  libnftnl 1.3.2 fix) to the signed `repo` release; generation 28 is
  re-signed at the later docs-only commit with the same package set
  (previous_generation 27) so the publish gate matches HEAD, while
  live generation.json retains the applied manifest sha
  `4752042b...` from commit `a6be0de`.
- Live proof steps actually run: chain refusal at gen24 (rc=1);
  adopt after backing up the gen24 marker to
  `/etc/omni/generation.json.gen24.bak` (gen0 baseline, adopted kernel
  label corrected from uname release to `7.4.rc5-2` because OmniPM
  0.57.7 adopt ignores `kernel-cachyos-rc`); `omni upgrade --manifest
  --plan`; `pkexec omni upgrade --manifest -y` applied gen27 (3
  upgrades + 22 installs, rc=0) then gen28 (libnftnl, rc=0); tampered
  manifest signature refused (`manifest.json signature verification
  failed`, rc=1); replay of gen28 refused (rc=1).
- **Reboot NOT yet performed**, and no ISO hash recorded, so the full
  "adopt -> plan -> apply -> reboot -> tamper refused bound to commit
  + ISO hash" desktop proof is still incomplete until a reboot is
  verified. Generation marker currently records gen28, previous 27,
  commit `a6be0de`, kernel `7.4.rc5-2`.
