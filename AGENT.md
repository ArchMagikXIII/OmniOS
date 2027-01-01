# OmniOS agent notes — bare-metal test unit fixes

Recorded: 2026-12-28. This file records fixes made on the first bare-metal
OmniOS install test unit and the matching changes added to this repo.

## Live-system fixes and matching repo changes

| Live system change | Repo change |
|---|---|
| `~/.config/fish/config.fish` adds `/usr/share/magikos/bin` to PATH (fixes the fastfetch warning) | `config/default-user/fish/config.fish` |
| Sway bindings use `foot` (Mod+Return) and `luciole` (Mod+Shift+f) | `config/default-user/sway/bindings.conf` |
| `sway.desktop` has `DesktopNames=sway` so SDDM sets `XDG_CURRENT_DESKTOP=sway` | `packages/recipes/sway.recipe` appends it |
| `/etc/udev/rules.d/60-ssd-scheduler.rules`: scheduler `none` for NVMe and `sda` SSD | `rootfs-overlay/etc/udev/rules.d/60-ssd-scheduler.rules` |
| `/etc/xdg-desktop-portal/portals.conf`: default `wlr`; Access, FileChooser, Settings = `gtk` | `rootfs-overlay/etc/xdg-desktop-portal/portals.conf` |
| `pkexec` and `polkit-agent-helper-1` setuid root | `lfs/02-base.sh` chmods them after the polkit build; `lfs/base-pkg.sh` adds a polkit `.INSTALL` scriptlet so `.omni` installs/upgrades restore setuid |
| Rebuilt GLib/GIO/GDK-Pixbuf/MIME/font/desktop caches on the live system | `lfs/02-base.sh` regenerates them after the base build |
| `~/.config/fastfetch/MagikOS.txt` uses the OMNIOS ASCII logo | `config/default-user/fastfetch/MagikOS.txt` |
| `~/.config/sway/config` adds `xwayland enable` for X11 apps | `config/default-user/sway/config` |
| `shell.qml` binds the bar to a `shellRoot` alias to avoid a QML loop | `rootfs-overlay/usr/share/magikos/shell/shell.qml` |
| `/etc/sysctl.d/99-omni-performance.conf`: `vm.swappiness=10` | `rootfs-overlay/etc/sysctl.d/99-omni-performance.conf` |
| `cpu-performance.service` runs `/usr/local/sbin/omni-cpu-performance` to set the performance governor | `rootfs-overlay/etc/systemd/system/cpu-performance.service`, enabled in `multi-user.target.wants`, and `rootfs-overlay/usr/local/sbin/omni-cpu-performance` |
| `/usr/local/bin/magikos-agent-usage-update`: compatibility collector wrapper for the agents panel | `rootfs-overlay/usr/local/bin/magikos-agent-usage-update` |
| `brightnessctl` was missing so the Display panel hid its brightness slider (`FIXED BRIGHTNESS`); installed it from a new `packages/recipes/brightnessctl.recipe` (with its udev rule giving group `video` write access to `/sys/class/backlight/*/brightness`) | `packages/recipes/brightnessctl.recipe`; added to `DEPENDS` of `meta-magikos` and `omnios-magikos-config` |
| `/usr/bin/Xwayland` wrapper (`EGL_PLATFORM` unset, EGL vendor dir, `/opt/xwayland-libs:/usr/lib64`, `-glamor es`), `/usr/bin/xkbcomp` and `/usr/bin/pinentry-qt` wrappers, and `/usr/local/bin/freecode` plain `exec /opt/freecode/freecode` | `rootfs-overlay/usr/bin/{Xwayland,xkbcomp,pinentry-qt}`, `rootfs-overlay/usr/local/bin/freecode`, `packages/recipes/xwayland.recipe` installs the Xwayland wrapper |
| `~/.local/share/applications/freecode.desktop` runs freecode with `env -u GTK_THEME -u LD_LIBRARY_PATH` | `rootfs-overlay/usr/share/applications/freecode.desktop` |
| freecode single-instance relaunch did not focus/switch to its existing window on Sway (second launch exited 0, window stayed on its workspace). `/usr/local/bin/freecode` now checks for an existing freecode window and runs `swaymsg -- '[app_id="freecode"] focus'`; desktop entry calls the wrapper. | `rootfs-overlay/usr/local/bin/freecode`, `rootfs-overlay/usr/share/applications/freecode.desktop` |
| xdg-document-portal fuse3 workaround: `/opt/fuse3-compat/libfuse3.so.3`, `/etc/ld.so.conf.d/fuse3-compat.conf`, `/usr/lib64/libfuse3.so.3`, setuid `fusermount3` | `rootfs-overlay/opt/fuse3-compat/libfuse3.so.3`, `rootfs-overlay/etc/ld.so.conf.d/fuse3-compat.conf` (setuid `fusermount3` still needs a fuse3 recipe scriptlet) |
| Audio fix: `pipewire-pulse.socket` enabled (`~/.config/systemd/user/sockets.target.wants/`), PipeWire user services in `/etc/systemd/user`, and `/usr/lib/spa-0.2/{alsa,filter-graph}` -> `/usr/lib64/spa-0.2/...` symlinks | `rootfs-overlay/etc/systemd/user/...` symlinks, `rootfs-overlay/usr/lib/spa-0.2/{alsa,filter-graph}`, and `--libdir=lib64` pinned in `pipewire.recipe` and `wireplumber.recipe` |
| `/etc/omnios/gpu.env.local` sets `WLR_DRM_DEVICES=/dev/dri/card1` and `WLR_RENDERER=gles2` on this hybrid AMD/NVIDIA unit (machine-specific, not shipped) | read by `rootfs-overlay/usr/bin/omnios-sway` from `/etc/omnios/gpu.env.local` |
| `/usr/lib64/libcairo` was rebuilt with Xlib/XCB support so `/usr/lib/libgdk-3.so.0` resolves `cairo_xlib_surface_get_display` (it was missing in the old 1.18.0 build and freecode failed with a symbol lookup error); the temporary `~/.local/bin/freecode` wrapper with `~/.local/lib/freecode-cairo` was removed and the wrapper is now a plain `exec /opt/freecode/freecode` | `packages/recipes/cairo.recipe` enables `-Dxlib=enabled -Dxcb=enabled` and depends on `libx11 libxext libxcb libxrender` |

## Live-system-only packages and workarounds

These were installed on the bare-metal unit from foreign binary packages
(Arch/Ubuntu/RPM downloads in `~/Downloads` and `~/.cache/omnipkg/`) or
copied by hand into `/usr` and `/opt`. They are NOT yet source recipes in
this repo, so a clean ISO rebuild does not include them yet.

- **Portal stack** (manually staged from Arch packages):
  - `xdg-desktop-portal` 1.18.4 — 1.22.2 fails on system GLib 2.82.4
    (`g_unix_mount_entry_get_options` / `g_variant_builder_init_static`
    undefined). 1.18.4 works.
  - `xdg-desktop-portal-wlr` 0.7.1 — 0.8.x says "Compositor supports
    neither ext_image_copy_capture or wlr_screencopy!" even though sway
    advertises `zwlr_screencopy_manager_v1` v3. 0.7.1 works.
  - `xdg-desktop-portal-gtk` 1.15.0 — 1.15.3 needs newer GLib
    (`g_variant_builder_init_static`). 1.15.0 works and supplies the
    `Access` backend that the Screenshot portal requires.
  - `grim` 1.5.0, `slurp` 1.5.0, `libinih` 62.
  - `fuse3` 3.18.3 + `json-glib` 1.10.8 + `gtk3` 3.24.52 already came
    from foreign packages; repo has no source recipes for them yet.
