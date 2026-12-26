#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 2 ]]; then
  echo "Usage: $0 <artifact-path> <max-mb>" >&2
  exit 1
fi

ARTIFACT="$1"
MAX_MB="$2"

if [[ ! -e "$ARTIFACT" ]]; then
  echo "ERROR: Artifact not found: $ARTIFACT" >&2
  exit 1
fi

if ! [[ "$MAX_MB" =~ ^[0-9]+$ ]]; then
  echo "ERROR: max-mb must be a positive integer, got: $MAX_MB" >&2
  exit 1
fi

ACTUAL_MB="$(du -sm "$ARTIFACT" | awk '{print $1}')"
echo "==> Bundle size check: $ARTIFACT = ${ACTUAL_MB} MB (budget <= ${MAX_MB} MB)"

if [[ -d "$ARTIFACT" ]]; then
  du -sh "$ARTIFACT"/* 2>/dev/null | sort -hr | head -n 10 || true
fi

if (( ACTUAL_MB > MAX_MB )); then
  echo "ERROR: Bundle size ${ACTUAL_MB} MB exceeds budget ${MAX_MB} MB" >&2
  exit 1
fi

echo "==> Bundle size OK (${ACTUAL_MB} MB <= ${MAX_MB} MB)"
