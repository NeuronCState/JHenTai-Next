#!/usr/bin/env bash
set -euo pipefail

# Downloads and verifies the official mihomo binary (same version & SHA-256 as
# lib/src/service/proxy_core/mihomo_runtime_store.dart) into <dest_dir> for
# Full desktop packages. Lite packages intentionally skip this script.

if [[ $# -ne 3 ]]; then
  echo "Usage: $0 <macos|windows|linux> <arm64|x64> <dest_dir>" >&2
  exit 2
fi

OS="$1"
ARCH="$2"
DEST_DIR="$3"
VERSION="v1.19.36"

case "${OS}-${ARCH}" in
  macos-arm64)
    FILE="mihomo-darwin-arm64-${VERSION}.gz"
    SHA256="49ef7ee8877093f645c1c3b233af7846411591fca2c02c95e9626ae558536acb"
    OUT_NAME="mihomo"
    ;;
  macos-x64)
    FILE="mihomo-darwin-amd64-compatible-${VERSION}.gz"
    SHA256="36cd7990fe964a73fc17d0cfa7faf95e29e2d4cdfbd7c810bdb395f3e34c3f63"
    OUT_NAME="mihomo"
    ;;
  linux-arm64)
    FILE="mihomo-linux-arm64-${VERSION}.gz"
    SHA256="8ded8c0519e8c10cecdc0e41f1317e798c47947f7337c91a562600ab3ce60925"
    OUT_NAME="mihomo"
    ;;
  linux-x64)
    FILE="mihomo-linux-amd64-compatible-${VERSION}.gz"
    SHA256="fd5dffb1d8b3a9428fc63b42dc31c7620165cb46a76e0fe313eb1d41ef4d0f69"
    OUT_NAME="mihomo"
    ;;
  windows-arm64)
    FILE="mihomo-windows-arm64-${VERSION}.zip"
    SHA256="814bfafc43d5d5ddc51b7cf9d8c97f8a083a84b8ba9aab1a002d6ca4a69a96ed"
    OUT_NAME="mihomo.exe"
    ;;
  windows-x64)
    FILE="mihomo-windows-amd64-compatible-${VERSION}.zip"
    SHA256="db4f54de11ebc2e8dcfeb1fe5bee722a4cdcafe66c5f79fc652a55ad98911609"
    OUT_NAME="mihomo.exe"
    ;;
  *)
    echo "Unsupported target: ${OS}-${ARCH}" >&2
    exit 1
    ;;
esac

mkdir -p "$DEST_DIR"

# The GPL asks for its text and a way to the source next to the binary.
cp "$(dirname "$0")/licenses/mihomo-LICENSE.txt" "${DEST_DIR}/mihomo-LICENSE.txt"
cat > "${DEST_DIR}/mihomo-SOURCE.txt" <<EOF
This package contains an unmodified copy of mihomo ${VERSION}, a separate
program that JHenTai-Next starts on demand. It is licensed under the GNU
General Public License v3.0, see mihomo-LICENSE.txt.

Source code: https://github.com/MetaCubeX/mihomo/tree/${VERSION}
Archive:     https://github.com/MetaCubeX/mihomo/archive/refs/tags/${VERSION}.tar.gz
EOF

OUT_PATH="${DEST_DIR}/${OUT_NAME}"
if [[ -f "$OUT_PATH" ]]; then
  echo "==> [mihomo] already present at ${OUT_PATH}"
  exit 0
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
ARCHIVE="${TMP_DIR}/${FILE}"
URL="https://github.com/MetaCubeX/mihomo/releases/download/${VERSION}/${FILE}"

echo "==> [mihomo] downloading ${URL}"
curl -fL --retry 3 -o "$ARCHIVE" "$URL"

if command -v sha256sum >/dev/null 2>&1; then
  ACTUAL="$(sha256sum "$ARCHIVE" | awk '{print $1}')"
else
  ACTUAL="$(shasum -a 256 "$ARCHIVE" | awk '{print $1}')"
fi

if [[ "$ACTUAL" != "$SHA256" ]]; then
  echo "SHA-256 mismatch for ${FILE}: expected ${SHA256}, got ${ACTUAL}" >&2
  exit 1
fi

if [[ "$FILE" == *.zip ]]; then
  mkdir -p "${TMP_DIR}/unpack"
  if command -v unzip >/dev/null 2>&1; then
    unzip -q "$ARCHIVE" -d "${TMP_DIR}/unpack"
  elif command -v 7z >/dev/null 2>&1; then
    ARCHIVE_WIN="$(cygpath -w "$ARCHIVE" 2>/dev/null || printf '%s' "$ARCHIVE")"
    UNPACK_WIN="$(cygpath -w "${TMP_DIR}/unpack" 2>/dev/null || printf '%s' "${TMP_DIR}/unpack")"
    7z x -y -bd "-o${UNPACK_WIN}" "$ARCHIVE_WIN" >/dev/null
  elif command -v pwsh >/dev/null 2>&1; then
    ARCHIVE_WIN="$(cygpath -w "$ARCHIVE" 2>/dev/null || printf '%s' "$ARCHIVE")"
    UNPACK_WIN="$(cygpath -w "${TMP_DIR}/unpack" 2>/dev/null || printf '%s' "${TMP_DIR}/unpack")"
    pwsh -NoProfile -NonInteractive -Command "Expand-Archive -LiteralPath '${ARCHIVE_WIN}' -DestinationPath '${UNPACK_WIN}' -Force"
  elif command -v python3 >/dev/null 2>&1; then
    python3 -m zipfile -e "$ARCHIVE" "${TMP_DIR}/unpack"
  elif command -v tar >/dev/null 2>&1; then
    tar -xf "$ARCHIVE" -C "${TMP_DIR}/unpack"
  else
    echo "No zip extraction tool (unzip, 7z, pwsh, python3, tar) found" >&2
    exit 1
  fi
  FOUND="$(find "${TMP_DIR}/unpack" -type f -iname '*.exe' | head -n 1)"
  if [[ -z "$FOUND" ]]; then
    echo "No .exe found inside ${FILE}" >&2
    exit 1
  fi
  cp "$FOUND" "$OUT_PATH"
else
  gzip -dc "$ARCHIVE" > "$OUT_PATH"
  chmod 755 "$OUT_PATH"
fi

echo "==> [mihomo] installed ${OUT_PATH}"
