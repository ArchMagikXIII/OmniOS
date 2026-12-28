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
  supplies `xwayland.pc`, and Mesa/wlroots rebuilt with X11/GLX and
  Xwayland support. The live binaries, wrappers and `/opt/xwayland-libs`
  are still staged by hand and not in this repo.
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
