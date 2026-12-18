#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
mkdir -p build

LINKER_FLAGS=()
if [[ "$(uname -s)" == "Darwin" ]]; then
  LINKER_FLAGS=(-extra-linker-flags:"-Wl,-rpath,/opt/homebrew/lib -Wl,-rpath,/usr/local/lib")
  export VK_ICD_FILENAMES="${VK_ICD_FILENAMES:-/opt/homebrew/etc/vulkan/icd.d/MoltenVK_icd.json}"
fi

echo "=== 1. Release (-o:speed) Builds (Zero Warnings) ==="
odin build cmd/showcase \
  -out:build/fyre-skald-showcase-release \
  -collection:fyre=packages -collection:gui=third_party/skald \
  "${LINKER_FLAGS[@]}" -o:speed \
  -vet -vet-packages:fyre_bridge,fyre_skald,fyre_showcase,main \
  -warnings-as-errors

odin build examples/fyre_starter \
  -out:build/fyre-skald-starter-release \
  -collection:fyre=packages -collection:gui=third_party/skald \
  "${LINKER_FLAGS[@]}" -o:speed \
  -vet -vet-packages:fyre_bridge,fyre_skald,main \
  -warnings-as-errors

echo "=== 2. Release 16-Route --check & Starter --check ==="
./build/fyre-skald-showcase-release --check
./build/fyre-skald-starter-release --check

echo "=== 3. Release Performance Benchmark ==="
./build/fyre-skald-showcase-release --bench

echo "=== 4. Release Tests (No Memory Leaks, Debug-Only Code Stripped) ==="
odin test packages/bridge -collection:fyre=packages -collection:gui=third_party/skald "${LINKER_FLAGS[@]}" -o:speed
odin test packages/skald  -collection:fyre=packages -collection:gui=third_party/skald "${LINKER_FLAGS[@]}" -o:speed

echo "=== 5. Layer-3 Privacy Isolation Audit (SPEC.md §3.3 & §8.1) ==="
if grep -rnE 'fyre:(location|motion|notifications)' packages/bridge packages/skald packages/showcase cmd/showcase examples/fyre_starter; then
  echo "[audit] FAIL: Default Layer 1/2/4 targets import an opt-in Layer-3 privacy module!" >&2
  exit 1
fi
echo "[audit] PASS: Zero Layer-3 privacy imports in Layer 1, Layer 2, Showcase, or Starter."

if [[ "$(uname -s)" == "Darwin" ]]; then
  for bin in build/fyre-skald-showcase-release build/fyre-skald-starter-release; do
    if otool -L "$bin" | grep -iE '(CoreLocation|CoreMotion|UserNotifications)'; then
      echo "[audit] FAIL: $bin links a restricted OS privacy framework!" >&2
      exit 1
    fi
  done
  echo "[audit] PASS: otool -L confirms zero CoreLocation/CoreMotion/UserNotifications linkage."
fi

echo "=== 6. Release DevTools / MCP Symbol Strip Audit (SPEC.md §11.3–§11.4) ==="
for bin in build/fyre-skald-showcase-release build/fyre-skald-starter-release; do
  if nm -gU "$bin" 2>/dev/null | grep -iE '(devtools_server|devtools_guard|DevTools_Security_Guard|inspector_handle_toggle|inspector_render)'; then
    echo "[audit] FAIL: Release binary $bin leaked Debug-only DevTools/MCP symbols!" >&2
    exit 1
  fi
done
echo "[audit] PASS: nm confirms zero DevTools/MCP or debug inspector symbols in Release binaries."

echo "=== ALL RELEASE GATES PASSED ==="
