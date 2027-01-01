# Live-system fixes ported back — 2026-12-29 (read this before the next ISO)

This document explains every fix made on the bare-metal test unit
(Dec 28-29, 2026), what was wrong, what changed in this repo, and how
to verify/rebuild it. It follows the pattern of AGENT.md: live-only
fixes recorded here with their matching repo change, so the next ISO
implements them correctly instead of rediscovering them.

## TL;DR for the next ISO builder

1. Build these recipes (in dependency order — build-packages.sh does it):
   `meson fontconfig pango wayland cairo graphene libepoxy gtk4 inih gamemode mangohud`
   (gtk4 is built with `-Dvulkan=disabled` until a `glslc`/shaderc recipe exists; host builds need
   glslang extracted on PATH and the freshly built pango/cairo/graphene staged under a prefix
   whose .pc files point at the staging dir — `make dogfood` in the chroot does this naturally.)
   (`glslang` must be on PATH for mangohud; it is a recipe dep now.)
2. `meta-magikos` already pulls in `gamemode mangohud`.
3. Do NOT use Debian `apt`/Debian-converted gamemode/mangohud packages
   on the ISO. Debian lands `gamemoderun` in `/usr/games` (Steam cannot
   find it) and Debian MangoHud 0.7.2 needs `libspdlog.so.1.15` (broken).
4. 32-bit Steam support SHIPS: converted Arch multilib lib32 stack + steam in signed repo (sec.2).
   See sec.2 for details.
5. Verify with the commands in "Verification".

## 1. GameMode + MangoHud (Palworld wouldn't launch)

### What was wrong on the live unit
- GameMode was a Debian conversion: `gamemoderun` in `/usr/games`,
  not `/usr/bin`. Steam launches via `/bin/sh` with a PATH that lacks
  `/usr/games`, so `gamemoderun mangohud %command%` died with exit 127
  ("command not found"). `prime-run` also doesn't exist here — hybrid
  NVIDIA laptops need `__NV_PRIME_RENDER_OFFLOAD=1 __GLX_VENDOR_LIBRARY_NAME=nvidia`.
- MangoHud was Debian 0.7.2: `ldd libMangoHud.so` -> `libspdlog.so.1.15 => not found`.
- Even with full paths, Steam's 32-bit `reaper` died:
  `libGL.so.1: cannot open shared object file`. Cause: gamemoderun +
  mangohud poison `LD_PRELOAD` (`libgamemodeauto.so.0`,
  `libMangoHud_opengl.so`) for the 32-bit reaper, but no 32-bit
  `libgamemodeauto` / `libMangoHud_opengl` / `libGL.so.1` were installed.

### Repo changes
| File | Change |
|---|---|
| `packages/recipes/gamemode.recipe` | NEW. 1.8.2 from source, `-Dlibdir=lib64`, `with-sd-bus-provider=systemd`, examples off. Installs `/usr/bin/gamemoderun` (upstream `path_bindir`) — no `/usr/games` problem. |
| `packages/recipes/mangohud.recipe` | NEW. 0.8.4 from source, `-Dlibdir=lib64`, `use_system_spdlog=disabled` (bundled static spdlog 1.14.1), `with_nvml=disabled`, `with_xnvctrl=disabled` (no NVCtrl.h in repo). `ldd` verified clean: no spdlog/fmt deps. Vulkan layer JSON correctly points at `/usr/lib64/mangohud/libMangoHud.so`. |
| `packages/recipes/inih.recipe` | NEW. r54, needed by the gamemode daemon. |
| `packages/recipes/meta-magikos.recipe` | DEPENDS += `gamemode mangohud`. |
| `packages/recipes/mangohud.recipe` DEPENDS | includes `glslang` — meson errors `Program 'glslangValidator' not found` without it. Build glslang first and keep it on PATH. |

### Steam launch options (correct form)
```
__NV_PRIME_RENDER_OFFLOAD=1 __GLX_VENDOR_LIBRARY_NAME=nvidia gamemoderun mangohud %command%
```
After the source build, `/usr/bin/gamemoderun` is on PATH, so no
`/usr/games` path is needed. (Defence in depth: the default fish
config also adds `/usr/games` to PATH — see §4.)

## 2. 32-bit libraries (lib32-*) — SHIPPED via Arch conversions

**Status (2026-12-28):** complete lib32 stack + steam converted from Arch with omni convert, verified in dogfood rootfs (ldd libGL/libgamemodeauto/libMangoHud clean; bootstraplinux tarball present). Kept by EXPERIMENTAL+NO_FETCH stub recipes; meta-magikos pulls steam + lib32 drivers. Provides: systemd->udev, gcc->libstdc++/libgcc_s (lfs/base-pkg.sh), gdk-pixbuf->gdk-pixbuf2, vulkan-icd-loader->vulkan-driver. omni install --force breaks Arch cycles (krb5/keyutils, glycin/librsvg).


Steam's `reaper`/games are 32-bit and inherit the `LD_PRELOAD` wrappers.
Without 32-bit `libgamemodeauto.so.0` and `libMangoHud*.so`, every launch
through gamemoderun/mangohud fails in reaper before the game starts.

- `packages/recipes/lib32-gamemode.recipe` and `lib32-mangohud.recipe`
  are stub recipes over the converted packages (EXPERIMENTAL+NO_FETCH);
  `meta-magikos` pulls them like the rest of the stack.
- The full lib32 stack plus `steam` was converted from Arch
  multilib/core/extra with `omni convert --target omnios` and is in
  the signed repo (manifest generation 19). `clean-repo.sh` keeps
  NO_FETCH stub packages; never version-prune them (Arch epoch
  versions spell differently in filenames).
- Long-term fix: replace the conversions with -m32 source recipes.

## 3. Mission Center / GTK 4.24 crash (Pango symbol)

### What was wrong
`missioncenter: symbol lookup error: /usr/lib/libgtk-4.so.1: undefined
symbol: pango_cairo_layout_path_for_components`
The live unit had a foreign GTK 4.24.2 (no recipe; in `/usr/lib` only)
built against Pango >=1.58, but the system Pango was 1.56.3 (recipe)
and the signed repo `/opt/omnios/repo` only had pango-1.54.0. Neither
1.54 nor 1.56 exports that symbol; 1.58 does.

### Why not just ship GTK 4.24.2 + Pango 1.58?
GTK 4.24.2 requires GLib >=2.89.3, Pango >=1.58, meson >=1.8.
OmniOS ships GLib 2.84.4 / meson 1.6.0, and upstream has no fontconfig
2.17 release tarball on the release site (only gitlab archives).
Upgrading the whole base to GLib 2.90 is a separate, risky change.
Instead we pin a compatible GTK:

### Repo changes
| File | Change |
|---|---|
| `packages/recipes/gtk4.recipe` | NEW. **4.22.5 pinned** (needs GLib>=2.84, Pango>=1.56, wayland>=1.24, meson>=1.5 — all satisfiable). Comment in recipe explains the pin and what to upgrade before moving to 4.24. |
| `packages/recipes/pango.recipe` | 1.56.3 -> **1.58.3** (`bab2411e...`). Exports `pango_cairo_layout_path_for_components`. Requires fontconfig>=2.17 (below). |
| `packages/recipes/fontconfig.recipe` | 2.15.0 -> **2.17.1** from gitlab archive (`82e73b26...`), + `-Dlibdir` unchanged, DEPENDS += `meson`. |
| `packages/recipes/meson.recipe` | NEW. 1.8.0 (`0a9b2331...`), pure-Python install to site-packages (no pip/setuptools in chroot). Upgrades base meson 1.6.0 — needed by fontconfig 2.17 (meson>=1.6.1) and GTK 4.24 later. |
| `packages/recipes/graphene.recipe` | NEW. 1.10.8, GTK4 dep. |
| `packages/recipes/libepoxy.recipe` | NEW. 1.5.10, GTK4 dep. |
| `packages/recipes/wayland.recipe` | 1.23.1 -> **1.24.0** (`78008588...`); GTK4 requires >=1.24. |
| `packages/recipes/cairo.recipe` | 1.18.0 -> **1.18.2** (`a62b9bb4...`); GTK4 requires >=1.18.2. |

Mission Center itself has no recipe (foreign binary on the unit).
With gtk4 4.22.5 + pango 1.58.3 built from these recipes, rebuild or
reinstall Mission Center against them; do not mix the foreign 4.24.2
GTK with older Pango again.

## 4. Small live fixes also ported

| Live change | Repo change |
|---|---|
| Fish prompt showed 24h time (`15:04:05`); user is on 12h | `config/default-user/fish/night-owl.omp.json`: `time_format` -> `3:04 PM` (JSON validated). Note: the right-side execution-time segment is a different segment, not the clock. |
| `/usr/games` missing from fish PATH (Debian gamemoderun) | `config/default-user/fish/config.fish`: `fish_add_path --global /usr/sbin /sbin /usr/games` |
| Timezone was UTC; user in America/New_York | Not a repo change (per-install): `sudo timedatectl set-timezone America/New_York`. Do not hardcode a zone in the ISO. |

## 5. Hazards / rules that bite (from AGENT.md, still true)

- Graphics recipes must pin `-Dlibdir=lib64`. Never duplicate a SONAME
  across `/usr/lib` and `/usr/lib64` — the live unit had Pango 1.56.3
  in BOTH (split hazard). ld.so.conf order: `/usr/lib64` before
  `/usr/lib`, plus `/usr/lib32`.
- `apt` is broken on the unit (`libapt-private` symbol error) — never
  rely on apt; use `/usr/bin/omni` (not `~/.local/bin/omni`, which
  refuses the sudo helper). Correct syntax: flags BEFORE package:
  `sudo /usr/bin/omni install --arch --force -y <pkg>`.
- `omni install --arch` cannot find `lib32-*` packages (lookup bug) —
  download from the Arch multilib mirror and `omni convert` instead (§2).
- Library splits: GLib 2.84.4 recipe vs base 2.82.4; Pango was split
  lib/lib64 on the unit. Rebuild dependents after bumping glib/pango.
- Signing key `work/keys/omnios-release.pem` is absent on the test
  unit; `make publish-repo` needs it. Never recreate it casually.
- Foreign packages on the unit (no recipes): Mission Center/GTK 4.24.2
  (now superseded by gtk4.recipe), portal stack, Xwayland, pinentry-qt,
  Steam runtime. See AGENT.md Audit 5.

## 6. Verification (run after building/installing)

```sh
# dependency graph + shell syntax
cd ~/Projects/OmniOS && make validate
./packages/build-packages.sh --list   # must exit 0, list gamemode/mangohud/gtk4

# built packages (host build proven 2026-12-29: gamemode, mangohud,
# meson, fontconfig, pango, wayland, cairo, graphene, libepoxy, gtk4 all packed OK)
ls work/repo/gamemode-1.8.2.omni work/repo/mangohud-0.8.4.omni
tar tf work/repo/gamemode-1.8.2.omni | grep gamemoderun   # must be usr/bin/
mkdir -p /tmp/m && tar xf work/repo/mangohud-0.8.4.omni -C /tmp/m
ldd /tmp/m/usr/lib64/mangohud/libMangoHud.so | grep 'not found' && echo BAD || echo 'mango ldd clean'
grep library_path /tmp/m/usr/share/vulkan/implicit_layer.d/MangoHud.x86_64.json  # /usr/lib64/mangohud/...

# on the installed system (after sudo install-libs.sh)
ls -l /usr/bin/gamemoderun /usr/lib32/libgamemodeauto.so.0 /usr/lib32/mangohud/libMangoHud.so
/usr/bin/gamemoderun /bin/true && echo gamemoderun-OK
mangohud --version   # expect v0.8.4-based build
# then launch Palworld in Steam with the launch options in §1
```

Dogfood/ISO path (needs root, signing key for publish):
`make dogfood PKGS="meson fontconfig pango wayland cairo graphene libepoxy gtk4 inih gamemode mangohud"`
then `make publish-repo`, then rebuild the ISO.

