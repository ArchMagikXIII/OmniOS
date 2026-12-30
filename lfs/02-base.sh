#!/bin/bash
# Chapter 7/8-style base system build inside the OmniOS rootfs chroot.
# Host side (default): prepares $ROOTFS, mounts pseudo-fs, enters chroot
# and re-runs this script with --in-chroot. In-chroot side: builds every
# package in base-packages.list in order with /usr prefix.
set -euo pipefail
HERE="$(cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/versions.env"
ROOTFS=${ROOTFS:-"$HERE/../work/rootfs"}
SRC_DIR=${SRC_DIR:-"$HERE/../work/sources"}

if [[ ${1:-} != --in-chroot ]]; then
  echo "==> preparing $ROOTFS"
  TOOLS_SRC=${OMNIOS_PREFIX:-$HOME/omnios-tools}
  mkdir -p "$ROOTFS"/{usr/{lib,lib64,bin,sbin,include},proc,sys,dev/run,run,dev/pts,sys/fs/cgroup,etc,root,sources,tmp/lfs,var/{log,cache,lib}}
  ln -sfn usr/lib "$ROOTFS/lib" 2>/dev/null || true
  ln -sfn usr/bin "$ROOTFS/bin" 2>/dev/null || true
  ln -sfn usr/lib64 "$ROOTFS/lib64" 2>/dev/null || true
  # Merged /usr: /sbin must be a symlink to /usr/sbin, otherwise packages
  # install split binaries (agetty, modprobe, ldconfig) where systemd and
  # udev cannot find /sbin/<tool>.
  if [[ -d $ROOTFS/sbin && ! -L $ROOTFS/sbin ]]; then
    mkdir -p "$ROOTFS/usr/sbin"
    cp -a "$ROOTFS/sbin/." "$ROOTFS/usr/sbin/" 2>/dev/null || true
    rm -rf "$ROOTFS/sbin"
  fi
  ln -sfn usr/sbin "$ROOTFS/sbin"
  ln -sfn ../run "$ROOTFS/var/run" 2>/dev/null || true
  # Dynamic linker search paths (ldconfig cache is built after glibc).
  # /usr/lib64 BEFORE /usr/lib: native OmniOS packages live in /usr/lib64,
  # while Debian-converted duplicates flatten into /usr/lib. Letting
  # /usr/lib win mixes versions (Discord vs pango 1.56/1.58 symbol error).
  printf '/usr/lib64\n/usr/lib\n' > "$ROOTFS/etc/ld.so.conf"
  # Extract source dirs on the host: the in-chroot bootstrap tar may lack
  # xz/zstd support. Do not copy the tarballs themselves into the rootfs
  # (large, and not needed after extraction). Match real archive suffixes
  # only (.tar.sign is not an archive) and use the tarball's own top-level
  # dir name. Skip kernel/firmware: 03-boot.sh handles those directly.
  # Start clean so stale, partly extracted dirs from older runs cannot
  # hide files such as configure or build-aux.
  rm -rf "$ROOTFS/sources"; mkdir -p "$ROOTFS/sources"
  for t in "$SRC_DIR"/*.tar.gz "$SRC_DIR"/*.tar.xz "$SRC_DIR"/*.tar.bz2 "$SRC_DIR"/*.tgz; do
    [[ -f $t ]] || continue
    base=$(basename "$t")
    case $base in linux-*|linux-firmware-*) continue ;; esac
    local_strip=1
    case $base in
      # tzdata/tzcode archives have files at the root, not one top directory.
      tzdata*.tar.*) d="$ROOTFS/sources/tzdata"; local_strip=0 ;;
      tzcode*.tar.*) d="$ROOTFS/sources/tzcode"; local_strip=0 ;;
      *)
        top=$(tar -tf "$t" 2>/dev/null | head -1 | cut -d/ -f1 || true)
        [[ -n $top ]] || { echo "SKIP bad archive $t" >&2; continue; }
        case $top in linux-*|linux-firmware-*) continue ;; esac
        d="$ROOTFS/sources/$top" ;;
    esac
    # Always re-extract pristine: older in-place builds polluted these dirs.
    rm -rf "$d"; mkdir -p "$d"
    if [[ $local_strip == 1 ]]; then
      tar --no-same-owner -xf "$t" -C "$d" --strip-components=1 || true
    else
      tar --no-same-owner -xf "$t" -C "$d" || true
    fi
  done
  cp "$HERE/SHA256SUMS" "$ROOTFS/sources/" 2>/dev/null || true
  # libxcrypt's release tarball ships configure.ac only; generate configure
  # here with the host's autotools (in-chroot autoconf is not built yet).
  if [[ -f $ROOTFS/sources/libxcrypt-4.4.38/configure.ac && \
        ! -x $ROOTFS/sources/libxcrypt-4.4.38/configure ]] && command -v autoreconf >/dev/null; then
    ( cd "$ROOTFS/sources/libxcrypt-4.4.38" && autoreconf -fi ) >/dev/null 2>&1 || true
  fi
  # Seed /tools with the cross toolchain (relocated whole tree: gcc/binutils
  # find their sysroot relative to argv0) + glibc runtime for /usr.
  if [[ ! -e $ROOTFS/tools/bin/gcc ]]; then
    echo "==> seeding /tools from $TOOLS_SRC"
    mkdir -p "$ROOTFS/tools"; rsync -a "$TOOLS_SRC"/. "$ROOTFS/tools/"
  fi
  # Some Makefiles (lz4, zstd) hardcode `cc`; the toolchain only ships gcc.
  ln -sfn gcc "$ROOTFS/tools/bin/cc"
  mkdir -p "$ROOTFS/usr/lib64"
  cp -a "$TOOLS_SRC/usr/lib64/." "$ROOTFS/usr/lib64/" 2>/dev/null || true
  cp -a "$TOOLS_SRC/usr/include/." "$ROOTFS/usr/include/" 2>/dev/null || true
  cp -a "$TOOLS_SRC/$(uname -m)-pc-linux-gnu/include/." "$ROOTFS/usr/include/" 2>/dev/null || true
  # Point the cross toolchain's sysroot target dirs at /usr. Stage-1
  # packages are built before the native gcc and must see headers/libs
  # that earlier packages installed into /usr (zlib, openssl, ncurses,
  # readline, libffi, ...). Without these symlinks the cross compiler only
  # looks in /tools/usr/{include,lib64} and misses them.
  if [[ -d $ROOTFS/tools/usr && ! -L $ROOTFS/tools/usr/include ]]; then
    rm -rf "$ROOTFS/tools/usr/include" "$ROOTFS/tools/usr/lib64" "$ROOTFS/tools/usr/lib"
    ln -sfn /usr/include "$ROOTFS/tools/usr/include"
    ln -sfn /usr/lib64 "$ROOTFS/tools/usr/lib64"
    ln -sfn /usr/lib "$ROOTFS/tools/usr/lib"
  fi
  # /bin/sh must exist before any configure script can run in-chroot.
  ln -sfn /tools/bin/bash "$ROOTFS/usr/bin/sh"
  # The cross toolchain was configured with an absolute sysroot/prefix under
  # the build user's home; inside the chroot that path must resolve to /tools
  # or gcc/g++/ld cannot find headers and libraries. Compute it from the
  # environment instead of hardcoding a username, and remove it after the build.
  TOOLS_PREFIX_HOST=$(readlink -m "${OMNIOS_PREFIX:-$HOME/omnios-tools}")
  mkdir -p "$ROOTFS$(dirname "$TOOLS_PREFIX_HOST")"
  ln -sfn /tools "$ROOTFS$TOOLS_PREFIX_HOST"
  printf '%s\n' "$TOOLS_PREFIX_HOST" > "$ROOTFS/root/omnios-tools-prefix"
  # Temporary bootstrap tools (bash/make/coreutils/perl...) cross-built.
  ROOTFS="$ROOTFS" SRC_DIR="$SRC_DIR" "$HERE/bootstrap-tools.sh" || \
    { echo "bootstrap-tools failed; fix and re-run 02-base.sh" >&2; exit 1; }
  # rootfs-overlay also holds desktop-package payload (Plymouth/SDDM
  # themes and configs, MagikOS shell, wallpapers). Those files are owned
  # by .omni packages; planting them in the base rootfs leaves them unowned
  # and omni refuses to overwrite them when the packages are installed.
  tar -C "$HERE/../rootfs-overlay" \
    --exclude=./etc/plymouth \
    --exclude=./etc/sddm.conf.d \
    --exclude=./etc/systemd/system/sddm.service.d \
    --exclude=./usr/share/plymouth \
    --exclude=./usr/share/sddm \
    --exclude=./usr/share/magikos \
    --exclude=./usr/share/omnios/wallpapers \
    -cf - . | tar -C "$ROOTFS" -xf - 2>/dev/null || true
  # CA bundle seed (proper ca-certificates package is a later phase; the
  # host bundle makes in-chroot https fetches work during the build).
  mkdir -p "$ROOTFS/etc/ssl/certs"
  cp /etc/ssl/certs/ca-certificates.crt "$ROOTFS/etc/ssl/certs/ca-certificates.crt" 2>/dev/null || true
  ln -sfn certs/ca-certificates.crt "$ROOTFS/etc/ssl/cert.pem"
  # Extract p11-kit Mozilla bundle when building on an Arch-like host;
  # converted ca-certificates .INSTALL does the same at install time.
  command -v update-ca-trust >/dev/null 2>&1 && update-ca-trust extract >/dev/null 2>&1 || true
  cp -a /etc/ca-certificates/extracted "$ROOTFS/etc/ca-certificates/" 2>/dev/null || true
  mkdir -p "$ROOTFS/etc/ca-certificates/extracted" 
  cp -a /etc/ca-certificates/extracted/. "$ROOTFS/etc/ca-certificates/extracted/" 2>/dev/null || true
  # OmniPM is OmniOS's package manager: seed it into the base (stdlib-only
  # python package + thin wrapper) so Calamares and later .omni installs
  # run with the target's own `omni`. Require the pinned checkout instead of
  # silently skipping when ../OmniPM is missing or has moved.
  OMNIPM_DIR=${OMNIPM_DIR:-"$HERE/../../OmniPM"}
  [[ -f "$OMNIPM_DIR/omni/omnios.py" ]] || {
    echo "OmniPM checkout not found at $OMNIPM_DIR (set OMNIPM_DIR or clone ../OmniPM)" >&2
    exit 1
  }
  command -v git >/dev/null 2>&1 || {
    echo "git is required to verify the OmniPM commit pin ($OMNIPM_COMMIT)" >&2
    exit 1
  }
  git -C "$OMNIPM_DIR" rev-parse --git-dir >/dev/null 2>&1 || {
    echo "OmniPM checkout at $OMNIPM_DIR is not a git repository; a pinned commit is required" >&2
    exit 1
  }
  omnipm_got=$(git -C "$OMNIPM_DIR" rev-parse HEAD)
  [[ $omnipm_got == "$OMNIPM_COMMIT" ]] || {
    echo "OmniPM commit mismatch: expected $OMNIPM_COMMIT, got $omnipm_got in $OMNIPM_DIR" >&2
    echo "Update OMNIPM_COMMIT in lfs/versions.env after reviewing the OmniPM change." >&2
    exit 1
  }
  # Never ship a dirty checkout under a pinned-commit label.
  [[ -z $(git -C "$OMNIPM_DIR" status --porcelain) ]] || {
    echo "OmniPM checkout at $OMNIPM_DIR has uncommitted changes; refusing to seed it as $OMNIPM_COMMIT" >&2
    exit 1
  }
  PYTHON_SITE="usr/lib/python${PYTHON_VER%.*}/site-packages"
  mkdir -p "$ROOTFS/$PYTHON_SITE" "$ROOTFS/etc/omni"
  rm -rf "$ROOTFS/$PYTHON_SITE/omni"
  cp -a "$OMNIPM_DIR/omni" "$ROOTFS/$PYTHON_SITE/"
  rm -rf "$ROOTFS/$PYTHON_SITE/omni/__pycache__"
  printf '#!/bin/sh\nexec /usr/bin/python3 -m omni "$@"\n' > "$ROOTFS/usr/bin/omni"
  chmod 755 "$ROOTFS/usr/bin/omni"
  printf '%s\n' "$OMNIPM_COMMIT" > "$ROOTFS/etc/omni/omnipm-commit"
  cp "$HERE/versions.env" "$HERE/base-packages.list" "$ROOTFS/root/"
  cp "$HERE/02-base.sh" "$HERE/base-pkg.sh" "$ROOTFS/root/"
  cp /etc/resolv.conf "$ROOTFS/etc/resolv.conf" 2>/dev/null || true
  # Run the in-chroot build. As real root use chroot with per-device bind
  # mounts (user namespaces cannot bind host device nodes writable).
  # Unprivileged, use bubblewrap: it creates a working /dev inside its
  # own user namespace. This lets a normal user run the whole build.
  RUN_ENV=(HOME=/root TERM="${TERM:-xterm}" PATH=/tools/bin:/usr/bin:/usr/sbin
    LD_LIBRARY_PATH=/tools/lib:/usr/lib:/usr/lib64)
  if [[ $EUID -eq 0 ]]; then
    echo "==> entering chroot"
    mount -t proc proc "$ROOTFS/proc" 2>/dev/null || true
    mount -t sysfs sysfs "$ROOTFS/sys" 2>/dev/null || true
    rm -f "$ROOTFS/dev/null" "$ROOTFS/dev/zero" "$ROOTFS/dev/full" "$ROOTFS/dev/random" "$ROOTFS/dev/urandom" 2>/dev/null || true
    if mount -t tmpfs tmpfs "$ROOTFS/dev" 2>/dev/null; then
      mkdir -p "$ROOTFS/dev/pts" "$ROOTFS/dev/shm"
      mount -t devpts devpts "$ROOTFS/dev/pts" 2>/dev/null || true
      for d in null zero full random urandom tty; do
        touch "$ROOTFS/dev/$d"; mount --bind "/dev/$d" "$ROOTFS/dev/$d" 2>/dev/null || true
      done
      ln -sfn /proc/self/fd "$ROOTFS/dev/fd" 2>/dev/null || true
      ln -sfn /proc/self/fd/0 "$ROOTFS/dev/stdin" 2>/dev/null || true
      ln -sfn /proc/self/fd/1 "$ROOTFS/dev/stdout" 2>/dev/null || true
      ln -sfn /proc/self/fd/2 "$ROOTFS/dev/stderr" 2>/dev/null || true
      mount -t tmpfs tmpfs "$ROOTFS/dev/shm" 2>/dev/null || true
    fi
    rc=0
    chroot "$ROOTFS" /tools/bin/env -i "${RUN_ENV[@]}" \
      /tools/bin/bash /root/02-base.sh --in-chroot || rc=$?
    umount -R "$ROOTFS/dev" 2>/dev/null || true
    umount -R "$ROOTFS/sys" 2>/dev/null || true
    umount -R "$ROOTFS/proc" 2>/dev/null || true
    exit $rc
  elif command -v bwrap >/dev/null; then
    echo "==> entering rootfs via bubblewrap (rootless)"
    # Builds need a large /tmp. Use a disk-backed dir when asked (a tmpfs
    # /tmp can fill RAM on full base builds).
    if [[ -n ${OMNIOS_BUILD_TMP:-} ]]; then
      mkdir -p "$OMNIOS_BUILD_TMP"
      TMP_MOUNT=(--bind "$OMNIOS_BUILD_TMP" /tmp)
    else
      TMP_MOUNT=(--tmpfs /tmp)
    fi
    bwrap --unshare-user --uid 0 --gid 0 --cap-add CAP_DAC_OVERRIDE \
      --bind "$ROOTFS" / --dev /dev --proc /proc --ro-bind /sys /sys \
      "${TMP_MOUNT[@]}" --tmpfs /run \
      /tools/bin/env -i "${RUN_ENV[@]}" \
      /tools/bin/bash /root/02-base.sh --in-chroot
    exit $?
  else
    echo "need root (sudo), or install bubblewrap to build rootless" >&2
    exit 1
  fi
fi

# ---------------- in-chroot build ----------------
export LC_ALL=C
export FORCE_UNSAFE_CONFIGURE=1
export SOURCES=/sources
# Base packages are also produced as .omni packages (see base-pkg.sh).
. /root/base-pkg.sh
export BASE_ROOT=/ BASE_PKG_DIR=/var/tmp/omnios-base-pkgs
mkdir -p "$BASE_PKG_DIR"
MAKEFLAGS=${MAKEFLAGS:--j"$(nproc)"}; export MAKEFLAGS
# meson defaults to libdir=lib64 on this image; autotools uses lib.
PKGCONF_PATH=/usr/lib/pkgconfig:/usr/lib64/pkgconfig:/usr/share/pkgconfig

build_one() { # build_one <name> <version>
  local name=$1 ver=$2
  echo "==> base: $name $ver"
  local dir="/tmp/lfs/$name"
  # Prefer pre-extracted source dirs (host side extracted them); fall back
  # to tarballs (filenames vary: Python-, NetworkManager-, sqlite-autoconf-).
  local extracted
  extracted=$(ls -d "$SOURCES"/*/ 2>/dev/null | grep -i "/${name}[-_][^/]*${ver}/" | head -1 || true)
  [[ -z $extracted ]] && extracted=$(ls -d "$SOURCES"/*/ 2>/dev/null | grep -i -- "${ver}/" | head -1 || true)
  # Tarballs whose top-level dir has no version (e.g. icu4c -> icu/).
  [[ -z $extracted && -d "$SOURCES/$name" ]] && extracted="$SOURCES/$name/"
  if [[ -n $extracted ]]; then
    # Always build in a fresh copy: building in-place in /sources leaves
    # stale artifacts (corrupt config.status etc.) across reruns.
    rm -rf "$dir"; mkdir -p "$dir"
    cp -a "${extracted%/}/." "$dir"/
  else
    local src
    src=$(ls "$SOURCES/" 2>/dev/null | grep -i "^${name}[-_][^/]*${ver}\.tar\." | head -1 || true)
    [[ -z $src ]] && src=$(ls "$SOURCES/" 2>/dev/null | grep -i -- "${ver}\.tar\." | head -1 || true)
    [[ -n $src ]] || { echo "SKIP $name: no source in $SOURCES" >&2; return 1; }
    rm -rf "$dir"; mkdir -p "$dir"
    tar --no-same-owner -xf "$SOURCES/$src" -C "$dir" --strip-components=1
  fi
  ( cd "$dir"
    export PKG_CONFIG_PATH=$PKGCONF_PATH
    case $name in
      man-pages) make prefix=/usr install ;;
      bzip2)
        # Default Makefile only installs the static lib; some later
        # packages (systemd, python _bz2) need the shared library.
        make -f Makefile-libbz2_so
        install -Dm755 bzip2-shared /tmp/bzip2-shared
        install -Dm644 libbz2.so.1.0.8 /usr/lib/libbz2.so.1.0.8
        ln -sfn libbz2.so.1.0.8 /usr/lib/libbz2.so.1.0
        ln -sfn libbz2.so.1.0.8 /usr/lib/libbz2.so
        make clean && make && make PREFIX=/usr install
        install -m755 /tmp/bzip2-shared /usr/bin/bzip2 ;;
      lz4) make && make PREFIX=/usr install ;;
      zstd) make && make PREFIX=/usr install ;;
      ncurses)
        ./configure --prefix=/usr --mandir=/usr/share/man --with-shared \
          --without-debug --without-normal --without-ada --enable-widec \
          --disable-stripping --enable-pc-files \
          --with-pkg-config-libdir=/usr/lib/pkgconfig && make && make install
        # Wide-char build installs only libncursesw.so / ncursesw.pc.
        # readline links -lncurses; procps-ng asks pkg-config (ncursesw
        # first, then ncurses). Provide the non-wide aliases.
        for l in ncurses form panel menu; do
          [[ -e /usr/lib/lib${l}w.so ]] && ln -sfn "lib${l}w.so" "/usr/lib/lib${l}.so"
          [[ -f /usr/lib/pkgconfig/${l}w.pc ]] && ln -sfn "${l}w.pc" "/usr/lib/pkgconfig/${l}.pc"
        done
        ln -sfn libncursesw.so /usr/lib/libcurses.so
        # Wide-char headers install flat in /usr/include but some sources
        # (gptfdisk) include <ncursesw/ncurses.h>.
        ln -sfn . /usr/include/ncursesw ;;
      readline)
        ./configure --prefix=/usr --disable-static --with-curses && make SHLIB_LIBS=-lncursesw && make install ;;
      bash)
        CFLAGS="-O2 -std=gnu89 -Wno-implicit-function-declaration -Wno-int-conversion" \
          ./configure --prefix=/usr --without-bash-malloc \
          --with-installed-readline --bindir=/usr/bin && make && make install ;;
      perl)
        # glibc (and its localedef) is built after perl, so in a clean build
        # there is no locale archive yet. Configure's LC_ALL probe then falls
        # back to positional notation (all undef), which locale.c fails to
        # compile. glibc uses name=value pairs, so set that result in the
        # generated config before building (a -D flag is overwritten by the
        # probe).
        ./Configure -des -Dprefix=/usr -Dusethreads -Duseshrplib \
          -Doptimize="-O2" \
          && sed -i 's|^/\*#define PERL_LC_ALL_USES_NAME_VALUE_PAIRS.*|#define PERL_LC_ALL_USES_NAME_VALUE_PAIRS|' config.h \
          && sed -i "s/^d_perl_lc_all_uses_name_value_pairs=.*/d_perl_lc_all_uses_name_value_pairs='define'/" config.sh \
          && make && make install ;;
      pkgconf)
        ./configure --prefix=/usr \
          --with-pkg-config-dir=/usr/lib/pkgconfig:/usr/share/pkgconfig \
          && make && make install
        # Some build systems call `pkg-config`; provide the alias if the
        # install did not create it.
        [[ -e /usr/bin/pkg-config ]] || ln -sfn pkgconf /usr/bin/pkg-config ;;
      openssl)
        ./Configure --prefix=/usr --openssldir=/etc/ssl --libdir=lib \
          shared zlib && make && make install_sw ;;
      python)
        ./configure --prefix=/usr --enable-shared --with-ensurepip=yes \
          && make && make install ;;
      markupsafe|jinja2)
        # Pure-Python modules needed by systemd's meson build. MarkupSafe's
        # _native.py fallback works without compiling the C speedups.
        site=$(python3 -c 'import sysconfig; print(sysconfig.get_path("purelib"))')
        mkdir -p "$site/$name"
        cp -a "src/$name/." "$site/$name/" ;;
      cpio)
        ./configure --prefix=/usr --disable-nls && make && make install ;;
      libxcrypt)
        [[ -x configure ]] || autoreconf -fi
        ./configure --prefix=/usr --disable-obsolete-api \
          && make && make install ;;
      glibc)
        # Native glibc rebuild (fresh objdir: stale config.status breaks
        # reruns, like the toolchain build).
        rm -rf /tmp/lfs/glibc-obj
        mkdir -p /tmp/lfs/glibc-obj && cd /tmp/lfs/glibc-obj
        echo "rootsbindir=/usr/sbin" > configparms
        "$dir/configure" --prefix=/usr --disable-werror \
          || return 1
        # Drop the post-install test: it links against every glibc
        # soname, including -lnsl/-lnss_dns which have no dev symlink
        # here, and would fail after a good install.
        sed -i '/test-installation\.pl/d' "$dir/Makefile"
        make && make install
        # Ensure glibc built with --libdir=/usr/lib64 resolves locale & gconv cache
        if [[ -d /usr/lib/locale && ! -e /usr/lib64/locale ]]; then
          ln -sfn ../lib/locale /usr/lib64/locale
        fi
        [[ -x /usr/sbin/iconvconfig && -d /usr/lib64/gconv ]] && /usr/sbin/iconvconfig /usr/lib64/gconv 2>/dev/null || true ;;
      binutils)
        ./configure --prefix=/usr --disable-nls --disable-werror \
          --disable-gprofng --enable-plugin && make && make install ;;
      gcc)
        for p in gmp mpfr mpc isl; do
          f=$(ls -d /sources/${p}-*/ 2>/dev/null | head -1)
          [[ -n $f ]] && cp -a "${f%/}" "$p"
        done
        ./configure --prefix=/usr --enable-languages=c,c++ --disable-multilib \
          --disable-bootstrap --disable-nls --disable-werror \
          && make && make install ;;
      flex)
        ./configure --prefix=/usr --disable-nls && make && make install ;;
      bc)
        # bc's fix-libmath_h script calls `ed` (not in the base). Do the
        # same line edits with python3 (already installed at this point).
        cat > bc/fix-libmath_h <<'PY'
