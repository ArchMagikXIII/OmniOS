#!/bin/bash
# Download every source tarball the OmniOS build needs (LFS base +
# kernel + firmware). Sources are cached in work/sources and verified
# against work/sources/SHA256SUMS when present; first fetch records
# checksums there so later builds are reproducible and tamper-evident.
# List format (base-packages.list): name <TAB> version <TAB> full-url
# Fetch failures are collected and reported (exit 1) instead of hidden.
set -uo pipefail
HERE="$(cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/versions.env"
SRC_DIR=${SRC_DIR:-"$HERE/../work/sources"}
mkdir -p "$SRC_DIR"
cd "$SRC_DIR"
SUMS="$SRC_DIR/SHA256SUMS"; touch "$SUMS"
FAILURES=()

fetch() { # fetch <url> [file]
  local url=$1
  local file=${2:-$(basename "$url")}
  if [[ -s $file ]]; then
    if grep -q "  $file\$" "$SUMS"; then
      sha256sum -c --quiet < <(grep "  $file\$" "$SUMS") || { echo "CHECKSUM MISMATCH: $file" >&2; FAILURES+=("$file"); return 1; }
    fi
    return 0
  fi
  echo "==> $file  ($url)"
  if ! curl -fL --retry 3 --connect-timeout 20 -o "$file.tmp" "$url"; then
    echo "FAILED: $file" >&2; rm -f "$file.tmp"; FAILURES+=("$file $url"); return 1
  fi
  mv "$file.tmp" "$file"
  if grep -q "  $file\$" "$SUMS"; then
    sha256sum -c --quiet < <(grep "  $file\$" "$SUMS") || { echo "CHECKSUM MISMATCH: $file" >&2; FAILURES+=("$file"); return 1; }
  else
    sha256sum "$file" >> "$SUMS"
  fi
}

# Kernel + firmware
fetch "$KERNEL_MIRROR/linux/kernel/v6.x/linux-$LINUX_VER.tar.xz"
fetch "https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-$LINUX_VER.tar.sign" "linux-$LINUX_VER.tar.sign" || true
fetch "https://cdn.kernel.org/pub/linux/kernel/firmware/linux-firmware-$LINUX_FIRMWARE_VER.tar.xz" || true
# tzcode contains zic/zdump; 02-base.sh merges it with tzdata from base-packages.list.
fetch "https://data.iana.org/time-zones/releases/tzcode$TZDATA_VER.tar.gz"

# Base packages from base-packages.list: name  version  full-url
while read -r name ver url extra; do
  [[ -n ${name:-} && $name != \#* ]] || continue
  if [[ $name == linux-headers ]]; then continue; fi  # kernel tarball above
  fetch "$url"
done < "$HERE/base-packages.list"

echo "==> sources in $SRC_DIR ($(ls | wc -l) files)"
if (( ${#FAILURES[@]} )); then
  echo "FAILED DOWNLOADS:" >&2
  printf '  %s\n' "${FAILURES[@]}" >&2
  exit 1
fi
echo "==> all sources present"