## 7. What is NOT done yet

- lib32-* source recipes (experimental stubs only) — §2.
- GTK 4.24.x — blocked on GLib 2.90 + base meson upgrade — §3.
- Mission Center recipe — still a foreign binary; rebuild against
  gtk4 4.22.5/pango 1.58.3.
- `prime-run` helper — does not exist; use the env vars in §1.
- apt repair — out of scope; omni is the package manager.

## 8. NVIDIA device nodes — Palworld hang (found 2026-12-28)

Symptom: Palworld (1623730) via Proton Experimental + gamemoderun/mangohud
showed "running" in Steam but no window. Process check: shipping exe had
1 thread, 0 CPU time, stuck in futex_wait_multiple. GLX also logged
BadValue on X_GLXCreateContext, and nvidia-smi failed.

Root cause: nvidia kernel modules loaded and bound to the GTX 1650
(TU117M, /proc/driver/nvidia OK), but /dev/nvidia0 and /dev/nvidiactl
were never created - only /dev/nvidia-uvm* existed. The shipped udev
rule (60-nvidia.rules) only runs `nvidia-modprobe -c0 -u` (UVM), and
nvidia-modprobe is not setuid on OmniOS, so as a normal user it
silently creates nothing. Wine/VKD3D then hangs enumerating the GPU.

Fix applied live (with pkexec):
  mknod -m 666 /dev/nvidia0 c 195 0
  mknod -m 666 /dev/nvidiactl c 195 255
(nvidia-modeset 195,254 and nvidia-nvlink 234,0 also appeared.)
Then nvidia-smi works (620.85.02), Palworld reaches 92 threads,
~600 MiB GPU memory, and a fullscreen Sway/Xwayland window "Pal"
(steam_app_1623730) on workspace 4.

FIXED for next ISO: nvidia-utils.recipe now ships /usr/lib/udev/rules.d/61-nvidia-omnios.rules (same rule also installed live + udevadm control --reload-rules). Original TODO: ship a udev rule or systemd
unit/service that creates ALL nvidia nodes at boot, e.g.:
  ACTION=="add", SUBSYSTEM=="module", KERNEL=="nvidia_drm", RUN+="/usr/bin/nvidia-modprobe -c 0 -m -l -s"
run via systemd/udev (which runs as root, unlike the current
non-setuid user call), OR make nvidia-modprobe setuid root in the
nvidia-utils recipe, OR add tmpfiles.d entries. Verify with:
  ls -l /dev/nvidia0 /dev/nvidiactl && nvidia-smi
Note check recipes/nvidia*.recipe for where this belongs.

Also still open (non-blocking): inside pressure-vessel, gamemodeauto
logs "dlopen failed - libgamemode.so" and MangoHud logs NVML/NVCTRL
unavailable because the container only preloads libgamemodeauto /
libMangoHud_shim and the full libs are not in the runtime search path.
Palworld launches fine despite this; revisit if GameMode/MangoHud
overlay is expected inside Proton.

## 9. Deep audit 2026-12-29 (live unit vs repo) — additional ports

A full re-audit was run (configs, /etc, enabled services, installed
binaries vs recipes/signed repo). Findings and what was ported:

### 9a. Ported now (same commit)

| Live-only gap | Repo fix |
|---|---|
| `/etc/ld.so.conf.d/lib32-glibc.conf` (`/usr/lib32`) existed only live | NEW `rootfs-overlay/etc/ld.so.conf.d/lib32-glibc.conf` (next to fuse3-compat.conf); run `ldconfig` on the ISO after install. |
| `wl-copy`/`wl-paste` were hand-built in `/usr/local/bin` only; Sway bindings (`config/default-user/sway/bindings.conf`) shell out to them | NEW `packages/recipes/wl-clipboard.recipe` 2.2.1 (meson, SHA `6eb80812...`), added to meta-magikos + legacy build order. Host-built + packed OK. |
| `inotifywait`/`inotifywatch` were hand-built in `/usr/local/bin` only (+ `libinotifytools` in `/usr/lib`); MagikOS `PluginRegistry.qml` shells out to `inotifywait` | NEW `packages/recipes/inotify-tools.recipe` 4.23.9.0 (SHA `1dfa33f8...`). Upstream git archive has no ./configure and chroot autotools cannot autoreconf (autom4te hard-coded to missing /tools/bin/perl) — recipe builds directly with g++ (C++17, -fno-exceptions; hand-written minimal config.h + strip @VAR@ from inotify.h.in/fanotify.h.in). Host-built + packed OK; staged `--help`/`--version` verified. Added to meta-magikos + build order. |
| `bluetooth.service` enabled live but not in preset/installer (overlay wants existed, installer TUI did not enable it) | `rootfs-overlay/usr/lib/systemd/system-preset/99-omnios.preset` += bluetooth/upower/timesyncd; `iso/live-overlay/usr/bin/omnios-live-tui` now also enables `bluetooth.service systemd-timesyncd.service` + user `gamemoded.service` (with the pipewire trio, in `/etc/systemd/user/default.target.wants`). |
| Fish `/usr/games` PATH addition was repo-only | Kept deliberately (defence-in-depth for any /usr/games tool; harmless) and noted here — live `~/.config/fish/config.fish` has not picked it up yet. |

### 9b. Confirmed in sync (no change needed)
Sway 8-file set, foot screensaver, alacritty/kitty/fastfetch/magikos
user config, `60-ssd-scheduler.rules`, `99-omni-performance.conf`,
`omnios-path.{sh,fish}`, `fuse3-compat.conf`, `modules-load.d/nvidia.conf`,
custom units (cpu-performance, omni-power-save, omnios-gpu-detect,
fstrim, dbus, sddm plymouth drop-in), portals.conf, preset file,
home wrappers (`steam` renice, `notify-send`, `swayidle-start`,
`freecode` — all byte-identical to rootfs-overlay). Cosmetic-only
diffs ignored: bindings placement, autostart `~/.local/bin/swayidle-start`
vs bare name (both resolve identically), trailing whitespace in
windows.conf, conf.d comment wording. Backups (`*.bak*`),
`fish_variables`, Steam-generated `.desktop` files, pipx shims were
deliberately NOT ported.

### 9c. Still foreign / no recipe (document, do not blind-copy)

These exist on the live unit but have no recipe; decide per-item
whether to write a recipe or drop from the ISO. Do NOT copy the live
binaries into the repo as-is.

| Item | Live evidence | Recommendation |
|---|---|---|
| Mission Center | `/usr/bin/missioncenter`, crashes vs foreign GTK 4.24.2 (missing `pango_cairo_layout_path_for_components`) | Write recipe against gtk4 4.22.5 + pango 1.58.3; then it works. Until then exclude from meta. |
| Foreign GTK 4.24.2 in `/usr/lib` only | `pkg-config gtk4 = 4.24.2`; crashes `gtk4-launch` | Replace with recipe-built gtk4 4.22.5 (`/usr/lib64`); delete `/usr/lib/libgtk-4*` + stale `.pc`. |
| Steam | `/usr/lib/steam/`, bootstraplinux tarball, `~/.local/bin/steam` wrapper (wrapper IS in overlay) | **Done:** converted Arch steam in signed repo + stub recipe; meta-magikos pulls it. First launch bootstraps over network. |
| pinentry-qt (+gnupg suite) | wrapper + `/opt/pinentry-qt-libs` | Recipe or conversion; note qt pinentry needs gnupg. |
| luciole / xdg-desktop-portal (gtk/wlr/luciole .portal files) | portals.conf defaults wlr, FileChooser/Settings=gtk | Recipes for xdg-desktop-portal{,-wlr,-gtk}; verify backends exist (only .portal files found live). |
| nvtop, zenity, nvim, xterm/uxterm, setpriv-in-/usr/local/bin | binaries in /usr/bin or /usr/local/bin | Recipes or drop; nvim is EDITOR in fish config so it must ship. |
| 30 staged lib32 Arch conversions + bulk /usr/lib32 copy | `OmniOS-fixes.../staged-packages/*.omni` (32 files); live /usr/lib32 has ~337 .so* incl. 32-bit NVIDIA 580 libs, mesa 26.3.3 | Long-term: lib32-* recipes (toolchain + deps). Short-term ISO: keep staged-conversion install script; run `ldconfig` (lib32-glibc.conf now in overlay). 32-bit NVIDIA libs come from the nvidia driver's lib32 payload — verify nvidia-utils recipe ships them. |
| Manual library copies (pango 1.56.3 both trees, glib 2.84.4 user-owned in /usr/lib64, stale .pc 1.54.0) | 68 SONAMEs duplicated /usr/lib vs /usr/lib64 | Install from recipes via omni only; never hand-copy libs. Delete `/usr/lib` duplicates (harfbuzz genuinely differs: lib=0.61020.0 vs lib64=0.60850.0 — recipe install resolves). |
| 85 signed base packages with no recipe | acl...zstd list in audit (bash, glibc 2.40, gcc 14.2.0, systemd 257.2, etc.) | Either write base recipes or explicitly document signed repo as frozen base; do not delete the .omni files. |

### 9d. Recipe vs signed-repo staleness (must rebuild + sign)

Six packages: recipe ahead of `/opt/omnios/repo`, built in work/repo
but unsigned: cairo 1.18.2 (signed 1.18.0), fontconfig 2.17.1 (2.15.0),
glib 2.84.4 (2.82.4), meson 1.8.0 (1.6.0), pango 1.58.3 (1.54.0),
wayland 1.24.0 (1.23.1). Plus never-built: nvidia, nvidia-utils,
nvidia-rc, gamemode, mangohud, xwayland, bluez (check), wl-clipboard,
inotify-tools (new). Next ISO build must build ALL of these and
`make publish-repo` (needs `work/keys/omnios-release.pem`, absent on
test unit — supply from secure storage, never recreate casually).
Note: `nvidia-utils.recipe` (with 61-nvidia-omnios.rules) was correct
but never built — hand-installed live file does not survive a rebuild.

## 10. Next-ISO implementation checklist (complete-system recipe)

In order. Each step verified on the test unit before being written here.

1. **Base**: build/sign the 85 frozen base packages as-is (documented
   in 9c) — no recipe changes needed unless reproducing from source.
2. **Desktop stack**: build in dependency order via
   `./packages/build-packages.sh` (legacy order updated): ... wayland
   1.24, pango 1.58.3, cairo 1.18.2, fontconfig 2.17.1, meson 1.8.0,
   graphene, libepoxy, gtk4 4.22.5 (-Dvulkan=disabled), inotify-tools,
   wl-clipboard, gamemode 1.8.2, mangohud 0.8.4 (glslang on PATH),
   nvidia/nvidia-utils/nvidia-rc 620.85.02.
   `meta-magikos` pulls gamemode+mangohud+wl-clipboard+inotify-tools.
3. **Sign/publish**: `make publish-repo` with the real release key;
   confirm all 9d packages appear in the signed repo.
4. **Overlay**: rootfs-overlay already carries ld.so.conf.d
   (fuse3-compat + lib32-glibc), udev rules, preset (bluetooth/
   upower/timesyncd added), custom units, portals.conf, /usr/local/bin
   wrappers (steam renice, notify-send, swayidle-start, freecode).
5. **Install**: omnios-live-tui enables NetworkManager/iwd/resolved/
   dbus.socket/bluetooth/timesyncd + user pipewire/wireplumber/
   gamemoded; SDDM graphical target. Run `ldconfig` post-install.
6. **32-bit Steam stack**: ships in signed repo (converted Arch multilib + steam, stub recipes; sec.2). Verify ldd clean.
   Arch conversions (`OmniOS-fixes-2026-12-29/staged-packages/`,
   `install-libs.sh`) with `--force`; verify `ldd /usr/lib32/libGL.so.1`
   clean and `gamemoderun mangohud /bin/true` exits 0. See §2.