- **xdg-document-portal** needs `libfuse3.so.3`. The installed fuse3
  library has SONAME `libfuse3.so.4`. Live workaround: a patched SONAME
  copy at `/opt/fuse3-compat/libfuse3.so.3`, a copy at
  `/usr/lib64/libfuse3.so.3`, `/etc/ld.so.conf.d/fuse3-compat.conf`,
  and `chmod 4755 /usr/bin/fusermount3`. A source-built fuse3 3.18.3
  should produce `libfuse3.so.3` directly, so the workaround should not
  be needed once fuse3 is a recipe. Its scriptlet must set setuid on
  `fusermount3`.
- **Xwayland** 26.1.0 + **xkbcomp** 1.5.0: Arch binaries in
  `/usr/bin/Xwayland.bin` and `/usr/bin/xkbcomp.bin`, with wrapper
  scripts in `/usr/bin/Xwayland` and `/usr/bin/xkbcomp` that set
  `LD_LIBRARY_PATH=/opt/xwayland-libs`. Private libs there include
  libpixman, libXfont2, libxcvt, libxshmfence, libxkbfile, libfontenc,
  libei, liboeffis, libdecor-0 and wayland. The repo now has recipes for
  the Xwayland build deps (`libxcb-util`, `libxcb-util-wm`,
  `libxshmfence`, `libxkbfile`, `libxxf86vm`), an `xwayland.recipe` that
  supplies `xwayland.pc` and the `/usr/bin/Xwayland` wrapper, and
  Mesa/wlroots rebuilt with X11/GLX and Xwayland support. The live
  binaries (`Xwayland.bin`, `xkbcomp.bin`) and `/opt/xwayland-libs` are
  still staged by hand and not in this repo.
- **pinentry-qt** 1.3.3: `/usr/bin/pinentry-qt` wrapper runs
  `/usr/bin/pinentry-qt.bin` with `LD_LIBRARY_PATH=/opt/pinentry-qt-libs`
  because the Arch binary needs Qt 6.11/KF6 libs newer than the repo Qt
  6.8.3. Clean fix is a pinentry recipe built against repo Qt6.
- Other foreign packages installed on the unit are listed in
  `/var/lib/omni/installed.json` entries whose `repo` is not `base` or
  `/opt/omnios/repo`.

## Verification done on the live unit

- `xdg-desktop-portal`, `xdg-desktop-portal-gtk`,
  `xdg-desktop-portal-wlr` and `xdg-document-portal` are active.
- The session bus exposes `org.freedesktop.portal.Desktop` with
  `Screenshot`, `ScreenCast`, `FileChooser`, `Settings` and other
  interfaces; startup takes about 0.3 s after the document-portal fix.
- `flameshot full -p /tmp/fltest` exits 0 and saves a PNG through the
  portal; the portal log shows `sending response: 0`.
- `grim /tmp/grimtest.png` works directly.
- `Xwayland -version` reports 26.1.0; `xkbcomp -version` reports 1.5.0.
- `freecode` launches and shows a working window via `freecode` in the shell, `swaymsg exec freecode`, and `uwsm-app -- gtk-launch freecode.desktop`. A second launch focuses the existing window and exits 0.
- `make validate` passes in this repo after the changes above.

## Known hazards / rules for future edits

- Sway advertises `zwlr_screencopy_manager_v1` version 3, not 4; use
  xdg-desktop-portal-wlr 0.7.1 until that is fixed.
- System GLib is 2.82.4 (base package). Do not add recipes that require
  GLib >= 2.84 unless the base GLib is upgraded first.
- `screencast`/`screenshot` portal creation in xdg-desktop-portal 1.18
  requires an `Access` backend; that is why `portals.conf` maps Access
  to the gtk backend.
- Keep `DesktopNames=sway` in `sway.desktop`; MagikOS autostart and the
  portal rely on `XDG_CURRENT_DESKTOP`.
- Repo rootfs overlay files land in `/` of the base rootfs; add new
  config files there rather than only editing the live system.
- **Library split (fixed 2026-12-28)**: OmniOS recipes install to
  `/usr/lib64` but foreign Arch packages landed the same SONAMEs in
  `/usr/lib`, giving two glvnd/Cairo copies. Fixed permanently by
  rebuilding cairo (Xlib+XCB enabled) and libglvnd 1.7.0 into
  `/usr/lib64` (`-Dlibdir=lib64` pinned in both recipes), deleting the
  stale `/usr/lib` duplicates (backup in `~/xwayland-fix/unify-backup-*`),
  and removing session `LD_LIBRARY_PATH` shims. Rule: never install a
  second copy of a SONAME in the other libdir; pin `-Dlibdir=lib64` /
  `--libdir=/usr/lib64` in every graphics recipe. Remaining known
  duplicate: `libpangocairo` (resolves to `/usr/lib64`, harmless).
- **Xwayland wrapper** (`/usr/bin/Xwayland`): unsets `EGL_PLATFORM`, sets
  `__EGL_VENDOR_LIBRARY_DIRS` to the mesa-vendor dir and
  `LD_LIBRARY_PATH=/opt/xwayland-libs:/usr/lib64`, appends `-glamor es`.
  Without this epoxy aborts on `GL_VERSION` and GLX is missing for Steam.
- **Audio (fixed 2026-12-28)**: `pipewire-pulse` failed at boot (exit 254,
  socket was disabled) leaving a stale Pulse socket, and
  `/usr/lib/spa-0.2/` lacked `alsa`/`filter-graph` (only in
  `/usr/lib64/spa-0.2/`), so WirePlumber found no sound cards. Fixed by
  enabling+starting `pipewire-pulse.socket` and symlinking
  `/usr/lib/spa-0.2/{alsa,filter-graph}` -> `/usr/lib64/spa-0.2/...`.
  All of these are now in the repo (overlay symlinks + `--libdir=lib64`
  in the pipewire and wireplumber recipes). Steam's
  bundled PulseAudio 16.1 client no longer crashes once a healthy
  server+sink exist; do NOT set `PULSE_SERVER=/nonexistent` for Steam.

## System audit (2026-12-28, second round)

- **GLib split (same class as glvnd/Cairo)**: newer GLib 2.84.4 lived in
  `/usr/lib/x86_64-linux-gnu/`, older 2.82 in `/usr/lib64` won the loader
  order, crashing `udisks2` and `xdg-desktop-portal` (missing
  `g_variant_builder_init_static`, `g_unix_mount_entry_get_options`).
  Promoted the 2.84.4 family (glib/gio/gobject/gmodule/gthread) to
  `/usr/lib64`; old 2.82 backed up at `~/xwayland-fix/glib-backup-copy/`.
  `glib.recipe` updated to 2.84.4 with `-Dlibdir=lib64` pinned. Both
  services now active; `systemctl --failed` is empty.
