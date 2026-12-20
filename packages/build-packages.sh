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
ALL=(fish oh-my-posh zig nodejs opencode wlroots sway hyprland aquamarine \
     oxwm foot kitty alacritty flameshot plymouth sddm quickshell \
     brave-origin omnios-magikos-config meta-magikos meta-kde meta-gnome meta-xfce \
     kernel-cachyos kernel-cachyos-rc)
names=("$@")
[[ ${#names[@]} -gt 0 ]] || names=("${ALL[@]}")
# If building inside the LFS rootfs, recipes can use its toolchain/libs.
if [[ -n ${OMNIOS_BUILD_CHROOT:-} ]]; then
  echo "==> building inside chroot $OMNIOS_BUILD_CHROOT"
  mkdir -p "$OMNIOS_BUILD_CHROOT/tmp/omnios-packages"
  cp -a "$HERE"/. "$OMNIOS_BUILD_CHROOT/tmp/omnios-packages/"
  chroot "$OMNIOS_BUILD_CHROOT" /usr/bin/env -i PATH=/usr/bin:/usr/sbin TERM="$TERM" \
    MAKEFLAGS="$MAKEFLAGS" WORK=/tmp/omnios-packages/work REPO=/tmp/omnios-packages/repo \
    bash /tmp/omnios-packages/build-packages.sh "${names[@]}"
  mkdir -p "$REPO"; cp -a "$OMNIOS_BUILD_CHROOT/tmp/omnios-packages/repo"/. "$REPO/" 2>/dev/null || true
  index_repo; exit 0
fi
for n in "${names[@]}"; do
  r="$HERE/recipes/$n.recipe"
  [[ -f $r ]] || { echo "no recipe: $n ($r)" >&2; exit 1; }
  run_build "$r"
done
index_repo
echo "==> done: ${#names[@]} recipe(s), repo at $REPO"