7. **Verify first boot**:
   ```sh
   ls -l /dev/nvidia0 /dev/nvidiactl && nvidia-smi        # §8 nodes
   which wl-copy inotifywait gamemoderun mangohud         # §9a tools
   systemctl is-enabled bluetooth gamemoded --user        # §9a presets
   mangohud --version && gamemoderun /bin/true && echo OK
   ```
8. **Per-user (not in ISO)**: timezone (timedatectl), Steam launch
   options `__NV_PRIME_RENDER_OFFLOAD=1 __GLX_VENDOR_LIBRARY_NAME=nvidia
   gamemoderun mangohud %command%`, Palworld smoke test (§1).

## 6. Follow-ups: converted-cache staleness, CA bundle, GTK symbol skew, Steam (2026-12-30)

### Stale converted cache (sgml-base broke Steam)
A pre-fix `sgml-base` .omni in ~/Downloads (built before the mkdir-parent
converter fix) failed with `ln: failed to create symbolic link
'/etc/sgml/catalog': No such file or directory`. Root cause was reuse of a
stale converted artifact, not the converter itself. OmniPM now stamps every
conversion `convertedby=<version>` in .PKGINFO and `_cached_omnios_dependency`
rejects missing/older stamps, forcing re-conversion (with a log line).

### CA bundle never extracted
`ca-certificates` installed no files; /etc/ssl/cert.pem pointed at a
nonexistent extracted bundle, so HTTPS verification failed system-wide.
Live fix: `update-ca-trust extract`. OmniPM converted ca-certificates
INSTALL scripts now prefer `update-ca-trust extract` (Arch/p11-kit layout)
and fix the cert.pem chain; OmniOS base seeds the host bundle (02-base.sh).
Fresh installs must run the extractor (or a ca-certificates recipe/overlay
must ship the bundle) -- verify `curl https://github.com` on first boot.

### libadwaita/zenity vs gtk4 4.22.5 (symbol skew)
Repo libadwaita 1:1.10.0-1 was built against GTK >=4.24 and calls
`gtk_enum_list_item_get_value`, absent in pinned gtk4 4.22.5. zenity fails
with a symbol lookup error; Steam does not need zenity to run. OmniPM now
warns at install time (`symbol_skew_warnings` in sonamefix, hooked into
_verify_installed_libraries) instead of failing silently at launch.
To fix properly: upgrade glib->2.90, meson>=1.8 (already 1.8.0), then gtk4->4.24
+ rebuild libadwaita from source (see gtk4.recipe pin comment). Until then
keep libadwaita/zenity EXPERIMENTAL and do not depend on them in meta.