- **New packages built via recipes** (in `packages/recipes/`, staged +
  tar-installed via pkexec; tarball install route because omnipkg lacks
  `_sqlite3` and apt is broken): `nano`, `htop`, `playerctl`, `swaylock`,
  `swayidle`, `swaybg`, `alsa-utils` (1.2.12 to match alsa-lib), `groff`,
  `libpipeline`, `man-db` (2.13.0, installed). Recipes added and
  `meta-magikos` `DEPENDS` updated.
  Backups in `~/xwayland-fix/audit-backup-1798473233/`.
- **Idle lock**: `swayidle-start` runs via `exec_always` in sway
  autostart: lock at 600s (honours stay-awake flag), DPMS off 660s,
  lock before sleep. Live copy in `~/.local/bin/`; repo copy in
  `rootfs-overlay/usr/local/bin/swayidle-start`, autostart updated, and
  PAM file added at `rootfs-overlay/etc/pam.d/swaylock`.
- **Boot**: Limine `timeout: 5 -> 3` in all copies under `/boot`; repo
  `iso/build-iso.sh` and `iso/live-overlay/usr/bin/omnios-live-tui`
  now use `timeout: 3`.
- **Fish**: `/usr/sbin:/sbin` on PATH + `EDITOR`/`VISUAL=nvim` in
  `config/default-user/fish/config.fish` and
  `config/default-user/fish/conf.d/00-audit.fish`.
- **Sway screenshots**: region/fullscreen screenshot bindings
  (`grim` + `slurp` + `wl-copy`) added to
  `config/default-user/sway/bindings.conf`.
- **notify-send**: gdbus shim at `~/.local/bin/notify-send` (fixed arg
  quoting; verified rc 0). libnotify package not installed. Repo copy at
  `rootfs-overlay/usr/local/bin/notify-send`.
- **Still known**: `libpangocairo` duplicate in `/usr/lib` (harmless,
  ldconfig picks lib64); no `libepoxy.recipe` (Xwayland wrapper path
  depends on the Arch copy in `/usr/lib`).

## Rolling release (2026-12-28, OmniPM 0.56.0)

OmniOS is rolling-release: no fixed generations. In `~/Projects/OmniPM`:
`omni upgrade` now defaults to a rolling system update (newest version in
the signed repos per package, Btrfs snapshot first, run recorded in
`/etc/omni/rolling.json`); legacy signed-manifest mode is `--manifest`.
`omni detect` reports `Release model: rolling`. Remote repo indexes are
re-fetched every run (cache TTL 0). Pip/pipx self-update is disabled on
the live OmniOS system (omni is a system `.omni` package updated by
`omni update`). Live system copy still 0.55.60 until rebuilt/published.
Note: `/var/lib/omni/installed.json` is root:root 600, so unprivileged
`omni update --plan`/`versions` see no packages; use the sudo helper path.

## OmniPM self-update on OmniOS (2026-12-28, OmniPM 0.57.0)

`omni self-update` on a live OmniOS system now installs the `omnipm`
package from the signed rolling repos (same privileged path as
`omni update`) instead of refusing / only working from a local OmniPM
checkout via git pull. Checkout git-pull and pip/pipx paths unchanged
off OmniOS. `omni update`/`upgrade` plans synthesize the `omnipm`
record when the DB predates tracking it. New recipe
`packages/recipes/omnipm.recipe` (PKGVER must match OmniPM
`__version__`; builds from pinned sibling checkout, `OMNIPM_COMMIT`
in `lfs/versions.env`) packs `omnipm-0.57.0.omni` (DEPENDS empty:
`python` is base, not a repo package). Built + fake-root install
verified; publishing into `/opt/omnios/repo` + GitHub release still
needs the release signing key (`work/keys/omnios-release.pem`, not
present on this machine) via `make release-manifest` + `publish-repo.sh`.

## Battery drain (2026-12-28): fixed 22W -> ~15W

Battery itself healthy (44.7Wh = design, 402 cycles, 100% capacity).
Culprits: (1) /etc/systemd/system/cpu-performance.service +
/usr/local/sbin/omni-cpu-performance forced every CPU to the
`performance` governor at boot even on battery; (2) NVIDIA TU117M
(GTX 1650 Mobile, 01:00.0) had no driver bound (nouveau/nvidia not
loaded) so it sat at runtime_status=active wasting several W;
(3) backlight at 100%. Fixes (pkexec, persistent):
omni-cpu-performance now AC-aware (performance on AC, schedutil on
battery); new omni-power-save.service sets vendor 0x10de devices to
power/control=auto and pci-stub-binds 01:00.0 if it won't suspend
(verified: runtime_status=suspended); brightnessctl set 40%.
Measured draw 22.2W -> 14.8W (~1.2h -> ~1.7h at full charge ~2.9h
-> ~4h at 57%->; remaining draw is Steam webhelper + Freecode +
freebuff CPU). Note: GPU work needing the NVIDIA card will need
nouveau/proprietary driver + unbind first.

## Audit 2 (2026-12-28): speed/stability pass

Boot 20.8s is mostly firmware (4.9s) + loader (9.3s) + kernel/initrd —
not OS-fixable. Userspace ~2.9s, no failed units, RAM/disk healthy.

Applied live (pkexec):
- Weekly TRIM: /etc/systemd/system/fstrim.{timer,service} enabled
  (next run randomized weekly, Persistent). /usr/sbin/fstrim existed
  but nothing ran it on this btrfs/NVMe system.
- Time sync: systemd-timesyncd enabled+started, timedatectl set-ntp;
  clock was unsynchronized UTC (likely cause of odd timestamps).
- journald capped: /etc/systemd/journald.conf.d/99-omnios.conf
  SystemMaxUse=200M RuntimeMaxUse=50M MaxRetentionSec=14day.
- coredump capped+pruned: /etc/systemd/coredump.conf.d/99-omnios.conf
  ExternalSize=10MiB KeepFree=20%; pruned 121 cores/441M -> newest 5.
- polkit: /etc/polkit-1/rules.d/10-omnios-admin.rules returns
  unix-group:wheel (default upstream rule referenced nonexistent
  unix-group:sudo, spamming warnings). No more warnings observed.
- Pango split fixed like GLib: /usr/lib had newer 1.56.3 while
  /usr/lib64 (loader-first) had older 1.54.0 winning for sway.
  Promoted 5600.3 family to /usr/lib64 (1.54 backed up to
  xwayland-fix/audit2-backup-*); pango.recipe bumped to 1.56.3 with
  -Dlibdir=lib64 pinned so rebuilds land in canonical dir.

