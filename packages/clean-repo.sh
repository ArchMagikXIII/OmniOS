#!/bin/bash
# Remove stale .omni packages from the repo that are no longer produced by
# the default recipe closure, then rebuild index.txt.
# Keeping stale packages indexed masks missing recipes on clean builds.
set -euo pipefail
HERE="$(cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib.sh"
# Refuse to prune when the build that called us produced nothing: an empty
# or failed build must never delete real packages from work/repo.
if [[ ${OMNIOS_BUILD_COUNT:-} == 0 ]]; then
  echo "FENCE: refusing to prune: the build produced no packages" >&2
  exit 1
fi
# --list only walks non-experimental roots; converted packages kept by
# EXPERIMENTAL+NO_FETCH stub recipes (see docs/LIVE-FIXES-2026-12-29.md
# sec.2) must also count as kept, or this prunes the shipped lib32/steam
# .omni files. Include every stub recipe name plus its PROVIDES aliases.
KEEP_FILE=$(mktemp)
if ! "$HERE/build-packages.sh" --list >"$KEEP_FILE"; then
  rm -f "$KEEP_FILE"
  echo "FENCE: refusing to prune: recipe closure could not be resolved" >&2
  exit 1
fi
mapfile -t KEEP < <(grep -v '^[[:space:]]*$' "$KEEP_FILE")
rm -f "$KEEP_FILE"
for r in "$HERE"/recipes/*.recipe; do
  if grep -q '^NO_FETCH=1' "$r" && grep -q '^EXPERIMENTAL=1' "$r"; then
    KEEP+=("$(basename "$r" .recipe)")
    while IFS= read -r ali; do [[ -n $ali ]] && KEEP+=("$ali"); done < <(sed -n 's/^PROVIDES="\([^"]*\)".*/\1/p' "$r" | tr ' ' '\n')
  fi
done
if (( ${#KEEP[@]} == 0 )); then
  echo "FENCE: refusing to prune: recipe closure is empty (the build produced nothing)" >&2
  exit 1
fi
declare -A want=()
for n in "${KEEP[@]}"; do
  [[ -n $n ]] || continue
  want["$n"]=1
done
# Base packages are .omni packages too (lfs/base-pkg.sh writes this index).
# Rows whose package file is gone are stale metadata and must not keep a
# base name alive (that would prune a real recipe package with that name).
declare -A base_name=() base_file=()
if [[ -f $REPO/base-packages.tsv ]]; then
  base_tsv_new=$(mktemp)
  while IFS=$'\t' read -r bname bver bfile bfiles; do
    [[ -n $bname && -n $bfile ]] || continue
    if [[ -f $REPO/$bfile ]]; then
      base_name["$bname"]=1
      base_file["$bfile"]=1
      printf '%s\t%s\t%s\t%s\n' "$bname" "$bver" "$bfile" "$bfiles" >> "$base_tsv_new"
    else
      echo "==> pruning stale base metadata: $bname ($bfile)"
    fi
  done < "$REPO/base-packages.tsv"
  mv "$base_tsv_new" "$REPO/base-packages.tsv"
fi
removed=0
for f in "$REPO"/*.omni; do
  [[ -f $f ]] || continue
  base=$(basename "$f" .omni)
  fname=$(basename "$f")
  # Keep the base-built package itself.
  if [[ -n ${base_file[$fname]:-} ]]; then
    continue
  fi
  # Package filename is <name>-<version>.omni; match the longest kept name.
  match=""
  for n in "${KEEP[@]}"; do
    [[ -n $n ]] || continue
    if [[ $base == "$n-"* || $base == "$n" ]]; then
      if (( ${#n} > ${#match} )); then match=$n; fi
    fi
  done
  # Drop recipe builds whose OWN name a base package already provides.
  # Do not prefix-match base names: base "polkit" must not prune the
  # separate recipe "polkit-qt6".
  if [[ -n $match && -n ${base_name[$match]:-} ]]; then
    echo "==> pruning recipe package shadowed by base: $fname"
    rm -f "$f"
    removed=$((removed + 1))
    continue
  fi
  if [[ -z $match ]]; then
    echo "==> pruning stale package: $(basename "$f")"
    rm -f "$f"
    removed=$((removed + 1))
  else
    # A single version per package must be indexed; older .omni files from
    # earlier recipe versions would shadow or confuse omni's resolver.
    # A PROVIDES alias has no recipe file of its own: leave it alone.
    want_ver=""
    if [[ -f "$HERE/recipes/$match.recipe" ]]; then
      want_ver=$(sed -n 's/^PKGVER=//p' "$HERE/recipes/$match.recipe" | head -1)
    fi
    # Converted packages (NO_FETCH stubs) keep their Arch-derived filename
    # version; the stub PKGVER uses Arch spelling (1:26.3.3-1 -> file
    # 1_26.3.3-1). Never version-prune them.
    if grep -q '^NO_FETCH=1' "$HERE/recipes/$match.recipe" 2>/dev/null; then want_ver=""; fi
    if [[ -n $want_ver && $base != "$match-$want_ver" && $base != "$match" ]]; then
      echo "==> pruning stale version: $(basename "$f")"
      rm -f "$f"
      removed=$((removed + 1))
    fi
  fi
done
index_repo
echo "==> clean-repo: pruned $removed stale package(s), ${#KEEP[@]} recipes in closure"
