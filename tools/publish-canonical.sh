#!/bin/bash
# Publish canonical converted repo. See docs/LIVE-FIXES-2026-12-29.md sec.7/sec.10.
# --stage: restage only. --check: audit live vs canonical/recipes.
set -euo pipefail
HERE=$(cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$HERE")
SRC_OPT=${SRC_OPT:-/opt/omnios/repo}
DEST=${DEST:-$ROOT/work/canonical-repo}
KEY=${KEY:-$ROOT/work/keys/omnios-release.pem}
mkdir -p "$DEST"
# NOTE: $HOME/Downloads and /tmp staging dirs are deliberately NOT
# harvested (2026-12-30 audit): stray/downloads copies reintroduce
# superseded duplicate-pkgname artifacts and can overwrite rebuilt
# canonical packages. Harvest only durable caches + /opt repo.
for d in "$SRC_OPT" "$ROOT/work/repo" "$HOME/.cache/omnipkg/arch-downloads" "$HOME/.cache/omnipkg/omnios-deps"; do
  [[ -d $d ]] || continue
  for f in "$d"/*.omni; do
    [[ -f $f && -s $f ]] || { [[ -f $f ]] && echo "WARN: skipping empty artifact $f" >&2; continue; }
    # Superseded source builds: sway 1.10.1 (no Xwayland) and libdisplay-info
    # 0.2.0 (.so.2 only) must never re-enter canonical alongside the pinned
    # converted artifacts (sway 1:1.12-4.1, libdisplay-info 0.4.0-1.1) --
    # duplicate pkgname breaks make-release-manifest signing. See sec.13.
    case "$(basename "$f")" in sway-1.10.1.omni|libdisplay-info-0.2.0.omni) continue;; esac
    cp -f "$f" "$DEST/" 2>/dev/null && chmod 644 "$DEST/$(basename "$f")" 2>/dev/null || true
  done
done
# Root-owned converted artifacts (0600) in /root cache + /tmp fixes:
if command -v pkexec >/dev/null && [ -d /root/.cache/omnipkg/arch-downloads ]; then
  pkexec sh -c "cp -f /root/.cache/omnipkg/arch-downloads/*.omni /root/.cache/omnipkg/omnios-deps/*.omni '$DEST'/ 2>/dev/null; chmod 644 '$DEST'/*.omni 2>/dev/null; true" || true
fi
for f in /tmp/opencode/xwout/*.omni; do
  [ -f "$f" ] && cp -f "$f" "$DEST/" 2>/dev/null && chmod 644 "$DEST/$(basename "$f")" 2>/dev/null || true
done
# Repacked sway (guarded setcap) must win over the raw Arch conversion:
[ -f /tmp/opencode/sway-1.12-fixed.omni ] && cp -f /tmp/opencode/sway-1.12-fixed.omni "$DEST/sway-1_1.12-4.1.omni" 2>/dev/null && chmod 644 "$DEST/sway-1_1.12-4.1.omni" 2>/dev/null || true
# Guarded-setcap gstreamer repack must win over the raw Arch conversion:
[ -f /tmp/opencode/gstreamer-fixed.omni ] && cp -f /tmp/opencode/gstreamer-fixed.omni "$DEST/gstreamer-1.28.10-3.omni" 2>/dev/null || true
# Repacked kitty (bin symlink fix) must win over raw conversion:
[ -f /tmp/opencode/kitty-0.39.1-fixed.omni ] && cp -f /tmp/opencode/kitty-0.39.1-fixed.omni "$DEST/kitty-0.39.1.omni" 2>/dev/null && chmod 644 "$DEST/kitty-0.39.1.omni" 2>/dev/null || true
rm -f "$DEST/sway-1.10.1.omni" "$DEST/libdisplay-info-0.2.0.omni"
( cd "$DEST" && ls *.omni 2>/dev/null | sort > index.txt )
echo "canonical staged: $(ls "$DEST"/*.omni 2>/dev/null | wc -l) packages in $DEST"
# Soname shims + base stamps rebuilt in an audit (sec.10); stage if present:
pkexec sh -c 'chmod 644 /tmp/opencode/sonashims/*.omni 2>/dev/null; true' >/dev/null 2>&1 || true
for f in /tmp/opencode/sonashims/*soname*.omni /tmp/opencode/sonashims/*-base.omni; do
  [ -f "$f" ] && cp -f "$f" "$DEST/" 2>/dev/null && chmod 644 "$DEST/$(basename "$f")" 2>/dev/null || true
done
( cd "$DEST" && ls *.omni 2>/dev/null | sort > index.txt )
[[ ${1:-} == --stage ]] && { echo "canonical staged: $(ls "$DEST"/*.omni 2>/dev/null | wc -l) packages in $DEST"; exit 0; }
[[ ${1:-} == --check ]] && { python3 "$ROOT/tools/audit-system-vs-repo.py"; exit $?; }
# Integrity gate: refuse empty files and duplicate pkgname versions
# (a duplicate pkgname breaks make-release-manifest signing downstream;
# catch it here with the file names before anything is signed/uploaded).
for f in "$DEST"/*.omni; do
  [[ -s $f ]] || { echo "FENCE: refusing to publish empty artifact: $f" >&2; exit 1; }
done
_dup=$(ls "$DEST"/*.omni 2>/dev/null | sed -E 's/-([0-9][^-]*)\.omni$//' | sort | uniq -d)
if [[ -n $_dup ]]; then
  echo "FENCE: duplicate package names in canonical staging:" >&2
  for d in $_dup; do ls "$DEST/$d"-*.omni; done >&2
  echo "Dedupe by live/canonical version, then re-run." >&2
  exit 1
fi
[[ -s $KEY ]] || { echo "missing signing key: $KEY (restore from backup)" >&2; exit 1; }
command -v gh >/dev/null || { echo "missing gh; run: gh auth login" >&2; exit 1; }
REPO=$DEST python3 "$ROOT/tools/make-release-manifest.py" --repo "$DEST" --key "$KEY"
REPO=$DEST "$ROOT/tools/publish-repo.sh"
echo "published. Fresh installs cfg: https://github.com/ArchMagikXIII/OmniOS/releases/download/repo"