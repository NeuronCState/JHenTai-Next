#!/usr/bin/env bash
set -euo pipefail

# Bundles official prebuilt GPU C++ runtime binaries & shared libraries
# (ggml-org/llama.cpp b9637 + 0xShug0/audio.cpp v0.9.9) into a Full desktop
# package directory under <dest_dir>/runtime/{llama,audiocpp,cuda}.
#
# Usage:
#   scripts/bundle_gpu_runtimes.sh <platform> <arch> <backend> <dest_dir>
#
# Examples:
#   scripts/bundle_gpu_runtimes.sh macos   arm64 metal    build/.../Contents/Resources
#   scripts/bundle_gpu_runtimes.sh windows x64   cuda     build/windows/JHenTai-Next_...
#   scripts/bundle_gpu_runtimes.sh windows x64   rocm     build/windows/JHenTai-Next_...
#   scripts/bundle_gpu_runtimes.sh windows x64   openvino build/windows/JHenTai-Next_...
#   scripts/bundle_gpu_runtimes.sh windows x64   vulkan   build/windows/JHenTai-Next_...
#   scripts/bundle_gpu_runtimes.sh linux   x64   cuda     build/linux/.../opt/jhentai
#   scripts/bundle_gpu_runtimes.sh linux   x64   rocm     build/linux/.../opt/jhentai
#   scripts/bundle_gpu_runtimes.sh linux   x64   openvino build/linux/.../opt/jhentai
#   scripts/bundle_gpu_runtimes.sh linux   x64   vulkan   build/linux/.../opt/jhentai
#   scripts/bundle_gpu_runtimes.sh linux   arm64 default  build/linux/.../opt/jhentai

if [[ $# -ne 4 ]]; then
  echo "Usage: $0 <platform> <arch> <backend> <dest_dir>" >&2
  exit 1
fi

PLATFORM="$1"
ARCH="$2"
BACKEND="$3"
DEST_DIR="$4"

LLAMA_VER="b9637"
AUDIO_VER="v0.9.9"
LLAMA_BASE="https://github.com/ggml-org/llama.cpp/releases/download/${LLAMA_VER}"
AUDIO_BASE="https://github.com/0xShug0/audio.cpp/releases/download/${AUDIO_VER}"

LLAMA_URL=""
AUDIO_URL=""
CUDART_URL=""

case "${PLATFORM}-${ARCH}-${BACKEND}" in
  macos-arm64-metal)
    LLAMA_URL="${LLAMA_BASE}/llama-${LLAMA_VER}-bin-macos-arm64.tar.gz"
    AUDIO_URL="${AUDIO_BASE}/audio-${AUDIO_VER}-bin-macos-arm64-metal.tar.gz"
    ;;
  windows-x64-cuda)
    LLAMA_URL="${LLAMA_BASE}/llama-${LLAMA_VER}-bin-win-cuda-12.4-x64.zip"
    CUDART_URL="${LLAMA_BASE}/cudart-llama-bin-win-cuda-12.4-x64.zip"
    AUDIO_URL="${AUDIO_BASE}/audio-${AUDIO_VER}-bin-windows-x64-cuda12.4.zip"
    ;;
  windows-x64-rocm)
    LLAMA_URL="${LLAMA_BASE}/llama-${LLAMA_VER}-bin-win-hip-radeon-x64.zip"
    AUDIO_URL="${AUDIO_BASE}/audio-${AUDIO_VER}-bin-windows-x64-rocm10.0.0-rocblas-test.zip"
    ;;
  windows-x64-openvino)
    LLAMA_URL="${LLAMA_BASE}/llama-${LLAMA_VER}-bin-win-sycl-x64.zip"
    AUDIO_URL="${AUDIO_BASE}/audio-${AUDIO_VER}-bin-windows-x64-vulkan-portable.zip"
    ;;
  windows-x64-vulkan)
    LLAMA_URL="${LLAMA_BASE}/llama-${LLAMA_VER}-bin-win-vulkan-x64.zip"
    AUDIO_URL="${AUDIO_BASE}/audio-${AUDIO_VER}-bin-windows-x64-vulkan-portable.zip"
    ;;
  linux-x64-cuda)
    LLAMA_URL="${LLAMA_BASE}/llama-${LLAMA_VER}-bin-ubuntu-vulkan-x64.tar.gz"
    CUDART_URL="${AUDIO_BASE}/audio-${AUDIO_VER}-cudart-ubuntu-x64-cuda12.8.tar.gz"
    AUDIO_URL="${AUDIO_BASE}/audio-${AUDIO_VER}-bin-ubuntu-x64-cuda12.8-colab.tar.gz"
    ;;
  linux-x64-rocm)
    LLAMA_URL="${LLAMA_BASE}/llama-${LLAMA_VER}-bin-ubuntu-rocm-7.2-x64.tar.gz"
    AUDIO_URL="${AUDIO_BASE}/audio-${AUDIO_VER}-bin-ubuntu-x64-rocm10.0.0-rocblas-test.tar.gz"
    ;;
  linux-x64-openvino)
    LLAMA_URL="${LLAMA_BASE}/llama-${LLAMA_VER}-bin-ubuntu-openvino-2026.0-x64.tar.gz"
    AUDIO_URL="${AUDIO_BASE}/audio-${AUDIO_VER}-bin-ubuntu-x64-vulkan-portable.tar.gz"
    ;;
  linux-x64-vulkan)
    LLAMA_URL="${LLAMA_BASE}/llama-${LLAMA_VER}-bin-ubuntu-vulkan-x64.tar.gz"
    AUDIO_URL="${AUDIO_BASE}/audio-${AUDIO_VER}-bin-ubuntu-x64-vulkan-portable.tar.gz"
    ;;
  linux-arm64-default)
    LLAMA_URL="${LLAMA_BASE}/llama-${LLAMA_VER}-bin-ubuntu-vulkan-arm64.tar.gz"
    AUDIO_URL="${AUDIO_BASE}/audio-${AUDIO_VER}-b583f2ff-bin-ubuntu-arm64-cpu-portable.tar.gz"
    ;;
  *)
    echo "Unsupported runtime bundle target: ${PLATFORM}-${ARCH}-${BACKEND}" >&2
    exit 1
    ;;
