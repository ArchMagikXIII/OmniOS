#!/bin/bash
# OmniOS package build helpers, sourced by build-packages.sh and recipes.
# A recipe sets PKGNAME/PKGVER/SOURCE_URL/DEPENDS/PROVIDES and defines
# build() which installs into $DESTDIR (a staging root mirroring /).
set -euo pipefail
# Host layout: <root>/packages/lib.sh. Chroot layout: build tree root
# itself contains lib.sh + recipes/ + rootfs-overlay/ (see build-packages.sh).
OMNIOS_ROOT="$(cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ $(basename "$OMNIOS_ROOT") == packages ]] && OMNIOS_ROOT="$(dirname "$OMNIOS_ROOT")"
WORK=${WORK:-"$OMNIOS_ROOT/work/packages"}
REPO=${REPO:-"$OMNIOS_ROOT/work/repo"}
SOURCES=${SOURCES:-"$WORK/sources"}
export MAKEFLAGS=${MAKEFLAGS:--j"$(nproc)"}
# OmniOS uses lib64 libdir; pkgconf's compiled-in default search path
# does not include /usr/lib64/pkgconfig, so meson/cmake dep lookups fail.
export PKG_CONFIG_PATH=${PKG_CONFIG_PATH:-/usr/lib64/pkgconfig:/usr/lib/pkgconfig:/usr/share/pkgconfig}

_looks_like_archive() { # _looks_like_archive <file>: magic check for tarballs
  local f=$1 magic
  magic=$(head -c 6 "$f" 2>/dev/null | od -An -tx1 | tr -d ' \n')
  case $magic in
    1f8b*|28b52ffd*|fd377a585a00*|504b*|425a68*) return 0 ;;  # gzip/zstd/xz/zip/bzip2
    *) return 1 ;;
  esac
}

fetch_source() { # fetch_source <url> <file> [sha256]
  local url=$1 file=$2 sum=${3:-}
  mkdir -p "$SOURCES"
  # Some hosts serve HTML stubs with HTTP 200 on archive URLs (GitLab bot
  # protection); never trust a cached non-archive payload for tarballs.
  case $file in
    *.tar.*|*.tgz|*.txz|*.zip)
      if [[ -s $SOURCES/$file ]] && ! _looks_like_archive "$SOURCES/$file"; then
        echo "==> discarding non-archive cached $file (HTML stub?)"
        rm -f "$SOURCES/$file"
      fi ;;
  esac
  if [[ ! -s $SOURCES/$file ]]; then
    echo "==> fetch $url"
    curl -fL --retry 3 -o "$SOURCES/$file.tmp" "$url" && mv "$SOURCES/$file.tmp" "$SOURCES/$file"
    case $file in
      *.tar.*|*.tgz|*.txz|*.zip)
        _looks_like_archive "$SOURCES/$file" || { echo "FETCHED NON-ARCHIVE: $file ($url)" >&2; rm -f "$SOURCES/$file"; return 1; } ;;
    esac
  fi
  if [[ -n $sum ]]; then
    echo "$sum  $SOURCES/$file" | sha256sum -c --quiet || { echo "CHECKSUM MISMATCH $file" >&2; exit 1; }
  else
    # Fail closed: every downloaded file must be pinned by the recipe's
    # SHA256= or by the checked-in baseline packages/SHA256SUMS (or the
    # local work/SHA256SUMS). Unknown files are refused instead of being
    # trusted on first download; a mismatch is fatal.
    local manifest="$WORK/SHA256SUMS" baseline="$OMNIOS_ROOT/packages/SHA256SUMS"
    # In dogfood/chroot builds the packages/ tree is copied flat into
    # /tmp/omnios-packages, so SHA256SUMS sits at the tree root.
    [[ -f $baseline ]] || baseline="$OMNIOS_ROOT/SHA256SUMS"
    local hash recorded base_hash work_hash
    hash=$(sha256sum "$SOURCES/$file" | awk '{print $1}')
    # The checked-in baseline is authoritative. The local work manifest is
    # only a fallback for entries the baseline lacks, and any disagreement
    # between the two is fatal (a stale work/SHA256SUMS must never override
    # the reviewed baseline).
    base_hash=""; work_hash=""
    [[ -f $baseline ]] && base_hash=$(awk -v f="$file" '$2 == f {print $1}' "$baseline" | tail -1)
    [[ -f $manifest ]] && work_hash=$(awk -v f="$file" '$2 == f {print $1}' "$manifest" | tail -1)
    if [[ -n $base_hash && -n $work_hash && $base_hash != "$work_hash" ]]; then
      echo "CHECKSUM BASELINE CONFLICT for $file: packages/SHA256SUMS=$base_hash work/SHA256SUMS=$work_hash" >&2
      echo "The checked-in baseline wins; remove the stale entry from $manifest." >&2
      exit 1
    fi
    recorded=${base_hash:-$work_hash}
    if [[ -z $recorded ]]; then
      echo "NO PINNED CHECKSUM for $file" >&2
      echo "Add SHA256=\"$hash\" to its recipe (or a line to packages/SHA256SUMS) after review." >&2
      rm -f "$SOURCES/$file" "$SOURCES/$file.tmp"
      exit 1
    fi
    [[ $recorded == "$hash" ]] || {
      echo "CHECKSUM MISMATCH $file: recorded $recorded, got $hash" >&2
      echo "Remove $SOURCES/$file or update packages/SHA256SUMS after review." >&2
      exit 1
    }
  fi
}

