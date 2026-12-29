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
  # ctime is part of the snapshot: an install that preserves the source
  # mtime (cp -a, meson data, perl) still changes ctime when it overwrites
  # an existing file, so rebuilding in place captures the whole package.
  ( cd "$BASE_ROOT" && find usr etc var/lib -xdev \
      \( -path 'var/lib/omni' -o -path 'var/lib/omni/*' \) -prune -o \
      ! -path 'etc/ld.so.cache' \
      -printf '%y\t%m\t%s\t%T@\t%C@\t%l\t%p\n' 2>/dev/null \
      | LC_ALL=C sort -t $'\t' -k7,7 ) > "$1"
}

base_changed() { # base_changed <before> <after> <out>
  awk -F'\t' -v out="$3" '
    NR == FNR { if ($1 != "d") old[$7] = $0; next }
    $1 != "d" && old[$7] != $0 {
      line = $0
      for (i = 0; i < 6; i++) sub(/^[^\t]*\t/, "", line)
      print line > out
    }
  ' "$1" "$2"
}

base_pack() { # base_pack <name> <version> <filelist>
  local name=$1 ver=$2 list=$3
  local out="$BASE_PKG_DIR/$name-$ver.omni"
  local pid=$$ info="tmp/base-pkginfo.$$" tar_list="/tmp/base-tarlist.$$"
  local install="tmp/base-install.$$"
  mkdir -p "$BASE_ROOT/tmp" "$BASE_PKG_DIR"
  {
    echo "pkgname=$name"
    echo "pkgver=$ver"
    echo "arch=x86_64"
    echo "description=OmniOS base package $name"
    # Compatibility provides: packages converted from other distros name
    # these split packages (udev is part of systemd; libstdc++/libgcc_s
    # ship with gcc), so the base packages must provide them or dep
    # resolution fails (e.g. steam-devices needs udev, libjxl needs
    # libstdc++).
    case $name in
      systemd) echo "provides=udev" ;;
      gcc) echo "provides=libstdc++"; echo "provides=libgcc_s" ;;
    esac
  } > "$BASE_ROOT/$info"
  { cat "$list"; echo "$info"; } > "$tar_list"
  # tar members are packed as root:root. The D-Bus launch helper must stay
  # root:messagebus and setuid after an .omni update, so ship an .INSTALL
  # scriptlet that restores its owner and mode.
  if [[ $name == dbus ]]; then
    cat > "$BASE_ROOT/$install" <<'EOF'
post_install() {
  chown root:messagebus /usr/libexec/dbus-daemon-launch-helper 2>/dev/null || true
  chmod 4750 /usr/libexec/dbus-daemon-launch-helper 2>/dev/null || true
}
post_upgrade() { post_install "$@"; }
EOF
    echo "$install" >> "$tar_list"
  elif [[ $name == polkit ]]; then
    cat > "$BASE_ROOT/$install" <<'EOF'
post_install() {
  chmod 4755 /usr/bin/pkexec 2>/dev/null || true
  for h in /usr/lib/polkit-1/polkit-agent-helper-1 \
           /usr/libexec/polkit-agent-helper-1 \
           /usr/lib/policykit-1/polkit-agent-helper-1; do
    [ -e "$h" ] && chmod 4755 "$h" 2>/dev/null || true
  done
}
post_upgrade() { post_install "$@"; }
EOF
    echo "$install" >> "$tar_list"
  fi
  rm -f "$BASE_PKG_DIR/$name-"*.omni
  ( cd "$BASE_ROOT" && tar --verbatim-files-from --no-recursion --sort=name \
      --owner=0 --group=0 --numeric-owner \
      --transform="s|^|./|" \
      --transform="s|^\./$info$|./.PKGINFO|" \
      --transform="s|^\./$install$|./.INSTALL|" \
      --use-compress-program='zstd -19 -T0 -q' -cf "$out" -T "$tar_list" ) || {
    rm -f "$out" "$BASE_ROOT/$info" "$BASE_ROOT/$install" "$tar_list"
    return 1
  }
  rm -f "$BASE_ROOT/$info" "$BASE_ROOT/$install" "$tar_list"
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

base_filter_archive() { # base_filter_archive <name> <version> <filelist>
  # Rewrite an existing .omni to contain only the paths in <filelist>
  # (plus .PKGINFO/.INSTALL). Used when a later base package stole a file
  # or a later build deleted one: the old owner's package must stop
  # shipping/owning that path, or an upgrade can resurrect it and fight
  # over ownership at apply time.
  local name=$1 ver=$2 list=$3
  local out="$BASE_PKG_DIR/$name-$ver.omni"
  [[ -f $out ]] || return 0
  local tmp tl
  tmp=$(mktemp -d "$BASE_PKG_DIR/.filter.XXXXXX") || return 1
  if ! tar --zstd -xf "$out" -C "$tmp"; then
    rm -rf "$tmp"; return 1
  fi
  tl="$tmp/.tarlist"
  {
    sed 's|^|./|' "$list"
    echo ./.PKGINFO
    [[ -f $tmp/.INSTALL ]] && echo ./.INSTALL
  } > "$tl"
  if ! ( cd "$tmp" && tar --verbatim-files-from --no-recursion --sort=name \
      --owner=0 --group=0 --numeric-owner \
      --use-compress-program='zstd -19 -T0 -q' -cf "$out.new" -T "$tl" ); then
    rm -rf "$tmp" "$out.new"; return 1
  fi
  mv "$out.new" "$out"
  rm -rf "$tmp"
}

base_finalize() {
  # Resolve deletions and steals across all base packages once every build
  # is done. A path belongs to the LAST package that installed it and only
  # if it still exists on disk; earlier owners lose it from their .files
  # list and their .omni archive.
  local idx=$BASE_INDEX
  [[ -f $idx ]] || return 0
  local -a names=() vers=() lists=()
  local n v f fl
  while IFS=$'\t' read -r n v f fl; do
    [[ -n $n && -n $fl ]] || continue
    names+=("$n"); vers+=("$v"); lists+=("$fl")
  done < "$idx"
  declare -A owner=()
  local i p
  for i in "${!names[@]}"; do
    fl=${lists[$i]}
    [[ -f "$BASE_PKG_DIR/$fl" ]] || continue
    while IFS= read -r p; do
      [[ -n $p ]] || continue
      if [[ -e "$BASE_ROOT/$p" || -L "$BASE_ROOT/$p" ]]; then
        owner["$p"]=${names[$i]}
      fi
    done < "$BASE_PKG_DIR/$fl"
  done
  for i in "${!names[@]}"; do
    n=${names[$i]}; v=${vers[$i]}; fl=${lists[$i]}
    [[ -f "$BASE_PKG_DIR/$fl" ]] || continue
    local tmp="$BASE_PKG_DIR/$fl.new"
    : > "$tmp"
    while IFS= read -r p; do
      [[ -n $p && ${owner[$p]:-} == "$n" ]] && printf '%s\n' "$p" >> "$tmp"
    done < "$BASE_PKG_DIR/$fl"
    if cmp -s "$tmp" "$BASE_PKG_DIR/$fl"; then
      rm -f "$tmp"
      continue
    fi
    mv "$tmp" "$BASE_PKG_DIR/$fl"
    base_filter_archive "$n" "$v" "$BASE_PKG_DIR/$fl" || {
      echo "ERROR: could not repack $n-$v.omni after deletions/steals" >&2
      return 1
    }
    echo "==> repacked $n-$v.omni after file deletions/steals"
  done
}
