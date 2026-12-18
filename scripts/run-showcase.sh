#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

ACTION="run"
if [[ $# -gt 0 ]]; then
  case "$1" in
    run|build|check|bench|test)
      ACTION="$1"
      shift
      ;;
  esac
fi

MODE="debug"
ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --release)
      MODE="release"
      shift
      ;;
    *)
      ARGS+=("$1")
      shift
      ;;
  esac
done

if [[ "$ACTION" == "test" ]]; then
  exec "$ROOT/scripts/run-tck-adapter.sh"
fi

mkdir -p build

LINKER_FLAGS=()
if [[ "$(uname -s)" == "Darwin" ]]; then
  LINKER_FLAGS=(-extra-linker-flags:"-Wl,-rpath,/opt/homebrew/lib -Wl,-rpath,/usr/local/lib")
  export VK_ICD_FILENAMES="${VK_ICD_FILENAMES:-/opt/homebrew/etc/vulkan/icd.d/MoltenVK_icd.json}"
fi

if [[ "$MODE" == "release" ]]; then
  BIN="build/fyre-skald-showcase-release"
  echo "[run-showcase] Building Release (-o:speed)..."
  odin build cmd/showcase \
    -out:"$BIN" \
    -collection:fyre=packages \
    -collection:gui=third_party/skald \
    "${LINKER_FLAGS[@]}" \
    -o:speed \
    -vet -vet-packages:fyre_bridge,fyre_skald,fyre_showcase,main \
    -warnings-as-errors
else
  BIN="build/fyre-skald-showcase"
  echo "[run-showcase] Building Debug..."
  odin build cmd/showcase \
    -out:"$BIN" \
    -collection:fyre=packages \
    -collection:gui=third_party/skald \
    "${LINKER_FLAGS[@]}" \
    -debug \
    -vet -vet-packages:fyre_bridge,fyre_skald,fyre_showcase,main \
    -warnings-as-errors
fi

case "$ACTION" in
  build)
    echo "[run-showcase] Built $ROOT/$BIN"
    ;;
  check)
    exec "$ROOT/$BIN" --check "${ARGS[@]}"
    ;;
  bench)
    exec "$ROOT/$BIN" --bench "${ARGS[@]}"
    ;;
  run)
    exec "$ROOT/$BIN" "${ARGS[@]}"
    ;;
esac
