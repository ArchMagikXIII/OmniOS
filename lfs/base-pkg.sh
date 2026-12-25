#!/bin/bash
# Turn every OmniOS base package into a .omni package.
# Sourced by lfs/02-base.sh inside the build chroot. Each build is bracketed
# by a snapshot of /usr, /etc and /var/lib; new or changed files are packed
# with .PKGINFO into BASE_PKG_DIR, plus a .files list for DB seeding.
# BASE_ROOT can point at a staging root for tests.
BASE_ROOT=${BASE_ROOT:-/}
BASE_PKG_DIR=${BASE_PKG_DIR:-$BASE_ROOT/var/tmp/omnios-base-pkgs}
BASE_INDEX=$BASE_PKG_DIR/index.tsv
mkdir -p "$BASE_PKG_DIR"
touch "$BASE_INDEX"

base_snapshot() { # base_snapshot <out>
  ( cd "$BASE_ROOT" && find usr etc var/lib -xdev \
      \( -path 'var/lib/omni' -o -path 'var/lib/omni/*' \) -prune -o \
      ! -path 'etc/ld.so.cache' \
      -printf '%y\t%m\t%s\t%T@\t%l\t%p\n' 2>/dev/null \
      | LC_ALL=C sort -t $'\t' -k6,6 ) > "$1"
}

base_changed() { # base_changed <before> <after> <out>
  awk -F'\t' -v out="$3" '
    NR == FNR { if ($1 != "d") old[$6] = $0; next }
    $1 != "d" && old[$6] != $0 {
      line = $0
      for (i = 0; i < 5; i++) sub(/^[^\t]*\t/, "", line)
      print line > out
    }
  ' "$1" "$2"
}

base_pack() { # base_pack <name> <version> <filelist>
  local name=$1 ver=$2 list=$3
  local out="$BASE_PKG_DIR/$name-$ver.omni"
  local pid=$$ info="tmp/base-pkginfo.$$" tar_list="/tmp/base-tarlist.$$"
  mkdir -p "$BASE_ROOT/tmp" "$BASE_PKG_DIR"
  {
    echo "pkgname=$name"
    echo "pkgver=$ver"
    echo "arch=x86_64"
    echo "description=OmniOS base package $name"
  } > "$BASE_ROOT/$info"
  { cat "$list"; echo "$info"; } > "$tar_list"
  rm -f "$BASE_PKG_DIR/$name-"*.omni
  ( cd "$BASE_ROOT" && tar --verbatim-files-from --no-recursion --sort=name \
      --owner=0 --group=0 --numeric-owner \
      --transform="s|^$info$|.PKGINFO|" \
      --use-compress-program='zstd -19 -T0 -q' -cf "$out" -T "$tar_list" ) || {
    rm -f "$out" "$BASE_ROOT/$info" "$tar_list"
    return 1
  }
  rm -f "$BASE_ROOT/$info" "$tar_list"
  cp "$list" "$BASE_PKG_DIR/$name.files"
  grep -v "^$name	" "$BASE_INDEX" > "$BASE_INDEX.tmp" 2>/dev/null || true
  printf '%s\t%s\t%s\t%s\n' "$name" "$ver" "$name-$ver.omni" "$name.files" \
    >> "$BASE_INDEX.tmp"
  mv "$BASE_INDEX.tmp" "$BASE_INDEX"
  echo "==> packed $out ($(wc -l < "$list") file(s))"
}

base_have() { # base_have <name> <version>: cached package with .omni and list
  [[ -f "$BASE_PKG_DIR/$1-$2.omni" && -f "$BASE_PKG_DIR/$1.files" ]]
}