#!/usr/bin/env python3
lines = open('libmath.h').read().splitlines()
out = ['{"' + lines[0] + '",']
out += ['"' + l + '",' for l in lines[1:-1]]
out[-1] = out[-1][:-1] + ',0}'
open('libmath.h', 'w').write('\n'.join(out) + '\n')
PY
        chmod +x bc/fix-libmath_h
        ./configure --prefix=/usr && make && make install ;;
      gperf)
        ./configure --prefix=/usr --disable-c++ && make && make install ;;
      meson)
        # Meson is pure Python and its setup.py needs setuptools, which
        # Python 3.13's ensurepip no longer ships. Install the package
        # directory and entry script directly.
        site=$(python3 -c 'import sysconfig; print(sysconfig.get_path("purelib"))')
        mkdir -p "$site"
        cp -a mesonbuild "$site/"
        install -Dm755 meson.py /usr/bin/meson ;;
      ninja) python3 configure.py --bootstrap && install -m755 ninja /usr/bin/ ;;
      cmake)
        ./bootstrap --prefix=/usr --parallel="$(nproc)" && make && make install ;;
      sqlite)
        ./configure --prefix=/usr --disable-static \
          CFLAGS="-O2 -DSQLITE_ENABLE_FTS5 -DSQLITE_ENABLE_COLUMN_METADATA" \
          && make && make install ;;
      libxml2)
        ./configure --prefix=/usr --without-python --disable-static \
          && make && make install ;;
      glib)
        meson setup build --prefix=/usr --buildtype=plain \
          -Dtests=false -Dnls=disabled -Dselinux=disabled \
          -Dman=false -Dintrospection=disabled -Ddocumentation=false \
          && ninja -C build && ninja -C build install ;;
      icu)
        # The icu4c tarball has the configure script in source/.
        cd source && ./configure --prefix=/usr && make && make install ;;
      pcre2)
        # Qt6 (SDDM, Quickshell) needs libpcre2-16 and fish needs libpcre2-32.
        ./configure --prefix=/usr --enable-pcre2-16 --enable-pcre2-32 \
          --enable-unicode && make && make install ;;
      libndp)
        # GitHub tag archive has no generated configure script.
        [[ -x configure ]] || autoreconf --force --install -I m4
        ./configure --prefix=/usr && make && make install ;;
      libcap)
        # No PAM and no Go in the base: skip pam_cap and the Go bindings.
        make PAM_CAP=no GOLANG=no && \
          make PAM_CAP=no GOLANG=no RAISE_SETFCAP=no lib=/usr/lib PKGCONFIGDIR=/usr/lib/pkgconfig \
            install ;;
      attr)
        ./configure --prefix=/usr --disable-static && make && make install ;;
      acl)
        ./configure --prefix=/usr --disable-static && make && make install ;;
      shadow)
        ./configure --prefix=/usr --sysconfdir=/etc --without-libbsd --disable-nls \
          --disable-static --with-group-name-max-length=32 \
          && make && make install ;;
      util-linux)
        # systemd 257's getty units pass "-" and let agetty resolve the tty
        # from stdin. If that lookup fails (no tty on stdin), 2.40.4 leaves
        # op->tty NULL and strncmp(op->tty, "tty", 3) segfaults in glibc's
        # __strncmp_sse2. Backport upstream commit bd6c104f ("agetty: fix
        # stdin conversion to tty name", included in util-linux 2.41).
        patch -p1 <<'PATCH'
