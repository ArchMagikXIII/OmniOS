# OmniOS architecture

```
upstream tarballs ──lfs/01,02,03──▶ base rootfs (systemd, kernel, dracut)
upstream tarballs ──packages/──────▶ work/repo/*.omni  (own format)
config/default-user + rootfs-overlay ─▶ planted by TUI installer
work/rootfs + base.squashfs + repo ──iso/build-iso.sh──▶ omnios-*.iso
live ISO ──TUI──▶ GPT: 1M BIOS boot + 1G EFI + 1G /boot +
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

The installer is the text TUI (`/usr/bin/omnios-live-tui` in
`iso/live-overlay/`), selectable from the Limine boot menu: automatic
GPT layout, desktop/kernel/terminal choices, user creation. Calamares
was removed (TUI-only). Desktop is fixed to MagikOS Sway + Quickshell;
experimental desktops are not offered. The TUI unpacks `base.squashfs`
then runs the **target's own** `/usr/bin/omni` (seeded as a base
package; see `lfs/build-base.sh` DB seeding and
`tools/make-base-squashfs.sh` omni guard) for every package install.
See `docs/CALAMARES.md` (historical).

## Default desktop

MagikOS (Sway + Quickshell) is the default because that is the working
setup on the development machine: live `~/.config/sway` bindings,
`../MagikOS/shell/` Quickshell, `../MagikOS/bin/` `magikos-*` tools,
Fish + Oh-My-Posh Night Owl (`config/default-user/fish/`), wallpapers,
Plymouth theme and SDDM drop-ins — all borrowed, rebranded OmniOS where
user-visible (Plymouth theme name/dir, SDDM `Current=omnios`).
