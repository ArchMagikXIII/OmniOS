#!/bin/bash
# Build OmniOS .omni packages from recipes.
#   ./build-packages.sh                 # build every recipe (deps order below)
#   ./build-packages.sh fish sway oxwm   # build selected recipes
# Builds run on the host (or inside the LFS chroot when
# OMNIOS_BUILD_CHROOT=$ROOTFS is set) with $DESTDIR staging; results land
# in work/repo/*.omni with an index.txt for omni's repo fetcher.
set -euo pipefail
HERE="$(cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib.sh"
mkdir -p "$REPO" "$SOURCES"
# Default build order: every recipe, ordered by its DEPENDS. Keeping the
# historical order as the tie-breaker avoids unnecessary rebuild churn.
ORDER_FILE=$(mktemp)
if ! python3 - "$HERE/recipes" >"$ORDER_FILE" <<'PY'
import os, re, sys
recipes = sys.argv[1]
legacy = """wayland-protocols wayland pixman libpciaccess libdrm
xkeyboard-config libxkbcommon libevdev mtdev seatd hwdata libglvnd mesa libinput vulkan-headers nvidia-utils nvidia
freetype harfbuzz fontconfig libpng cairo pcre2 glib pango libjpeg-turbo
libtiff json-c scdoc fish oh-my-posh zig nodejs opencode libdisplay-info
wlroots sway hyprland aquamarine limine oxwm foot kitty alacritty flameshot inotify-tools wl-clipboard
plymouth sddm quickshell util-macros xtrans libx11 libxext libxfixes libxcomposite libxdamage libxrender libxrandr cups at-spi2-core brave-origin omnios-magikos-config meta-magikos
meta-kde meta-gnome meta-xfce kernel-cachyos kernel-cachyos-rc""".split()
priority = {name: i for i, name in enumerate(legacy)}
# Names provided by the base system rather than a package recipe.
# Derived from lfs/base-packages.list when present (host layout); the
# chroot/dogfood layout copies only packages/, so fall back to the
# historical list there.
base_provides = set()
_base_list = os.path.join(os.path.dirname(recipes), "..", "lfs", "base-packages.list")
if os.path.exists(_base_list):
    for _line in open(_base_list, encoding="utf-8"):
        _line = _line.strip()
        if _line and not _line.startswith("#"):
            base_provides.add(_line.split()[0].lower())
if not base_provides:
    base_provides = set("""coreutils acl attr autoconf autoconf-archive automake bash bc
binutils bison btrfs-progs busybox bzip2 cmake coreutils cpio curl
dbus diffutils dosfstools dracut duktape e2fsprogs elfutils expat
file findutils flex gawk gcc gettext git glib glibc gmp gperf
gptfdisk grep gzip icu iproute2 isl iwd jinja2 jq kbd kmod
libarchive libcap libffi libndp libtool libxcrypt libxml2
linux-headers lz4 m4 make man-pages markupsafe meson mpc mpfr
ncurses networkmanager ninja openssh openssl pam patch pciutils
pcre2 perl pkgconf polkit procps-ng psmisc python readline rsync sed
shadow sqlite sudo systemd tar texinfo tzdata util-linux wget
wpa_supplicant xz zlib zstd""".split())
    # Dogfood fallback must cover every name in lfs/base-packages.list
    # deps now need (meson->ninja was the first miss); keep in sync there.
deps, experimental, provides, no_fetch = {}, set(), {}, set()
for entry in os.listdir(recipes):
    if not entry.endswith(".recipe"):
        continue
    text = open(os.path.join(recipes, entry), encoding="utf-8").read()
    match = re.search(r'^DEPENDS="([^"]*)"', text, re.M)
    name = entry[:-7]
    deps[name] = match.group(1).split() if match else []
    pmatch = re.search(r'^PROVIDES="([^"]*)"', text, re.M)
    if pmatch:
        for _prov in pmatch.group(1).split():
            # First provider wins for ordering; name lookup happens first in visit().
            provides.setdefault(_prov.split("=")[0], name)
    if re.search(r'^EXPERIMENTAL=1', text, re.M):
        experimental.add(name)
    if re.search(r'^NO_FETCH=1', text, re.M):
        no_fetch.add(name)
# Compatibility provides emitted by base packages (see lfs/base-pkg.sh
# base_pack): systemd provides udev, gcc provides libstdc++/libgcc_s.
# Converted packages depend on those bare names from other distros.
for _alias in ("udev", "libstdc++", "libgcc_s"):
    base_provides.add(_alias)
order, state = [], {}
def key(name):
    return (priority.get(name, len(legacy)), name)
