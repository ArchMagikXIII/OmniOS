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
  installed system boot with **Limine** in both BIOS and UEFI mode;
  installed systems use the **stock LFS** kernel by default
  (CachyOS regular / RC optional).
- **Installer**: the Limine boot menu offers Calamares (GUI) and a text
  **TUI installer** that works without Sway. GPT partitioning is automatic:
  1 MiB BIOS boot partition, 1 GiB `/boot/efi`, 512 MiB FAT `/boot`, Btrfs `/`.
- **Choices at install time**:
  - Terminal: **Foot** (default), Kitty
  - Kernel: **stock LFS** (default), CachyOS regular, or CachyOS RC
- **Desktop**: **MagikOS Sway + Quickshell** with Sway (fixed default).
  KDE Plasma, GNOME, Xfce, Hyprland and OXWM recipes are experimental
  and are not offered by Calamares or the TUI installer yet.
- **Default shell**: Fish + Oh-My-Posh (Night Owl theme, vendored in
  `config/default-user/fish/`).
- **Preinstalled**: OpenCode, Node.js + npm, Brave Origin (default
  browser), Flameshot (screenshots), Plymouth boot splash (MagikOS theme,
  rebranded), SDDM display manager with the wait-for-Plymouth drop-in.
- **Default desktop config**: this machine's Sway bindings plus the whole
  MagikOS Sway+Quickshell setup, borrowed from `../MagikOS`
  (`config/default-user/sway/`, `rootfs-overlay/usr/share/magikos/`,
  wallpapers in `rootfs-overlay/usr/share/omnios/wallpapers/`).
- **Package manager**: `omni` — OmniOS uses the `.omni` format
  (tar + `.PKGINFO`, `/var/lib/omni/installed.json` DB,
  `/etc/omni/repos.conf`). The OmniPM checkout is pinned in
  `lfs/versions.env`. OmniPM's `.omni.tar.zst` / `/var/lib/omnipkg`
  format is not used by OmniOS. See `docs/PACKAGES.md`.

## Honest scope note

Compiling a full LFS base plus the desktop stack from source is a
multi-hour, multi-10-GiB build on the build host. This repo contains the complete,
runnable pipeline (download → toolchain → base → kernel → packages →
ISO → Calamares VM test); it does not ship prebuilt binaries. First
successful runs are tracked in `docs/ROADMAP.md`. Calamares makes the
*install* easy for end users; it does not shorten the *distro build*.

## Layout

| Path | What |
|---|---|
| `lfs/` | Source downloads, cross-toolchain, base-system and kernel build scripts |
| `packages/` | `.omni` packaging engine + per-package recipes (foot/kitty/alacritty, sway, fish, nodejs, opencode, Calamares, …; experimental desktop recipes are skipped by default) |
| `calamares/` | Installer config: partitioning (GPT/BIOS boot/1G EFI/512M `/boot`/Btrfs), package choosers, `omnios` job module |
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

See `docs/BUILD.md` for the long version, `docs/ROADMAP.md` for status,
and `docs/PROOF.md` for recorded boot/install runs.

## Installing to USB

Write the ISO **raw** to a USB stick (whole-device write): BalenaEtcher,
Rufus in **DD mode**, or

```bash
sudo dd if=omnios-0.1.0-x86_64.iso of=/dev/sdX bs=4M status=progress conv=fsync
```

(Use the whole-device name from `lsblk`, not a partition; verify with
`sudo sha256sum /dev/sdX` against the ISO's checksum. Boot via the
firmware's **UEFI: USB** entry with Secure Boot off.)

> **Known issue — Ventoy does not work (yet):** copying the ISO onto a
> Ventoy stick fails to boot (“failed to read boot sector”). Ventoy
> emulates a virtual CD and injects into the initramfs, which conflicts
> with our custom live initramfs media probing. Raw writing works and is
> the supported method for now; Ventoy support is a TODO.

## Name and license

OmniOS here is an independent Linux distribution. It is not related to
the illumos-based OmniOS distribution.

OmniOS is released under the MIT License. See `LICENSE`.