target_python_site() { # -> usr/lib/pythonX.Y/site-packages for the target
  local v=""
  [[ -f $OMNIOS_ROOT/lfs/versions.env ]] && \
    v=$(sed -n 's/^PYTHON_VER=//p' "$OMNIOS_ROOT/lfs/versions.env" | head -1)
  # In dogfood mode OMNIOS_ROOT is inside the target rootfs, so python3
  # there is the target interpreter; in host mode versions.env wins.
  [[ -n $v ]] || v=$(python3 -c 'import sys; print("%d.%d" % sys.version_info[:2])')
  # Normalize to major.minor from either "3.13.1" (versions.env) or "3.13"
  # (interpreter fallback): the old ${v%.*} turned the fallback "3.13"
  # into "3", yielding usr/lib/python3/site-packages in chroot builds.
  v=$(printf '%s' "$v" | cut -d. -f1,2)
  printf 'usr/lib/python%s/site-packages' "$v"
}

unpack_source() { # unpack_source <file> -> $SRCDIR
  SRCDIR="$WORK/src/$PKGNAME"
  rm -rf "$SRCDIR"; mkdir -p "$SRCDIR"
  case $1 in
    *.tar.*|*.tgz|*.txz)
      # Strip the single top directory only when the archive has exactly
      # one top-level component and it is a directory (some binary
      # tarballs like opencode's ship files at the root; stripping those
      # would delete them).
      local tops ntop
      tops=$(tar -tf "$SOURCES/$1" 2>/dev/null | sed -e 's|^\./||' -e 's|/.*||' | sort -u)
      ntop=$(printf '%s\n' "$tops" | grep -c .)
      if [[ $ntop -eq 1 ]] && printf '%s\n' "$tops" | grep -qx "$(printf '%s' "$tops")"; then
        local top=$tops
        if tar -tf "$SOURCES/$1" 2>/dev/null | grep -qx "$top"; then
          tar -xf "$SOURCES/$1" -C "$SRCDIR"
        else
          tar -xf "$SOURCES/$1" -C "$SRCDIR" --strip-components=1
        fi
      else
        tar -xf "$SOURCES/$1" -C "$SRCDIR"
      fi ;;
    *.zip) python3 -c "import zipfile,sys; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])" "$SOURCES/$1" "$SRCDIR" ;;
    *) install -m755 "$SOURCES/$1" "$SRCDIR/$(basename "$1")" ;;  # raw binary release asset
  esac
}