Installed via new OmniOS recipes (built work/repo/*.omni, staged
tar-extracted live): tmux 3.5a, smartmontools 7.4 (smartctl/smartd,
~/.local/bin symlinks since /usr/sbin not on agent PATH; fish conf
already adds /usr/sbin), ncdu 1.22, btop 1.4.8, eza 0.21.4, fd 10.2.0,
bat 0.24.0, dust 1.1.1. All verified runnable.
NOT built: zip 3.0 / unzip 6.0 recipes exist but old Info-ZIP code
conflicts with modern glibc headers (memset/DIR redefinitions);
parked — python3 zipfile covers scripting; revisit with patches.

Mystery disk /dev/sda (465.8G) identified via pkexec blkid:
GPT, sda1 MSR 16M, sda2 464.9G BitLocker (Windows, encrypted,
not mountable/accessible from Linux), sda3 815M NTFS recovery.
Left untouched — do not touch without user request.

## Drivers (2026-12-28): AMD RADV + NVIDIA 620 open

AMD Renoir Vulkan (RADV): Mesa 25.0.3 rebuilt identical to live GLX
build + -Dvulkan-drivers=amd (deps: SPIRV-Tools 2025.1, glslang 16.7.0).
Only libvulkan_radeon.so + radeon_icd.x86_64.json installed to
/usr/lib64 + /usr/share/vulkan/icd.d (live GL/EGL untouched). Verified:
Vulkan enumerates the AMD GPU (and the NVIDIA one, below). Missing
headers fixed by installing upstream X11/xshmfence.h (libxshmfence 1.3.1)
and X11/extensions/xf86vmode.h (libXxf86vm 1.1.0) to /usr/include.
mesa.recipe updated (upstream 179e744f once_flag guard + LLVM23 fixes).

NVIDIA TU117M GTX 1650 Mobile: was userspace-only 580.196.07, no kernel
module. Installed matching set: CachyOS prebuilt signed open modules
620.85.02 for linux-cachyos 7.3.9 (vermagic matches; Secure Boot loads
them, no MOK/DKMS needed) to /usr/lib/modules/7.3.9-1-cachyos/extramodules/
+ depmod, and nvidia-utils 620.85.02 userspace (580 stack backed up to
/root/xwayland-fix/nvidia580-backup-*). Loaded live: modprobe nvidia
nvidia_drm nvidia_modeset nvidia_uvm + udevadm trigger; nvidia-smi shows
GTX 1650 42C 2W idle. Enabled at boot via /etc/modules-load.d/nvidia.conf.
omni-power-save patched: never pci-stub-bind a device that has a driver
bound (only auto runtime-PM). Sway stays on AMD (WLR_DRM_DEVICES=/dev/dri/
card1 = AMD; NVIDIA is card0/renderD129, unused by compositor).
New recipes: nvidia, nvidia-utils, libxshmfence (fixed), libxxf86vm (fixed).

## Audit 3 (2026-12-28 late): stability pass

- Fixed /etc/udev/rules.d/60-ssd-scheduler.rules: KERNEL=="nvme*" matched
  controllers/workqueues (sysfs paths that don't exist -> journal spam on
  every udev run). Now KERNEL=="nvme[0-9]*n[0-9]*" (block device, verified
  scheduler=none) + sd[a-z] for SATA. Synced to rootfs-overlay.
- Enabled user pipewire.socket + wireplumber (pipewire-pulse.socket was
  already enabled): audio now starts cleanly at login instead of needing
  a manual start after the earlier stale-socket failure. Overlay
  sockets.target.wants/pipewire.socket added.
- NVMe health: PASSED, 2% used, 0 media errors (76 unsafe shutdowns
  are past power losses, not drive faults).
- Steam wrapper ~/.local/bin/steam: launches Steam then renices
  steamwebhelper to nice 10 after 3s (was eating ~23% CPU idle,
  starving games/desktop). Current running helper already nice 10.
- Synced: overlay modules-load.d/nvidia.conf (620 open modules at boot),
  omni-power-save driver-bound guard.
- NOT doing: forcing performance governor or swappiness changes
  (swappiness already 10; schedutil correct on battery). Offered
  persistent webhelper renice earlier; now automated via wrapper.

## Audit 4 / post-restart (2026-12-28 23:14): deep dive

Restart booted RC kernel 7.4.0-rc5 (Limine default_entry was 1 = RC
fallback) -> NVIDIA modules-load failed (no modules for RC kernel),
no /dev/nvidia*, nvidia-smi dead. Audio/PipeWire, Sway, services
all healthy (0 failed units, crackling-free: default sink OK).

Fixes:
- Installed matching signed open modules for RC kernel
  (linux-cachyos-rc-nvidia-open 7.4.rc5-2, driver 620.85.02,
  vermagic matches) to 7.4.0-rc5-2-cachyos-rc/extramodules + depmod;
  recipe nvidia-rc. Now NVIDIA works on BOTH kernels; loaded live
  and verified (nvidia-smi GTX 1650, 2W idle).
- Limine default_entry 1 -> 3 (stable 7.3.9) so reboots land on the
  supported kernel; RC still selectable in menu. Backup
  /boot/limine.conf.bak-audit3-*.
- SSD udev rule v3: partitions matched again (nvme0n1p1) because the
  earlier KERNEL glob didn't exclude DEVTYPE=partition. Now whole-disk
  only via ENV{DEVTYPE}!="partition" (scheduler=none verified).
- Boot is dominated by loader wait (57s = Limine 3s timeout x retries?)
  + firmware 7.6s; userspace only 4s. dracut-pre-udev 5.9s is initrd
  cost, not fixable without lighter initramfs.
- Left alone: ACPI BIOS warnings (vendor firmware, harmless),
  journal 8M, coredumps 5/52M, cache 1.7G (normal), swappiness 10,
  schedutil (correct), governor shows performance only because on AC.

## Audit 5 / Quickshell defaults + Bluetooth (2026-12-28 23:29)

- Default Quickshell shell.json: source is MagikOS
  config/magikos/shell.json (github ArchMagikXIII/MagikOS). It was
  missing at /usr/share/magikos/config/magikos/shell.json, causing
  "default shell.json load failed: 2" on every launch. Fetched from
  raw.githubusercontent and installed live (pkexec), verified in new
  Quickshell log: 0 failures, user override at
  ~/.config/magikos/shell.json still loads. Synced into
  rootfs-overlay/usr/share/magikos/config/magikos/shell.json.
- Bluetooth / BlueZ: kernel BT healthy (hci0, rfkill unblocked) but
  no userspace existed (bluetoothd/bluetoothctl absent,
  bluetooth.service not-found), so Quickshell logged failure to
  create DBusObjectManagerInterface for org.bluez / "BlueZ is not
  running". Built BlueZ 5.82 (sha256 0739fa60..., kernel.org) with
  --disable-obex --disable-manpages --disable-client
  --disable-monitor, PKG_CONFIG_PATH=/usr/lib64/pkgconfig:/usr/lib/pkgconfig
  (dbus-1.pc only there), installed staged via pkexec to
  /usr/lib/bluetooth/bluetoothd, /usr/lib/systemd/system/
  bluetooth.service, dbus-1 service/conf. Enabled + started;
  verified org.bluez on system bus, Quickshell now tracks adapter
  /org/bluez/hci0 Powered=true, alias omnios. Recipe:
  packages/recipes/bluez.recipe. Note: --disable-client means no
  bluetoothctl binary (daemon-only install, by design).
- Quickshell reload verified: new instance log shows 0 default
  shell.json failures, adapter tracked. Remaining noise:
  QQmlComponent Cannot create a component in an invalid context
  (pre-existing, shell stays up) and one transient polkit
  "already exists" while old instance was still registered.

## Repo sync after audits (2026-12-28 late)

- Added the live `~/.local/bin/steam` wrapper (renices `steamwebhelper`)
  to `rootfs-overlay/usr/local/bin/steam`.
- Added `rootfs-overlay/etc/systemd/system/bluetooth.target.wants/bluetooth.service`
  so the BlueZ daemon is enabled at boot like on the live unit.
- `meta-magikos` now depends on the audit tools/daemons installed live:
  `tmux smartmontools ncdu btop eza fd bat dust` plus `bluez` and
  `nvidia-rc` (NVIDIA modules for the RC kernel).
- Live-only packages with no source recipe yet remain unchanged: portal
  stack, fuse3/json-glib/gtk3, grim/slurp/libinih, pinentry-qt, Xwayland
  and xkbcomp binaries, and upower.

## Open notes from 2026-12-28 audit (not yet fixed)
- Neovim/fastfetch: NO recipes exist (no neovim.recipe/fastfetch.recipe, only nano.recipe) and neither is in meta-magikos DEPENDS. Helpers/config reference them optionally (magikos-default-editor magikos-pkg-add neovim will fail until a recipe+.omni exist; fish/fastfetch config guarded by existence). TODO: add recipes or drop references; do not claim shipped until built.
- LLVM version mismatch: mesa.recipe carries glibc-2.44 + LLVM 23 patches (ac_llvm_helper getMCSubtargetInfo) and AGENT line notes LLVM23 fixes, but llvm.recipe is still PKGVER=19.1.7 and docs/PROOF.md records Mesa built with LLVM 19.1.7. TODO: decide - bump llvm.recipe to 23.x and rebuild mesa+spirv, or retarget patches to 19.1.7. Unresolved; lib23 request ambiguous (no .so.23 list recorded).
- Base metadata stale: work/repo/base-packages.tsv + rootfs var/lib/omni/installed.json still say glibc 2.40 / glib 2.82.4 while lfs/versions.env + base-packages.list say glibc 2.44 and rootfs libs are 2.44. Regenerate base .omni packs/tsv from current rootfs before signing release manifest, or omni update may plan downgrade. Base pkgs glibc/glibc-common/filesystem stay blocked without --allow-base (OmniPM).
- Drivers ARE marked/shipped: meta-magikos DEPENDS mesa+nvidia+nvidia-utils+nvidia-rc (+bluez), Mesa RADV (see Drivers section above); rebuild must land mesa/nvidia .omni in work/repo before ISO.
- Rolling updates ARE marked: see Rolling release section above (omni upgrade default rolling via /etc/omni/rolling.json; --manifest legacy).


## Audit 6 / Secure Boot EFI restore (2026-12-29)

Windows boot overwrote the OmniOS EFI chain; Secure Boot had to be
disabled to get back in. State found: SecureBoot OFF, ESP holds a
Microsoft-signed shim + Rocky mmx64 + Limine signed by a lost
"OmniOS Local Module Signing" key (not in firmware db, no
work/keys/ on disk), all 3 kernels unsigned, limine.conf hash NOT
enrolled in the surviving Limine, Boot0000 "OmniOS Limine Shim"
-> \EFI\BOOT\BOOTX64.EFI intact, OEM db/KEK (HP + Microsoft
2023 CAs) intact. Windows disk /dev/sda has no ESP of its own
(sda1=MSR 16M, sda2 BitLocker, sda3 recovery NTFS); Windows
bootloader files were on this shared ESP as "System Volume
Information" remnants only - untouched.

Restore (new key, old key unrecoverable):
- Full ESP backup: ~/xwayland-fix/esp-backup-1798525161/ (222M).
- sbsigntools 0.9.5-5 from archive.archlinux.org (sha256
  3df0a8ab...) extracted to /tmp/opencode/sbsigntools/.
- New key: work/keys/omnios-sb.key (600, NEVER commit) +
  omnios-sb.crt + omnios-mok.cer, CN="OmniOS Local Module
  Signing", SHA1 40:EB:F0:41:51:1F:4C:FA:40:D2:EB:27:00:9A:F3:65:
  EF:0F:24:68, valid 2026-2036. Same paths iso/build-iso.sh uses.
- Staged signed copies in /tmp/opencode/esp-stage/, deployed live:
  Limine enrolled-config with BLAKE2b of the canonical
  limine.conf (default_entry: 3 = stable 7.3.9, per audit4) and
  signed -> EFI/BOOT/grubx64.efi + EFI/limine/limine_x64.efi;
  all 3 kernels (vmlinuz=RC 7.4, vmlinuz-stable=7.3.9,
  vmlinuz-6.12.8) signed in place. All verified with sbverify
  live on the ESP before enrollment. All limine.conf copies
  synced (sha256 0eba4212...). NOTE Limine 12 enroll-config takes
  the 128-char hex WITHOUT a leading # (the ISO script's # prefix
  is for Limine's own config-file reference syntax, not this CLI).
- MOK enrollment queued: mokutil --import omnios-mok.cer done
  (one-time password [REDACTED - rotate; scrubbed 2026-12-30 audit] set via --import-hash);
  cert shows in --list-new. User must reboot, confirm in
  MokManager (Enroll MOK > Continue > Yes > enter that password),
  then re-enable Secure Boot in BIOS. Shim -> signed Limine ->
  signed kernels then validates; Windows bootmgfw also validates
  against the intact OEM db, so dual-boot works with SB on.
- If a future kernel/Limine update replaces signed binaries,
  re-sign with work/keys/omnios-sb.key + sbsigntools and re-enroll
  the limine.conf hash, or Secure Boot boot will fail closed.

Correction (2026-12-29 01:40): first reboot with Secure Boot still
OFF booted normally and discarded MokList pending enrollment -
MokManager only runs when shim loads under Secure Boot ON.
Correct order: enable Secure Boot in BIOS FIRST, reboot (shim
presents MokManager pending enrollment), Enroll MOK with password
[REDACTED - rotate; scrubbed 2026-12-30 audit] Continue/Yes, then normal Limine boot.
Enrollment re-queued and verified in --list-new after that boot.
ESP signed files verified intact post-reboot (grubx64 enrolled,
kernels signed). BootCurrent was Boot0009 (USB reader) that boot;
BootOrder 0009,0008 with Boot0000 OmniOS Limine Shim still present.


## Audit 7 / lid-close lock screen fix (2026-12-29)

Lid close -> logind suspend (HandleLidSwitch default) -> swayidle
'before-sleep swaylock -f' (pid from ~/.local/bin/swayidle-start).
The pale/white 'verifying -> wrong' screen is swaylock's default
indicator (inside-ver / inside-wrong colors), NOT MokManager and
NOT Quickshell. Password rejected every time because PAM's
unix_chkpwd helper had lost its setgid bit in the pam.recipe
install (755 root:root); non-root swaylock cannot read
/etc/shadow (root:root 0640) without it, so pam_unix fails closed
while root-run SDDM login works. Fixed live: chmod 2755
/usr/sbin/unix_chkpwd (now -rwxr-sr-x root root); pam.recipe
build() now chmods 2755 in DESTDIR so reinstalls keep it.
Separate latent conflict (not triggered this boot: Quickshell
lock status passwordPam:false, lastEvent init; sleep monitor not
running): Quickshell lock plugin needs /etc/pam.d/
magikos-lock-password (installer magikos-apply-lock not run;
its stack also needs pam_systemd_home which this system lacks)
and magikos-system-lid-close/sleep-monitor also want to lock on
lid/suspend. Two lockers cannot both hold the session lock.
Longer-term either install that PAM stack (adapted: pam_unix +
pam_faillock, no pam_systemd_home) and remove swayidle's
swaylock, or keep swaylock and disable the QS lock path.
Left as-is for now since swaylock is fixed; do not run
magikos-apply-lock verbatim on this system.

Remove swaylock from lid path (user approved 2026-12-29): idle +
before-sleep now run magikos-system-lock (Quickshell session
lock) instead of 'swaylock -f', in ~/.local/bin/swayidle-start
and rootfs-overlay/usr/local/bin/swayidle-start (identical).
Installed /etc/pam.d/magikos-lock-password (adapted
magikos-apply-lock stack without pam_systemd_home, which this
system lacks; pam_faillock/pam_unix/pam_env/pam_permit present
in /usr/lib64/security) + overlay copy. QS lock status now
passwordPam:true. swayidle restarted live with new command
(pid check: before-sleep magikos-system-lock). swaylock binary
and /etc/pam.d/swaylock left on disk unused (harmless; deleting
system binary not needed). unix_chkpwd 2755 fix retained -
QS lock PAM also needs it.

## Audit 8 / full-system perf + swaylock purge (2026-12-29)

Live perf: 0 failed units (system+user); Ryzen 5 4600H,
governor schedutil on battery (performance on AC via
omni-cpu-performance - correct, this boot is on battery,
39.177/41.764Wh); acpitz 49C; NVIDIA GTX1650 46C 2W P8 idle
(runtime-PM auto, nvidia bound 620.85.02); Mem 14Gi, 13Gi
available, swap 0; swappiness 10 (99-omni-performance.conf);
fstrim.timer enabled. Kernel ACPI errors are harmless HP BIOS
noise (TAAD/WMID). Top CPU is Freecode itself, then sway;
Quickshell 0.3-0.5% - no background hogs.

Fixed live during audit:
- /dev/nvidia0 + /dev/nvidiactl missing (nvidia-smi failed
  though driver loaded/bound). udevadm trigger --action=change
  on 0000:01:00.0 + settle recreated nodes; nvidia-smi OK.
  Likely boot race vs omni-power-save; watch next boot.
- NVMe came up mq-deadline despite 60-ssd-scheduler.rules
  (none). Set queue/scheduler=none live ([none] verified).
  Rule existed in overlay+live; boot-order/race - recheck
  after next reboot.

swaylock purge (user: remove from lid close on ALL systems;
broken out of box, ugly, may not want it back):
- packages/recipes/meta-magikos.recipe: DEPENDS swaylock
  REMOVED (ISO builds from meta-magikos, so fresh installs
  no longer pull swaylock). swaylock.recipe file kept in
  repo but nothing depends on it.
- rootfs-overlay/usr/share/magikos/bin/magikos-power-menu:
  Lock action swaylock -f -c 000000 -> magikos-system-lock.
- rootfs-overlay/.../magikos-menu-keybindings: swaylock*
  label -> magikos-system-lock*.
- config/default-user/sway/autostart.conf + live
  ~/.config/sway/autostart.conf: comment corrected to QS lock.
- rootfs-overlay/etc/pam.d/swaylock DELETED; live
  /etc/pam.d/swaylock removed. (swaylock binary may remain
  on existing installs, unused; nothing launches it.)
- Live /usr/share/magikos/bin/{magikos-power-menu,
  magikos-menu-keybindings} synced from overlay via pkexec.
Gate: make validate / repo-closure still needs swaylock
recipe? No - removed from DEPENDS, closure recomputes.

## Audit 9 / desktop max-performance pass (2026-12-30)

Desktop unit: Ryzen 7 3700X (16 threads), 39 GiB RAM, NVMe btrfs root,
RX 6700 (card2, HDMI-A-2) + idle RX 580 (card1), no battery/AC supply.

Live fixes + repo ports:
- `omni-cpu-performance`: no AC adapter now counts as desktop/AC ->
  `performance` governor + amd-pstate EPP `performance`; battery uses
  schedutil (or powersave on amd-pstate-epp) + EPP `power`. Previously a
  desktop with no `/sys/class/power_supply/*/online` wrote the unavailable
  `schedutil` and stayed on `powersave` / `balance_performance`. Verified
  all 16 CPUs `performance` + EPP `performance` live.
- New `omni-io-scheduler.service` + `/usr/local/sbin/omni-io-scheduler`:
  the 60-ssd-scheduler udev rule did not stick across boot (NVMe came up
  `mq-deadline` again on this boot). Service sets `none` for every
  non-rotational disk; symlink enabled in overlay and enabled/started live.
  Verified `nvme0n1`, `sda`, `sdb`, `sdc` all `[none]`.
- `99-omni-performance.conf`: added `vm.max_map_count=2147483642`,
  `fs.inotify.max_user_watches=524288`, `fs.inotify.max_user_instances=1024`,
  `net.core.default_qdisc=fq`, `net.ipv4.tcp_congestion_control=bbr`; new
  `modules-load.d/tcp_bbr.conf`. Verified live (`bbr`, `fq`, values applied,
  `sysctl --system` no errors).
- `coredump.conf.d/99-omnios.conf`: invalid keys `ProcessSize`,
  `ExternalSize`, `KeepFree=20%` were ignored by systemd 257; replaced with
  `ProcessSizeMax=64M`, `ExternalSizeMax=64M`, `MaxUse=200M`, `KeepFree=2G`.
  Pruned old cores (kept newest 5; /var/lib/systemd/coredump was 186M).
- NVIDIA: removed unconditional `modules-load.d/nvidia.conf`; new
  `omnios-nvidia-load.service` + `/usr/local/sbin/omni-nvidia-load` load
  `nvidia nvidia_modeset nvidia_drm nvidia_uvm` only when a PCI device with
  vendor `0x10de` exists. Service enabled live/overlay. On this AMD-only
  desktop unloaded the nvidia* modules (no `/dev/nvidia*`; modules were
  loaded with no GPU).
- Installed missing local-repo packages live with `omni install -y`:
  `wl-clipboard`, `inotify-tools`, `lm_sensors`, `gamemode` (+`inih`),
  `mangohud`. Enabled user `gamemoded.service` live (now active).
  `meta-magikos` DEPENDS now includes `lm_sensors`. Quickshell warnings for
  missing `inotifywait`/`wl-paste` fixed; `sensors` runs (prints harmless
  unreadable fan1/power1 subfeature errors on this board).
- Live `/usr/local/bin/swayidle-start` was still the old `swaylock -f`
  script; synced the overlay copy and restarted `swayidle` (now uses
  `magikos-system-lock` / QS lock).
- Added minimal `/usr/local/bin/setpriv` fallback (OmniOS base util-linux
  has no setpriv binary): supports `--pdeathsig SIGNAL` via prctl then execs
  the command. Verified `setpriv --pdeathsig TERM /bin/echo` works. Needed by
  Quickshell clipboard plugin and `magikos-voxtype-status`.

Remaining / not fixed:
- Sway session started before the new `/etc/omnios/gpu.env`; log out and back
  in to load `WLR_DRM_DEVICES=/dev/dri/card2:/dev/dri/card1` and the Mesa
  EGL/RADV env (Sway already uses card2 by default on this boot).
- Quickshell 0.3.2 segfaults in `QQuickWindowPrivate::~QQuickWindowPrivate()`
  (`/usr/lib/libQt6Quick.so.6.8.3` offset 0x2c9d12) every few minutes; not
  fixed by this audit (separate investigation in progress).
- Missing packages with no recipe/repo package on this unit:
  `gsettings-desktop-schemas` (`at-spi-dbus-bus.service` aborts with
  "Cannot get the default GSettingsSchemaSource") and `upower` (Quickshell
  and browser log org.freedesktop.UPower ServiceUnknown; preset lists
  upower.service but no unit/binary is shipped). Need recipes + signed build.

## Upower Debian conversion incident (2026-12-30)

`sudo omni install --force upower` tried a cross-distro Debian conversion.
It replaced base `libblkid.so.1`/`libmount.so.1` (util-linux) and
`libpcre2-8.so.0` (pcre2), added `libselinux1`, then aborted in the
converted `libglib2.0-0t64` `pre_install` scriptlet (generated shell syntax
error, exit 2). UPower itself was NOT installed. Do NOT use cross-distro
conversion for system libraries or daemons (upower, gsettings-desktop-
schemas); it can replace base libs and ship unsafe generated scriptlets.

Recovery applied live and verified (backup of DB + replaced libs at
`/var/backups/omnios-upower-failed-20261230-003309`):
- `omni install --force -y util-linux` (2.40.4) and `pcre2` (10.44) from
the local repo restored the base libraries and ownership.
- Removed converted `libblkid1`, `libmount1`, `libpcre2-8-0`, `libselinux1`;
  ran `ldconfig`.
- Verified `omni`, `python3`, `systemctl`, `mount`, `ls`, `sway`, and
  `quickshell` have no missing libs; no failed units except the existing
  at-spi schema failure. Real fix remains source recipes for `upower` and
  `gsettings-desktop-schemas` with a signed build, not Debian conversion.

## UPower + gsettings-desktop-schemas recipes (2026-12-30)

- `packages/recipes/upower.recipe` (NEW): official freedesktop GitLab
  archive v1.91.6 (SHA256 `a8c255b28c0995606d3a72f9602305691a5c2e6c0b33a2c59ed7d3972318a08c`),
  meson with `--sysconfdir=/etc --libdir=lib64`, man/gtk-doc off,
  introspection/idevice disabled, history/statedir=/var/lib/upower,
  systemd unit + udev/hwdb dirs set. Built `upower-1.91.6.omni` and
  installed live from the local file; `upower.service` enabled + active,
  `org.freedesktop.UPower` on the system bus, `upower -d` reports the
  Logitech G305 mouse. Backup of the pre-install DB:
  `/var/backups/omnios-upower-install-20261230-004054`.
- `packages/recipes/gsettings-desktop-schemas.recipe` (NEW): 47.1 tarball
  (SHA256 `a60204d9c9c0a1b264d6d0d134a38340ba5fc6076a34b84da945d8bfcc7a2815`),
  meson `-Dintrospection=false`, plus a `scriptlet()` running
  `glib-compile-schemas /usr/share/glib-2.0/schemas` in post_install and
  post_upgrade. Built `gsettings-desktop-schemas-47.1.omni`, installed
  live, schema cache present. Backup:
  `/var/backups/omnios-gsettings-install-20261230-004304`.
  `at-spi-dbus-bus.service` now starts and is active; no system or user
  failed units remain.
- `meta-magikos` DEPENDS now includes `upower gsettings-desktop-schemas`.
- `nvidia-utils.recipe` no longer writes `modules-load.d/nvidia.conf`
  (the conditional `omnios-nvidia-load.service`/script handles module
  load only on NVIDIA GPU systems); `nvidia.recipe` README text updated.
- `sudo omni install https://github.com/maximeallanic/upower.git` failed
  before install (pkg-config lacked /usr/lib64 and used a fork); use the
  official source recipe above, not the fork or Debian conversion.

## Audit 10 / Quickshell crash fix (2026-12-30 00:57)

- **Symptom:** Quickshell segfaulted every time a `PanelWindow` was hidden
  (most visible with the polkit password dialog: auth completed, shell died
  with SIGSEGV at `libQt6Quick.so.6.8.3[0x2c9d12]` in
  `QQuickWindowPrivate::~QQuickWindowPrivate`). Also happened on menu/panel
  close. `magikos-shell`/polkit continued working because the shell
  relaunches after the crash.
- **Root cause:** ABI mismatch between installed Qt libraries and headers.
  `qt6-declarative-6.8.3.omni` in `/opt/omnios/repo` was built on
  2026-12-21 against qt6-base headers with `FEATURE_vulkan=OFF`; the live
  qt6-base (rebuilt later with `-DFEATURE_vulkan=ON`) gives `QWindowPrivate`
  an extra 8-byte `vulkanInstance` member. Quickshell (and its headers)
  computed `QQuickWindowPrivate::updatesEnabled` at 0x398, while the stale
  `libQt6Quick.so.6.8.3` put `windowPaletteRef` there. Quickshell's write
  set bit 3 of that pointer to 8; hiding the window deleted the window and
  crashed dereferencing 8 in the destructor. Any Qt private-header user could
  hit this.
- **Fix live:** rebuilt `qt6-declarative` and `quickshell` from the current
  recipes with `packages/build-packages.sh qt6-declarative quickshell`
  (now `QQuickWindowPrivate::init` stores `contentItem` at 0x198 /
  `deliveryAgent` at 0x1a8, matching headers), then tar-installed both
  `.omni` files as root (`--exclude=./.PKGINFO`) + `ldconfig`.
  Rebuilt packages in `work/repo/`:
  `qt6-declarative-6.8.3.omni` sha256
  `5f029e224c0836d3cd23709bb4827a91fadd46be1f4c84fe5857020b5aa39bbb`,
  `quickshell-0.3.2.omni` sha256
  `7b71d07649c7c105123f8207db935666455a84f4ede11cd9d40056553a6c0554`.
- **Verified:** minimal `PanelWindow` show/hide test in a nested headless
  sway exits 0 with no crash; live shell stayed on the same PID after
  toggling the menu panel open/closed; no new `quickshell` coredumps.
- **TODO (needs signing key, not on this machine):** publish rebuilt
  `qt6-declarative` and `quickshell` into the signed repo (and update
  `manifest.json`/`index.txt.sig`). `/opt/omnios/repo` still has the stale
  2026-12-21 `.omni` packages (qt6-declarative sha256 prefix `800905e6`,
  quickshell `47d6b748`). The published GitHub `repo` release (2026-12-25)
  is ALSO broken: its `qt6-declarative-6.8.3.omni` (`03bab9bd`) still has
  `QQuickWindowPrivate::init` at contentItem 0x190 (Vulkan off) while its
  `quickshell-0.3.2.omni` (`ee227e83`) writes `updatesEnabled` at 0x398;
  its `qt6-base` has Vulkan on (QWindowPrivate size 0x188). So a fresh
  install/rolling update from the repo reintroduces the crash until
  `qt6-declarative` + `quickshell` are rebuilt and the signed repo is
  republished (`make release-manifest` + `tools/publish-repo.sh`; release
  private key is not in `work/keys/` on this machine, and `gh` is absent).
  Other Qt modules do not include QtGui/QtQuick private window headers
  (checked: qt6-wayland, qt6-svg, qt6-shadertools, qt6-tools), except
  qt6-declarative's own rebuild (done) and quickshell (done).
## Audit 9 / webapp install fix - missing gum (2026-12-30)

Root menu 'Web App' (install.webapp in magikos-menu.jsonc)
runs: magikos-launch-floating-terminal-with-presentation
magikos-webapp-install  (no args -> interactive gum prompts).
Root cause: gum (charmbracelet TUI) was not installed at all
on OmniOS - no recipe, no binary - so the installer died at
the first prompt: 'gum: command not found'. gum is used by
37 MagikOS scripts (webapp install/remove, channel-set,
docker-dbs, battlenet, plugin add/remove, provisioning,
hibernation, factory reset, theme install, ...), all broken
the same way until now.

Fix: official prebuilt release binary (no Go toolchain on
builders), hash-pinned:
- gum 0.17.0 Linux x86_64 tarball sha256 69ee169b... verified
  against upstream checksums.txt (exact match).
- packages/recipes/gum.recipe (binary + manpage + bash/fish/
  zsh completions).
- meta-magikos DEPENDS += gum (so ISO installs include it).
- Installed live: /usr/bin/gum 0.17.0 + completions/man.

Hardened installer (overlay + live synced):
magikos-webapp-install interactive path now checks for gum
first (clear error + exit 1) and rejects empty name/URL
instead of dying silently or creating a nameless entry.

Verified end-to-end (non-interactive + icon paths):
- magikos-webapp-install 'GitHub Test' https://github.com ''
  -> fetch_site_icon auto-downloaded github-test.png (10.9K),
  valid .desktop (Exec=magikos-launch-webapp https://github.com,
  Icon=github-test). Launcher resolves default browser
  brave-origin.desktop -> /usr/bin/brave-origin correctly.
  (example.com test 404s Google favicon - no favicon exists;
  installer correctly errors 'Failed to download icon'.)
- gum input in headless shell: 'could not open a new TTY' -
  expected; menu launches it in a real floating terminal.
Test .desktop + icon cleaned up after verification.
NOTE: live sync of hardened installer via pkexec was still
pending at commit time (password dialog); gum + recipe +
meta dep are the functional fix, installer guard follows.
## Deep audit tuning + Limine snapshots (2026-12-31)

Live audit: Ryzen 7 3700X, 39GiB RAM (34GiB avail, swap 0B), NVMe
~1.9GB/s direct write, temps CPU 53-59C/GPU 39C/NVMe 37C, load 0.85,
no failed services/zombies. Runtime already tuned (sec.31); boot is
49.6s = firmware 21.4s + Limine 14.4s + kernel 4.0s + initrd 8.1s +
userspace 1.77s. Userspace is not the problem.

Changes (live verified 2026-12-31 + repo overlay):
- vm.swappiness 60 -> 100 (zram priority 100 preferred over disk
  swapfile; /etc/sysctl.d/99-omni-performance.conf).
- Monthly btrfs scrub: etc/systemd/system/btrfs-scrub.{service,timer}
  (OnCalendar=monthly, Persistent, idle IO, Nice=10), preset-enabled.
  Complements weekly fstrim.timer.
- Limine Btrfs snapshot boot entries: usr/local/sbin/
  omni-limine-snapshot-sync clones the first limine.conf entry block
  exactly, rewriting subvol=@ -> subvol=@/.snapshots/<name> for the
  5 newest dirs in /.snapshots; idempotent managed section, backs up
  limine.conf (.bak-YYYYMMDDHHMMSS), refuses snapshot-typed templates.
  omni-snapshot-create <label> makes a read-only snapshot + syncs.
  Snapshot layout on this host: /.snapshots/<name> (no snapper;
  /snapshots/pre-audit-followup is a legacy copy of the same tree).
- tools/install-omni-tuning.sh: one-shot live installer (sysctl,
  scrub timer, helpers, Limine sync).
Verified: sandbox limine.conf (both //Name and Name: styles, rerun
idempotent, bad names skipped), units pass systemd-analyze verify.
TODO: lower limine timeout (14.4s is mostly menu wait); BIOS Fast
Boot for the 21.4s firmware portion. AMD-Vi Completion-Wait timeouts
x7 at boot (RX 580, startup only, none ongoing).

## virt-manager launch + prioritized audit 2026-12-31 (2027-01-01)

- virt-manager needed the Python `libxml2` module (new
  `python3-libxml2.recipe` from libxml2 2.13.4) and a
  `glib-compile-schemas` scriptlet in `virt-manager.recipe` (it
  hard-overrides `GSETTINGS_SCHEMA_DIR`). Both are in the repo and live.
- Build ordering: `libclc` / `spirv-llvm-translator` are provenance stubs
  matching the canonical converted packages (`llvm.recipe` now
  `PROVIDES="llvm-libs"`); `tesseract-data-eng` no longer DEPENDS on
  `tesseract` and always curls + verifies its traineddata hashes.
  `build-packages.sh` propagates ordering failures (temp file + exit
  status), aborts on empty closure/zero built, and skips NO_FETCH stubs in
  the implicit default build (explicit stub requests still hit FENCE).
  `clean-repo.sh` refuses to prune on failed/empty closure or
  `OMNIOS_BUILD_COUNT=0`. `_stub_shape` normalises `declare -f` whitespace.
  Fixture: `packages/test-fences.sh` / `make test-fences`.
- Known hazard: the converted `gcc` package's
  `include-fixed/pthread.h` is stale vs base glibc 2.44 (C++ `std::mutex`
  fails with `PTHREAD_COND_INITIALIZER` mismatch). Live header was
  refreshed from `/usr/include/pthread.h` (backup `.bak-20270101`);
  `mesa.recipe` and `wf-recorder.recipe` force-include
  `/usr/include/pthread.h` so clean builds work regardless.
- Lock fallback on fresh installs: `swaylock` is in
  `omnios-magikos-config` + `meta-magikos` DEPENDS, and PATH is exported
  in the sway lock binding, autostart theme-seed, `swayidle-start` and
  `magikos-system-lock`. `omnios-magikos-config` no longer pulls
  `nvidia`/`nvidia-utils` (the installer TUI handles NVIDIA hardware).
- Capture: `ffmpeg.recipe` gained `--enable-zlib --enable-libwebp` (png +
  libwebp encoders); `wf-recorder.recipe` DEPENDS += `libdrm mesa`; the
  capture fallback no longer passes the resolution width as wf-recorder
  `-r` framerate; `tools/install-omni-tuning.sh` now sources its units
  and helpers from `../rootfs-overlay/`; README Ventoy/iris/layout notes
  updated.
- Still open (unchanged): generation-upgrade desktop proof, NO_FETCH
  stub payloads only in canonical, clean-room iris build against LLVM 19
  + Intel verification, MOK rotation.
