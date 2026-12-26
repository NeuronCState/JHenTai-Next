#!/usr/bin/env bash
set -euo pipefail

# Headless Instruments CLI profiling helper for JHenTai-Next on macOS.
# Usage:
#   ./scripts/profile_macos.sh [cpu|coreml] [seconds]
# Example:
#   ./scripts/profile_macos.sh cpu 15
#   ./scripts/profile_macos.sh coreml 20

MODE="${1:-cpu}"
SECONDS_LIMIT="${2:-15}"
OUT_DIR="${OUT_DIR:-/tmp}"
STAMP="$(date +%Y%m%d_%H%M%S)"

case "$MODE" in
  cpu)
    TEMPLATE="Time Profiler"
    OUT="$OUT_DIR/jhentai_cpu_${STAMP}.trace"
    ;;
  coreml)
    TEMPLATE="Core ML"
    OUT="$OUT_DIR/jhentai_coreml_${STAMP}.trace"
    ;;
  *)
    echo "Usage: $0 [cpu|coreml] [seconds]" >&2
    exit 1
    ;;
esac

echo "==> Recording '$TEMPLATE' for ${SECONDS_LIMIT}s attached to JHenTai-Next -> $OUT"
xcrun xctrace record \
  --template "$TEMPLATE" \
  --time-limit "${SECONDS_LIMIT}s" \
  --output "$OUT" \
  --attach "JHenTai-Next"

echo "==> Exporting trace table of contents:"
xcrun xctrace export --input "$OUT" --toc
