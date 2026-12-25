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

# Upload exactly what index.txt lists (plus index.txt itself) so the release
# can never serve a package the index does not mention. Each line can be a
# bare filename or filename + SHA256 in either order.
files=("$REPO/index.txt")
declare -A want=([index.txt]=1)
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
for extra in index.txt.sig manifest.json manifest.json.sig omnios-release.pub; do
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

echo "==> uploading ${#files[@]} files from $REPO to $GH_REPO release $TAG"
gh release upload "$TAG" --repo "$GH_REPO" --clobber "${files[@]}"

# Old packages removed from the index stay as release assets unless deleted;
# drop them so the release mirrors the current repo.
while IFS= read -r asset; do
  [[ -n $asset ]] || continue
  if [[ -z ${want[$asset]:-} ]]; then
    echo "==> removing stale asset $asset"
    gh release delete-asset "$TAG" "$asset" --repo "$GH_REPO" --yes
  fi
done < <(gh release view "$TAG" --repo "$GH_REPO" --json assets --jq '.assets[].name' 2>/dev/null || true)

echo "==> update repo URL: https://github.com/$GH_REPO/releases/download/$TAG"
