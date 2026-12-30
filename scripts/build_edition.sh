#!/usr/bin/env bash
set -euo pipefail

export PATH="/opt/homebrew/bin:$PATH"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [[ $# -lt 2 ]]; then
  echo "Usage: $0 <lite|full> <macos|ios|android|windows|linux> [--dry-run]" >&2
  exit 1
fi

EDITION="$1"
PLATFORM="$2"
DRY_RUN="${3:-}"

if [[ "$EDITION" != "lite" && "$EDITION" != "full" ]]; then
  echo "Invalid edition: $EDITION (expected lite or full)" >&2
  exit 1
fi

case "$PLATFORM" in
  macos|ios|android|windows|linux) ;;
  *)
    echo "Invalid platform: $PLATFORM (expected macos|ios|android|windows|linux)" >&2
    exit 1
    ;;
esac

CONFIG_FILE="config/edition_${EDITION}.json"
BACKUP_DIR=""

restore_pubspec() {
  if [[ -n "$BACKUP_DIR" && -d "$BACKUP_DIR" ]]; then
    cp "$BACKUP_DIR/pubspec.yaml" "$ROOT_DIR/pubspec.yaml"
    cp "$BACKUP_DIR/pubspec.lock" "$ROOT_DIR/pubspec.lock"
    for rel in \
      macos/Podfile.lock \
      ios/Podfile.lock \
      macos/Flutter/GeneratedPluginRegistrant.swift \
      ios/Runner/GeneratedPluginRegistrant.m; do
      if [[ -f "$BACKUP_DIR/$rel" ]]; then
        mkdir -p "$(dirname "$ROOT_DIR/$rel")"
        cp "$BACKUP_DIR/$rel" "$ROOT_DIR/$rel"
      fi
    done
    rm -rf "$BACKUP_DIR"
    BACKUP_DIR=""
    flutter pub get --offline >/dev/null 2>&1 || true
  fi
}

if [[ "$EDITION" == "lite" ]]; then
  BACKUP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/jhentai_edition_XXXXXX")"
  cp "$ROOT_DIR/pubspec.yaml" "$BACKUP_DIR/pubspec.yaml"
  cp "$ROOT_DIR/pubspec.lock" "$BACKUP_DIR/pubspec.lock"
  for rel in \
    macos/Podfile.lock \
    ios/Podfile.lock \
    macos/Flutter/GeneratedPluginRegistrant.swift \
    ios/Runner/GeneratedPluginRegistrant.m \
    "macos/Runner.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved" \
    "macos/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved" \
    "ios/Runner.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved" \
    "ios/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved"; do
    if [[ -f "$ROOT_DIR/$rel" ]]; then
      mkdir -p "$(dirname "$BACKUP_DIR/$rel")"
      cp "$ROOT_DIR/$rel" "$BACKUP_DIR/$rel"
    fi
  done
  trap restore_pubspec EXIT

  echo "==> [edition:lite] patching pubspec.yaml to use zero-native AI stubs"
  python3 - "$ROOT_DIR/pubspec.yaml" <<'PY'
import sys

path = sys.argv[1]
with open(path, "r", encoding="utf-8") as f:
    text = f.read()

# 1. Swap flutter_onnxruntime override to pure-Dart zero-native stub.
old_ort = "  flutter_onnxruntime:\n    path: third_party/flutter_onnxruntime"
new_ort = "  flutter_onnxruntime:\n    path: third_party/lite_stubs/flutter_onnxruntime_stub"
if old_ort not in text:
    raise SystemExit("ERROR: Could not find flutter_onnxruntime override in pubspec.yaml")
text = text.replace(old_ort, new_ort, 1)

# 2. Override lib_llama_cpp to pure-Dart zero-native stub.
stub_llama = "\n  lib_llama_cpp:\n    path: third_party/lite_stubs/lib_llama_cpp_stub\n"
if "lib_llama_cpp:\n    path: third_party/lite_stubs/lib_llama_cpp_stub" not in text:
    anchor = "dependency_overrides:"
    if anchor not in text:
        raise SystemExit("ERROR: Could not find dependency_overrides in pubspec.yaml")
    text = text.replace(anchor, anchor + stub_llama, 1)

# 3. Exclude bundled Full-edition HDRTVNet++ ONNX asset from Lite builds.
text = text.replace("    - assets/models/hdrtvnet-pp/hdrtvnetpp.onnx\n", "")

with open(path, "w", encoding="utf-8") as f:
    f.write(text)
PY

  echo "==> [edition:lite] running flutter pub get --offline"
  flutter pub get --offline >/dev/null
fi

if [[ "$DRY_RUN" == "--dry-run" ]]; then
  echo "==> [edition:$EDITION] dry-run dart analyze"
  dart analyze \
    lib/src/config/edition_config.dart \
    lib/src/service/inference/ \
    lib/src/service/inference_service.dart \
    lib/src/service/engine/llama_cpp_ffi_engine.dart \
    lib/src/bridge/native_bridge_v3_handlers.dart
  echo "==> [edition:$EDITION] dry-run OK"
  exit 0
fi

echo "==> [edition:$EDITION] building $PLATFORM Release using $CONFIG_FILE"
case "$PLATFORM" in
  android)
    EXTRA_ARGS=(--target-platform android-arm64)
    if [[ "$EDITION" == "full" ]]; then
      MAX_MB=160
    else
      MAX_MB=70
    fi
    flutter build apk --release -t lib/src/main.dart --dart-define-from-file="$CONFIG_FILE" ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"}
    for abi in arm64-v8a; do
      apk="build/app/outputs/flutter-apk/app-release.apk"
      if [[ -e "$apk" ]]; then
        bash "$ROOT_DIR/scripts/check_bundle_size.sh" "$apk" "$MAX_MB"
      fi
      split_apk="build/app/outputs/flutter-apk/app-${abi}-release.apk"
      if [[ -e "$split_apk" ]]; then
        bash "$ROOT_DIR/scripts/check_bundle_size.sh" "$split_apk" "$MAX_MB"
      fi
    done
    ;;
  macos)
    MAX_MB=180
    if [[ "$EDITION" == "lite" ]]; then
      MAX_MB=80
    fi
    flutter build macos --release -t lib/src/main.dart --dart-define-from-file="$CONFIG_FILE"
    APP_PATH="build/macos/Build/Products/Release/JHenTai-Next.app"
    if [[ -d "$APP_PATH" ]]; then
      bash "$ROOT_DIR/scripts/check_bundle_size.sh" "$APP_PATH" "$MAX_MB"
    fi
    ;;
  ios)
    MAX_MB=180
    if [[ "$EDITION" == "lite" ]]; then
      MAX_MB=80
    fi
    # CI runners have no signing identity and need --no-codesign via IOS_EXTRA_ARGS.
    flutter build ios --release -t lib/src/main.dart --dart-define-from-file="$CONFIG_FILE" ${IOS_EXTRA_ARGS:-}
    APP_PATH="build/ios/iphoneos/Runner.app"
    if [[ -d "$APP_PATH" ]]; then
      bash "$ROOT_DIR/scripts/check_bundle_size.sh" "$APP_PATH" "$MAX_MB"
    fi
    ;;
  windows)
    flutter build windows --release -t lib/src/main.dart --dart-define-from-file="$CONFIG_FILE"
    ;;
  linux)
    flutter build linux --release -t lib/src/main.dart --dart-define-from-file="$CONFIG_FILE"
    ;;
esac
