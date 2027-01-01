# OmniOS

An independent Linux distribution built from source (Linux From Scratch
methodology), using [OmniPM](../OmniPM) (`omni`) as its native package
manager and the text TUI installer (`omnios-live-tui`) as the installer front-end.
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
- **Installer**: the Limine boot menu offers the text
  **TUI installer** that works without Sway. GPT partitioning is automatic:
  1 MiB BIOS boot partition, 1 GiB `/boot/efi`, 1 GiB FAT `/boot`, Btrfs `/`,
  optional swapfile on Btrfs when no swap is chosen.
- **Choices at install time**:
  - Terminal: **Foot** (default), Kitty
  - Kernel: **stock LFS** (default), CachyOS regular, or CachyOS RC
- **Desktop**: **MagikOS Sway + Quickshell** with Sway (fixed default).
  KDE Plasma, GNOME, Xfce, Hyprland and OXWM recipes are experimental
  and are not offered by the TUI installer yet.
- **Default shell**: Fish + Oh-My-Posh (Night Owl theme, vendored in
  `config/default-user/fish/`).
- **Preinstalled**: OpenCode, Node.js + npm, Brave Origin (default
  browser), Flameshot (screenshots), Plymouth boot splash (MagikOS theme,
  rebranded), SDDM display manager with the wait-for-Plymouth drop-in,
  and audio via PipeWire + WirePlumber + pipewire-pulse (`pactl` from
  pulseaudio; user services enabled for every user).
- **Default desktop config**: this machine's Sway bindings plus the whole
  MagikOS Sway+Quickshell setup, borrowed from `../MagikOS`
  (`config/default-user/sway/`, `rootfs-overlay/usr/share/magikos/`,
  wallpapers in `rootfs-overlay/usr/share/omnios/wallpapers/`).
- **Package manager**: `omni` — OmniOS uses the `.omni` format
  (tar + `.PKGINFO`, `/var/lib/omni/installed.json` DB,
  `/etc/omni/repos.conf`). The OmniPM checkout is pinned in
  `lfs/versions.env`. OmniPM's `.omni.tar.zst` / `/var/lib/omnipkg`
  format is not used by OmniOS. Installed systems update `.omni` packages
  from the signed GitHub release repo (`make publish-repo`; see
  `docs/PACKAGES.md`). Plain `omni upgrade` is the **rolling** blanket
  replace of installed packages; generation moves require the signed
  manifest explicitly: `omni upgrade --manifest` (`make release-manifest`).

## Honest scope note

Compiling a full LFS base plus the desktop stack from source is a
multi-hour, multi-10-GiB build on the build host. This repo contains the complete,
runnable pipeline (download → toolchain → base → kernel → packages →
ISO → TUI VM test); it does not ship prebuilt binaries. First
successful runs are tracked in `docs/ROADMAP.md`. The TUI makes the
*install* easy for end users; it does not shorten the *distro build*.

## Layout

| Path | What |
|---|---|
| `lfs/` | Source downloads, cross-toolchain, base-system and kernel build scripts |
| `packages/` | `.omni` packaging engine + per-package recipes (foot/kitty, sway, fish, nodejs, opencode, brave-origin, at-spi2-core, …; experimental desktop recipes are skipped by default) |
| `iso/` | Live-ISO assembly (xorriso, Limine, live initramfs) and the TUI installer (`iso/live-overlay/`) |
| `rootfs-overlay/` | Files planted into the base rootfs (os-release, Plymouth/SDDM, MagikOS shell+bin, wallpapers) |
| `config/default-user/` | Default user config planted on install (Sway, Fish+OMP, MagikOS, terminals) |
| `tools/` | Release manifest/publish scripts, tuning installer, system-vs-repo audit |
| `docs/` | Architecture, build order, package list, roadmap |

## Build (outline)

```bash
make check-host     # verify build-host tools (gcc, make, xorriso, …)
make download       # fetch all LFS + package sources into work/sources
make lfs-base       # cross-toolchain + base system + kernel → work/rootfs
make packages       # build .omni repo → work/repo/*.omni
make iso            # live ISO (TUI installer) → iso/releases/omnios-*.iso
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

(Use the whole-device name from `lsblk`, not a partition; verify only the
ISO-sized prefix of the stick against the ISO's checksum, since trailing
unused bytes on the device are not part of the image:
`head -c "$(stat -c%s omnios-0.1.0-x86_64.iso)" /dev/sdX | sha256sum`.
Boot via the firmware's **UEFI: USB** entry with Secure Boot off.)

> **Ventoy:** supported. Stock Ventoy's first-match `BOOTX64.EFI` search
> can pick the wrong ESP, so the stick's `localboot.cfg` needs explicit
> entries (OmniOS ESP by fs-uuid, plus the Windows ESP); see
> `docs/LIVE-FIXES-2026-12-29.md` sec.29. Raw writing also works.

### Display / GPU rescue entries

The stock kernel builds in `i915` (Intel), `amdgpu` (AMD), `simpledrm`
and EFI/VESA framebuffer fallback; `nouveau` (NVIDIA) is a loadable
module. If a machine's GPU hangs during modeset (black screen with
backlight), pick the **nomodeset** entry from the Limine menu — the live
ISO offers both GUI and text-installer nomodeset entries, and installed
systems have `/OmniOS (nomodeset)`. This is a per-boot menu choice; to
make it permanent on an installed system, set `default_entry: 3` in
`/boot/limine/limine.conf` and `/boot/efi/limine.conf` (the fallback
initramfs is entry 2, nomodeset is entry 3). Mesa ships radeonsi,
crocus, nouveau and llvmpipe; the mesa recipe also enables **iris** +
ANV (Intel Gen8+ GL/Vulkan), but a reproducible clean build of that path
is still pending (the canonical `spirv-llvm-translator` is built against
LLVM 23 while `llvm.recipe` pins 19.1.7) and Intel hardware is not
verified yet, so Intel Gen8+ should still be treated as software-GL
until that lands.

### Secure Boot and firmware NVRAM

Limine's EFI payload is **not signed**: disable Secure Boot in firmware
to boot the live ISO or an installed system. The installer writes the
fallback `EFI/BOOT/BOOTX64.EFI` to the ESP rather than registering a
NVRAM boot entry, so if your firmware does not pick up the fallback
automatically, add one from the installed system's firmware menu or with
`efibootmgr -c -d /dev/sdX -p 2 -L OmniOS -l '\EFI\BOOT\BOOTX64.EFI'`
(adjust disk/partition to match your ESP).

## Name and license

OmniOS here is an independent Linux distribution. It is not related to
the illumos-based OmniOS distribution.

OmniOS is released under the MIT License. See `LICENSE`.
