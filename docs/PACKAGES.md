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

**Format decision:** this `.omni` + `.PKGINFO` + `/var/lib/omni` format
is the OmniOS package format. OmniPM's separate native
`.omni.tar.zst` + metadata JSON + `/var/lib/omnipkg` format is not used
by OmniOS. `lfs/02-base.sh` copies OmniPM at the commit pinned by
`OMNIPM_COMMIT` in `lfs/versions.env` and records it in
`/etc/omni/omnipm-commit`.

Usage on OmniOS: `omni search <q>`, `omni install <pkg> [--root DIR]`,
`omni remove <pkg>`. `--root` is used by tooling that manages a non-live root.

## Updates from GitHub

Installed systems keep the offline repo at `/opt/omnios/repo`. After the
package installs finish, both installers add the rolling GitHub repo URL
`https://github.com/ArchMagikXIII/OmniOS/releases/download/repo` to
`/etc/omni/repos.conf`. `sudo omni update --plan` lists upgrades and
`sudo omni update -y` installs newer `.omni` packages from `index.txt`
there. The offline repo stays first in the file.

Publish or refresh that repo from the build host:

```bash
make clean-repo        # prune stale packages, rebuild work/repo/index.txt
make release-manifest  # sign index.txt + manifest.json, create key pair once
make publish-repo      # upload packages, signed index, manifest and key
```

`tools/make-release-manifest.py` rewrites `work/repo/index.txt` with
`<sha256>  <file>.omni` lines and signs it (`index.txt.sig`) for
`omni update`. It also builds `work/repo/manifest.json` from the same
packages: name, version, filename and SHA256 for every `.omni`, signed as
`manifest.json.sig` for `omni upgrade`. On the first run it also creates
the release key pair: private key `work/keys/omnios-release.pem` (never
commit or publish it; back it up) and public key
`rootfs-overlay/etc/omni/keys/omnios-release.pub`, copied to
`work/repo/omnios-release.pub` for upload. Use `--generation N` to set the
generation; the default is the previous manifest generation + 1.

## Auto-harvest of converted packages

When OmniPM converts a foreign package to `.omni` (`convert_to_omnios`) or
builds one natively from AUR, it stages the payload durably in
`~/.cache/omnipkg/repo-harvest` (override: `OMNI_REPO_HARVEST_DIR`; off:
`OMNI_REPO_HARVEST=0`). Staging is deduped by `.PKGINFO` pkgname/pkgver +
SHA256 against every existing harvest payload (``OMNI_REPO_HARVEST_DIRS``
to add the canonical dir): identical copies are skipped, same
name+version with different bytes is a conflict, and a second version of
the same name is never staged alongside the first — the repo catalog
forbids duplicate pkgnames, and existing files are never overwritten.
Each decision is appended to `harvest.jsonl` in the harvest dir.

Staging is **not** publishing: signing a generation and uploading to the
GitHub `repo` release remains the maintainer's explicit step. Harvested
files flow into `work/canonical-repo` via `tools/publish-canonical.sh`
(which harvests `~/.cache/omnipkg/repo-harvest` but refuses to let a
harvested file overwrite a differing canonical copy), then
`make-release-manifest.py --repo work/canonical-repo` + upload.

`tools/publish-repo.sh` needs the GitHub CLI once (`gh auth login`). It
uploads every listed `.omni` first, then the public key, signatures and
`index.txt`, and `manifest.json` last (the generation-upgrade trigger), so
a client never sees a manifest pointing at packages that are not uploaded
yet. Changed assets are replaced; assets from earlier generations are kept
so rollback and stragglers still work. Release assets allow files up to
2 GB (the kernel and Brave packages are 150-170 MB, too large for the
normal git tree).

## Signed generation upgrades

**Plain `omni upgrade` (no flags) is the rolling blanket-replace** of
installed packages - it is *not* a generation move. Generation moves
require the signed manifest explicitly (`omni upgrade --manifest`); the
trigger is the signed `manifest.json`, which is published last.

With an OmniPM that has the upgrade command, installed systems can move
from generation N to N+1 using the signed manifest:

```bash
sudo omni upgrade --manifest --adopt                   # record current install as gen 0
sudo omni upgrade --manifest --plan                    # show the plan
sudo omni upgrade --manifest -y                        # download, verify, apply
```
(`--key omnios-release.pub` once, on installs that predate the shipped
public key in `/etc/omni/keys/`.)

