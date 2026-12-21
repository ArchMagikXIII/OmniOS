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
