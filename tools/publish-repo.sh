#!/bin/bash
# Publish work/repo (signed index.txt, every .omni listed in it, the signed
# generation-upgrade manifest and release public key) as assets of a GitHub
# release, so installed OmniOS systems can run `omni update` and
# `omni upgrade` from it. The release tag is fixed ("repo"); installers write
#   https://github.com/ArchMagikXIII/OmniOS/releases/download/repo
# into /etc/omni/repos.conf.
#
#   ./tools/publish-repo.sh
#
# Needs the GitHub CLI (`gh`) logged in once: gh auth login
# Run `make release-manifest` first so index.txt.sig, manifest.json,
# manifest.json.sig and omnios-release.pub match the current packages.
set -euo pipefail
HERE="$(cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
REPO=${REPO:-"$ROOT/work/repo"}
GH_REPO=${GH_REPO:-ArchMagikXIII/OmniOS}
TAG=${TAG:-repo}

command -v gh >/dev/null || {
  echo "missing gh (GitHub CLI); install it and run: gh auth login" >&2
  exit 1
}
gh auth status >/dev/null 2>&1 || {
  echo "gh is not logged in; run: gh auth login" >&2
  exit 1
}
[[ -s $REPO/index.txt ]] || {
  echo "missing $REPO/index.txt; build packages first (make dogfood)" >&2
  exit 1
}

# Upload exactly what index.txt lists so the release can never serve a
# package the index does not mention. Each line can be a bare filename or
# filename + SHA256 in either order.
#
# Upload order is deliberate (the fixed "repo" tag is mutable): .omni
# payloads first, then the public key and signatures, then index.txt, and
# manifest.json (the generation-upgrade trigger) LAST, so a client can
# never observe a manifest pointing at packages that have not landed yet.
# Old release assets are intentionally kept: previous-generation packages
# must stay downloadable for rollback and for systems still on that
# generation. Prune assets by hand only after every supported generation
# has moved past them.
files=()
declare -A want=()
while IFS= read -r line; do
  line=${line%$'\r'}
  [[ -n $line ]] || continue
  name=""
  read -r -a parts <<<"$line"
  for token in "${parts[@]}"; do
    if [[ $token == *.omni ]]; then name=$token; break; fi
  done
  [[ -n $name ]] || {
    echo "invalid repo index line: $line" >&2
    exit 1
  }
  [[ -f $REPO/$name ]] || {
    echo "repo index lists missing file: $name" >&2
    exit 1
  }
  files+=("$REPO/$name")
  want["$name"]=1
done < "$REPO/index.txt"

# Signed updates and generation upgrades need these files and the public key.
# Order: pubkey + index signature, then index, then manifest + signature last.
for extra in omnios-release.pub index.txt.sig; do
  [[ -f $REPO/$extra ]] || {
    echo "missing $REPO/$extra; run: make release-manifest" >&2
    exit 1
  }
  files+=("$REPO/$extra")
  want["$extra"]=1
done
files+=("$REPO/index.txt")
want["index.txt"]=1
for extra in manifest.json manifest.json.sig; do
  [[ -f $REPO/$extra ]] || {
    echo "missing $REPO/$extra; run: make release-manifest" >&2
    exit 1
  }
  files+=("$REPO/$extra")
  want["$extra"]=1
done
if [[ $REPO/manifest.json -ot $REPO/index.txt ]]; then
  echo "$REPO/manifest.json is older than index.txt; run: make release-manifest" >&2
  exit 1
fi

# Fail before upload if signatures, package hashes, the OmniPM pin or the
# recorded commit do not match the current repo and git HEAD.
python3 "$ROOT/tools/make-release-manifest.py" --check --repo "$REPO"

if ! gh release view "$TAG" --repo "$GH_REPO" >/dev/null 2>&1; then
  echo "==> creating release $TAG in $GH_REPO"
  gh release create "$TAG" --repo "$GH_REPO" \
    --title "OmniOS package repo" \
    --notes "Rolling .omni package repo for 'omni update' and signed 'omni upgrade'. Managed by tools/publish-repo.sh." \
    --latest=false
fi

echo "==> uploading ${#files[@]} files from $REPO to $GH_REPO release $TAG (manifest last)"
gh release upload "$TAG" --repo "$GH_REPO" --clobber "${files[@]}"

# NOTE: assets from previous generations are deliberately NOT deleted.
# Rollback and stragglers on older generations still need them; the signed
# index/manifest-chain checks in omni refuse stale generations regardless
# of what assets remain. Delete old assets manually once no supported
# generation can reference them.

echo "==> update repo URL: https://github.com/$GH_REPO/releases/download/$TAG"