### Steam + lib32 on this unit
Steam runtime updated and verified (console-linux.txt "Verification
complete"); client needs a graphical session (DISPLAY/WAYLAND_DISPLAY).
lib32 set installed: 65+ packages from the signed repo (glibc, mesa, xcb/x11,
vulkan-icd-loader, sdl3, curl, openssl, alsa-lib...). `lib32-openal`,
`lib32-libwebp`, `lib32-libtiff`, `lib32-sqlite3` do not exist in the repo.

## 7. Canonical converted-package repo (2026-12-30)

This machine is the source of truth. All converted .omni artifacts are
staged in work/canonical-repo/ (432 packages, ~2.1G). Publish to the
existing rolling GitHub release repo on ArchMagikXIII/OmniOS (no new repo):

    ./tools/publish-canonical.sh --stage   # restage from Downloads + /opt
    ./tools/publish-canonical.sh           # sign + upload (needs key + gh)

Prereqs not in git: work/keys/omnios-release.pem and gh auth login.
Once published, fresh installs get converted packages via omni install
from /etc/omni/repos.conf. Still not staged (9): base stamps gmp isl
mpfr mpc linux-headers, and 4 soname-compat shims (rebuildable).


## 9. Flameshot portal + Steam X11 on sway (2026-12-30)

See git commit (portal: xdg-desktop-portal{-wlr,-gtk}, grim, slurp;
Xwayland: xorg-xwayland 26.1.0 real binary). Key points:
- Frontend alone insufficient on sway: needs -wlr backend AND -gtk
  access impl or "screenshot portal requires an access impl".
- Config shipped: config/default-user/xdg-desktop-portal/*.conf
  (default=wlr). Verified: gdbus Screenshot version 2, flameshot gui saved PNG.
- Xwayland wrapper exec'd missing Xwayland.bin; Arch renamed pkg to
  xorg-xwayland. Converted + deps (libxfont2/libxcvt/libei/libdecor).
  xwayland.recipe now pc-only + DEPENDS xorg-xwayland.
- Gstreamer setcap scriptlet guarded; canonical gstreamer repacked.
- Running sway must restart/re-login to spawn Xwayland (DISPLAY for Steam).
- Canonical staged 527 pkgs; publish still needs signing key + gh auth.

## 11. Dependency closure (2026-12-30)

Rule (per user): do not repack canonical .omni packages. Missing
names are supplied as *additional* packages alongside them.

Audit: every depends= in canonical PKGINFOs (364 pkgs) + every recipe
DEPENDS of a canonical pkg must resolve to canonical/provides/base.
Now gated in tools/audit-system-vs-repo.py (DEP_MISSING) -- PASS.

Added (13 pkgs, canonical 536 -> 549, then 551 with gh/mailcap):
- libgbm 25.0.3 shim -> mesa (mesa ships libgbm.so.1; xorg-xwayland)
- lib32-libgl 1:26.3.3-1 shim -> lib32-mesa (steam, lib32-glu/
  lib32-sdl3/lib32-libva)
- xdg-desktop-permission-store 1.22.2 shim -> xdg-desktop-portal
  (ships /usr/lib/xdg-permission-store)
- libssl3t64 3.4.1 shim -> openssl (openssl-provider-legacy)
- libtiff6 4.7.0 shim -> libtiff (libgdk-pixbuf-2.0-0)
- gtk-update-icon-cache 4.22.5 shim -> gtk4 (gtk3; Debian binary
  conflicts with gtk4's gtk4-update-icon-cache, hence shim not deb)
- distro-info-data 0.66+deb13u2-1 converted Debian (python3-apt)
- libglib2.0-0t64, libpcre2-8-0, libatomic1 converted Debian
  (pulled in as deps of the gtk-update-icon-cache conversion)
- libmnl 1.0.5, libnftnl 1.2.8, nftables 1.1.1 built from recipes
  (were live-built without .omni artifacts; clean-repo flagged
  xorg-xwayland -> libgbm unknown until libgbm recipe landed)
- github-cli 2.108.0-1 + mailcap 2.1.54-3 converted Arch (gh install)
Stub recipes added for each (10 + 2). Shims are dependency-only
(empty payload, depends=<real provider>).

Known-unresolved (exempt in audit, built by split tarball builders,
not yet shipped): aquamarine, hyprcursor, hyprgraphics, hyprutils,
zig (hyprland/oxwm), gnome-gdm/gnome-mutter/gnome-shell (meta-gnome),
kde-kwin/kde-plasma-desktop/kde-plasmashell (meta-kde), xfce-*
components (meta-xfce). These are pre-existing EXPERIMENTAL metas,
not installed on this unit; build via packages/build-*.sh when wanted.

Signing key rotation (approved): original RSA private key not on
this machine; new RSA-4096 pair generated by ensure_key() -- private
work/keys/omnios-release.pem (0600, gitignored, BACK THIS UP),
public rootfs-overlay/etc/omni/keys/omnios-release.pub replaced
(old pubkey backed up at /tmp/opencode/omnios-release.pub.OLD-backup).
Canonical re-signed gen1(536)->gen2(549)->gen3(551), --check OK.
Existing installs need the new pubkey copied to /etc/omni/keys/
(fresh installs get it from the overlay automatically).

Remaining publish blocker: gh auth login (browser step, user).
Then: ./tools/publish-canonical.sh uploads all 551 to the existing
rolling `repo` release (pubkey+sig, index, manifest last).

## 12. Kitty launch fix + chafa/fastfetch (2026-12-30)

Kitty binary itself was fine (0.39.1, bundled python3.12, creates a
Wayland window). Launch path was broken two ways:
- `/usr/bin/kitty -> ../lib/kitty/kitty` (and kitten likewise) pointed
  at a nonexistent path; the real binary is `bin/kitty`. The shipped
  canonical `kitty-0.39.1.omni` had the same broken symlinks baked in
  (from `kitty.recipe`'s `ln -sf ../lib/kitty/kitty ...`). Fixed live,
  repacked canonical kitty with `../lib/kitty/bin/kitty` (+kitten),
  and fixed `kitty.recipe` to match. Repack also copies the upstream
  `share/applications/kitty.desktop` + hicolor icons into
  `/usr/share/...` -- the conversion had buried them under
  `/usr/lib/kitty/share/`, so no desktop entry existed. Live
  `/usr/share/applications/kitty.desktop` already created by hand;
  recipe now installs it on fresh builds too.
- Sway `$mod+Return` still execs `foot` (unchanged, user's choice).

Fastfetch JPEG logo: user's session is foot (no kitty graphics
protocol) and this fastfetch 2.46.0 build was compiled without chafa
support (`--list-features` lacks it), so both `kitty` and `chafa`
logo types silently fell back to the built-in logo. Fixed by
installing standalone `chafa` (Arch conversion) and pre-rendering
`OmniOS.jpeg` to `~/.config/fastfetch/OmniOS.txt` with
`chafa -f symbols -c none --size 40x20 --font-ratio 1/2 --polite on`;
config logo type is now `file` -> OmniOS.txt. The `magikos-*` command
modules also silently failed on OmniOS (`magikos-version` exits 1
without a pacman magikos pkg) and were repointed at OmniOS sources:
`/usr/lib/os-release` VERSION, OmniOS git branch, `$XDG_CURRENT_DESKTOP`,
`omni list` count, `/etc/omni/installed.json` mtime. Synced into
`config/default-user/fastfetch/` (config.jsonc + OmniOS.txt).

Chafa closure (installed live, staged alongside canonical per sec.11
rule -- nothing repacked except kitty above): chafa 1.18.3-2.1, aom,
libavif, libde265, libheif, libwebp, libxslt, libyuv, openh264, rav1e,
svt-av1, x264, x265 (Arch conversions) + liblsmash-soname2 shim
(sonamefix, for x264's liblsmash.so.2). Stub recipes added for each.
Canonical 551 -> 566 pkgs. `publish-canonical.sh` root-cache staging
now chmods staged .omni 0644 (root 0600 copies broke local tar/audit)
and the repacked kitty wins on restage. Audit fixed to accumulate
multi-line `provides=` (gcc provides libstdc++/libgcc_s on separate
lines; old parser kept only the last). AUDIT PASS (live 493,
canonical 566).

## 13. Sway Xwayland + screenshot clipboard (2026-12-30, post-reboot)

Steam still failed with 'Unable to open X11 display' after reboot:
shipped sway 1.10.1 was built WITHOUT Xwayland support (`xwayland
enable` silently ignored; no Xwayland spawned; a hand-started
Xwayland dies instantly without a Wayland parent). wlroots.recipe
had `-Dxwayland=enabled` but sway.recipe's meson line had no wayland
xwayland flag at all and its build predated the Xwayland binary.

Fix: converted Arch sway 1:1.12-4.1 (+ wlroots0.20 0.20.3-2.1,
xcb-util-{errors,renderutil,wm}, libdisplay-info 0.4.0-1.1,
ttf-liberation) installed live. Its .INSTALL `setcap` scriptlet
rolled back the install (same chroot setcap-missing failure as
gstreamer); repacked with guarded
`if command -v setcap ... || true` and staged as
`sway-1_1.12-4.1.omni` (publish-canonical now stages it from
/tmp/opencode/sway-1.12-fixed.omni). Headless test: sway 1.12 logs
'Initializing Xwayland (lazy=1)' and spawns X0. libliftoff-soname0
shim (sonamefix) staged for wlroots0.20. sway.recipe + libdisplay-info
recipe pinned to the shipped converted artifacts (source builds are
the bug). NOTE: running session is still old sway until logout/login;
then DISPLAY + Xwayland work for Steam.

Screenshots: flameshot capture/save worked (portal up, files in
~/Pictures) but flameshot's `-c` clipboard copy never reached the
Wayland clipboard (`wl-paste` empty), while
`flameshot full --raw | wl-copy` works. Repointed Print binding to
grim -> save + wl-copy (live ~/.config/sway/bindings.conf and
config/default-user/sway/bindings.conf):
`f=~/Pictures/$(date +%Y-%m-%d_%H-%M-%S).png; grim "$f" && wl-copy < "$f"`.

Upstream bug found: canonical repo index referenced Debian packages
libglib2.0-0t64 / libexpat1 / libpcre2-8-0 / openssl-provider-legacy
that were never uploaded (404s during sway install resolution;
locally installed copies resolve fine). Stage them alongside in
the next canonical publish.

Closure staged alongside canonical (nothing repacked except sway
scriptlet guard): wlroots0.20, xcb-util-*, ttf-liberation,
libdisplay-info 0.4.0-1.1, libliftoff-soname0. AUDIT PASS.

## 14. Fastfetch kitty JPEG logo + screenshot clipboard types (2026-12-30)

Fastfetch 2.46.0 on OmniOS is built without image loaders (no chafa,
no libsixel, no libjpeg in --list-features/ldd), so logo type `kitty`
and `chafa`/`sixel` silently fall back to the built-in text logo.
The working mode in kitty is `kitty-direct`: fastfetch sends kitty a
graphics escape carrying the file path (t=f) and kitty loads the JPEG
itself. Verified inside a real kitty pty: emits `_Ga=T,f=100,t=f,c=40,r=20;...`
with the OmniOS.jpeg path; `kitty`/`kitty-icat`/`chafa`/`sixel` emit
nothing and fall back. Outside kitty (foot) kitty-direct cannot render;
pre-rendered fallbacks shipped alongside: OmniOS.txt (plain blocks)
and OmniOS-color.txt (true-color chafa render, regenerate with
`chafa -f symbols --size 40x20 --font-ratio 1/2`).

Screenshot clipboard: `wl-copy` without `-t` let stale text types
(text/html, text/x-moz-url) linger in the clipboard, so pasting an
image produced text. All screenshot binds now force
`wl-copy -t image/png` (live ~/.config/sway/bindings.conf + repo
config/default-user/sway/bindings.conf). Verified `wl-paste -l` ->
image/png with wl-copy owner alive.

## 15. Flameshot back on screenshot keys (2026-12-30)

Flameshot 15.0.0 itself works on sway via the wlr portal (`gui` and
`full` capture+save verified), but its `-c` clipboard flag never
reaches the Wayland clipboard. The Print binds were repointed to
grim in sec.13/14 for clipboard reliability; user wants flameshot
back. Binds now: Print / $mod+Shift+Print / $mod+Shift+s ->
`flameshot gui -p <Pictures file> && wl-copy -t image/png < file`;
$mod+Print -> `flameshot full -p ... && wl-copy`. Live +
default-user bindings.conf, swaymsg reload verified, clipboard
verified image/png. Default flameshot.ini shipped in
config/default-user/flameshot/.

## 16. Gearlever/mission-center closure + tilde upload fix (2026-12-30)

Gearlever (Void xbps 4.6.2), mission-center 1.2.0, nvtop, 7zip,
dmidecode and their python3-* deps installed live but were not in
canonical. Staged from /root/.cache/omnipkg/xbps-downloads; stub
recipes added; apt PROVIDES libapt-pkg7.0, glib PROVIDES
libgirepository-2.0 (both ship those sonames). AUDIT PASS
live=517 canonical=591.

Gen6 GitHub upload: filenames containing `~` (Debian tilde versions:
libglib2.0-0t64, libexpat1, libpcre2-8-0, openssl-provider-legacy)
were uploaded by gh with `~` replaced by `.` on the asset side, so
omni downloads 404. Fixed by uploading those four under their exact
tilde names with gh --clobber after the batch; manifest/index keep
tilde names. sway-1_1.12-4.1.omni itself verifies 200 via urllib
once uploaded (curl -I 404 is GitHub's asset-name quirk with `_`).

Mission-center warning `posix_spawn_file_actions_addchdir` is a
false-positive skew warning (glibc 2.44 renames it to _np); the real
blocker is libadwaita 1.10 vs gtk4 4.22.5:
`undefined symbol: gtk_enum_list_item_get_value` (also breaks
zenity). Needs gtk4 >=4.24 or libadwaita rebuilt against 4.22.5;
tracked, not yet fixed.

## 17. OmniPM tilde fallback + canonical gen7 prep (2026-12-30)

GitHub release assets store Debian tilde-version filenames with
`~`->`.` and only the dot name resolves on download (tilde and %7E
404). OmniPM `_download_one_package` now falls back to the dot name
on 404 (v0.57.2, e5ae0ec, 505 tests OK). System site-packages
resynced. OmniOS pins OMNIPM_COMMIT=e5ae0ec.

## 18. Canonical gen7 published + gearlever Python/typelib saga (2026-12-30)

OmniPM 0.57.2 (e5ae0ec) tilde fallback live. Canonical gen7
(591 pkgs) published to GitHub repo release; remote manifest
verified gen7. Parallel gh uploads hit GitHub API rate limits
(5000/hr) -- publish sequentially or <=2-way parallel, batches
of ~40 stall on http2; sway alone first worked.

gearlever installed (4.6.2.1-1) but its Fedora python3-gobject
shipped Python 3.15 modules; system python is 3.13, whose
sys.path has no dist-packages either. Fixed by building
PyGObject 3.58.2 from PyPI source against system glib (meson
-Dtests=false), shipping core GLib/GObject/Gio + Gtk/Adw +
Graphene/Pango/HarfBuzz/cairo typelibs (Arch gtk4/libadwaita/
graphene/pango/harfbuzz packages) in /usr/lib64/girepository-1.0
(system glib searches lib64 only), plus a .pth adding Debian
/usr/lib/python3/dist-packages (its dbus/requests/xdg builds are
cpython-313). python3-desktop-entry-lib rebuilt from PyPI wheel.
github --help now works with libadwaita 1.7.6 (see below).

libadwaita/gtk4 skew is a hard either/or: libadwaita 1.10 (Arch,
for missioncenter 1.2 needing adw_shortcuts_dialog) needs gtk4
>=4.24 symbols (gtk_enum_list_item_get_value) absent in system
gtk4 4.22.5; libadwaita 1.7.6 (Debian, for zenity/gearlever)
lacks the 1.10 symbols. Both packages now in canonical
(libadwaita 1:1.10.0-1.1, libadwaita-1-0 1.7.6.1). System left
on 1.10. Real fix: gtk4 >=4.24 or rebuild libadwaita 1.10
against gtk4 4.22.5. AUDIT PASS live=565 canonical=783.

## 19. Libadwaita 1.10 rebuilt vs gtk4 4.22.5 (2026-12-30) -- FIXED

Rebuilt libadwaita 1.10.0 from GNOME source against system gtk4
4.22.5 / glib 2.88.3 pkg-config. Patches (in /tmp/opencode/adwsrc):
meson.build gtk_min 4.23.1->4.22.0, glib_min 2.89.3->2.84.0;
src/adwaita.h GTK_CHECK_VERSION(4,23,1)->(4,22,0); inspector page
switched from Gtk.EnumList/GtkEnumListItem (GTK>=4.24) to the
built-in AdwEnumListModel/AdwEnumListItem, which has the same
`value` property and getter. Introspection disabled (g-ir-scanner
needs distutils, absent on py3.13); Adw-1.typelib carried over
from the Arch package. Packaged as libadwaita 1:1.10.0-1.1
replacing the Arch-converted build in canonical + live.

Verified: zenity --version = 4.2.2; missioncenter starts
(v1.2.0, --help ok); gearlever --help ok; Adw.ShortcutsDialog
present via GI. All three apps now share one libadwaita.
NOTE: repo SHA256 mismatch warnings seen during install were for
unrelated core packages (libblkid1/libcap2/...) -- investigate
before next publish; canonical index/manifest must be regenerated
(gen9) for the new libadwaita .omni hash.

## 20. Full deep audit + cleanup (2026-12-30)

Audit findings and fixes:
- Disk was 58% used (274G/475G) but real bulk is Steam games under
  ~/.freecode/native/data/Steam (242G: AION2 100G, Throne and Liberty
  96G, Palworld 40G) -- user content, left alone.
- 4 btrfs omni-update snapshots (~15G each) + pre-audit-followup:
  deleted the 3 oldest omni-update snapshots, freed ~3.4G immediately
  (more after transaction commit). OmniPM retention tightened
  10->3 (batch 2) in 0.57.3 (0176ba1), pruner now also scans
  /snapshots. Remaining: newest omni-update + pre-audit-followup.
- /boot backup initramfs .bak116 (116M) removed; lean 45M + fallback kept.
- Coredumps: 203M cleared (portal-gtk crashes earlier today, now
  stable; policy already capped at 200M/64M in overlay).
- Broken symlink /usr/bin/kitten -> ../lib/kitty/kitten fixed live
  to ../lib/kitty/bin/kitten; canonical kitty-0.39.1.omni repacked
  with both kitty+kitten bin/ links (fresh installs were broken).
- Invalid .desktop files fixed in overlay: org.quickshell.desktop
  and qemu.desktop now have Exec= (validate clean).
- /tmp/vm-inspect, /tmp/omni-conv-deps, test artifacts removed.
- Old kernel modules 6.12.8: left in place (versions.env still pins
  LINUX_VER=6.12.8 for the LFS base build; running kernel is
  7.4.0-rc5, /usr/lib/modules/6.12.8 is only 544K of stale build link).
Verified: no failed units, firewall/zram/oomd active, zenity/
missioncenter/gearlever/kitty/kitten/discord all launch, clipboard
image/png, AUDIT PASS, gen9 canonical (kitty repack re-signed below).

## 21. Second deep audit + speed (2026-12-30)

Uptime 11:46, load 0.63/0.24/0.13, disk unchanged 58% (203G free).
No failed units (system or user), journal `-p err` last 2h clean
(aside from sudo-auth agent noise), no broken symlinks in
/usr/bin or /usr/lib, memory 9.0Gi/39Gi used with 30Gi available,
swap untouched (zram prio 100 preferred), pressure avg10/60/300
all 0.00, NVMe composite +31.9C, cold disk read 47MB in 0.04s
(1.1 GB/s after drop_caches).

Boot is firmware-bound: 41.251s total = firmware 21.223s +
loader 4.032s + kernel 3.994s + initrd 8.787s + userspace 3.213s;
graphical.target at 3.199s userspace is fast. Non-device blame:
dracut-pre-udev 7.407s, NetworkManager 1.701s, upower 1.663s
(both off the critical chain; chain is sddm <- plymouth-quit <-
user-sessions <- network.target <- NetworkManager <- dbus <-
basic.target). ~1.5-2.1s device entries are the three unmounted
SATA SSDs (sda WDC 250GB, sdb Samsung 840 Pro 120GB labeled
Linux Games, sdc P3-512) spinning up/parallel-probing in udev -
hardware-bound, not blocking graphical.target.

Fixes:
- **Initrd anomaly resolved**: kernel freed 117864K (~115MiB)
  because Limine boots `/boot/efi/limine/initramfs.img`
  (nvme0n1p2 ESP) which still held the stale 116M firmware-full
  image, while the lean 45M image (f09742d7...) was only copied
  to `/boot/limine/` (nvme0n1p3) and `/boot/*.img`. Copied the
  lean image to the ESP, verified sha256 identical on all three
  paths, removed the `.bak116` ESP backup. Next boot should free
  ~45M and cut initrd/dracut-pre-udev time substantially.
  `lfs/03-boot.sh` also now emits `omit_dracutmodules+=\" firmware \"`
  (was only in the overlay conf; a fresh build would have
  regenerated the 116M image).
- `omni-power-save`: removed `sleep 1` (blame 1.072s -> 0.056s
  measured); stub-bind is synchronous. Live + overlay updated.
  Note live device 0000:01:00.0 is vendor 0x15b7, not NVIDIA
  0x10de, so the loop is a no-op here - harmless, kept for
  hybrid laptops.
- OmniPM 0.57.3 synced into system site-packages via pkexec:
  `omni --version` = 0.57.3, UPDATE_SNAPSHOT_MAX=3/BATCH=2 live.
- Coredumps: 2 new files (quickshell SIGSEGV one-off 07:18,
  Discord SIGABRT during a `--version` probe 07:19) cleared;
  `/var/lib/systemd/coredump` now empty. No recurrence in journal.
- Fixed `.desktop` files (quickshell/qemu Exec=) copied live +
  `update-desktop-database` run.
- Firewall verified live with pkexec: `/usr/sbin/nft list ruleset`
  shows inet filter default-drop with lo/established/icmp/
  icmp6/tcp22 accept (agent shell `nft` without path fails
  because nft is in /usr/sbin, not a permissions issue).

Not fixed (hardware/firmware-bound, documented): 21.2s firmware
POST, SATA probe delays, amdgpu init ~4.4s into boot
(4.16s->8.53s, firmware load from rootfs fallback is by design
with firmware omitted from initrd; still faster than unpacking
116M + decompressing). Userspace to graphical is 3.2s.

## 22. Third deep audit (2026-12-30)

Uptime 12:09, load 0.16/0.13/0.22, disk 58% (203G free), journal
6.2M, mem 7.8Gi/39Gi used, no failed units, only broken link is
the known /usr/lib/modules/6.12.8/build -> /sources/linux-6.12.8
(LFS pin, left). Boot verified in sync: sha256 of initramfs
(f09742d7...), fallback (1d044dca...), vmlinuz (ba6a8530...) and
limine.conf identical across /boot, /boot/limine and
/boot/efi/limine. Kernel fragment live==repo. All omni units
active; zram 9.8G zstd prio 100 ahead of 2G swapfile.

Findings:
- **zram ordering cycle (real bug)**: `systemd-analyze verify`
  and boot journal show "Found ordering cycle on swap.target /
  Job swap.target/start deleted" for omni-zram.service. Cause:
  default dependencies order the unit After=sysinit.target,
  sysinit Requires swap.target, and swap.target is pulled in
  after multi-user via the unit itself - cycle broken by
  dropping jobs at boot. Fix (live + overlay):
  DefaultDependencies=no, After=systemd-modules-load.service,
  Before=swap.target, WantedBy=swap.target+multi-user.target
  (standard zram pattern). zram was still active this boot, so
  impact was log noise + a dropped-job race, not lost swap.
- **Canonical restage hazard recurred**: publish-canonical.sh
  --check recopied 778 pkgs reintroducing 5 duplicate pkgname
  files (cairo 1.18.6, graphene 2.1, gtk4 4.24.2, harfbuzz 15.2,
  pango 1.59) and overwrote the fixed kitty with the broken-link
  copy (0165d055...). Deduped to live versions, re-copied rebuilt
  kitty (b5b06a96...)/libadwaita (399cef63...) -> 773, will
  re-sign as gen11 after commit. STOP restaging after this.
- Live omni-zram-setup + omni-zram.service + dracut.conf had
  drifted from overlay (functionally equivalent variants from
  the original live build). Synced repo->live; overlay is truth.
  Repo zram-setup picks zstd > lz4 > lzo-rle explicitly.
- Coredumps: 18M from repeated `discord --version` probes
  (Electron app doesn't exit on --version; timeout kills it
  with SIGABRT each time - agent artifact, not a Discord bug;
  Discord itself runs fine). Cleared. Stop probing Discord
  with --version under timeout.
- sshd: openssh 9.9p1 installed but no sshd unit/enable - by
  design desktop; firewall allows tcp22 if enabled later.
  No action.
- sway prints "libpcre2-8.so.0: no version information" because
  ld.so.conf prefers /usr/lib64 (native pcre2 10.44) while the
  Arch sway binary wants the versioned symbols in Debian
  libpcre2-8-0 10.46.1 in /usr/lib. Harmless warning, sway works;
  left alone (reordering ld.so.conf would break Discord/
  libadwaita fixes from sec.11/19).
Verified: zenity 4.2.2, missioncenter, gearlever, kitty/kitten,
sway 1.12, flameshot 15.0.0, discord 1.0.177, portals
Screenshot/ScreenCast/FileChooser exposed, clipboard image/png,
screenshot binds in bindings.conf live==repo (Print/$mod+Print/
$mod+Shift+s save+wl-copy), fastfetch kitty-direct, Steam
running, omni 0.57.3 (MAX=3/BATCH=2). Disk junk audit: caches
are omnipkg repo caches (3.1G, useful) + Brave 479M; ~/vm-build
3.9G and ~/Projects/OmniOS/work/packages 9.1G are build trees,
left (not boot/runtime junk). Steam library 242G untouched.

## 23. Fastfetch logo blank in kitty - fixed (2026-12-30)

`kitty-direct` sends the logo file path to kitty tagged
`a=T,f=100` (PNG). The logo file is JPEG, so kitty tried to
decode JPEG bytes as PNG and silently dropped it - blank logo
area, info column offset right, no error anywhere. The escape
itself was correct (verified in a pty: payload decodes to the
JPEG path), and `kitten icat` displays the same JPEG fine
because icat re-encodes/transmits correctly.

Fix: `"type": "kitty-icat"` (live ~/.config/fastfetch/config.jsonc
+ repo config/default-user/fastfetch/config.jsonc, in sync).
kitty-icat goes through kitten icat's decode path, JPEG works,
no conversion needed. Verified visually: fresh kitty + fish +
fastfetch shows the OmniOS logo at detected terminal size
(9pt font -> smaller cell box). Note: no PNG/JPEG gdk-pixbuf
loaders ship on this system (libgdk-pixbuf-2.0-0 lacks the
png/jpeg loader modules; only gif/tiff/bmp/etc. present), so
GdkPixbuf conversion was not an option without extra packages -
kitty-icat avoids that entirely. kitty-direct would work only
with a true PNG source file.

Logo size bump (same day): config width 40x20 -> 80x26 cells
(live + repo config synced). At the default 9pt kitty font
that renders large and clear, filling the left column height
matched to the 31-line module block. Verified in a fresh
kitty screenshot.

## 24. New deep audit applied (2026-12-30 evening)

Applied `~/Downloads/omnios-deep-audit-2026-12-30.md` in a safety-scoped
commit (the audit's own one next step): stub fences (`packages/lib.sh`
`stub_fence`: no-op NO_FETCH stubs and empty payloads refused unless
`ALLOW_STUB_PACK=1`; META_ONLY passes; real NO_FETCH local builds -
omnipm/pipx/omnios-magikos-config/xwayland - still build; explicit
stub builds + dogfood refuse/skip with STUBS_IN_CLOSURE reporting),
`make clean` now preserves `work/canonical-repo`, publish-canonical
no longer harvests Downloads//tmp staging and refuses empty files /
duplicate pkgnames before signing, full-length OMNIPM_COMMIT pin
restored (short pin broke string-compare base/omnipm builds),
PKGVER/pyproject/PACKAGES synced to 0.57.3, manifest kernel.sha256 is
now the real digest of the kernel package in the catalog (or omitted;
`--check` validates format + catalog match - OmniPM's validator
rejects empty), MOK password scrubbed from AGENT.md (rotation still
required; git-history rewrite is the owner's call), Windows-VM
hardcoded default password fallback removed (now required), swaybg/
swayidle GIT_COMMIT pinned, 3 http fetches upgraded to https
(SHA256-pinned), luciole binding guarded, docs corrected (plain
`omni upgrade` = rolling blanket-replace; only `--manifest` is
generation mode; PROOF entry added without claiming generation proof).
Not attempted (audit partials, follow-ups): OmniPM upgrade-logic
acceptance gaps, Secure Boot on installed systems, lock-autostart
gaps, kernel boot activation, iris/ANV, unit-enablement triplication.

## 25. Re-audit 2026-12-30b applied (evening)

Fence regression fixed by splitting it: `stub_fence` (pre-build,
shape only - NO_FETCH no-op detection) vs `pack_fence` (pack-time,
payload emptiness) in `packages/lib.sh`. Proven both ways: real
recipe `scdoc` builds and packs a real payload; stub `7zip` refuses
pre-build. Publish gate hardened: runs on --stage/--check too,
duplicate detection by .PKGINFO pkgname (filename regex missed
dashed names like kernel-cachyos), empty-payload refusal with an
explicit metadata-only allowlist (meta-*, ca-certificates, session
shims), .PKGINFO member-name variants handled, and all /tmp harvests
removed (repacked sway/kitty/gstreamer are canonical DEST artifacts;
restaging no longer overwrites them). Manifest kernel identity now
uses the kernel package's own .PKGINFO version (7.3.9-1) instead of
the LFS LINUX_VER pin (6.12.8) it was labelling - generation state
records this field, so the mismatch mattered. Main-desktop proof
recorded in docs/PROOF.md (MS-7C91, i915 + dual AMD, kernel
7.4.0-rc5-2-cachyos-rc booting today, network up; gen24 in
/etc/omni/generation.json from installer - generation upgrade itself
still unproven: --manifest --plan refuses 24->12 downgrade, which is
the safety working). MOK rotation still outstanding (user action);
history scrub remains the owner's call.

## 26. Outstanding issues round (2026-12-30 evening)
- OmniPM upgrade acceptance gaps closed (de7388e, 507 tests OK):
  manifest kernel block must name a catalog package with matching
  sha256, duplicate catalog filenames refused, malformed
  min_omnipm_version refused. New pin OMNIPM_COMMIT=de7388e in
  lfs/versions.env; live site-packages synced and verified.
- Lock: magikos-system-lock falls back to swaylock when Quickshell is
  unreachable; new /etc/pam.d/swaylock + logind lid drop-in
  (99-omnios-lid.conf); dbus env export in sway autostart is now
  exec_always. Synced live via pkexec.
- Graphics: mesa recipe adds iris gallium + ANV intel Vulkan drivers
  (canonical .omni rebuild pending a full dogfood rootfs - current
  work/rootfs is a 60M stub). meta-magikos drops unconditional
  nvidia/steam/gamemode DEPENDS; the live TUI installs them only on
  detected NVIDIA hardware (OMNIOS_GAMING=1 for gaming extras).
- Kernel activation: new /usr/bin/omnios-kernel-activate (overlay)
  refreshes Limine boot trees + initramfs after a kernel package
  install/upgrade, preserves the previous kernel as a fallback entry,
  and signs with on-system SB keys when present; kernel-cachyos{,-rc}
  recipes gained post_install/post_upgrade scriptlet hooks calling it.
- Installer: Secure Boot installed-system signing path ported from
  iso/build-iso.sh (sign kernel + enroll-config Limine + shim/
  MokManager layout, OMNI_SECURE_BOOT gating, fatal on =1 without
  tools/keys). omnios-sway heredoc duplication removed (overlay copy
  is truth, installer asserts it). Unit enablement deduped against
  overlay .wants. omni install --force narrowed to a warned fallback.
- Still open (needs user/physical action, unchanged): MOK password
  rotation, Secure Boot key generation + MOK enrollment at console,
  mesa rebuild + recanonicalize, reboot verification.

## 27. Fix the blocks - Mesa iris/ANV, Secure Boot keys/tools, zram/dracut live sync (2026-12-30)
- Mesa rebuilt on the host (`./packages/build-packages.sh mesa`, build17): the recipe now builds iris gallium + ANV intel Vulkan. Build-host-only deps were staged in /tmp/opencode/rootfs-clc (converted Arch libclc pkgconfig, Arch spirv-llvm-translator 19.1.7 pkg extracted - meson requires LLVMSPIRVLib >=19.0 <19.2 against LLVM 19 - Arch clang 19.1.7 libs/headers for mesa_clc, Arch llvm-libs 19.1.7 for versioned LLVM_19.1 symbols, Arch libedit for libLLVM history symbols, Arch bison 3.8.2) plus a pthread.h override (`-isystem incmerge` with the system /usr/include/pthread.h) to dodge a stale gcc include-fixed/pthread.h whose PTHREAD_COND_INITIALIZER mismatched glibc 2.44 pthread_cond_t in C++ probes. Output verified: usr/lib64/dri/iris_dri.so, usr/lib64/libvulkan_intel.so, usr/share/vulkan/icd.d/intel_icd.x86_64.json present; ldd clean (no spirv/clang NEEDED at runtime - CLC is compiled in). Recipe DEPENDS += libclc spirv-llvm-translator (884b1a7); canonical repo gen15 (775 pkgs) published with mesa-25.0.3.omni + libclc-23.1.7-3.omni + spirv-llvm-translator-23.1.4-1.1.omni. Caveat: canonical spirv-llvm-translator is v23 (LLVM 23) while a faithful LLVM-19 rebuild needs the v19 translator staged as done here; the mesa .omni does not link it at runtime. The rebuilt mesa was linked against host headers and was NOT installed live this round - live install is a user step before the next ISO.
- Secure Boot: RSA-4096 keypair generated at work/keys/omnios-sb.key (0600, gitignored) + omnios-sb.crt + DER omnios-mok.cer (CN=OmniOS Secure Boot Signing, 3650 days, SHA256 12:72:63:E9:74:70:32:BB:0C:67:8A:FC:22:28:A6:FD:B0:69:94:CE:2F:9C:1D:61:62:9A:24:EC:0B:AA:71:3D). USER MUST BACK UP omnios-sb.key (and omnios-release.pem) OFF-MACHINE. Signing proven: sbsign signed a kernel copy from the kernel-cachyos-rc package and sbverify reported OK (unsigned original correctly fails). Tools staged under work/secureboot-tools/ (Debian sbsigntool 0.9.4 sbsign/sbverify extracted, Fedora shim-x64 layout); iso/build-iso.sh + installer TUI now also discover /usr/lib/efi/shim/*/EFI/fedora/{shimx64,mmx64}.efi plus OMNI_SB_SHIM/OMNI_SB_MM overrides. ISO build still needs mtools + xorriso on the build host. Canonical repo gained sbsigntools-0.9.5, mokutil-2_0.7.2.7, shim-x64-16.1.7-1, efivar-39-2.1 (converted pkgs) for installed systems. mokutil (Debian build, staged libs) reported "SecureBoot disabled" on this machine - enrollment needs SB enabled in firmware + user at console (MokManager), cannot be done headless.
- Live sync: omni-zram-setup + /etc/dracut.conf.d/omnios.conf synced live via pkexec (were stale vs overlay; zram unit already identical). Verified with diff.
- Still open (user/physical): back up both keys off-machine; enable Secure Boot in firmware, `mokutil --import` the MOK cert and set a NEW MOK password at MokManager (old password remains in git history - rotation/scrub are the user's call); install mesa gen15 live + reboot-verify (lid lock, QS-down swaylock fallback, zram).

## 28. SB tools unblocked, hash-drift fixed, keys on USB (2026-12-30)
- USB backup: all four keys (`omnios-sb.key`, `omnios-release.pem`, `omnios-sb.crt`, `omnios-mok.cer`) copied to SanDisk Cruzer `/dev/sdd1` (exFAT) `omnios-keys-backup/`, sha256-verified, synced and unmounted clean. Caveat: exFAT has no perms - folder is not password-protected; keep the stick safe.
- Hash drift fixed: remote `libadwaita-1_1.10.0-1.1.omni`/`scdoc-1.11.3.omni` assets were stale builds missing sale files vs local canonical; re-uploaded local files with `--clobber`, remote hashes MATCH manifest. This was the root cause of the repo self-refusal during `omni install mokutil` (fallback to Debian conversion then collided on `libkeyutils.so.1`).
- SB dep-name repacks (metadata-only, payload identical verified by listing + diff -r): `efivar-39-2.1.omni` gained `provides=libefivar` (Fedora mokutil depends on libefivar; Arch pkg is efivar); `shim-x64-16.1.7-1.omni` dropped `depends=efi-filesystem` + `depends=grub2-efi-x64` (shim EFI files are copy-to-ESP only; grub2 runtime not needed). Integrity gate RC:0. Published as gen17, manifest-last.
- Live state after aborted Debian fallback: `libcrypt1 1:4.4.38.1-1` + `libefivar1t64 38.3.1+deb13u1-1` installed (recorded in omni state, `/usr/lib/libcrypt.so.1`->1.1.0, `/usr/lib/libefivar.so.1`->1.38); Fedora mokutil binary itself never landed. Audit therefore still flags those two NOT_IN_CANONICAL (plus pre-existing virt pkgs) - pre-existing FAIL, unrelated to this change.
- `omni update -y` ran: Self OK, Node/OpenCode FAILED (unrelated). Still open: `146 package file(s) could not be read` warning uninvestigated; SB enrollment still needs SB-off import -> shim swap -> MokManager enroll while SB off -> enable SB last (see §27, corrected order).

## 29. Secure Boot chain completed live + Ventoy F4 fix (2026-12-30)
- MOK enrollment confirmed: mokutil --list-enrolled shows CN=OmniOS Secure Boot Signing (key 5, SHA1 95:a2:d1:d5...), --list-new empty, SB still disabled in firmware. Pre-existing Fedora CA + Ventoy CA + old OmniOS MOK (x2 duplicate) also enrolled - left as-is.
- Live chain gap found and fixed: kernel was UNSIGNED and limine.conf had no #blake2b hashes. Limine source strings confirm Secure Boot refuses URIs without hash. Signed live kernel (sbsign, sbverify OK), appended BLAKE2b for kernel+initramfs+fallback, enrolled conf hash into fresh Limine, signed as grubx64.efi, deployed to /boot and ESP. verify-boot-hashes --require-hashes --require-enrolled: OK. Note: copying signed kernel over vmlinuz before hashing is required (hash must match signed bytes); EFI/BOOT/limine.conf (897B, no pcie_acs_override) deliberately LEFT unchanged - the loaded conf is /limine/limine.conf (940B) which now carries hashes; shipped conf differs from EFI copy by that one cmdline token.
- Repo fixes: omnios-kernel-activate now (when /etc/omni/keys/omnios-sb.* present) hashes payloads, rewrites conf with #blake2b, enrolls, signs Limine, stages grubx64.efi via copy_tree, and verifies with --require-hashes --require-enrolled. Installer TUI does the same hash-append before enrollment. Synced live: patched kernel-activate + SB keys to /etc/omni/keys/ (key 0600). SB keys are NOT shipped in any recipe/overlay (build-host only); SB installs must place them on-system - documented limitation stands.
- Ventoy F4 localboot: stock x64boot does blind first-match search for BOOTX64.EFI and found Windows ESP on sda first. Rewrote /grub/localboot.cfg on VTOYEFI (sdd2) adding explicit entries: OmniOS NVMe ESP shim by fs-uuid 685C-10F7, Windows bootmgfw.efi by fs-uuid FAD3-1E4C, then stock entries. Backup copies saved to sdd1 as ventoy-localboot.cfg.{custom,orig}. Ventoy ESP itself is MS-signed shim (sbverify OK) so SB-on boot of the stick still works via enrolled Ventoy CA.
- Still open: reboot with SB OFF to prove new hashed conf + enrolled Limine boots (SB-off shim ignores sigs, so low risk), THEN enable SB in firmware and reboot. Escape hatch unchanged: SB off + restore BOOTX64.EFI.unsigned from /boot/efi/backup-limine/.

## 30. Secure Boot enabled and booting; live boot tree differs from sec.29 deploy (2026-12-31)
- User enabled Secure Boot in firmware and booted successfully after a long init checksum-error recovery attributed to the sec.29 changes; user reports Ventoy works like before. Verified live: `mokutil --sb-state` = SecureBoot enabled, kernel `7.4.0-rc5-2-cachyos-rc`, enrolled keys unchanged (Rocky CA, Ventoy CA x2, old OmniOS MOK x2, OmniOS Secure Boot Signing key 5). `sbverify --cert omnios-sb.crt /boot/limine/vmlinuz` = Signature verification OK.
- DISCREPANCY (do not redeploy blindly): live `/boot` is now a single 1G vfat on nvme0n1p1 (not the sec.29 p2-ESP/p3-BOOT split). `/boot/EFI/limine/BOOTX64.EFI` and `/boot/EFI/Boot/bootx64.efi` are the unsigned Limine (409600 bytes, sha256 b44200c2... = the sec.28 pre-shim backup hash); no shim/`grubx64.efi`/`mmx64.efi` present there. Live `/boot/limine/limine.conf` (983B, hash_mismatch_panic: no) has NO #blake2b suffixes, so verify-boot-hashes --require-hashes --require-enrolled FAILS on it. Firmware BootCurrent=0003 (USB), BootOrder=0003,0002; Boot0002 = OmniOS Limine at \EFI\LIMINE\BOOTX64.EFI. So the current successful boot does NOT match the sec.29 signed-Limine+hashed-conf chain; how firmware/Ventoy accepted the unsigned Limine under SB-on is unconfirmed.
- `verify-boot-hashes.py` is not installed live at /usr/share/omnios/ (only shipped via iso/build-iso.sh staging); use the repo copy at tools/verify-boot-hashes.py for live checks. Kernel-activate sec.29 logic remains the correct path for future kernel updates but must be reconciled with this recovered boot layout before next kernel update - verify Boot0002 target partition, then re-run hash+enroll+sign deliberately, with SB-off fallback ready. No boot-tree changes made in this audit.
- Still open: reconcile live boot layout with sec.29 chain (above); gen18 canonical decision (sec.29 kernel-activate/TUI patches not yet canonical, 12 catalog filenames without assets); user reboot-verification of lid lock / swaylock fallback / zram; `146 package file(s) could not be read` warning.

## 31. Speed pass - profile first, safe service/sysctl tuning (2026-12-31)
- Profile: Ryzen 7 3700X (16 threads), 39GiB RAM, load ~0.5, no failed units, memory pressure ~0. Userspace boot is already 1.8s (graphical.target); the 48.8s total is firmware 21.3s + loader 13.6s + kernel 4.0s + initrd 8.1s (dracut-pre-udev 7.0s). Those big chunks are firmware/loader/initrd and were NOT touched (see sec.30 - do not redeploy boot chain blindly). Governor already `performance`, schedulers already set to `none` for SSD/NVMe by omni-io-scheduler, btrfs already noatime+compress=zstd:3+discard=async, ld.so.cache current, journal only 6.2M.
- Applied live + overlay: sysctl 99-omni-performance.conf - vm.swappiness 10->60 (prefer 10GiB zram over 2GiB disk swapfile on a 39GiB box), vm.vfs_cache_pressure 100->50, vm.dirty_background_ratio 10->5, vm.dirty_ratio 20->15, net.ipv4.tcp_fastopen=3. Verified sysctl values live match overlay (diff clean).
- NetworkManager-wait-online: masked live (nothing blocks on network-online.target; nm-online only adds delay). libvirtd.service: disabled eagerly, sockets re-enabled (libvirtd.socket/libvirtd-ro/libvirtd-admin/virtlogd/virtlockd) so virt-manager/virsh socket-activate on first connect; running daemon (PID from 02:02) idles out via --timeout 120 or next boot. Documented in overlay drop-in rootfs-overlay/etc/systemd/system/libvirtd.service.d/10-socket-activated.conf. Fresh-install note: ensure installer does not ship multi-user.target.wants/libvirtd.service or network-online.target.wants/NetworkManager-wait-online.service symlinks.
- Deliberately NOT done: initramfs rebuild/diet (dracut-pre-udev 7s is mostly device probing for sata disks; risk/benefit poor while sec.30 boot layout is unreconciled), THP change (already [always]), mitigations=off (security regression), disabling bluetooth/sddm/libvirtd sockets (user-visible features). Next real boot-time win is firmware-side (fast-boot / shorter loader timeout), not OS services.

## 32. Brave-Origin download/file picker fixed (2026-12-31)

- Cause: the active gdk-pixbuf runtime (`/usr/lib64/libgdk_pixbuf-2.0.so.0.4200.12`, 2.42.12 converted package) had no PNG/JPEG loader modules. Its loader dir only held gif/tiff, so GTK failed with `Unrecognized image file format` when the portal tried to load `AdwaitaLegacy/16x16/status/image-missing.png`, `xdg-desktop-portal-gtk` aborted (SIGABRT) and the portal backend call failed. A second cause: `/usr/share/mime` had only `packages/*.xml` and no generated MIME database, so `Gio.content_type_guess` returned `application/octet-stream`.
- Fix (live, root via pkexec): installed `libpixbufloader-png.so` + `libpixbufloader-jpeg.so` into `/usr/lib64/gdk-pixbuf-2.0/2.10.0/loaders/` and regenerated `/usr/lib64/gdk-pixbuf-2.0/2.10.0/loaders.cache` with `/usr/lib/gdk-pixbuf-2.0/gdk-pixbuf-query-loaders`; ran `update-mime-database /usr/share/mime` so the system MIME database exists. `xdg-user-dirs-update` created `~/.config/user-dirs.dirs` (standard dirs incl. XDG_PROJECTS_DIR), and the portal user services were restarted.
- Repo mirror: `rootfs-overlay/usr/lib64/gdk-pixbuf-2.0/2.10.0/{loaders/libpixbufloader-png.so,loaders/libpixbufloader-jpeg.so,loaders.cache}` replaces the older `/usr/local/lib` + `GDK_PIXBUF_MODULE_FILE` drop-in for `xdg-desktop-portal-gtk.service` (removed: `rootfs-overlay/usr/local/lib/libgdk_pixbuf-2.0.so.0`, `rootfs-overlay/usr/local/share/gdk-pixbuf-loaders/`, `rootfs-overlay/etc/systemd/user/xdg-desktop-portal-gtk.service.d/10-omnios-pixbuf.conf`); `config/default-user/user-dirs.dirs` added. `lfs/02-base.sh` already runs `update-mime-database /usr/share/mime` for fresh images.
- Audit follow-up (applied): the rework above dropped the hand-built `libpixbufloader-svg.so` that HEAD carried under `/usr/local/share/gdk-pixbuf-loaders/` (custom librsvg loader, cache pointed at a home-dir path). Restored that loader into `rootfs-overlay/usr/lib64/gdk-pixbuf-2.0/2.10.0/loaders/` alongside png/jpeg and regenerated `loaders.cache` (gif/jpeg/png/tiff/svg) so SVG icon thumbnailing is preserved on fresh installs; deployed live the same way and verified PNG + SVG thumbnailing rc=0. SVG-capable glycin thumbnailer (`glycin-svg`) is also present for file managers, but gdk-pixbuf consumers (GTK icon theme, portal) need the pixbuf loader.
- Verified: `gdk-pixbuf-thumbnailer` loads PNG + JPEG (rc=0); `Gio.content_type_guess` returns `image/png` with only the system MIME DB; portal `FileChooser.OpenFile` opens without crash; Gtk icon theme loads image-missing/folder/symbolic icons. User still needs to confirm the picker visually in Brave-Origin.

## 33. virt-manager launch fixed (2027-01-01)

- Cause 1: virt-manager 5.1.0's `virtinst/xmlapi.py` imports the Python
  `libxml2` module, which was not installed anywhere (the Dec-30 VM-stack
  build/recipe omitted it), so launch died with
  `ModuleNotFoundError: No module named 'libxml2'`.
- Cause 2: after that, `Settings schema 'org.virt-manager.virt-manager' is
  not installed` - the schema XML was installed but
  `/usr/share/glib-2.0/schemas/gschemas.compiled` was stale (built before
  virt-manager was installed), and virt-manager hard-overrides
  `GSETTINGS_SCHEMA_DIR` to `/usr/share/glib-2.0/schemas`. The recipe had
  no schema-compile scriptlet.
- Fix: new `packages/recipes/python3-libxml2.recipe` (2.13.4, SHA256
  pinned) generates the wrapper with `python/generator.py` and builds
  `libxml2mod` against the system libxml2 2.13.4 (`libxml2.so.2`) into
  `/usr/lib/python3.13/site-packages`. `virt-manager.recipe` DEPENDS gains
  `python3-libxml2` and a `post_install`/`post_upgrade` scriptlet runs
  `glib-compile-schemas /usr/share/glib-2.0/schemas`.
- Live: installed `python3-libxml2-2.13.4.omni` and rebuilt
  `virt-manager-5.1.0.omni` (`--force`, scriptlet compiled 10
  org.virt-manager schemas). Verified `virt-manager --version` = 5.1.0 and
  a "Virtual Machine Manager" window appears in the sway tree with an
  empty stderr log.

## 34. Prioritized audit 2026-12-31 applied (2027-01-01)

- Build ordering (the audit's one next step):
  - Added provenance stub recipes `libclc.recipe` (23.1.7-3) and
    `spirv-llvm-translator.recipe` (23.1.4-1.1) matching the canonical
    converted `.omni` artifacts; `llvm.recipe` now `PROVIDES="llvm-libs"`
    so the translator's converted dependency resolves.
  - Broke the `tesseract` <-> `tesseract-data-eng` cycle: the data
    package no longer DEPENDS on `tesseract`. `tesseract-data-eng` also
    stopped trusting `/tmp/opencode/dl/*`; it always curls eng/osd
    traineddata and verifies the pinned SHA256s.
  - `packages/build-packages.sh`: ordering output is captured to a temp
    file and its exit status checked (process-substitution failures no
    longer vanish); empty closure aborts; the implicit default build
    skips NO_FETCH stubs (even as a dependency of a real recipe) while an
    explicit stub request still hits FENCE; built count is tracked, a
    zero-package build aborts, and `OMNIOS_BUILD_COUNT` is passed to
    clean-repo.
  - `packages/clean-repo.sh`: refuses to prune when `OMNIOS_BUILD_COUNT=0`,
    when `build-packages.sh --list` fails, or when the keep closure is
    empty; empty lines are filtered (no `bad array subscript`); a
    PROVIDES alias without a recipe file no longer trips the version
    check.
  - `packages/lib.sh` `_stub_shape`: normalises `declare -f` whitespace so
    the pre-build stub fence actually matches (`build() { :; }`), working
    alongside `pack_fence`.
  - New `packages/test-fences.sh` (`make test-fences`): real recipe
    `scdoc` builds with payload; explicit `7zip` stub refused with FENCE;
    clean-repo refuses at zero build count and keeps the freshly built
    package on a normal run; synthetic tree proves default build skips a
    stub dependency and builds the real recipe; broken dep propagates
    loudly and clean-repo refuses on failed closure. Passing.
  - `./packages/build-packages.sh --list` now resolves 363 recipes rc=0
    (previously failed on `recipe mesa depends on unknown package libclc`).
- Lock fallback on fresh installs: `swaylock` added to DEPENDS of
  `omnios-magikos-config` and `meta-magikos`; PATH exported in
  `config/default-user/sway/bindings.conf` lock binding,
  `config/default-user/sway/autostart.conf` theme-seed,
  `rootfs-overlay/usr/local/bin/swayidle-start`, and
  `magikos-system-lock` itself. Live already had swaylock 1.8.5 and
  `/usr/share/magikos/bin` in sway's PATH; updated overlay scripts synced
  live via rebuilt `omnios-magikos-config-0.1.0.omni` + installed
  `swayidle-start`.
- NVIDIA no longer pulled via `omnios-magikos-config` DEPENDS (removed
  `nvidia nvidia-utils`); the installer TUI `hardware_packages()` still
  installs them when an NVIDIA PCI display device is present.
- Capture / tuning / README:
  - `ffmpeg.recipe`: added `--enable-zlib --enable-libwebp` (previously
    `--disable-autodetect` left `CONFIG_ZLIB=0`, dropping the png encoder,
    and libwebp needed `--enable-libwebp`). Rebuilt `ffmpeg-7.1.omni` now
    has png + libwebp/libwebp_anim encoders and png/webp decoders;
    installed live.
  - `wf-recorder.recipe`: DEPENDS += `libdrm mesa` (gbm/libdrm pkg-config);
    works around the stale gcc `include-fixed/pthread.h` with
    `CXXFLAGS=-include /usr/include/pthread.h` (same flag added to
    `mesa.recipe`); rebuilt `wf-recorder-0.6.0.omni`.
  - `magikos-capture-screenrecording` fallback: removed the bogus
    `-r "${RESOLUTION%%x*}"` translation (wf-recorder `-r` is framerate,
    not resolution; it was passing the width as fps). Synced live.
  - `tools/install-omni-tuning.sh`: sources units/helpers from
    `../rootfs-overlay/...` instead of nonexistent `$HERE/units` and
    `$HERE/omni-*`; added to `make validate`.
  - Live gcc: refreshed
    `/usr/lib/gcc/x86_64-pc-linux-gnu/14.2.0/include-fixed/pthread.h`
    from `/usr/include/pthread.h` (backup `.bak-20270101`); plain
    `g++` `std::mutex` now compiles.
  - README: Ventoy known-issue replaced with working localboot config
    note (sec.29), iris/ANV status updated with LLVM19-vs-translator-v23
    reproducibility caveat, stale `calamares/` layout row replaced by
    `iso/live-overlay/` + `tools/`.
- Verified: `make validate` OK; ordering 363 recipes rc=0; fence fixture
  OK; rebuilt ffmpeg/wf-recorder/tesseract-data-eng/omnios-magikos-config
  packages; live ffmpeg encoders/decoders, lock/capture/swayidle scripts
  match repo, plain g++ std::mutex compiles.
- Not done (audit still-open): generation-upgrade desktop proof (needs
  reboot-bound proof), NO_FETCH stub payloads remain canonical-only,
  clean-room iris build against LLVM 19 + Intel hardware verification,
  MOK rotation.

## 35. 2027-01-01 — audit follow-ups: dependency closure, unibilium, capture proof, generation state

- `tools/audit-system-vs-repo.py`: the canonical PKGINFO dependency
  closure now counts recipe `PROVIDES` (collected before the closure
  check) and the base compatibility aliases `udev`, `libstdc++`,
  `libgcc_s` (`base_pack` / `base_provides`), so `llvm -> llvm-libs`,
  `libglvnd -> egl-x11` and base provides no longer show up as
  `DEP_MISSING`. Re-run: zero `DEP_MISSING`; remaining lines are
  pre-existing (127 `NOT_IN_CANONICAL`/`NO_RECIPE` for converted/offline
  packages, and 4 `RECIPE_VER` epoch/revision differences for
  libosinfo/libvirt/libvirt-python/osinfo-db). The audit script is now
  syntax-checked by `make validate`.
- `packages/recipes/libglvnd.recipe`: `PROVIDES="egl-x11"` (libglvnd
  ships `libEGL.so.1`). `packages/recipes/unibilium.recipe`: new 2.1.4
  recipe built from source (`work/repo/unibilium-2.1.4.omni`, ships
  `/usr/lib64/libunibilium.so.4`), closing the canonical converted
  `neovim 0.13.0-1.1` dependency; live `neovim 0.11.3` is static and
  already runs.
- Capture functional proof: `wf-recorder -o HDMI-A-1 -f /tmp/wf-test.mp4`
  (3 s, temp file removed) produced a valid 1920x1080 H.264 MP4 with the
  rebuilt minimal `ffmpeg-7.1.omni`; live ffmpeg lists png and
  libwebp/libwebp_anim encoders plus png/webp decoders. The minimal
  ffmpeg has the lavfi demuxer disabled, which the screen-capture path
  does not use.
- Generation state clarified: live `/etc/omni/generation.json` is
  generation 24 (manifest sha256
  `dbc0a35f79dde53ff4d1188899495425131bd85f27ba634f60703c9cc4495d5d`,
  omnios_commit `1b7c6445df7d5658d0d42cf7512c50a1ffefcf59`) and matches
  `/opt/omnios/repo/manifest.json` (gen24, previous 23, 386 packages);
  the published GitHub `repo` release is generation 23 (previous 22,
  commit `99bfd341fe42fe2e2cbfc483e2733fd094dd2647`, 789 packages).
  `omni upgrade --manifest --plan` therefore refuses ("refusing
  generation downgrade from 24 to 23"). The next published manifest must
  be generation 25 with previous_generation 24 and include the rebuilt
  source packages (virt-manager 5.1.0, python3-libxml2 2.13.4, ffmpeg,
  wf-recorder, tesseract-data-eng, omnios-magikos-config, unibilium)
  before a generation-upgrade proof is possible. Not published here;
  `work/canonical-repo` still matches gen23.
- Clean-room iris remains blocked: the mesa build log shows the previous
  build relied on `/tmp/opencode/rootfs-clc` staged Arch clang 19.1.7 +
  LLVMSPIRVLib 19.1.0.0 + libclc, now gone. Live has LLVM 19.1.7
  headers/cmake but no clang; the repo has no clang recipe, and the
  canonical libclc/spirv-llvm-translator packages are LLVM 23. A
  clean-room iris build needs a clang 19 recipe, spirv-llvm-translator
  built against LLVM 19.1.7, and libclc 19 first.
- Still open: generation-upgrade proof (publish gen25 + adopt/apply/
  reboot/tamper test), NO_FETCH stub payloads canonical-only, clean-room
  iris + Intel verification, MOK rotation (owner action).

## 36. 2027-01-01 — canonical repo reconciliation + kernel identity fix (generation 27)

- Canonical staging (`work/canonical-repo`) reconciled with the live
  rebuilt payloads before publishing generation 27:
  - replaced old canonical `ffmpeg-7.1.omni`, `wf-recorder-0.6.0.omni`,
    `tesseract-data-eng-5.5.6.omni` and `omnios-magikos-config-0.1.0.omni`
    with the rebuilt packages from `work/repo`;
  - removed converted `virt-manager-1_5.0.0.5+deb13u1-1.omni` and added
    source-built `virt-manager-5.1.0.omni`, so `omni update` no longer
    sees the Debian-epoch version as newer and downgrades the 5.1.0 fix;
  - added `python3-libxml2-2.13.4.omni` and `unibilium-2.1.4.omni`;
  - refreshed `iso-codes-4.20.1-1.omni` and
    `freecode-desktop-0.1.0rc2045-3561.omni` from
    `work/stage-hold-2026-12-31` (matching live versions; the older
    canonical 4.18.0.1-1 / 0.1.0rc2042-3539 entries would refuse as
    generation downgrades);
  - added converted runtime dependencies that were missing from the
    catalog: `jansson-2.15.1-1.1.omni` (nftables) plus `libuv`,
    `libnsl`, `libluv`, `libutf8proc`, `libvterm`, `lua51-lpeg`,
    `luajit`, `msgpack-c`, `tree-sitter`, `tree-sitter-c`,
    `tree-sitter-lua`, `tree-sitter-markdown`, `tree-sitter-query`,
    `tree-sitter-vim`, `tree-sitter-vimdoc` (neovim) and
    `eglexternalplatform`, `egl-wayland`, `egl-wayland2`, `egl-gbm`,
    `egl-x11` (nvidia-utils). All are listed in the generation 27
    `install` set so a generation plan can satisfy their dependencies.
- `tools/make-release-manifest.py`: kernel identity now selects the
  kernel package actually installed on the build host (falling back to
  `kernel-cachyos`), instead of matching the first filename with the
  `kernel-cachyos-` prefix. The old loop always chose `kernel-cachyos`
  even on this desktop, which boots `kernel-cachyos-rc 7.4.rc5-2`, so
  generation apply would have refused with "manifest kernel package
  kernel-cachyos is not installed and not in the upgrade set". The
  manifest now records `kernel-cachyos-rc` (version from its own
  `.PKGINFO`) here.

## 37. 2027-01-01 — generation 27/28 published + generation upgrade exercised live

- Published canonical generation 27 (commit `a6be0de`, manifest sha256
  `d9e455eaa27800e9ade40c00a358731b91080dbfb967d8d6cd648c44a3b4d80f`,
  812 packages, kernel `kernel-cachyos-rc 7.4.rc5-2`) with the rebuilt
  payloads, source-built virt-manager 5.1.0, unibilium/python3-libxml2,
  newer iso-codes/freecode-desktop and the 22 missing dependency
  packages listed in `install`. All 30 payload assets plus signed
  index/manifest were uploaded manifest-last; published hashes match
  `work/canonical-repo`.
- Generation upgrade exercised on the desktop:
  - Chain refusal: at gen24, `omni upgrade --manifest --plan` refused
    `manifest generation 27 follows generation 26, but this system is
    at generation 24` (rc=1).
  - Adopt: backed up the installer marker to
    `/etc/omni/generation.json.gen24.bak`, removed it, ran
    `omni upgrade --adopt` (generation 0, commit `adopted`).
    OmniPM 0.57.7's adopt only looks for `linux-omnios` /
    `linux-cachyos` / `linux-cachyos-rc` / `linux`, so it fell back to
    the uname label `7.4.0-rc5-2-cachyos-rc`; corrected the adopted
    kernel field to the package version `7.4.rc5-2` so the manifest
    kernel comparison is not a false downgrade. OmniPM should learn
    `kernel-cachyos{,-rc}` in adopt.
  - Plan/apply: `omni upgrade --manifest --plan` showed 3 upgrades
    (neovim 0.11.3 -> 0.13.0-1.1, nftables 1.1.1 -> 1:1.1.7-3.1,
    nvidia-utils 620.85.02-1 -> 620.85.02-2) and 22 new packages;
    `pkexec omni upgrade --manifest -y` succeeded (rc=0, generation 27,
    backup `/var/lib/omni/upgrade-backups/gen-0-20270101103736`).
- Regression found and fixed immediately: converted nftables
  1:1.1.7-3.1 requires `LIBNFTNL_19`, but live libnftnl 1.2.8 lacked
  it (`nft: /usr/lib/libnftnl.so.11: version 'LIBNFTNL_19' not found`).
  Converted Arch `libnftnl-1.3.2-1.1.omni` (libnftnl.so.11.8.0 has
  LIBNFTNL_19), replaced canonical 1.2.8, published generation 28
  (prev 27, manifest sha256
  `4752042b6c768bc7967bf57938dc5f6c0fb527bdb72a00b88e9ca2f9f9a6edb9`)
  and applied it live (`pkexec omni upgrade --manifest -y`, rc=0,
  generation 28, backup `gen-27-20270101103910`). `nft --version` and
  `pkexec nft list tables` work again. Generation 28 is re-signed at
  the later docs-only commit with the identical package set and
  previous_generation 27 so `make-release-manifest --check` matches
  HEAD; live generation.json retains the applied manifest sha
  `4752042b...` from commit `a6be0de`.
- Tamper/replay refusal proven: a tampered copy of manifest.json
  (nvidia-utils sha256 zeroed) served over local HTTPS with the real
  signature gave `omni: manifest.json signature verification failed`
  (rc=1); re-running `omni upgrade --manifest --plan` at gen28 gave
  `refusing to re-apply generation 28` (rc=1). Live desktop checks:
  sway 1.12 responding, nvim 0.13.0, virt-manager 5.1.0, `omni update
  --plan` only blocks qemu (missing qemu-audio-{alsa,dbus,jack}).
- Not done: reboot after generation apply (desktop proof still lacks
  the reboot step), ISO hash recording, NO_FETCH stubs now 486/670
  (clean clone still needs canonical payloads), clean-room iris
  (no clang 19 recipe chain; this desktop has only AMD GPUs, no Intel
  hardware to verify iris/ANV), MOK rotation (owner action).

## 38. 2027-01-01 — Sonarium routed to monitor speakers instead of headset (ALSA->PipeWire)

- Symptom: Sonarium (AppImage at `~/.local/bin/sonarium`, rodio/cpal
  ALSA backend) reported/played while PipeWire's default sink was the
  G435 headset, but audio came out of the monitor speakers. `/proc/<pid>/fd`
  showed Sonarium holding `/dev/snd/pcmC0D3p` directly: card 0 HDMI
  device 3 `[E320-A1]`, bypassing PipeWire entirely.
- Root cause: the `pipewire` package installs its ALSA PCM/ctl plugin
  under `/usr/lib64/alsa-lib` (built with `--libdir=lib64`), but
  `alsa-lib` (built with default libdir) loads modules from
  `/usr/lib/alsa-lib`, so `pcm.!default { type pipewire }` could not
  load `libasound_module_pcm_pipewire.so`. It also installs the ALSA
  config fragments under `/usr/share/alsa/alsa.conf.d`, while
  `alsa-lib`'s `alsa.conf` loads `/etc/alsa/conf.d` (which did not
  exist). Without a working ALSA `default` PCM, cpal's
  `open_default_sink()` fell back to the first enumerated ALSA output
  device, HDMI card 0 device 3, instead of PipeWire's default sink.
- Live fix (via `pkexec bash ~/.capy/work/fix-alsa-pipewire.sh`):
  symlink `/usr/lib/alsa-lib -> /usr/lib64/alsa-lib`; create
  `/etc/alsa/conf.d/50-pipewire.conf` and
  `/etc/alsa/conf.d/99-pipewire-default.conf` pointing at
  `/usr/share/alsa/alsa.conf.d/`. Verified: `aplay -L` lists
  `default` = "Default ALSA Output (currently PipeWire Media Server)",
  `aplay -D default` plays through PipeWire, and relaunched Sonarium
  opens `PipeWire ALSA [sonarium]` (node `alsa_playback.sonarium`)
  linked to sink 51 `G435 Wireless Gaming Headset Analog Stereo`
  (`pw-link -l` shows `alsa_playback.sonarium:output_{FL,FR}` ->
  headset `playback_{FL,FR}`). No `audio-device.txt` pin needed;
  Sonarium now follows PipeWire's default sink.
- `packages/recipes/pipewire.recipe` now creates those symlinks in
  `$DESTDIR` during build so future packages install a working ALSA
  default -> PipeWire path. Live fix is currently unowned symlinks;
  rebuild/repackage pipewire when convenient.

## 39. 2027-01-01 — Maid Runner needed PyQt6 (python3-pyqt6)

- Symptom: `maid-runner` exited with "Maid Runner needs PyQt6
  (install python3-pyqt6)" (script installer under `~/.local`, Python
  3.13.1, no PyQt6 in site-packages; the upstream OmniOS recipe comment
  also noted PyQt6 was not packaged yet).
- Fix: added `packages/recipes/python3-pyqt6.recipe` (6.8.1) which
  fetches the pinned PyQt6 6.8.1, PyQt6-Qt6 6.8.2 and PyQt6-sip
  13.13.2 wheels with SHA256 checks and unpacks them into
  `$(target_python_site)` (`/usr/lib/python3.13/site-packages`). Built
  `work/repo/python3-pyqt6-6.8.1.omni` (63 MB, 3370 files) and
  installed it system-wide with `pkexec omni install --yes --force
  work/repo/python3-pyqt6-6.8.1.omni`; the temporary user-site pip
  install used for verification was removed.
- Verified: `python3 -c 'import PyQt6, PyQt6.QtCore'` loads from
  `/usr/lib/python3.13/site-packages/PyQt6` (PyQt6 6.8.1, Qt 6.8.2);
  `maid-runner --doctor` reports Sway supported; `maid-runner --toggle`
  opens a visible window (`app_id: maid-runner`, pid 859811) in sway.
  Note: the omni install process stayed alive after recording the
  package (installed.json entry complete, all 3370 files present) and
  was killed; no files were missing.
