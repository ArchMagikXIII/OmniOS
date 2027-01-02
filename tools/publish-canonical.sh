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
for d in "$SRC_OPT" "$ROOT/work/repo" "$HOME/.cache/omnipkg/arch-downloads" "$HOME/.cache/omnipkg/omnios-deps" "$HOME/.cache/omnipkg/repo-harvest"; do
  [[ -d $d ]] || continue
  for f in "$d"/*.omni; do
    [[ -f $f && -s $f ]] || { [[ -f $f ]] && echo "WARN: skipping empty artifact $f" >&2; continue; }
    # Superseded source builds: sway 1.10.1 (no Xwayland) and libdisplay-info
    # 0.2.0 (.so.2 only) must never re-enter canonical alongside the pinned
    # converted artifacts (sway 1:1.12-4.1, libdisplay-info 0.4.0-1.1) --
    # duplicate pkgname breaks make-release-manifest signing. See sec.13.
    case "$(basename "$f")" in sway-1.10.1.omni|libdisplay-info-0.2.0.omni) continue;; esac
    # Auto-harvested conversions (OmniPM repo_harvest) never overwrite
    # an existing canonical payload: same filename with different bytes
    # is a conflict for manual review, not a silent replace.
    if [[ "$d" == *"repo-harvest"* && -e "$DEST/$(basename "$f")" ]] && ! cmp -s "$f" "$DEST/$(basename "$f")"; then
      echo "FENCE: harvested $(basename "$f") differs from canonical copy; keeping canonical, review manually" >&2; continue;
    fi
    cp -f "$f" "$DEST/" 2>/dev/null && chmod 644 "$DEST/$(basename "$f")" 2>/dev/null || true
  done
done
# No /tmp harvest: staging dirs under /tmp are ephemeral and last-writer
# wins there (2026-12-30b). Repacked fixes (sway/kitty/gstreamer) are
# already canonical DEST artifacts - restaging must not overwrite them;
# copy a fixed rebuild in by hand if one is ever produced.
# Root-owned converted artifacts (0600) in /root cache:
if command -v pkexec >/dev/null && [ -d /root/.cache/omnipkg/arch-downloads ]; then
  pkexec sh -c "cp -f /root/.cache/omnipkg/arch-downloads/*.omni /root/.cache/omnipkg/omnios-deps/*.omni '$DEST'/ 2>/dev/null; chmod 644 '$DEST'/*.omni 2>/dev/null; true" || true
fi
rm -f "$DEST/sway-1.10.1.omni" "$DEST/libdisplay-info-0.2.0.omni"
( cd "$DEST" && ls *.omni 2>/dev/null | sort > index.txt )
echo "canonical staged: $(ls "$DEST"/*.omni 2>/dev/null | wc -l) packages in $DEST"
# Soname shims/base stamps are canonical DEST artifacts (sec.10); not re-harvested from /tmp.
( cd "$DEST" && ls *.omni 2>/dev/null | sort > index.txt )
# Integrity gate (runs on EVERY path including --stage/--check):
# refuse zero-byte files, empty-payload .omni (a non-empty tar whose
# only member is .PKGINFO - passes -s but ships nothing), and duplicate
# pkgnames by .PKGINFO pkgname (filename parsing is unreliable:
# kernel-cachyos-7.3.9-1 has dashes in both name and version).
integrity_gate() {
  local f n dup
  for f in "$DEST"/*.omni; do
    [[ -f $f ]] || continue
    [[ -s $f ]] || { echo "FENCE: refusing empty artifact: $f" >&2; return 1; }
    # .PKGINFO member name varies (./.PKGINFO vs .PKGINFO) by origin.
    n=$(tar --zstd -xOf "$f" ./.PKGINFO .PKGINFO 2>/dev/null | sed -n 's/^pkgname=//p' | head -1)
    [[ -n $n ]] || { echo "FENCE: artifact lacks .PKGINFO pkgname: $f" >&2; return 1; }
    # Empty-payload refusal, with a metadata-only allowlist: meta-*
    # dependency packages, ca-certificates (scriptlet-only payload by
    # design) and converted compatibility shims legitimately ship no
    # files. Keep this list explicit - everything else must carry a
    # real payload.
    case "$n" in
      meta-*|ca-certificates|*session-manager*|*soname*|*-base) : ;;  # allowlisted metadata-only
      *)
        if ! tar --zstd -tf "$f" 2>/dev/null | grep -qvE '^\./?\.?PKGINFO$|^\./?\.?INSTALL$|^\./$'; then
          echo "FENCE: refusing empty-payload artifact (metadata only): $f" >&2
          return 1
        fi ;;
    esac
    echo "$n $f"
  done | sort | awk '{ c[$1]++; files[$1]=files[$1]"\n  "$2 } END { bad=0; for (k in c) if (c[k]>1) { print "FENCE: duplicate pkgname " k ":" files[k] > "/dev/stderr"; bad=1 } exit bad }'
}
integrity_gate || { echo "Dedupe/fix canonical staging, then re-run." >&2; exit 1; }
[[ ${1:-} == --stage ]] && { echo "canonical staged: $(ls "$DEST"/*.omni 2>/dev/null | wc -l) packages in $DEST"; exit 0; }
[[ ${1:-} == --check ]] && { python3 "$ROOT/tools/audit-system-vs-repo.py"; exit $?; }
[[ -s $KEY ]] || { echo "missing signing key: $KEY (restore from backup)" >&2; exit 1; }
command -v gh >/dev/null || { echo "missing gh; run: gh auth login" >&2; exit 1; }
REPO=$DEST python3 "$ROOT/tools/make-release-manifest.py" --repo "$DEST" --key "$KEY"
REPO=$DEST "$ROOT/tools/publish-repo.sh"
echo "published. Fresh installs cfg: https://github.com/ArchMagikXIII/OmniOS/releases/download/repo"