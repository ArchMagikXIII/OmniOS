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

Usage on OmniOS: `omni search <q>`, `omni install <pkg> [--root DIR]`,
`omni remove <pkg>`. `--root` is what Calamares uses.

## Default package set (preinstalled)

fish, oh-my-posh (+ Night Owl theme), nodejs+npm, opencode,
brave-origin (default browser), flameshot, plymouth (omnios theme),
sddm (+ wait-for-plymouth drop-in), sway + quickshell +
omnios-magikos-config (default desktop), foot (default terminal).

## Choice groups

| Group | Options (default first) |
|---|---|
| Terminal | foot, kitty, alacritty |
| Desktop | magikos (Sway+Quickshell), kde, gnome, xfce |
| WM | sway, hyprland, oxwm |
| Kernel | cachyos (7.3.9-1, default), cachyos-rc (7.4.rc5-2), stock LFS |

Kernel recipes repack CachyOS's upstream `.pkg.tar.zst` payloads
(checksum-pinned in the recipes, pulled from mirror.cachyos.org) into
`.omni`; the base system itself stays the LFS build. Recipe copies
`/usr/lib/modules/<ver>/vmlinuz` to `/boot/vmlinuz-linux-cachyos{,-rc}`
since CachyOS relies on mkinitcpio hooks OmniOS does not ship.

Meta packages: `meta-magikos`, `meta-kde`, `meta-gnome`, `meta-xfce`
(dependencies only; desktop components built by
`packages/build-desktop.sh`).

OXWM recipe: upstream `zig build -Doptimize=ReleaseSmall --prefix /usr`
from github.com/tonybanters/oxwm; X11 session file written by the
recipe. Note OXWM is an X11 WM — with SDDM's Wayland mode it appears as
an X session; that matches upstream usage (LightDM/GDM/SDDM session list).
