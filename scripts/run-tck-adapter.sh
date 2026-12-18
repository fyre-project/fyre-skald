#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

export FYRE_TCK_DIR="${FYRE_TCK_DIR:-$ROOT/../fyre-tck}"
if [[ ! -d "$FYRE_TCK_DIR/fixtures" ]]; then
  echo "[tck] ERROR: FYRE_TCK_DIR/fixtures not found at $FYRE_TCK_DIR/fixtures" >&2
  exit 1
fi

LINKER_FLAGS=()
if [[ "$(uname -s)" == "Darwin" ]]; then
  LINKER_FLAGS=(-extra-linker-flags:"-Wl,-rpath,/opt/homebrew/lib -Wl,-rpath,/usr/local/lib")
  export VK_ICD_FILENAMES="${VK_ICD_FILENAMES:-/opt/homebrew/etc/vulkan/icd.d/MoltenVK_icd.json}"
fi

echo "[tck] Running Layer 1 (bridge) unit tests (Debug)..."
odin test packages/bridge \
  -collection:fyre=packages -collection:gui=third_party/skald \
  "${LINKER_FLAGS[@]}" -debug \
  -vet -vet-packages:fyre_bridge -warnings-as-errors

echo "[tck] Running Layer 2 (skald runtime) unit tests (Debug)..."
odin test packages/skald \
  -collection:fyre=packages -collection:gui=third_party/skald \
  "${LINKER_FLAGS[@]}" -debug \
  -vet -vet-packages:fyre_bridge,fyre_skald -warnings-as-errors

echo "[tck] Running fyre-tck binary wire, store, VSS, security, capabilities, and interactive UI audit tests..."
odin test tests \
  -collection:fyre=packages -collection:gui=third_party/skald \
  "${LINKER_FLAGS[@]}" -debug \
  -vet -vet-packages:fyre_bridge,fyre_skald,fyre_location,fyre_motion,fyre_notifications,fyre_showcase,fyre_tests \
  -warnings-as-errors

echo "[tck] PASS: All fyre-skald TCK conformance checks succeeded."
