#!/bin/bash
# Fence fixture for the build pipeline:
#   - a real recipe builds and packs a real payload
#   - a NO_FETCH stub recipe is refused when requested explicitly
#   - the default build skips stubs (even as a dependency of a real recipe)
#   - clean-repo refuses to prune when the build produced nothing
#   - recipe ordering failures propagate instead of yielding an empty closure
# Runs in temporary WORK/REPO directories; the real work/repo is untouched.
set -euo pipefail
HERE="$(cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

fail() { echo "FENCE FIXTURE FAIL: $*" >&2; exit 1; }

# --- Part A: real recipes from this repo, temp WORK/REPO --------------------
export WORK="$TMP/a/work" REPO="$TMP/a/repo"
mkdir -p "$WORK/sources" "$REPO"
# Seed the scdoc tarball when the host cache already has it (offline-friendly).
for f in "$HERE"/../work/packages/sources/scdoc-*.tar.gz; do
  [[ -f $f ]] && cp -a "$f" "$WORK/sources/"
done

if ! "$HERE/build-packages.sh" scdoc >"$TMP/real.log" 2>&1; then
  cat "$TMP/real.log" >&2
  fail "real recipe scdoc failed to build"
fi
ls "$REPO"/scdoc-*.omni >/dev/null 2>&1 || fail "real recipe scdoc produced no .omni"
tar --zstd -tf "$REPO"/scdoc-*.omni 2>/dev/null >"$TMP/scdoc.list"
grep -qx './usr/bin/scdoc' "$TMP/scdoc.list" \
  || fail "real scdoc package is missing its payload"

if "$HERE/build-packages.sh" 7zip >"$TMP/stub.log" 2>&1; then
  fail "stub recipe 7zip was not refused"
fi
grep -q 'FENCE: refusing to build NO_FETCH stub 7zip' "$TMP/stub.log" \
  || { cat "$TMP/stub.log" >&2; fail "stub refusal did not print the FENCE message"; }

touch "$REPO/keepme-1.0.omni"
if OMNIOS_BUILD_COUNT=0 "$HERE/clean-repo.sh" >"$TMP/prune0.log" 2>&1; then
  fail "clean-repo did not refuse when the build produced no packages"
fi
grep -q 'refusing to prune' "$TMP/prune0.log" \
  || { cat "$TMP/prune0.log" >&2; fail "clean-repo zero-build refusal lacked its FENCE message"; }
[[ -f $REPO/keepme-1.0.omni ]] || fail "clean-repo pruned a package despite zero build count"

if ! "$HERE/clean-repo.sh" >"$TMP/prune.log" 2>&1; then
  cat "$TMP/prune.log" >&2
  fail "normal clean-repo failed with a valid closure"
fi
[[ -f $REPO/keepme-1.0.omni ]] && fail "normal clean-repo kept an unrelated stale package"
ls "$REPO"/scdoc-*.omni >/dev/null 2>&1 || fail "normal clean-repo pruned the freshly built recipe"

# --- Part B: synthetic tree for default-build stub skipping and ordering ----
TREE="$TMP/tree"
mkdir -p "$TREE/packages/recipes" "$TREE/work/packages/sources"
cp "$HERE/build-packages.sh" "$HERE/lib.sh" "$HERE/clean-repo.sh" "$TREE/packages/"
cp "$HERE/recipes/scdoc.recipe" "$TREE/packages/recipes/"
for f in "$WORK"/sources/scdoc-*.tar.gz; do
  [[ -f $f ]] && cp -a "$f" "$TREE/work/packages/sources/"
done
cat >"$TREE/packages/recipes/stubdep.recipe" <<'EOF'
PKGNAME=stubdep
PKGVER=1.0
PKGDESC="fixture stub"
EXPERIMENTAL=1
NO_FETCH=1
build() { :; }
EOF
cat >"$TREE/packages/recipes/realapp.recipe" <<'EOF'
PKGNAME=realapp
PKGVER=1.0
PKGDESC="fixture real recipe depending on a stub"
NO_FETCH=1
DEPENDS="stubdep"
build() {
  install -d "$DESTDIR/usr/share/realapp"
  echo ok > "$DESTDIR/usr/share/realapp/marker"
}
EOF
if ! WORK="$TREE/work/packages" REPO="$TREE/repo" "$TREE/packages/build-packages.sh" >"$TMP/default.log" 2>&1; then
  cat "$TMP/default.log" >&2
  fail "default build failed in the synthetic tree"
fi
grep -q 'skipping NO_FETCH stub stubdep' "$TMP/default.log" \
  || { cat "$TMP/default.log" >&2; fail "default build did not skip the stub dependency"; }
[[ -f $TREE/repo/realapp-1.0.omni ]] || fail "default build did not build realapp"
ls "$TREE/repo"/scdoc-*.omni >/dev/null 2>&1 || fail "default build did not build scdoc"
[[ -e $TREE/repo/stubdep-1.0.omni ]] && fail "default build packed the stub recipe"

cat >"$TREE/packages/recipes/brokendep.recipe" <<'EOF'
PKGNAME=brokendep
PKGVER=1.0
DEPENDS="does-not-exist"
build() { :; }
EOF
if WORK="$TREE/work/packages" REPO="$TREE/repo" "$TREE/packages/build-packages.sh" --list >"$TMP/broken.log" 2>&1; then
  fail "ordering failure did not propagate from --list"
fi
grep -q 'depends on unknown package does-not-exist' "$TMP/broken.log" \
  || { cat "$TMP/broken.log" >&2; fail "ordering failure lost its unknown-package detail"; }
grep -q 'recipe dependency ordering failed' "$TMP/broken.log" \
  || { cat "$TMP/broken.log" >&2; fail "ordering failure did not print the loud abort message"; }
touch "$TREE/repo/sentinel-1.0.omni"
if WORK="$TREE/work/packages" REPO="$TREE/repo" "$TREE/packages/clean-repo.sh" >"$TMP/broken-prune.log" 2>&1; then
  fail "clean-repo ran despite a failed recipe closure"
fi
[[ -f $TREE/repo/sentinel-1.0.omni ]] || fail "clean-repo pruned when the closure failed to resolve"

echo "fence fixture OK: real recipe builds, stub refused, default build skips stubs, clean-repo guarded, ordering fails loudly"