def visit(name, stack):
    if state.get(name) == 1:
        # Real Arch cycles exist among converted packages (krb5 <->
        # keyutils, glycin <-> librsvg via gdk-pixbuf2). The .omni files
        # are already built, so ordering is cosmetic here: break the
        # cycle rather than failing --list/clean-repo. Non-experimental
        # recipes still fail closed below via the unknown-package check;
        # a cycle among them is reported by leaving the node unvisited
        # only when *every* member is experimental.
        _cyc = stack[stack.index(name):] if name in stack else stack
        if all(n in experimental for n in _cyc + [name]):
            print("recipe dependency cycle (experimental, broken): " +
                  " -> ".join(stack + [name]), file=sys.stderr)
            return
        raise SystemExit("recipe dependency cycle: " + " -> ".join(stack + [name]))
    if state.get(name) == 2:
        return
    state[name] = 1
    for dep in sorted(deps[name], key=key):
        if dep in deps:
            visit(dep, stack + [name])
        elif dep in provides:
            visit(provides[dep], stack + [name])
        elif dep not in base_provides:
            raise SystemExit(f"recipe {name} depends on unknown package {dep} "
                             "(not a recipe, not in lfs/base-packages.list)")
    state[name] = 2
    order.append(name)
for name in sorted(deps, key=key):
    if name not in experimental:
        visit(name, [])
_stubs = sorted(n for n in order if n in no_fetch)
if _stubs:
    print('STUBS_IN_CLOSURE: ' + ' '.join(_stubs), file=sys.stderr)
print("\n".join(order))
PY
then
  rm -f "$ORDER_FILE"
  echo "ERROR: recipe dependency ordering failed; refusing to build" >&2
  exit 1
