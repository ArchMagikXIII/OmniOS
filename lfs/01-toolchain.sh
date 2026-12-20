#!/bin/bash
# Chapter 5-style cross toolchain into $OMNIOS_PREFIX (default ~/omnios-tools).
# Builds: binutils pass1, kernel headers, glibc, gcc pass1, binutils pass2,
# gcc pass2. Long-running (expect 1-3h on a desktop). Re-runnable: each
# package build dir is under work/toolchain-build/<pkg>.
set -euo pipefail
HERE="$(cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/versions.env"
export OMNIOS_PREFIX="${OMNIOS_PREFIX:-$HOME/omnios-tools}"
export OMNIOS_TARGET="${OMNIOS_TARGET:-$(uname -m)-pc-linux-gnu}"
SRC_DIR=${SRC_DIR:-"$HERE/../work/sources"}
BUILD="$HERE/../work/toolchain-build"; mkdir -p "$BUILD" "$OMNIOS_PREFIX"
export PATH="$OMNIOS_PREFIX/bin:$PATH"
MAKEFLAGS=${MAKEFLAGS:--j"$(nproc)"}; export MAKEFLAGS
# Host GCC >=15/16 defaults to C23/C++23, which breaks binutils-2.43/gcc-14/
# glibc-2.40 era sources (K&R definitions, char8_t/u8 literal changes,
# incompatible-pointer errors). Pin gnu17/gnu++17.
export CFLAGS="${CFLAGS:--std=gnu17 -g -O2}"
# std goes in CXX (not CXXFLAGS): gcc-14 sub-configures probe -std=c++11
# *before* $CXXFLAGS, so a std in CXXFLAGS breaks their exact-version test.
export CXX="${CXX:-g++ -std=gnu++17}"
export CXXFLAGS="${CXXFLAGS:--g -O2}"

unpack() { # unpack <file> <destdir>
  mkdir -p "$2" && tar -xf "$SRC_DIR/$1" -C "$2" --strip-components=1
}
build() { # build <name> <file> <config-args...> ; runs in fresh dir (resumable)
  local name=$1 file=$2; shift 2
  [[ -f $BUILD/$name/.omnios-done ]] && { echo "==> toolchain: $name (cached, skipping)"; return 0; }
  echo "==> toolchain: $name"
  rm -rf "$BUILD/$name"; mkdir -p "$BUILD/$name"
  ( cd "$BUILD/$name" && unpack "$file" . && \
    case $name in gcc*)
      for p in gmp mpfr mpc isl; do
        f=$(ls "$SRC_DIR/$p"-*.tar.* 2>/dev/null | head -1)
        [[ -n $f ]] && tar -xf "$f" && mv ${p}-*/ $p 2>/dev/null || true
      done ;;
    esac && ./configure "$@" && make && make install )
  touch "$BUILD/$name/.omnios-done"
}
build binutils1 "binutils-$BINUTILS_VER.tar.xz" \
  --target="$OMNIOS_TARGET" --prefix="$OMNIOS_PREFIX" --with-sysroot="$OMNIOS_PREFIX" \
  --disable-nls --disable-werror --disable-gprofng
echo "==> toolchain: kernel headers"
rm -rf "$BUILD/linux-hdr"; unpack "linux-$LINUX_VER.tar.xz" "$BUILD/linux-hdr"
( cd "$BUILD/linux-hdr" && make mrproper && make headers_install INSTALL_HDR_PATH="$OMNIOS_PREFIX/$OMNIOS_TARGET" )
# Sysroot layout for the cross ld/gcc: glibc installs under usr/lib64, but
# its libc.so linker script references /lib64/... and gcc pass 2 expects
# headers at $sysroot/usr/include (LFS book symlinks lib64 -> usr/lib).
mkdir -p "$OMNIOS_PREFIX/usr/include"
cp -a "$OMNIOS_PREFIX/$OMNIOS_TARGET/include/." "$OMNIOS_PREFIX/usr/include/" 2>/dev/null || true
ln -sfn usr/lib64 "$OMNIOS_PREFIX/lib64"; ln -sfn usr/lib64 "$OMNIOS_PREFIX/lib"
echo "==> toolchain: glibc"
if [[ -f $BUILD/glibc/.omnios-done ]]; then echo "==> toolchain: glibc (cached, skipping)";
else
rm -rf "$BUILD/glibc-src" "$BUILD/glibc-obj" "$BUILD/glibc-install"
unpack "glibc-$GLIBC_VER.tar.xz" "$BUILD/glibc-src"; mkdir -p "$BUILD/glibc-obj"
( cd "$BUILD/glibc-obj" && \
  echo "rootsbindir=/usr/sbin" > configparms && \
  "$BUILD/glibc-src/configure" --prefix=/usr --host="$OMNIOS_TARGET" --build="$(uname -m)-pc-linux-gnu" \
    --enable-kernel=5.4 --with-headers="$OMNIOS_PREFIX/$OMNIOS_TARGET/include" \
    --disable-nscd --disable-werror && make && make install DESTDIR="$BUILD/glibc-install" && \
  cp -a "$BUILD/glibc-install/usr" "$OMNIOS_PREFIX/" && \
  cp -a "$BUILD/glibc-install/lib64/." "$OMNIOS_PREFIX/usr/lib64/" )
mkdir -p "$BUILD/glibc"; touch "$BUILD/glibc/.omnios-done"
fi
echo "==> toolchain: gcc pass 1"
build gcc1 "gcc-$GCC_VER.tar.xz" \
  --target="$OMNIOS_TARGET" --prefix="$OMNIOS_PREFIX" --with-sysroot="$OMNIOS_PREFIX" \
  --with-newlib --without-headers --enable-languages=c,c++ --disable-multilib \
  --disable-nls --disable-bootstrap --disable-libstdcxx --disable-libquadmath --disable-werror
echo "==> toolchain: binutils pass 2"
build binutils2 "binutils-$BINUTILS_VER.tar.xz" \
  --target="$OMNIOS_TARGET" --prefix="$OMNIOS_PREFIX" --with-sysroot="$OMNIOS_PREFIX" \
  --disable-nls --enable-plugin --enable-ld=default --disable-gprofng
echo "==> toolchain: gcc pass 2"
# Pass-2 host tools must be built by the HOST compilers: $OMNIOS_PREFIX/bin/g++
# is the pass-1 cross compiler (no libstdc++), and PATH puts it first.
CC=/usr/bin/gcc CXX="/usr/bin/g++ -std=gnu++17" build gcc2 "gcc-$GCC_VER.tar.xz" \
  --target="$OMNIOS_TARGET" --prefix="$OMNIOS_PREFIX" --with-sysroot="$OMNIOS_PREFIX" \
  --enable-languages=c,c++ \
  --disable-multilib --disable-bootstrap --disable-nls --disable-werror
echo "==> cross toolchain ready at $OMNIOS_PREFIX (target $OMNIOS_TARGET)"