--- a/term-utils/agetty.c
+++ b/term-utils/agetty.c
@@ -928,11 +928,15 @@ static void parse_args(int argc, char **argv, struct options *op)
 
 	/* resolve the tty path in case it was provided as stdin */
 	if (strcmp(op->tty, "-") == 0) {
+		int fd;
+		const char *name = op->tty;
+
 		op->tty_is_stdin = 1;
-		int fd = get_terminal_name(NULL, &op->tty, NULL);
-		if (fd < 0) {
+		fd = get_terminal_name(NULL, &name, NULL);
+		if (fd >= 0)
+			op->tty = name;	/* set real device name */
+		else
 			log_warn(_("could not get terminal name: %d"), fd);
-		}
 	}
 
 	/* On virtual console remember the line which is used for */
PATCH
        ./configure --prefix=/usr --disable-nls --disable-liblastlog2 \
          --disable-makeinstall-chown --without-python --disable-static \
          && make && make install ;;
      e2fsprogs)
        ./configure --prefix=/usr --sysconfdir=/etc --disable-nls \
          --disable-uuidd --enable-symlink-install && make && make install ;;
      btrfs-progs)
        # Base has no libudev/lzo yet; convert and python bindings are optional.
        ./configure --prefix=/usr --disable-documentation --disable-static \
          --disable-libudev --disable-lzo --disable-convert --disable-python \
          && make && make install ;;
      gptfdisk)
        # Skip sgdisk (needs popt); gdisk/cgdisk/fixparts have no extra deps.
        make gdisk cgdisk fixparts && \
          install -Dm755 gdisk /usr/sbin/gdisk && \
          install -Dm755 cgdisk /usr/sbin/cgdisk && \
          install -Dm755 fixparts /usr/sbin/fixparts ;;
      kmod)
        # Tarball ships libtool macros from a -dirty snapshot (2.5.4.1) and
        # an ltversion of 2.6.2, both mismatching the installed libtool 2.5.4
        # (libtool Error 63 at make time). Align every embedded version
        # string in configure + m4 macros to the installed 2.5.4.
        grep -rl '2\.5\.4\.1' --exclude-dir=autom4te.cache . | xargs sed -i 's/2\.5\.4\.1-baa1-dirty/2.5.4/g; s/2\.5\.4\.1/2.5.4/g'
        sed -i 's/\[2\.6\.2\]/[2.5.4]/' m4/ltversion.m4
        ./configure --prefix=/usr --sysconfdir=/etc --disable-static \
          --disable-manpages --disable-maintainer-mode \
          --with-openssl --with-zstd \
          && make && make install ;;
      pam)
        # Linux-PAM in base (before systemd): systemd needs libpam at
        # build time or it silently builds with HAVE_PAM=0 (no
        # pam_systemd.so, logind sessions broken). --disable-nls because
        # gettext is built after systemd in this list.
        ./configure --prefix=/usr --sysconfdir=/etc --disable-nls --disable-doc \
          && make && make install ;;
      systemd)
        # Merged /usr (split-usr is deprecated/auto), no man/html/translation
        # builds, no BPF. Needs python3 + jinja2 (installed earlier) + gperf.
        # -Dpam=enabled fails loudly if libpam is missing (see pam above).
        meson setup build --prefix=/usr --buildtype=plain \
          -Ddefault-dnssec=no -Dtests=false -Dpam=enabled \
          -Dman=false -Dhtml=false -Dtranslations=false \
          -Dbpf-framework=false \
          && ninja -C build && ninja -C build install ;;
      dbus)
        # post_install chowns the launch helper to root:messagebus. A rootless
        # user-namespace build does not map gid 106, so that chown fails with
        # EINVAL: tolerate it and set the setuid mode here instead.
        sed -i 's/^            os.chown(exe_path, 0, dbus_user_data.pw_gid)/            try: os.chown(exe_path, 0, dbus_user_data.pw_gid)\n            except OSError: pass/' meson_post_install.py
        meson setup build --prefix=/usr --buildtype=plain \
          -Dinstalled_tests=false -Dmodular_tests=disabled \
          -Ddoxygen_docs=disabled -Dducktype_docs=disabled \
          -Dxml_docs=disabled -Dselinux=disabled -Dapparmor=disabled \
          -Dlibaudit=disabled -Dsystemd=enabled \
          && ninja -C build && ninja -C build install \
          && chmod 4750 /usr/libexec/dbus-daemon-launch-helper ;;
      duktape)
        make -f Makefile.sharedlibrary && \
          make -f Makefile.sharedlibrary install INSTALL_PREFIX=/usr LIBDIR=/lib ;;
      polkit)
        meson setup build --prefix=/usr --buildtype=plain -Dtests=false \
          -Dman=false -Dexamples=false -Dgtk_doc=false -Dintrospection=false \
          -Dsession_tracking=libsystemd-login -Djs_engine=duktape \
          -Dauthfw=shadow \
          && ninja -C build && ninja -C build install \
          && chmod 4755 /usr/bin/pkexec \
          && find /usr -name polkit-agent-helper-1 -exec chmod 4755 {} + ;;
      sudo)
        ./configure --prefix=/usr --libexecdir=/usr/lib \
          --with-env-editor --disable-nls && make && make install ;;
      curl)
        ./configure --prefix=/usr --with-openssl --without-libpsl \
          --disable-static --disable-docs && make && make install ;;
      wget)
        ./configure --prefix=/usr --sysconfdir=/etc --without-libpsl \
          --with-ssl=openssl --disable-nls && make && make install ;;
      git)
        # No gettext in the base: skip po/ (msgfmt would be needed).
        # configure writes NO_GETTEXT= to config.mak.autogen; flip it.
        ./configure --prefix=/usr --sysconfdir=/etc \
          --with-gitconfig=/etc/gitconfig --without-python \
          && sed -i 's/^NO_GETTEXT=.*/NO_GETTEXT=YesPlease/' config.mak.autogen \
          && make NO_GETTEXT=YesPlease \
          && make NO_GETTEXT=YesPlease install ;;
      jq)
        ./configure --prefix=/usr --disable-docs --disable-maintainer-mode \
          --with-oniguruma=builtin && make && make install ;;
      rsync)
        ./configure --prefix=/usr --disable-md2man --disable-openssl \
          --disable-xxhash && make && make install ;;
      openssh)
        ./configure --prefix=/usr --sysconfdir=/etc/ssh \
          --with-privsep-path=/var/empty/sshd \
          --disable-strip && make && make install-nokeys ;;
      networkmanager)
        # xsltproc (for manpages) is absent and docs=false; meson still
        # insists on finding it at configure time, so make it optional.
        sed -i "s/find_program('xsltproc')/find_program('xsltproc', required: false)/" meson.build
        meson setup build --prefix=/usr --buildtype=plain \
          -Dsession_tracking=systemd -Dpolkit=true -Dwifi=true -Diwd=true \
          -Dconfig_wifi_backend_default=iwd \
          -Dsystemd_journal=true -Dselinux=false -Dlibaudit=no \
          -Dovs=false -Dppp=false -Dmodem_manager=false \
          -Dnm_cloud_setup=false -Debpf=false -Dteamdctl=false \
          -Dtests=no -Ddocs=false -Dintrospection=false -Dvapi=false \
          -Dnmcli=true -Dnmtui=false -Dqt=false -Dlibpsl=false \
          -Dcrypto=null -Dconcheck=true -Dreadline=libreadline \
          && ninja -C build && ninja -C build install ;;
      iwd)
        # NOTE: do not pass --with-dbus-datadir=/usr/share/dbus-1: upstream
        # appends /dbus-1/system.d to the pkg-config datadir (/usr/share),
        # so our override installed the policy to dbus-1/dbus-1/ where
        # D-Bus never reads it and iwd dies with "name request failed".
        ./configure --prefix=/usr --enable-systemd-service \
          --with-dbus-busdir=/usr/share/dbus-1/system-services \
          --with-systemd-unitdir=/usr/lib/systemd/system \
          --disable-manual-pages && make && make install ;;
      wpa_supplicant)
        cp -a wpa_supplicant/defconfig wpa_supplicant/.config
        # No libnl in the base: build without nl80211/macsec (iwd owns
        # nl80211 Wi-Fi); keep wired/WEXT drivers.
        sed -i -e 's/^CONFIG_DRIVER_NL80211=y/# CONFIG_DRIVER_NL80211 is not set/' \
          -e 's/^CONFIG_LIBNL32=y/# CONFIG_LIBNL32 is not set/' \
          -e 's/^CONFIG_DRIVER_MACSEC_LINUX=y/# CONFIG_DRIVER_MACSEC_LINUX is not set/' \
          -e 's/^CONFIG_MACSEC=y/# CONFIG_MACSEC is not set/' \
          -e 's/^CONFIG_IEEE80211AX=y/# CONFIG_IEEE80211AX is not set/' \
          -e 's/^CONFIG_IEEE80211BE=y/# CONFIG_IEEE80211BE is not set/' \
          -e 's/^CONFIG_SAE=y/# CONFIG_SAE is not set/' \
          -e 's/^CONFIG_AP=y/# CONFIG_AP is not set/' \
          -e 's/^CONFIG_P2P=y/# CONFIG_P2P is not set/' \
          wpa_supplicant/.config
        ( cd wpa_supplicant && make BINDIR=/usr/sbin && make BINDIR=/usr/sbin install ) ;;
      elfutils)
        ./configure --prefix=/usr --disable-nls --disable-debuginfod \
          --disable-libdebuginfod --program-prefix=eu- \
          && make && make install ;;
      busybox)
        out=$(mktemp -d)
        make defconfig
        # BusyBox has no olddefconfig target: edit .config directly. Build
        # static; install only the busybox binary (no applet links).
        sed -i 's/^# CONFIG_STATIC is not set/CONFIG_STATIC=y/; \
          s/^CONFIG_INSTALL_APPLET_SYMLINKS=y/# CONFIG_INSTALL_APPLET_SYMLINKS is not set/; \
          s/^# CONFIG_INSTALL_APPLET_DONT is not set/CONFIG_INSTALL_APPLET_DONT=y/; \
          s/^CONFIG_TC=y/# CONFIG_TC is not set/' .config
        yes '' | make oldconfig >/dev/null 2>&1 || true
        # oldconfig may re-enable TC (default y); its TCA_CBQ_* constants
        # were removed from kernel 6.12 headers. Disable after oldconfig.
        # Also force STATIC=y here: the live initramfs contains only the
        # busybox binary, so a dynamic build fails to exec /init (ENOENT
        # for the loader).
        sed -i 's/^CONFIG_TC=y/# CONFIG_TC is not set/; s/^# CONFIG_STATIC is not set/CONFIG_STATIC=y/' .config
        make && make CONFIG_PREFIX="$out" install
        install -Dm755 "$out/bin/busybox" /usr/bin/busybox
        [[ -L /usr/bin/sh ]] || ln -sfn busybox /usr/bin/sh
        test -x /usr/bin/busybox ;;
      tzdata)
        # The flat tzdata archive has no zic/zdump; merge the extracted
        # tzcode tree (staged by the host prep) and install both together.
        cp -a /sources/tzcode/. .
        cp -a /sources/tzdata/. .
        # tzcode's Makefile defaults to CC=c99, which glibc 2.40 no
        # longer installs; provide the traditional wrapper.
        if [ ! -x /usr/bin/c99 ]; then
          printf '#!/bin/sh\nexec gcc -std=c99 "$@"\n' > /usr/bin/c99
          chmod 755 /usr/bin/c99
        fi
        make LOCALTIME=UTC && make LOCALTIME=UTC install ;;
      kbd)
        # loadkeys/setfont and console keymaps (needed by systemd-vconsole-setup).
        # Only src + data: the top-level testsuite build needs autom4te.
        ./configure --prefix=/usr --disable-nls --disable-vlock --without-pam \
          && make -C src && make -C src install && make -C data install ;;
      procps-ng)
        ./configure --prefix=/usr --disable-nls --disable-kill \
          && make && make install ;;
      psmisc)
        ./configure --prefix=/usr --disable-nls && make && make install ;;
      pciutils)
        # Release tarball has no configure script (plain Makefile).
        make PREFIX=/usr && make PREFIX=/usr install ;;
      iproute2)
        ./configure --prefix=/usr && make && make install ;;
      dracut)
        ./configure --prefix=/usr --sysconfdir=/etc --disable-documentation \
          && make && make install ;;
      gzip)
        # zgrep's configure runs with /tools/bin first in PATH and bakes
        # that grep path into the script; rewrite it for the final rootfs.
        ./configure --prefix=/usr && make && make install
        sed -i "s|'/tools/bin/grep'|'/usr/bin/grep'|" /usr/bin/zgrep ;;
      *)
        if [[ -x configure ]]; then
          ./configure --prefix=/usr && make && make install
        elif [[ -f meson.build ]]; then
          meson setup build --prefix=/usr --buildtype=plain && ninja -C build && ninja -C build install
        elif [[ -f CMakeLists.txt ]]; then
          cmake -B build -DCMAKE_INSTALL_PREFIX=/usr -DCMAKE_BUILD_TYPE=Release && cmake --build build && cmake --install build
        else
          echo "SKIP $name: no recognised build system" >&2
        fi ;;
    esac )
  local rc=$?
  # Refresh the loader cache so newly installed /usr/lib libraries are
  # visible to the next package's configure tests and binaries.
  if [[ $rc -eq 0 && -x /usr/sbin/ldconfig ]]; then
    /usr/sbin/ldconfig 2>/dev/null || true
  fi
  return $rc
}