esac

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/jh_gpu_rt_XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

extract_archive() {
  local archive="$1"
  local out_dir="$2"
  mkdir -p "$out_dir"
  case "$archive" in
    *.tar.gz|*.tgz)
      tar -xzf "$archive" -C "$out_dir"
      ;;
    *.zip)
      if command -v unzip >/dev/null 2>&1; then
        unzip -q -o "$archive" -d "$out_dir"
      elif command -v python3 >/dev/null 2>&1; then
        python3 -m zipfile -e "$archive" "$out_dir"
      else
        local win_archive win_out
        win_archive="$(cygpath -w "$archive" 2>/dev/null || echo "$archive")"
        win_out="$(cygpath -w "$out_dir" 2>/dev/null || echo "$out_dir")"
        powershell.exe -NoProfile -NonInteractive -Command \
          "Microsoft.PowerShell.Archive\\Expand-Archive -LiteralPath '${win_archive}' -DestinationPath '${win_out}' -Force"
      fi
      ;;
    *)
      echo "Unsupported archive format: $archive" >&2
      exit 1
      ;;
  esac
}

download_file() {
  local url="$1"
  local dest="$2"
  echo "==> Downloading $(basename "$dest")"
  curl -fSL --retry 4 --retry-delay 3 --connect-timeout 30 -o "$dest" "$url"
}

copy_runtime_files() {
  local src_dir="$1"
  local dst_dir="$2"
  local target_bin="$3"
  mkdir -p "$dst_dir"

  # Locate the directory holding the target server binary (or fall back to root).
  local bin_path
  bin_path="$(find "$src_dir" -type f -name "$target_bin" | head -n 1 || true)"
  if [[ -z "$bin_path" ]]; then
    echo "ERROR: $target_bin not found in extracted archive ($src_dir)" >&2
    exit 1
  fi
  local bin_dir
  bin_dir="$(dirname "$bin_path")"

  cp -a "$bin_path" "$dst_dir/$target_bin"
  if [[ "$PLATFORM" != "windows" ]]; then
    chmod +x "$dst_dir/$target_bin"
  fi

  # Copy shared libraries & GPU kernel assets alongside the server binary,
  # skipping other CLI tools, symbols, static libs, and headers.
  find "$bin_dir" -maxdepth 1 \( -type f -o -type l \) \( \
    -iname "*.dll" -o \
    -iname "*.dylib" -o \
    -iname "*.so" -o \
    -iname "*.so.*" -o \
    -iname "*.metal" -o \
    -iname "*.metallib" \
  \) -exec cp -a {} "$dst_dir/" \;

  # Preserve sibling rocblas/ library data directory if present (AMDGPU/ROCm).
  if [[ -d "$bin_dir/rocblas" ]]; then
    cp -a "$bin_dir/rocblas" "$dst_dir/"
  fi
}

copy_cudart_files() {
  local src_dir="$1"
  local dst_dir="$2"
  mkdir -p "$dst_dir"
  find "$src_dir" \( -type f -o -type l \) \( \
    -iname "*.dll" -o \
    -iname "*.so" -o \
    -iname "*.so.*" \
  \) -exec cp -a {} "$dst_dir/" \;
}

LLAMA_BIN="llama-server"
AUDIO_BIN="audiocpp_server"
if [[ "$PLATFORM" == "windows" ]]; then
  LLAMA_BIN="llama-server.exe"
  AUDIO_BIN="audiocpp_server.exe"
fi

RUNTIME_ROOT="${DEST_DIR}/runtime"
mkdir -p "$RUNTIME_ROOT"

# 1. llama-server
llama_archive="${TMP_DIR}/$(basename "$LLAMA_URL")"
download_file "$LLAMA_URL" "$llama_archive"
extract_archive "$llama_archive" "${TMP_DIR}/llama_src"
rm -f "$llama_archive"
copy_runtime_files "${TMP_DIR}/llama_src" "${RUNTIME_ROOT}/llama" "$LLAMA_BIN"
rm -rf "${TMP_DIR}/llama_src"

# 2. Shared CUDA runtime (when applicable)
if [[ -n "$CUDART_URL" ]]; then
  cudart_archive="${TMP_DIR}/$(basename "$CUDART_URL")"
  download_file "$CUDART_URL" "$cudart_archive"
  extract_archive "$cudart_archive" "${TMP_DIR}/cudart_src"
  rm -f "$cudart_archive"
  copy_cudart_files "${TMP_DIR}/cudart_src" "${RUNTIME_ROOT}/cuda"
  rm -rf "${TMP_DIR}/cudart_src"
fi

# 3. audiocpp_server
audio_archive="${TMP_DIR}/$(basename "$AUDIO_URL")"
download_file "$AUDIO_URL" "$audio_archive"
extract_archive "$audio_archive" "${TMP_DIR}/audio_src"
rm -f "$audio_archive"
copy_runtime_files "${TMP_DIR}/audio_src" "${RUNTIME_ROOT}/audiocpp" "$AUDIO_BIN"
rm -rf "${TMP_DIR}/audio_src"

echo "==> Bundled GPU runtimes for ${PLATFORM}-${ARCH}-${BACKEND}:"
du -sh "${RUNTIME_ROOT}"/* 2>/dev/null || true
