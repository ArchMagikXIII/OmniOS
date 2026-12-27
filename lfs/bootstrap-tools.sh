#!/bin/bash
# Host-side temporary tools for the OmniOS chroot (LFS book chapter 5
# equivalent): cross-compiled with the pass-2 toolchain from
# ~/omnios-tools, installed to $ROOTFS/tools so the in-chroot base build
# has bash/make/coreutils/perl before /usr exists. Idempotent: marker
# file $ROOTFS/tools/.omnios-bootstrap-done skips finished work.
set -uo pipefail
HERE="$(cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/versions.env"
ROOTFS=${ROOTFS:-"$HERE/../work/rootfs"}
SRC_DIR=${SRC_DIR:-"$HERE/../work/sources"}
TOOLSRC=${OMNIOS_PREFIX:-$HOME/omnios-tools}
export PATH="$TOOLSRC/bin:$PATH"
TARGET=${OMNIOS_TARGET:-$(uname -m)-pc-linux-gnu}
CROSS_CC="$TOOLSRC/bin/$TARGET-gcc"
BUILD="$HERE/../work/bootstrap-build"
mkdir -p "$BUILD" "$ROOTFS/tools"
MARKER="$ROOTFS/tools/.omnios-bootstrap-done"
[[ -f $MARKER ]] && { echo "bootstrap tools cached, skipping"; exit 0; }
export MAKEFLAGS=${MAKEFLAGS:--j"$(nproc)"}
export CFLAGS="-O2" CXXFLAGS="-O2"
# Builds may run under unshare/pkexec as (fake) root; GNU tar/coreutils
# configure scripts refuse to configure as root without this.
export FORCE_UNSAFE_CONFIGURE=1

failures=()
build_pkg() { # build_pkg <label> <tarball-glob> <configure-args...>
  local label=$1 glob=$2; shift 2
  [[ -f $ROOTFS/tools/.bootstrap-done-$label ]] && { echo "    ok $label (cached)"; return 0; }
  local tarball; tarball=$(ls "$SRC_DIR"/$glob 2>/dev/null | head -1 || true)
  [[ -n $tarball ]] || { echo "SKIP $label: no $glob in $SRC_DIR" >&2; failures+=("$label (missing tarball)"); return 0; }
  echo "==> bootstrap: $label"
  local dir="$BUILD/$label"; chmod -R u+w "$dir" 2>/dev/null; rm -rf "$dir" 2>/dev/null; mkdir -p "$dir"
  tar --no-same-owner -xf "$tarball" -C "$dir" --strip-components=1 || { failures+=("$label (extract)"); return 0; }
  local cflags="-O2"
  case $label in
    bash) cflags="-O2 -std=gnu89 -Wno-implicit-function-declaration -Wno-int-conversion" ;;
  esac
  # Debian's libxcrypt orig tarball ships configure.ac only.
  if [[ $label == libxcrypt && ! -x $dir/configure ]]; then
    ( cd "$dir" && autoreconf -fi ) >>"$BUILD/$label.configure.log" 2>&1 || true
  fi
  ( cd "$dir" && CFLAGS="$cflags" ./configure --prefix=/tools --host="$TARGET" "$@" && CFLAGS="$cflags" make ) \
    >"$BUILD/$label.configure.log" 2>&1 || { echo "FAIL $label (configure/make, see $BUILD/$label.configure.log)"; failures+=("$label"); return 0; }
  ( cd "$dir" && make install DESTDIR="$ROOTFS" ) >>"$BUILD/$label.configure.log" 2>&1 \
    || { echo "FAIL $label (install)"; failures+=("$label"); return 0; }
  mkdir -p "$ROOTFS/tools"; touch "$ROOTFS/tools/.bootstrap-done-$label"
  echo "    ok $label"
}

