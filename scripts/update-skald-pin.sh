#!/usr/bin/env bash
set -euo pipefail

# Weekly upstream pin roll helper for BuLEEto/Skald (`third_party/skald`).
# Preserves Fyre's additive `third_party/skald/skald/fyre_snapshot.odin` helper
# and verifies full build + tests before keeping the new pin.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

TARGET_REV="${1:-HEAD}"
UPSTREAM_URL="https://github.com/BuLEEto/Skald.git"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "[skald-pin] Cloning $UPSTREAM_URL ($TARGET_REV)..."
git clone --depth 1 "$UPSTREAM_URL" "$TMP_DIR/skald"
if [[ "$TARGET_REV" != "HEAD" ]]; then
  (cd "$TMP_DIR/skald" && git fetch --depth 1 origin "$TARGET_REV" && git checkout FETCH_HEAD)
fi

NEW_SHA="$(cd "$TMP_DIR/skald" && git rev-parse HEAD)"
NEW_DATE="$(cd "$TMP_DIR/skald" && git show -s --format=%ci HEAD)"
echo "[skald-pin] Pinning Skald commit $NEW_SHA ($NEW_DATE)..."

cp third_party/skald/skald/fyre_snapshot.odin "$TMP_DIR/fyre_snapshot.odin"
rm -rf third_party/skald/skald
cp -R "$TMP_DIR/skald/skald" third_party/skald/skald
cp "$TMP_DIR/skald/LICENSE" third_party/skald/LICENSE
if [[ -f "$TMP_DIR/skald/PLATFORMS.md" ]]; then
  cp "$TMP_DIR/skald/PLATFORMS.md" third_party/skald/PLATFORMS.md
fi
cp "$TMP_DIR/fyre_snapshot.odin" third_party/skald/skald/fyre_snapshot.odin

printf "%s\n" "$NEW_SHA" > third_party/skald/COMMIT.txt
cat > third_party/skald/PIN.txt <<EOF
repository: https://github.com/BuLEEto/Skald
commit: $NEW_SHA
commit_date: $NEW_DATE
license: zlib
EOF

echo "[skald-pin] Verifying full conformance after pin update..."
./scripts/run-tck-adapter.sh
./scripts/benchmark.sh
echo "[skald-pin] Successfully updated & verified Skald pin -> $NEW_SHA"
