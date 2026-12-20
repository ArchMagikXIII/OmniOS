# Proof log

## 2026-12-20 — live ISO boot and TUI install

- **Code:** commit `9b71cdc49dadee2c965e2d3aaf17600e90bdc9c0` plus
  uncommitted working-tree changes.
- **Image:** `work/iso-test/omnios-0.1.0-x86_64.iso` (4.0 GiB, ignored
  test build)
- **SHA256:** `610ca48fb1e85291b54a663b0f8f937dfd3da2b935201bb3144e0d8805c2aad1`
- **Build command:**
  `OMNI_LIVE_DEBUG=0 ROOTFS=$PWD/work/rootfs-user OUT=$PWD/work/iso-test ./iso/build-iso.sh`

### What booted

- The ISO booted in QEMU both through OVMF (UEFI) and SeaBIOS (BIOS)
  with Limine.
- The live Calamares/Sway entry started Sway and Calamares. Serial
  console showed `systemd-vconsole-setup.service` as `OK`.
- The second Limine entry (`omnios.live.tui=1`) started the text TUI
  installer without Sway.

### What installed

- A minimal TUI install (base only, no desktop, stock kernel) completed
  with no warnings.
- The installed system reached systemd boot in both UEFI (OVMF) and BIOS
  (SeaBIOS) tests.

### Known limits at this run

- The test ISO used the prebuilt `work/iso-staging/base.squashfs` from
  the earlier base build, which lacked `kbd`. The installed system
  therefore still reported `systemd-vconsole-setup.service` failing.
  The current `lfs/base-packages.list` and `lfs/02-base.sh` add `kbd`
  (and `tzdata`), but a fresh `make lfs-base` was not run for this test.
- The Calamares GUI install path with the new BIOS boot partition layout
  was not re-run. Installed-system SDDM/Sway login was not verified.
- The ISO was rebuilt after the later audit edits (removed experimental
  installer choices, docs, and base packaging changes), but that final
  rebuild was only build-checked, not boot-tested.