_stub_shape() { # _stub_shape: true when this recipe is a provenance stub
  # A NO_FETCH recipe whose build() is a no-op (or absent): the shipped
  # .omni is a converted artifact kept in the canonical repo, and
  # packing the empty payload would destroy it. Real NO_FETCH builds
  # (local payloads: omnipm, pipx, omnios-magikos-config, xwayland)
  # have a real build() and are not stubs.
  [[ ${NO_FETCH:-0} == 1 ]] || return 1
  local _body=""
  declare -F build >/dev/null 2>&1 && _body=$(declare -f build)
  [[ -z $_body ]] && return 0
  # declare -f prints the body across lines; normalise whitespace before
  # checking for the no-op bodies (`:`, `true`).
  _body=$(printf '%s' "$_body" | tr -d '[:space:]')
  [[ $_body == *'{:}'* || $_body == *'{true}'* ]]
}
stub_fence() { # stub_fence <pkgname>: pre-build fence (shape only)
  # Called in run_build before build() runs: refuses provenance stubs
  # early, before any fetch/build work. MUST NOT check payload here -
  # DESTDIR is empty at this point and every real recipe would fail
  # (the 2026-12-30b regression). Payload emptiness is the pack-time
  # fence in pack_fence(). META_ONLY propagates dep-only packages and
  # passes; EXPERIMENTAL alone never fences a build.
  if [[ ${ALLOW_STUB_PACK:-0} == 1 ]]; then return 0; fi
  if [[ ${META_ONLY:-0} == 1 ]]; then return 0; fi
  if _stub_shape; then
    echo "FENCE: refusing to build NO_FETCH stub $1 (no-op build)" >&2
    echo "       converted artifacts belong to the canonical repo, not recipe builds;" >&2
    echo "       set ALLOW_STUB_PACK=1 only for an intentional provenance stub." >&2
    return 1
  fi
}
pack_fence() { # pack_fence <pkgname>: pack-time fence (payload)
  # Called in pack_omni after build() has populated DESTDIR: refuses
  # provenance stubs and any package with no real payload beyond the
  # .PKGINFO/.INSTALL metadata. META_ONLY passes (no files by design).
  if [[ ${ALLOW_STUB_PACK:-0} == 1 ]]; then return 0; fi
  if [[ ${META_ONLY:-0} == 1 ]]; then return 0; fi
  if _stub_shape; then
    echo "FENCE: refusing to pack NO_FETCH stub $1 (no-op build)" >&2
    echo "       converted artifacts belong to the canonical repo, not recipe builds;" >&2
    echo "       set ALLOW_STUB_PACK=1 only for an intentional provenance stub." >&2
    return 1
  fi
  local payload
  payload=$(find "$DESTDIR" -mindepth 1 ! -name '.PKGINFO' ! -name '.INSTALL' -print -quit 2>/dev/null)
  if [[ -z $payload ]]; then
    echo "FENCE: refusing to pack empty payload for $1" >&2
    echo "       set ALLOW_STUB_PACK=1 only deliberately." >&2
    return 1
  fi
}

pack_omni() { # pack_omni: DESTDIR + .PKGINFO (+optional .INSTALL) -> $REPO/*.omni
  mkdir -p "$REPO" "$DESTDIR"
  pack_fence "${PKGNAME:-unknown}"
  # All base packages are .omni packages now (lfs/base-pkg.sh). A base-built
  # package wins over a recipe with the same name (glib, pam, pcre2).
  if [[ -f $REPO/base-packages.tsv ]] && \
     awk -F'\t' -v n="$PKGNAME" '$1 == n { found = 1 } END { exit !found }' "$REPO/base-packages.tsv"; then
    echo "==> $PKGNAME is provided by the base package; skipping recipe output"
    return 0
  fi
  {
    echo "pkgname=$PKGNAME"
    echo "pkgver=$PKGVER"
    echo "arch=${PKGARCH:-x86_64}"
    echo "description=${PKGDESC:-}"
    for d in ${DEPENDS:-}; do echo "depends=$d"; done
    for p in ${PROVIDES:-}; do echo "provides=$p"; done
  } > "$DESTDIR/.PKGINFO"
  if [[ -n ${INSTALL_SCRIPT:-} && -f $INSTALL_SCRIPT ]]; then
    install -m644 "$INSTALL_SCRIPT" "$DESTDIR/.INSTALL"
  elif declare -F scriptlet >/dev/null; then
    scriptlet > "$DESTDIR/.INSTALL"
  fi
  local out="$REPO/$PKGNAME-$PKGVER.omni"
  # Exclude the top-level "./" directory entry: OmniPM's _safe_members()
  # rejects ""." members, and package archives must install cleanly.
  ( cd "$DESTDIR" && find . -mindepth 1 -print0 | LC_ALL=C sort -z | \
      tar --null --verbatim-files-from --no-recursion \
      --owner=0 --group=0 --numeric-owner \
      -I 'zstd -19 -T0 -q' -cf "$out" -T - )
  # Keep exactly one build per package in the repo: stale versions would
  # shadow the freshly packed one during omni version resolution.
  find "$REPO" -maxdepth 1 -name "$PKGNAME-*.omni" ! -name "$(basename "$out")" -delete
  echo "==> packed $out"
}