fi
mapfile -t ALL < <(grep -v '^[[:space:]]*$' "$ORDER_FILE")
rm -f "$ORDER_FILE"
if (( ${#ALL[@]} == 0 )); then
  echo "ERROR: recipe dependency ordering produced no packages; refusing to build" >&2
  exit 1
fi
if [[ ${1:-} == --list ]]; then
  printf '%s\n' "${ALL[@]}"
  exit 0
fi
names=("$@")
explicit_request=0
if [[ ${#names[@]} -eq 0 ]]; then
  names=("${ALL[@]}")
else
  explicit_request=1
  # Warn when an explicit experimental recipe is requested.
  for n in "${names[@]}"; do
    r="$HERE/recipes/$n.recipe"
    [[ -f $r ]] || { echo "no recipe: $n ($r)" >&2; exit 1; }
    if grep -q '^EXPERIMENTAL=1' "$r"; then
      echo "==> WARNING: $n is experimental and not part of the default build" >&2
    fi
  done
fi
# If building inside the LFS rootfs, recipes can use its toolchain/libs.
# Dogfood mode: each packed .omni is immediately installed into the chroot
# (with the chroot's own omni) so later recipes link against earlier ones.
if [[ -n ${OMNIOS_BUILD_CHROOT:-} ]]; then
  echo "==> building inside chroot $OMNIOS_BUILD_CHROOT (dogfood installs)"
  mkdir -p "$OMNIOS_BUILD_CHROOT/tmp/omnios-packages"
  cp -a "$HERE"/. "$OMNIOS_BUILD_CHROOT/tmp/omnios-packages/"
  # Recipes reference $OMNIOS_ROOT/rootfs-overlay and config/ (plymouth
  # theme, sddm drop-ins, MagikOS config payload).
  cp -a "$HERE/../rootfs-overlay" "$OMNIOS_BUILD_CHROOT/tmp/omnios-packages/" 2>/dev/null || true
  cp -a "$HERE/../config" "$OMNIOS_BUILD_CHROOT/tmp/omnios-packages/" 2>/dev/null || true
  # Chroot DNS: the stub resolver (127.0.0.53) is unreachable inside; plant
  # the resolved upstream list, and pre-seed the source cache from the host
  # so repeat builds need no network at all.
  if [[ -f /run/systemd/resolve/resolv.conf ]]; then
    rm -f "$OMNIOS_BUILD_CHROOT/etc/resolv.conf"
    cp /run/systemd/resolve/resolv.conf "$OMNIOS_BUILD_CHROOT/etc/resolv.conf" 2>/dev/null || true
  fi
  mkdir -p "$OMNIOS_BUILD_CHROOT/tmp/omnios-packages/work/sources"
  cp -a "$SOURCES"/. "$OMNIOS_BUILD_CHROOT/tmp/omnios-packages/work/sources/" 2>/dev/null || true
  grep -qx '/tmp/omnios-packages/repo' "$OMNIOS_BUILD_CHROOT/etc/omni/repos.conf" 2>/dev/null || \
    echo '/tmp/omnios-packages/repo' >> "$OMNIOS_BUILD_CHROOT/etc/omni/repos.conf"
  # Pseudo-fs mounts for the build chroots (meson/python need a real
  # /dev/null; without it subprocess checks fail with ENOENT).
  mount -t proc proc "$OMNIOS_BUILD_CHROOT/proc" 2>/dev/null || true
  mount -t sysfs sysfs "$OMNIOS_BUILD_CHROOT/sys" 2>/dev/null || true
  if mount -t tmpfs tmpfs "$OMNIOS_BUILD_CHROOT/dev" 2>/dev/null; then
    mkdir -p "$OMNIOS_BUILD_CHROOT/dev/pts" "$OMNIOS_BUILD_CHROOT/dev/shm"
    mount -t devpts devpts "$OMNIOS_BUILD_CHROOT/dev/pts" 2>/dev/null || true
    for d in null zero full random urandom tty; do
      touch "$OMNIOS_BUILD_CHROOT/dev/$d"
      mount --bind "/dev/$d" "$OMNIOS_BUILD_CHROOT/dev/$d" 2>/dev/null || true
    done
    # Bash process substitution (mapfile < <(...)) needs /dev/fd -> /proc/self/fd.
    ln -sfn /proc/self/fd "$OMNIOS_BUILD_CHROOT/dev/fd"
    ln -sfn /proc/self/fd/0 "$OMNIOS_BUILD_CHROOT/dev/stdin"
    ln -sfn /proc/self/fd/1 "$OMNIOS_BUILD_CHROOT/dev/stdout"
    ln -sfn /proc/self/fd/2 "$OMNIOS_BUILD_CHROOT/dev/stderr"
  fi
  built=0
  for n in "${names[@]}"; do
    if [[ ${ALLOW_STUB_PACK:-0} != 1 ]] && grep -q '^NO_FETCH=1' "$HERE/recipes/$n.recipe" 2>/dev/null && grep -qE '^build\(\) \{ :; \}' "$HERE/recipes/$n.recipe" 2>/dev/null; then
      echo "==> dogfood: skipping NO_FETCH stub $n (canonical converted artifact)" >&2
      continue
    fi
    chroot "$OMNIOS_BUILD_CHROOT" /usr/bin/env -i PATH=/usr/bin:/usr/sbin TERM="$TERM" \
      CURL_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt GIT_SSL_CAINFO=/etc/ssl/certs/ca-certificates.crt \
      MAKEFLAGS="$MAKEFLAGS" WORK=/tmp/omnios-packages/work REPO=/tmp/omnios-packages/repo \
      OMNIPM_DIR="${OMNIPM_DIR:-}" GIT_CEILING_DIRECTORIES="${GIT_CEILING_DIRECTORIES:-}" \
      bash /tmp/omnios-packages/build-packages.sh "$n" || { echo "BUILD FAILED (chroot): $n" >&2; exit 1; }
    chroot "$OMNIOS_BUILD_CHROOT" /usr/bin/omni install --yes --force "$n" \
      || { echo "INSTALL FAILED (chroot): $n" >&2; exit 1; }
    built=$((built + 1))
  done
  mkdir -p "$REPO"; cp -a "$OMNIOS_BUILD_CHROOT/tmp/omnios-packages/repo"/. "$REPO/" 2>/dev/null || true
  if (( built == 0 )); then
    echo "ERROR: dogfood build produced no packages" >&2
    exit 1
  fi
  # The chroot's /tmp/omnios-packages/repo accumulates old .omni files across
  # runs; pruning here stops dogfood from resurrecting recipes we removed.
  OMNIOS_BUILD_COUNT=$built "$HERE/clean-repo.sh"
  # No TOFU copy-back: hashes first observed inside a chroot build are NOT
  # merged into the checked-in baseline. The baseline is reviewed by hand;
  # fetch_source fails closed for unpinned files and prints the observed
  # hash for a human to review and pin in packages/SHA256SUMS.
  index_repo; exit 0
fi
built=0
for n in "${names[@]}"; do
  r="$HERE/recipes/$n.recipe"
  [[ -f $r ]] || { echo "no recipe: $n ($r)" >&2; exit 1; }
  if [[ $explicit_request == 0 ]] && grep -q '^NO_FETCH=1' "$r" && grep -qE '^build\(\) \{ :; \}' "$r"; then
    echo "==> skipping NO_FETCH stub $n (canonical converted artifact)" >&2
    continue
  fi
  if [[ ${ALLOW_STUB_PACK:-0} != 1 ]] && grep -q '^NO_FETCH=1' "$r" && grep -qE '^build\(\) \{ :; \}' "$r"; then
    echo "FENCE: refusing to build NO_FETCH stub $n (converted artifact lives in the canonical repo)" >&2
    echo "       set ALLOW_STUB_PACK=1 to pack a provenance stub deliberately." >&2
    exit 1
  fi
  run_build "$r"
  built=$((built + 1))
done
if (( built == 0 )); then
  echo "ERROR: build produced no packages" >&2
  exit 1
fi
index_repo
echo "==> done: $built recipe(s), repo at $REPO"
OMNIOS_BUILD_COUNT=$built "$HERE/clean-repo.sh"
