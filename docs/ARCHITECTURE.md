# OmniOS architecture

```
upstream tarballs ──lfs/01,02,03──▶ base rootfs (systemd, kernel, dracut)
upstream tarballs ──packages/──────▶ work/repo/*.omni  (own format)
config/default-user + rootfs-overlay ─▶ planted by Calamares omnios job
work/rootfs + base.squashfs + repo ──iso/build-iso.sh──▶ omnios-*.iso
live ISO ──Calamares──▶ GPT: 1G EFI + optional swap + Btrfs(@,@home,...)
                        unpackfs base → omni install choices → user config
```

## Why it is its own distro (not Arch/Fedora/Debian based)

- The base system is compiled from upstream sources by `lfs/` scripts
  (cross-toolchain → chroot base → kernel from source). No foreign
  distribution's package binaries are in the base.
- Desktop/terminal/WM packages are compiled from upstream release
  tarballs by `packages/recipes/`, staged with `DESTDIR`, and packed as
  `.omni` files (tar + `.PKGINFO` + optional POSIX `.INSTALL`
  scriptlets). `omni` (OmniPM's new `omni/omnios.py` backend) resolves
  dependencies from `/etc/omni/repos.conf`, extracts payloads safely,
  runs scriptlets chrooted, and records `/var/lib/omni/installed.json`.
- The only upstream *binary* repacks are tools that only ship binaries
  upstream: Oh-My-Posh, Kitty, OpenCode, Zig, and Brave Origin's `.deb`
  payload (same model as MagikOS's `brave-origin-bin`). These are
  payloads, not a base system.

## Installer

Calamares is only the front-end (partitioning UI, user creation,
choices). It is built from source (`calamares` recipe) and shipped on
the live ISO; the `omnios` job module does the OmniOS-specific work
with the target's own `omni` binary. See `docs/CALAMARES.md`.

## Default desktop

MagikOS (Sway + Quickshell) is the default because that is the working
setup on the development machine: live `~/.config/sway` bindings,
`../MagikOS/shell/` Quickshell, `../MagikOS/bin/` `magikos-*` tools,
Fish + Oh-My-Posh Night Owl (`config/default-user/fish/`), wallpapers,
Plymouth theme and SDDM drop-ins — all borrowed, rebranded OmniOS where
user-visible (Plymouth theme name/dir, SDDM `Current=omnios`).
