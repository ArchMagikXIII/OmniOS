# OmniOS

An independent Linux distribution built from source (Linux From Scratch
methodology), using [OmniPM](../OmniPM) (`omni`) as its native package
manager and [Calamares](https://calamares.io/) as the installer front-end.
Not based on Arch, Fedora, or Debian — the base system is compiled from
upstream sources by the scripts in `lfs/`, and every desktop/terminal/WM
package is compiled from its upstream release by the recipes in
`packages/recipes/` into OmniOS's own `.omni` package format.

## What you get

- **Base**: LFS cross-toolchain + systemd-based base system, kernel built
  from source, Btrfs root with `@`, `@home`, `@var_log`, `@var_cache`
  subvolumes, optional swap (partition or swapfile). The live ISO and
  installed system boot with **Limine**; installed systems use the
  **CachyOS regular** kernel by default (CachyOS RC optional).
- **Installer**: Calamares (built from source, shipped on the live ISO).
  GPT partitioning is automatic: 1 GiB `/boot/efi`, optional swap, Btrfs `/`.
- **Choices at install time**:
  - Terminal: **Foot** (default), Kitty, Alacritty
  - Desktop: **MagikOS Sway + Quickshell** (default), KDE Plasma, GNOME, Xfce
  - Window manager: **Sway** (default), Hyprland, OXWM
    ([tonybanters/oxwm](https://github.com/tonybanters/oxwm), Zig/X11)
  - Kernel: **CachyOS regular** (default), CachyOS RC, or the stock LFS kernel
- **Default shell**: Fish + Oh-My-Posh (Night Owl theme, vendored in
  `config/default-user/fish/`).
- **Preinstalled**: OpenCode, Node.js + npm, Brave Origin (default
  browser), Flameshot (screenshots), Plymouth boot splash (MagikOS theme,
  rebranded), SDDM display manager with the wait-for-Plymouth drop-in.
- **Default desktop config**: this machine's Sway bindings plus the whole
  MagikOS Sway+Quickshell setup, borrowed from `../MagikOS`
  (`config/default-user/sway/`, `rootfs-overlay/usr/share/magikos/`,
  wallpapers in `rootfs-overlay/usr/share/omnios/wallpapers/`).
- **Package manager**: `omni` — native OmniOS backend in
  `../OmniPM/omni/omnios.py` (`.omni` packages, `/var/lib/omni` DB,
  `/etc/omni/repos.conf`). OmniPM's cross-distro translation still works
  on other distros; on OmniOS it installs natively.

## Honest scope note

Compiling a full LFS base + KDE/GNOME from source is a multi-hour,
multi-10-GiB build on the build host. This repo contains the complete,
runnable pipeline (download → toolchain → base → kernel → packages →
ISO → Calamares VM test); it does not ship prebuilt binaries. First
successful runs are tracked in `docs/ROADMAP.md`. Calamares makes the
*install* easy for end users; it does not shorten the *distro build*.

## Layout

| Path | What |
|---|---|
| `lfs/` | Source downloads, cross-toolchain, base-system and kernel build scripts |
| `packages/` | `.omni` packaging engine + per-package recipes (foot/kitty/alacritty, sway/hyprland/oxwm, kde/gnome/xfce metas, fish, nodejs, opencode, …) |
| `calamares/` | Installer config: partitioning (GPT/1G EFI/Btrfs/optional swap), package choosers, `omnios` job module |
| `iso/` | Live-ISO assembly (xorriso, Limine, live initramfs) |
| `rootfs-overlay/` | Files planted into the base rootfs (os-release, Plymouth/SDDM, MagikOS shell+bin, wallpapers) |
| `config/default-user/` | Default user config planted on install (Sway, Fish+OMP, MagikOS, terminals) |
| `docs/` | Architecture, build order, package list, Calamares notes, roadmap |

## Build (outline)

```bash
make check-host     # verify build-host tools (gcc, make, xorriso, …)
make download       # fetch all LFS + package sources into work/sources
make lfs-base       # cross-toolchain + base system + kernel → work/rootfs
make packages       # build .omni repo → work/repo/*.omni
make iso            # live ISO with Calamares → iso/release/omnios-*.iso
make test-vm        # boot ISO in QEMU and sanity-check the live env
```

See `docs/BUILD.md` for the long version and `docs/ROADMAP.md` for what
has actually been executed so far.
