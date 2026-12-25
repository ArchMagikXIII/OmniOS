# OmniOS packages (.omni)

Format: tar (zstd) containing `.PKGINFO` (`pkgname=`, `pkgver=`,
`arch=`, `description=`, repeated `depends=`/`provides=`), optional
`.INSTALL` POSIX-sh scriptlets (`pre_install`/`post_install`/
`pre_upgrade`/`post_upgrade`/`pre_remove`/`post_remove`, `$1` = new
version), and payload paths relative to `/`. Implemented by
`../OmniPM/omni/omnios.py` (stdlib only): repo scan via
`/etc/omni/repos.conf` (+ `/opt/omnios/repo`), dependency-topological
resolve, path-traversal-safe extraction, scriptlets run chrooted into
the target root, DB at `/var/lib/omni/installed.json`.

**Format decision:** this `.omni` + `.PKGINFO` + `/var/lib/omni` format
is the OmniOS package format. OmniPM's separate native
`.omni.tar.zst` + metadata JSON + `/var/lib/omnipkg` format is not used
by OmniOS. `lfs/02-base.sh` copies OmniPM at the commit pinned by
`OMNIPM_COMMIT` in `lfs/versions.env` and records it in
`/etc/omni/omnipm-commit`.

Usage on OmniOS: `omni search <q>`, `omni install <pkg> [--root DIR]`,
`omni remove <pkg>`. `--root` is what Calamares uses.

## Default package set (preinstalled)

fish, oh-my-posh (+ Night Owl theme), nodejs+npm, opencode,
brave-origin (default browser; runtime deps `at-spi2-core` for
`libatk-1.0`, `libatk-bridge-2.0`, `libatspi.so.0` and `org.a11y.Bus`
activation, `cups` for `libcups.so.2`, and `libX11`/`libXext`/`libXfixes`/
`libXcomposite`/`libXdamage`/`libXrandr`), flameshot, plymouth (omnios theme),
sddm (+ wait-for-plymouth drop-in), sway + quickshell +
omnios-magikos-config (default desktop), foot (default terminal),
pipewire + wireplumber + pulseaudio (client libs and pactl/paplay; the
server is pipewire-pulse, enabled per-user through
`/etc/systemd/user/default.target.wants`). Quickshell is built with
`SERVICE_PIPEWIRE=ON`, so its audio/microphone/media panels work.

## Choice groups

| Group | Options (default first) |
|---|---|
| Terminal | foot, kitty (alacritty removed; its Rust build broke on the LFS toolchain and the chooser coerces stale choices to foot) |
| Kernel | stock LFS 6.12.8 (default), cachyos, cachyos-rc |

Desktop is fixed to MagikOS (Sway + Quickshell). The KDE, GNOME, Xfce,
Hyprland and OXWM recipes are marked `EXPERIMENTAL=1`. The default
`build-packages.sh` run skips them; an explicit recipe name can still
try them, but they are not offered by the installers.

Kernel recipes repack CachyOS's upstream `.pkg.tar.zst` payloads
(checksum-pinned in the recipes, pulled from mirror.cachyos.org) into
`.omni`; the base system itself stays the LFS build. Recipe copies
`/usr/lib/modules/<ver>/vmlinuz` to `/boot/vmlinuz-linux-cachyos{,-rc}`
since CachyOS relies on mkinitcpio hooks OmniOS does not ship.

Meta packages: `meta-magikos` is supported. `meta-kde`, `meta-gnome`,
`meta-xfce` are experimental (dependencies only; desktop components are
not built by the default recipe run).

OXWM recipe (experimental): upstream `zig build -Doptimize=ReleaseSmall
--prefix /usr` from github.com/tonybanters/oxwm; X11 session file written
by the recipe. It is not offered by the installers until it builds and
boots end to end.