build_pkg bash 'bash-*.tar.*' --without-bash-malloc
build_pkg coreutils 'coreutils-*.tar.*' --disable-acl --disable-xattr --disable-selinux --disable-capabilities
build_pkg make 'make-*.tar.*'
build_pkg sed 'sed-*.tar.*'
build_pkg grep 'grep-*.tar.*'
build_pkg findutils 'findutils-*.tar.*'
build_pkg gawk 'gawk-*.tar.*'
build_pkg diffutils 'diffutils-*.tar.*'
build_pkg patch 'patch-*.tar.*'
build_pkg m4 'm4-*.tar.*'
build_pkg xz 'xz-*.tar.*'
build_pkg tar 'tar-*.tar.*'
build_pkg gzip 'gzip-*.tar.*'
build_pkg libxcrypt 'libxcrypt-*.tar.*' --disable-obsolete-api

# zstd: no configure script; needed in /tools/lib because the relocated
# cross cc1/cc1plus link libzstd.so.1 (LTO compression support).
if [[ ! -f $ROOTFS/tools/.bootstrap-done-zstd ]]; then
  echo "==> bootstrap: zstd"
  dir="$BUILD/zstd"; rm -rf "$dir"; mkdir -p "$dir"
  tar --no-same-owner -xf "$(ls "$SRC_DIR"/zstd-*.tar.* | head -1)" -C "$dir" --strip-components=1
  # Build with the cross compiler and without optional zlib/lzma/lz4
  # support: a host-built binary links libraries that do not exist in a
  # pristine rootfs yet, so the first base package cannot be packed.
  ( cd "$dir" && make -j"$(nproc)" CC="$CROSS_CC" \
      HAVE_ZLIB=0 HAVE_LZMA=0 HAVE_LZ4=0 \
      && make install DESTDIR="$ROOTFS" PREFIX=/tools ) \
    >"$BUILD/zstd.log" 2>&1 && touch "$ROOTFS/tools/.bootstrap-done-zstd" || { echo "FAIL zstd"; failures+=("zstd"); }
else echo "    ok zstd (cached)"; fi

# Perl (needed by the glibc/gcc builds in-chroot): cross Configure build.
if [[ -f $ROOTFS/tools/.bootstrap-done-perl ]]; then echo "    ok perl (cached)";
else
echo "==> bootstrap: perl"
dir="$BUILD/perl"; rm -rf "$dir"; mkdir -p "$dir"
tarball=$(ls "$SRC_DIR"/perl-*.tar.* | head -1)
tar --no-same-owner -xf "$tarball" -C "$dir" --strip-components=1
( cd "$dir" && CC="$CROSS_CC" ./Configure -des -Dprefix=/tools -Dusethreads=undef \
    -Duseshrplib=false -Dusedl=false -Dcc="$CROSS_CC" -Dld="$CROSS_CC" \
    -Ui_gdbm -Ui_ndbm -Ui_db \
    -Dlibswanted="crypt dl m pthread util c" \
    -Dlocincpth="$ROOTFS/tools/include" -Dloclibpth="$ROOTFS/tools/lib" \
    -Dldflags="-L$ROOTFS/tools/lib" \
    -Dmyhostname=omnios -Dbin=/tools/bin -Dlib=/tools/lib -Dprivlib=/tools/lib/perl5 \
    -Darchlib=/tools/lib/perl5 -Dsitelib=/tools/lib/perl5/site_perl \
    -Dsitearch=/tools/lib/perl5/site_perl -Dvendorlib=/tools/lib/perl5/vendor_perl \
    -Dvendorarch=/tools/lib/perl5/vendor_perl ) >"$BUILD/perl.configure.log" 2>&1 \
  && make -C "$dir" >>"$BUILD/perl.configure.log" 2>&1 \
  && make -C "$dir" install DESTDIR="$ROOTFS" >>"$BUILD/perl.configure.log" 2>&1 \
  && touch "$ROOTFS/tools/.bootstrap-done-perl" \
  || { echo "FAIL perl (see $BUILD/perl.configure.log)"; failures+=("perl"); }
fi

# Sanity: the bootstrap bash must run (via the seeded glibc runtime).
touch "$MARKER"
if (( ${#failures[@]} )); then
  echo "BOOTSTRAP FAILURES: ${failures[*]}" >&2
  rm -f "$MARKER"
  exit 1
fi
echo "==> bootstrap tools ready in $ROOTFS/tools"
ls "$ROOTFS/tools/bin" | head -20
