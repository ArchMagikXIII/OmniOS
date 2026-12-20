#!/bin/bash
# Build a full desktop environment from upstream release tarballs into
# .omni packages. Each desktop is a list of <name> <version> <url> rows;
# every component is compiled with the same DESTDIR staging as recipes/.
# This is the long pole of the OmniOS build (hours for KDE/GNOME) and is
# intentionally explicit: extend the lists, keep versions in lockstep.
set -euo pipefail
HERE="$(cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib.sh"
desktop=${1:?usage: build-desktop.sh <kde|gnome|xfce>}

build_component() { # build_component <pkgname> <version> <url> <builddir>
  PKGNAME=$1 PKGVER=$2 SOURCE_URL=$3 PKGDESC="${4:-$1} for OmniOS"
  local srcfile; srcfile=$(basename "$3")
  SHA256="" DEPENDS="" PROVIDES="" META_ONLY=0 NO_FETCH=0 INSTALL_SCRIPT=""
  fetch_source "$SOURCE_URL" "$srcfile"
  unpack_source "$srcfile"
  DESTDIR="$WORK/stage/$PKGNAME"; rm -rf "$DESTDIR"; mkdir -p "$DESTDIR"
  (
    cd "$SRCDIR"
    if [[ -f meson.build ]]; then
      meson setup build --prefix=/usr --buildtype=plain && ninja -C build && \
        DESTDIR="$DESTDIR" ninja -C build install
    elif [[ -f CMakeLists.txt ]]; then
      cmake -B build -DCMAKE_INSTALL_PREFIX=/usr -DCMAKE_BUILD_TYPE=Release && \
        cmake --build build && DESTDIR="$DESTDIR" cmake --install build
    elif [[ -x configure ]]; then
      ./configure --prefix=/usr && make && make install DESTDIR="$DESTDIR"
    else
      echo "no build system recognised in $PKGNAME" >&2; exit 1
    fi
  )
  pack_omni
  unset -f build 2>/dev/null || true
}

case $desktop in
  xfce)
    V=4.20
    build_component xfce-libxfce4util 4.20.1 "https://archive.xfce.org/src/xfce/libxfce4util/4.20/libxfce4util-4.20.1.tar.zst"
    build_component xfce-xfconf 4.20.0 "https://archive.xfce.org/src/xfce/xfconf/4.20/xfconf-4.20.0.tar.zst"
    build_component xfce-libxfce4windowing 4.20.1 "https://archive.xfce.org/src/xfce/libxfce4windowing/4.20/libxfce4windowing-4.20.1.tar.zst"
    build_component xfce-xfwm4 4.20.0 "https://archive.xfce.org/src/xfce/xfwm4/4.20/xfwm4-4.20.0.tar.zst"
    build_component xfce-xfce4-session 4.20.0 "https://archive.xfce.org/src/xfce/xfce4-session/4.20/xfce4-session-4.20.0.tar.zst"
    build_component xfce-xfwm4-settings 4.20.0 "https://archive.xfce.org/src/xfce/xfwm4-settings/4.20/xfwm4-settings-4.20.0.tar.zst"
    build_component xfce-xfdesktop 4.20.0 "https://archive.xfce.org/src/xfce/xfdesktop/4.20/xfdesktop-4.20.0.tar.zst"
    build_component xfce-thunar 4.20.3 "https://archive.xfce.org/src/xfce/thunar/4.20/thunar-4.20.3.tar.zst"
    build_component xfce-meta "$V" "https://archive.xfce.org/src/xfce/xfce4/4.20/xfce4-$V.tar.zst" "Xfce meta (components above are the payload)"
    ;;
  gnome)
    V=47.2
    echo "GNOME $V: build mutter, gnome-shell, gsettings-desktop-schemas, ..." >&2
    echo "Component list lives in docs/ROADMAP.md phase 3; add rows here" >&2
    echo "as each component's tarball/version is pinned and tested." >&2
    exit 1
    ;;
  kde)
    V=6.2.5
    echo "KDE Plasma $V: build frameworkintegration, kwin, plasmashell, ..." >&2
    echo "Component list lives in docs/ROADMAP.md phase 3; add rows here" >&2
    echo "as each component's tarball/version is pinned and tested." >&2
    exit 1
    ;;
  *) echo "unknown desktop: $desktop" >&2; exit 1 ;;
esac
index_repo
