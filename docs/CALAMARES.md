# Calamares configuration notes

Sequence (`calamares/settings.conf`): welcome → locale → keyboard →
partition → packagechooser@terminal → packagechooser@desktop →
packagechooser@wm → users → summary; then partition, mount, unpackfs,
machineid, fstab, locale, keyboard, localecfg, hwclock, users,
**omnios** (custom job), umount. Calamares' own bootloader module is
not used: the omnios job installs Limine on the ESP itself.

## Partitioning

`modules/partition/partition.conf`: GPT only, `efiSystemPartitionSize:
1GiB`, `defaultFilesystemType: btrfs`, swap dropdown
(`userSwapChoices: none|file|partition`, default file). Manual
partitioning remains available. Btrfs subvolumes (@, @home, @var_log,
@var_cache, @swap) are declared in `modules/mount/mount.conf`
(`btrfsSubvolumes`).

## Choices → packages

packagechooser instances record `foot|kitty|alacritty`,
`magikos|kde|gnome|xfce`, `sway|hyprland|oxwm`. The `omnios` job maps
them to meta packages (`meta-magikos`, `meta-kde`, `meta-gnome`,
`meta-xfce`, terminal package, WM package) and runs
`chroot $rootMountPoint /usr/bin/omni install --yes <pkg>` for each,
after copying the live offline repo to `/opt/omnios/repo` in the target.

Globalstorage key spellings vary between Calamares versions
(`packagechooser_terminal` vs instance-qualified forms), so the job
scans keys defensively and falls back to the packagechooser defaults
(foot/magikos/sway). **Verify on the first VM install** with
`calamares -d` and check the `omnios:` debug lines — that is the one
integration point that cannot be fully validated without booting the
ISO. Bootloader: the live ISO boots with Limine (BIOS and UEFI) and the
omnios job installs Limine into the target ESP (`EFI/BOOT/BOOTX64.EFI`,
`boot/limine/limine.conf`, kernel and initramfs on the ESP). The
`root=` cmdline is taken from the generated `/etc/fstab`; verify it in
the first VM install with `calamares -d`.

## Swap on Btrfs

If the user picks a swap partition, Calamares/fstab handle it. If they
pick a swapfile (or nothing), the omnios job checks the generated
`/etc/fstab` and, when no swap entry exists, creates
`/swap/swapfile` (2G, `btrfs filesystem mkfile`, mode 600, `mkswap`)
and appends the fstab line. Btrfs swapfiles need the @swap subvolume
without compression — ensure mkfile/no-compress behaviour on first VM
test.
