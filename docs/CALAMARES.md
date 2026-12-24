# Calamares configuration notes

Sequence (`calamares/settings.conf`): welcome → locale → keyboard →
partition → packagechooser@terminal → packagechooser@kernel → users →
summary; then partition, mount, unpackfs,
machineid, fstab, locale, keyboard, localecfg, hwclock, users,
**omnios** (custom job), umount. Calamares' own bootloader module is
not used: the omnios job installs Limine on the ESP itself.

## Partitioning

`modules/partition/partition.conf`: GPT only, automatic 1 GiB `/boot/efi`
ESP, a 1 MiB BIOS boot partition (Limine BIOS stage2 on GPT), a 1 GiB
FAT32 `/boot` partition, `defaultFilesystemType: btrfs`, swap dropdown
(`userSwapChoices: none|file|small|suspend`, default file). Manual
partitioning remains available. Btrfs subvolumes (@, @home, @var_log,
@var_cache, @swap) are declared in `modules/mount/mount.conf`
(`btrfsSubvolumes`).

The live ISO boot menu has a second entry, **OmniOS Live (text TUI
installer, no Sway)**, which passes `omnios.live.tui=1`. It starts
`/usr/bin/omnios-live-tui` instead of Sway/Calamares and creates the same
layout and package selection from a plain text menu.

## Choices → packages

packagechooser instances record `foot|kitty` (alacritty removed; coerced to foot) and the kernel
choice. Desktop is fixed to MagikOS (`meta-magikos` + `sway`); KDE,
GNOME, Xfce, Hyprland and OXWM are experimental and not offered. The
`omnios` job installs the terminal package, kernel package, `meta-magikos`,
`sway`, `limine` and `pam`, and runs
`chroot $rootMountPoint /usr/bin/omni install --yes <pkg>` for each,
after copying the live offline repo to `/opt/omnios/repo` in the target.

Globalstorage key spellings vary between Calamares versions
(`packagechooser_terminal` vs instance-qualified forms), so the job
scans keys defensively and falls back to the packagechooser defaults
(foot/magikos/sway). Both installers add the user to `netdev` (iwd D-Bus)
alongside the other default groups. **Verify on the first VM install** with
`calamares -d` and check the `omnios:` debug lines — that is the one
integration point that cannot be fully validated without booting the
ISO. Bootloader: the live ISO boots with Limine (BIOS and UEFI) and the
omnios job installs Limine into both FAT volumes (`/boot` and `/boot/efi`:
`limine/limine.conf`, `limine/vmlinuz`, `limine/initramfs.img`,
`EFI/BOOT/BOOTX64.EFI`), then runs `limine bios-install` on the disk for
BIOS. The `root=` cmdline is taken from the generated `/etc/fstab`; verify
it in the first VM install with `calamares -d`.

## Swap on Btrfs

If the user picks a swap partition, Calamares/fstab handle it. If they
pick a swapfile (or nothing), the omnios job checks the generated
`/etc/fstab` and, when no swap entry exists and
`partitionChoices['swap'] != 'none'`, creates `/swap/swapfile` (2G,
`btrfs filesystem mkswapfile`, mode 600) and appends the fstab line.
The swapfile lives on the @swap subvolume without compression; choosing
"none" in the Calamares dropdown now reliably suppresses it.
