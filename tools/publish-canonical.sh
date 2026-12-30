#!/bin/bash
# Publish canonical converted repo. See docs/LIVE-FIXES-2026-12-29.md sec.7
set -euo pipefail
HERE=$(cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$HERE")
SRC_OPT=${SRC_OPT:-/opt/omnios/repo}
DEST=${DEST:-$ROOT/work/canonical-repo}
KEY=${KEY:-$ROOT/work/keys/omnios-release.pem}
mkdir -p "$DEST"
for d in "$HOME/Downloads" "$SRC_OPT" "$ROOT/work/repo"; do
  [[ -d $d ]] || continue
  for f in "$d"/*.omni; do
    [[ -f $f ]] || continue
    cp -f "$f" "$DEST/" 2>/dev/null || true
  done
done
( cd "$DEST" && ls *.omni 2>/dev/null | sort > index.txt )
echo "canonical staged: $(ls "$DEST"/*.omni 2>/dev/null | wc -l) packages in $DEST"
[[ ${1:-} == --stage ]] && exit 0
[[ -s $KEY ]] || { echo "missing signing key: $KEY (restore from backup)" >&2; exit 1; }
command -v gh >/dev/null || { echo "missing gh; run: gh auth login" >&2; exit 1; }
REPO=$DEST python3 "$ROOT/tools/make-release-manifest.py" --repo "$DEST" --key "$KEY"
REPO=$DEST "$ROOT/tools/publish-repo.sh"
echo "published. Fresh installs cfg: https://github.com/ArchMagikXIII/OmniOS/releases/download/repo"