index_repo() { # index_repo: refresh index.txt consumed by omni repo fetch
  mkdir -p "$REPO"
  ( cd "$REPO" && ls *.omni 2>/dev/null | sort > index.txt )
  echo "==> repo index: $(wc -l < "$REPO/index.txt") packages"
}

run_build() { # run_build <recipe-file>
  local recipe=$1
  # Run each recipe in a subshell: recipes set top-level variables
  # (SHA256, DEPENDS, SOURCE_FILE, META_ONLY, NO_FETCH, GIT_COMMIT, ...)
  # and define build()/scriptlet(). Sourcing them into this shell leaks
  # those into every later recipe (e.g. mtdev's SHA256 mismatches the
  # next tarball, plymouth's scriptlet() runs for all later packages).
  (
  unset PKGNAME PKGVER PKGARCH PKGDESC SOURCE_URL SOURCE_FILE SHA256 \
        DEPENDS PROVIDES META_ONLY NO_FETCH GIT_COMMIT EXPERIMENTAL \
        INSTALL_SCRIPT VER_US
  unset -f build scriptlet
  # shellcheck disable=SC1090
  . "$recipe"
  DESTDIR="$WORK/stage/$PKGNAME"; rm -rf "$DESTDIR"; mkdir -p "$DESTDIR"
  stub_fence "${PKGNAME:-unknown}"
  if [[ ${META_ONLY:-0} == 1 ]]; then
    echo "==> meta package $PKGNAME (depends: ${DEPENDS:-})"
  elif [[ ${NO_FETCH:-0} == 1 ]]; then
    SRCDIR="$DESTDIR"; echo "==> $PKGNAME: no-fetch recipe"
    ( cd "$DESTDIR" && build )
  elif [[ ${SOURCE_URL:-} == git+* ]]; then
    # git+<repo>@<tag-or-branch>: shallow clone straight into SRCDIR
    # (some hosts serve HTML stubs instead of archive tarballs).
    local repo=${SOURCE_URL#git+} ref=${SOURCE_URL##*@}
    repo=${repo%@*}
    SRCDIR="$WORK/src/$PKGNAME"; rm -rf "$SRCDIR"
    if [[ -n ${GIT_COMMIT:-} ]]; then
      # A pinned commit on a moving branch (e.g. @main) must fetch the
      # exact commit; cloning the branch tip would break as soon as it
      # advances. Fall back to the branch clone for servers that refuse
      # fetch-by-SHA, then the check below still enforces the pin.
      echo "==> fetch $repo @ $GIT_COMMIT"
      git init -q "$SRCDIR"
      git -C "$SRCDIR" remote add origin "$repo"
      if git -C "$SRCDIR" fetch --depth 1 origin "$GIT_COMMIT" 2>/dev/null; then
        git -C "$SRCDIR" checkout -q FETCH_HEAD
      else
        rm -rf "$SRCDIR"
        git clone --depth 1 --branch "$ref" "$repo" "$SRCDIR" \
          || { echo "GIT CLONE FAILED: $repo @ $ref" >&2; exit 1; }
      fi
      local got
      got=$(git -C "$SRCDIR" rev-parse HEAD)
      [[ $got == "$GIT_COMMIT" ]] || { echo "GIT COMMIT MISMATCH $PKGNAME: expected $GIT_COMMIT, got $got" >&2; exit 1; }
    else
      echo "==> clone $repo @ $ref"
      git clone --depth 1 --branch "$ref" "$repo" "$SRCDIR" \
        || { echo "GIT CLONE FAILED: $repo @ $ref" >&2; exit 1; }
    fi
    ( cd "$SRCDIR" && build )
  else
    fetch_source "$SOURCE_URL" "${SOURCE_FILE:-$(basename "$SOURCE_URL")}" "${SHA256:-}"
    unpack_source "${SOURCE_FILE:-$(basename "$SOURCE_URL")}"
    ( cd "$SRCDIR" && build )
  fi
  pack_omni
  )
}
