# OmniOS architecture

```
upstream tarballs ──lfs/01,02,03──▶ base rootfs (systemd, kernel, dracut)
upstream tarballs ──packages/──────▶ work/repo/*.omni  (own format)
config/default-user + rootfs-overlay ─▶ planted by Calamares omnios job
work/rootfs + base.squashfs + repo ──iso/build-iso.sh──▶ omnios-*.iso
live ISO ──Calamares or TUI──▶ GPT: 1M BIOS boot + 1G EFI + 512M /boot +
                                optional swap + Btrfs(@,@home,...)
                                unpackfs base → omni install choices → user config
```

## Why it is its own distro (not Arch/Fedora/Debian based)

- The base system is compiled from upstream sources by `lfs/` scripts
  (cross-toolchain → chroot base → kernel from source). No foreign
  distribution's package binaries are in the base.
- Desktop/terminal/WM packages are compiled from upstream release
  tarballs by `packages/recipes/`, staged with `DESTDIR`, and packed as
  `.omni` files (tar + `.PKGINFO` + optional POSIX `.INSTALL`
  scriptlets). `omni` (OmniPM's `omni/omnios.py` backend, pinned by
  `OMNIPM_COMMIT` in `lfs/versions.env`) resolves dependencies from
  `/etc/omni/repos.conf`, extracts payloads safely, runs scriptlets
  chrooted, and records `/var/lib/omni/installed.json`. This `.omni`
  format is the format used by OmniOS; OmniPM's `.omni.tar.zst` and
  `/var/lib/omnipkg` format is not used here.
- The only upstream *binary* repacks are tools that only ship binaries
  upstream: Oh-My-Posh, Kitty, OpenCode, Zig, and Brave Origin's `.deb`
  payload (same model as MagikOS's `brave-origin-bin`). These are
  payloads, not a base system.

## Installer

Calamares is the graphical front-end (partitioning UI, user creation,
terminal and kernel choices). Desktop is fixed to MagikOS Sway +
Quickshell; experimental desktops are not offered. A text TUI installer (`/usr/bin/omnios-live-tui` in
`iso/live-overlay/`) offers the same automatic GPT layout and package
choices without Sway, selectable from the Limine boot menu. Both use the
target's own `omni` binary for package installation. See
`docs/CALAMARES.md`.

## Default desktop

MagikOS (Sway + Quickshell) is the default because that is the working
setup on the development machine: live `~/.config/sway` bindings,
`../MagikOS/shell/` Quickshell, `../MagikOS/bin/` `magikos-*` tools,
Fish + Oh-My-Posh Night Owl (`config/default-user/fish/`), wallpapers,
Plymouth theme and SDDM drop-ins — all borrowed, rebranded OmniOS where
user-visible (Plymouth theme name/dir, SDDM `Current=omnios`).