New base images carry the public key in `/etc/omni/keys/`, so `--key` is
only needed on existing installs. `omni upgrade` reads the HTTPS repo from
`/etc/omni/repos.conf` (the same release URL) or `--repo URL`. It checks
the manifest signature before downloading anything, checks every package
SHA256 before writing to `/`, and backs up the package DB and generation
marker under `/var/lib/omni/upgrade-backups/`. The manifest is a catalog,
not the generation set: an upgrade only upgrades installed packages,
installs the manifest's explicit `install` adds, and applies its explicit
`remove` list; equal-generation replays and broken generation chains are
refused. `omni upgrade --rollback` restores files from the pre-upgrade
Btrfs snapshot and then the DB/marker; without a snapshot it refuses
rather than leaving a DB that disagrees with the files on disk.
The OmniOS `OMNIPM_COMMIT` pin is OmniPM 0.57.3 (`0176ba13a2f8e10c42d33b69f209f7c4137e5583`, full hash in `lfs/versions.env` `OMNIPM_COMMIT` - the shortened pin broke string-compare builds; see LIVE-FIXES sec.24). Both
installers record the shipped generation in `/etc/omni/generation.json`
(so `omni upgrade --plan` works without `--adopt` on new installs). It has
the upgrade and repo commands, verifies the signed repo index and
manifest, uses `sudo` automatically for system changes, resolves
package dependencies, and lets updates replace conflicting files with a
warning. The old owner loses that file in the package database. Repo
downloads use unique temporary files, duplicate index entries are
ignored, cached package hashes are reused during upgrades, and an
upgrade refuses a manifest whose packages or kernel differ from the
reviewed plan. An explicit base package install needs `--allow-base`;
`omni update` and `omni upgrade --manifest` pass it, so installed base
packages can upgrade.

`publish-repo.sh` runs `tools/make-release-manifest.py --check` before
upload. The check verifies both signatures, every package hash, the
OmniPM pin and that the manifest records the current git commit. If it
fails, commit your changes and run `make release-manifest` again.

Notes: the first `omni update` on a system downloads the full repo
(~824 MB) into `/var/cache/omni/repos/`; later runs download only new
files. `index.txt` and `manifest.json` are signed with `index.txt.sig`
and `manifest.json.sig`; both list every package SHA256. Kernel changes
still need a new base build and install.

Every base system package is built as a `.omni` package too
(`lfs/base-pkg.sh`, driven by `lfs/02-base.sh`). The build snapshots
`/usr`, `/etc` and `/var/lib` around each package build, packs the new or
changed files with `.PKGINFO`, and writes `work/repo/<name>-<version>.omni`
plus `work/repo/base-packages.tsv`. `lfs/build-base.sh` seeds
`/var/lib/omni/installed.json` with the real base versions and file lists,
so `omni update` and `omni upgrade` can update base packages like other
packages. Recipe builds whose name a base package provides (glib, pam,
pcre2) are skipped, and `make clean-repo` keeps the base packages.
Installed systems
with the old OmniPM pin need a base rebuild or reinstall to get signed
repo support.

## Default package set (preinstalled)

fish, oh-my-posh (+ Night Owl theme), nodejs+npm, opencode,
brave-origin (default browser; runtime deps `at-spi2-core` for
`libatk-1.0`, `libatk-bridge-2.0`, `libatspi.so.0` and `org.a11y.Bus`
activation, `cups` for `libcups.so.2`, and `libX11`/`libXext`/`libXfixes`/
`libXcomposite`/`libXdamage`/`libXrandr`), flameshot, plymouth (omnios theme),
sddm (+ wait-for-plymouth drop-in), sway + quickshell +
omnios-magikos-config (default desktop), foot (default terminal),
pipewire + wireplumber + pulseaudio (client libs and pactl/paplay; the
server is pipewire-pulse, enabled per-user through
`/etc/systemd/user/default.target.wants`). Quickshell is built with
`SERVICE_PIPEWIRE=ON`, so its audio/microphone/media panels work.

## Choice groups

| Group | Options (default first) |
|---|---|
| Terminal | foot, kitty (alacritty removed; its Rust build broke on the LFS toolchain and the chooser coerces stale choices to foot) |
| Kernel | stock LFS 6.12.8 (default), cachyos, cachyos-rc |

Desktop is fixed to MagikOS (Sway + Quickshell). The KDE, GNOME, Xfce,
Hyprland and OXWM recipes are marked `EXPERIMENTAL=1`. The default
`build-packages.sh` run skips them; an explicit recipe name can still
try them, but they are not offered by the installers.

Kernel recipes repack CachyOS's upstream `.pkg.tar.zst` payloads
(checksum-pinned in the recipes, pulled from mirror.cachyos.org) into
`.omni`; the base system itself stays the LFS build. Recipe copies
`/usr/lib/modules/<ver>/vmlinuz` to `/boot/vmlinuz-linux-cachyos{,-rc}`
since CachyOS relies on mkinitcpio hooks OmniOS does not ship.

Meta packages: `meta-magikos` is supported. `meta-kde`, `meta-gnome`,
`meta-xfce` are experimental (dependencies only; desktop components are
not built by the default recipe run).

OXWM recipe (experimental): upstream `zig build -Doptimize=ReleaseSmall
--prefix /usr` from github.com/tonybanters/oxwm; X11 session file written
by the recipe. It is not offered by the installers until it builds and
boots end to end.
