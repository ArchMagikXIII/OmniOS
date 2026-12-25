#!/bin/bash
# Remove stale .omni packages from the repo that are no longer produced by
# the default recipe closure, then rebuild index.txt.
# Keeping stale packages indexed masks missing recipes on clean builds.
set -euo pipefail
HERE="$(cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib.sh"
mapfile -t KEEP < <("$HERE/build-packages.sh" --list)
declare -A want=()
for n in "${KEEP[@]}"; do want["$n"]=1; done
removed=0
for f in "$REPO"/*.omni; do
  [[ -f $f ]] || continue
  base=$(basename "$f" .omni)
  # Package filename is <name>-<version>.omni; match the longest kept name.
  match=""
  for n in "${KEEP[@]}"; do
    if [[ $base == "$n-"* || $base == "$n" ]]; then
      if (( ${#n} > ${#match} )); then match=$n; fi
    fi
  done
  if [[ -z $match ]]; then
    echo "==> pruning stale package: $(basename "$f")"
    rm -f "$f"
    removed=$((removed + 1))
  else
    # A single version per package must be indexed; older .omni files from
    # earlier recipe versions would shadow or confuse omni's resolver.
    want_ver=$(sed -n 's/^PKGVER=//p' "$HERE/recipes/$match.recipe" | head -1)
    if [[ -n $want_ver && $base != "$match-$want_ver" && $base != "$match" ]]; then
      echo "==> pruning stale version: $(basename "$f")"
      rm -f "$f"
      removed=$((removed + 1))
    fi
  fi
done
index_repo
echo "==> clean-repo: pruned $removed stale package(s), ${#KEEP[@]} recipes in closure"
