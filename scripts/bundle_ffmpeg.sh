#!/usr/bin/env bash
set -euo pipefail

# Places a pre-downloaded static ffmpeg binary next to the built Windows/Linux
# Full-edition desktop bundle so AudioPcmDecoder runs zero-setup without
# committing large binaries into git.
#
# Usage:
#   ./scripts/bundle_ffmpeg.sh <ffmpeg-source-path> <build-output-dir>
# Example:
#   ./scripts/bundle_ffmpeg.sh /opt/ffmpeg/ffmpeg build/linux/x64/release/bundle
#   ./scripts/bundle_ffmpeg.sh /opt/ffmpeg/ffmpeg.exe build/windows/x64/runner/Release

if [[ $# -ne 2 ]]; then
  echo "Usage: $0 <ffmpeg-source-path> <build-output-dir>" >&2
  exit 1
fi

SRC="$1"
OUT_DIR="$2"

if [[ ! -f "$SRC" ]]; then
  echo "ERROR: ffmpeg binary not found: $SRC" >&2
  exit 1
fi

mkdir -p "$OUT_DIR/bin"
BASENAME="$(basename "$SRC")"
DEST="$OUT_DIR/bin/$BASENAME"
cp "$SRC" "$DEST"
chmod +x "$DEST" 2>/dev/null || true

echo "Bundled ffmpeg -> $DEST ($(du -h "$DEST" | cut -f1))"