# Native rebuilds (glibc early, binutils/gcc after perl) are in the list;
# only the gcc prerequisite tarballs are skipped as standalone packages.
failures=0; total=0
DONE=/root/base-done; touch "$DONE"
while read -r name ver urlt extra; do
  [[ -n ${name:-} && $name != \#* ]] || continue
  [[ $name == linux-headers ]] && continue   # headers seeded from toolchain sysroot
  case $name in gmp|mpfr|mpc|isl) continue ;; esac  # gcc prerequisites (built via gcc)
  # Key by name AND version so bumping a version in base-packages.list
  # forces a rebuild instead of silently skipping by name. A cached build
  # without its .omni package is rebuilt once so all base packages ship
  # as .omni.
  if grep -qx "$name $ver" "$DONE" && base_have "$name" "$ver"; then
    echo "==> base: $name $ver (cached)"; total=$((total+1)); continue
  fi
  total=$((total+1))
  # Perl's Configure probes locales by running them; without a generated
  # locale archive it mis-detects LC_ALL categories and generates a
  # broken locale.c (PERL_LC_ALL_CATEGORY_POSITIONS_INIT undeclared).
  # NOTE: must use the *new* /usr/bin/localedef; bare `localedef` resolves
  # to /tools' bootstrap binary (different sysroot) and fails silently.
  [[ $name == perl ]] && { mkdir -p /usr/lib/locale; /usr/bin/localedef -i POSIX -f UTF-8 C.UTF-8 2>/dev/null || true; /usr/bin/localedef -i en_US -f UTF-8 en_US.UTF-8 2>/dev/null || true; }
  base_before=$(mktemp); base_after=$(mktemp); base_files=$(mktemp)
  base_snapshot "$base_before"
  if build_one "$name" "$ver"; then
    base_snapshot "$base_after"
    base_changed "$base_before" "$base_after" "$base_files"
    base_pack "$name" "$ver" "$base_files"
    rm -f "$base_before" "$base_after" "$base_files"
    echo "$name $ver" >> "$DONE"
    [[ $name == bash ]] && ln -sf bash /usr/bin/sh   # native bash now provides sh
  else
    rm -f "$base_before" "$base_after" "$base_files"
    echo "WARNING: $name failed, continuing" >&2; failures=$((failures+1))
  fi
done < /root/base-packages.list
# Resolve cross-package file deletions and steals: later installs own a
# path, and deleted paths leave every .files list and .omni archive.
base_finalize || { echo "ERROR: base package finalize failed" >&2; exit 1; }
# /usr/bin/cc -> gcc (LFS system config; many Makefiles default to cc).
[[ -x /usr/bin/gcc ]] && ln -sfn gcc /usr/bin/cc
# Many build scripts call plain `python` (CPython installs only python3).
[[ -x /usr/bin/python3 ]] && ln -sfn python3 /usr/bin/python
# OpenSSL default cert file location (git/curl/python verify against it).
mkdir -p /etc/ssl/certs
[[ -f /etc/ssl/certs/ca-certificates.crt ]] && ln -sfn certs/ca-certificates.crt /etc/ssl/cert.pem
# /usr/bin/sh must survive without /tools once /tools is removed/deprecated.
[[ -x /usr/bin/bash ]] && ln -sfn bash /usr/bin/sh
# Rewrite any bootstrap /tools/bin/perl shebangs left by autoconf/automake/texinfo.
if [[ -x /usr/bin/perl ]]; then
  for f in /usr/bin/*; do
    [[ -f $f && ! -L $f ]] || continue
    IFS= read -r first <"$f" 2>/dev/null || continue
    case "$first" in
      '#!/tools/bin/perl'*|'#! /tools/bin/perl'*)
        sed -i '1s|^#![[:space:]]*/tools/bin/perl|#!/usr/bin/perl|' "$f"
        ;;
    esac
  done
fi
# Refresh caches generated from installed data: DESTDIR installs do not
# run the post-install generators, leaving missing or stale caches.
command -v glib-compile-schemas >/dev/null 2>&1 && \
  glib-compile-schemas /usr/share/glib-2.0/schemas 2>/dev/null || true
if command -v gdk-pixbuf-query-loaders >/dev/null 2>&1; then
  mkdir -p /usr/lib/gdk-pixbuf-2.0/2.10.0
  gdk-pixbuf-query-loaders > /usr/lib/gdk-pixbuf-2.0/2.10.0/loaders.cache 2>/dev/null || true
fi
if command -v gio-querymodules >/dev/null 2>&1; then
  mkdir -p /usr/lib/gio/modules
  gio-querymodules /usr/lib/gio/modules 2>/dev/null || true
fi
command -v update-mime-database >/dev/null 2>&1 && \
  update-mime-database /usr/share/mime 2>/dev/null || true
command -v fc-cache >/dev/null 2>&1 && fc-cache -f 2>/dev/null || true
command -v update-desktop-database >/dev/null 2>&1 && \
  update-desktop-database -q /usr/share/applications 2>/dev/null || true
[[ -x /usr/sbin/ldconfig ]] && /usr/sbin/ldconfig 2>/dev/null || true
echo "==> base build: $((total-failures))/$total packages succeeded"
if (( failures > 0 )); then
  echo "ERROR: $failures base package(s) failed; fix them and re-run 02-base.sh" >&2
  exit 1
fi

# Essential system files (LFS "system configuration" chapter, compressed)
cat > /etc/passwd <<EOF
root:x:0:0:root:/root:/bin/bash
systemd-network:x:101:103:systemd Network Management:/run/systemd/netif:/usr/sbin/nologin
systemd-resolve:x:102:104:systemd Resolver:/run/systemd/resolve:/usr/sbin/nologin
systemd-journal-gateway:x:103:105:systemd Journal Gateway:/run/systemd/journal-gateway:/usr/sbin/nologin
messagebus:x:104:106:system Message Bus:/nonexistent:/usr/sbin/nologin
polkitd:x:105:107:systemd PolicyKit Daemon:/run/polkitd:/usr/sbin/nologin
sshd:x:106:65534::/var/empty/sshd:/usr/sbin/nologin
EOF
echo "root:x:19565:0:99999:7:::" > /etc/shadow; chmod 640 /etc/shadow
cat > /etc/group <<'EOF'
root:x:0:
bin:x:1:root
sys:x:100:
kmem:x:101:
wheel:x:102:root
users:x:109:
utmp:x:110:
input:x:111:
# Conventional groups moved off 103-107: those GIDs are the primary
# groups of the systemd-*/messagebus/polkitd system users above, and
# sharing them granted e.g. every `video` member messagebus rights
# (the D-Bus launch helper is 4750 root:messagebus).
tty:x:112:
disk:x:113:
lp:x:114:
video:x:115:
audio:x:116:
netdev:x:117:
render:x:118:
seat:x:119:
network:x:120:
systemd-network:x:103:
systemd-resolve:x:104:
systemd-journal:x:105:
messagebus:x:106:
polkitd:x:107:
sshd:x:121:
EOF
mkdir -p /var/empty/sshd; chmod 711 /var/empty/sshd
ln -sf /run/systemd/resolve/stub-resolv.conf /etc/resolv.conf 2>/dev/null || true
# Default shell is Fish, but bash must exist for system scripts; root gets fish too.
grep -q "^/usr/bin/fish$" /etc/shells || echo "/usr/bin/fish" >> /etc/shells
grep -q "^/bin/bash$" /etc/shells || echo "/bin/bash" >> /etc/shells

echo "omnios" > /etc/hostname
cat >> /etc/hosts <<EOF
127.0.0.1 localhost
::1 localhost ip6-localhost ip6-loopback
EOF
touch /var/log/{btmp,lastlog,faillog,wtmp}
# Remove the build-time toolchain path shim (see host-side seeding).
if [[ -f /root/omnios-tools-prefix ]]; then
  tp=$(cat /root/omnios-tools-prefix)
  rm -f "$tp"
  pdir=$(dirname "$tp")
  case $pdir in
    /|/home|/root|/usr) ;;
    *) rmdir "$pdir" 2>/dev/null || true ;;
  esac
fi
echo "==> base system built in $ROOTFS"
