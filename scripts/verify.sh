#!/usr/bin/env bash
set -euo pipefail

export PATH="/opt/homebrew/bin:$PATH"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

detect_iphone_id() {
  if [[ -n "${IPHONE_ID:-}" ]]; then
    echo "$IPHONE_ID"
    return 0
  fi
  xcrun devicectl list devices 2>/dev/null \
    | awk '/iPhone/ && /connected|available/ { for (i=1; i<=NF; i++) if ($i ~ /^[0-9A-F]{8}-[0-9A-F]{16}$/) { print $i; exit } }' \
    || true
}

IPHONE_ID="${IPHONE_ID:-$(detect_iphone_id)}"
MODE="${1:---fast}"

run_fast() {
  echo "==> [fast] dart analyze"
  dart analyze \
    lib/src/service/inference/ \
    lib/src/service/lan_compute_runtime.dart \
    lib/src/service/lan_sharing_runtime.dart \
    lib/src/service/lan_device_trust_service.dart \
    lib/src/service/image_translation_service.dart \
    lib/src/service/fish_audio_speech_service.dart \
    lib/src/setting/fish_audio_setting.dart \
    lib/src/network/eh_request.dart \
    lib/src/bridge/native_bridge_service.dart \
    lib/src/bridge/native_bridge_v3_handlers.dart \
    lib/src/bridge/native_reader_session_manager.dart \
    lib/src/utils/image_text_grouping.dart \
    integration_test/

  echo "==> [fast] flutter unit tests"
  flutter test --no-pub \
    test/onnx_whisper_asr_test.dart \
    test/image_text_grouping_test.dart \
    test/onnx_super_resolution_tiling_test.dart \
    test/batch_fixes_verification_test.dart \
    test/ming_tts_test.dart \
    test/lan_compute_runtime_test.dart \
    test/lan_ai_sync_and_sr_default_test.dart \
    test/lan_secure_pairing_test.dart \
    test/lan_protocol_v2_test.dart \
    test/lan_transport_test.dart \
    test/lan_sharing_runtime_test.dart \
    test/lan_tls_stream_test.dart \
    test/model_store_download_test.dart \
    test/download_setting_test.dart \
    test/review_fixes_regression_test.dart

  echo "==> [fast] Swift build & targeted test"
  swift build --package-path "$ROOT_DIR/apple/JHenTaiNativeUI"
  swift test --package-path "$ROOT_DIR/apple/JHenTaiNativeUI" \
    --filter "translationTargetsIncludeVisiblePages"
}

run_smoke() {
  echo "==> [smoke] macOS native integration tests"
  flutter test integration_test/ai_and_lan_smoke_test.dart -d macos
}

run_smoke_ios() {
  echo "==> [smoke-ios] iPhone ($IPHONE_ID) native integration tests"
  flutter test integration_test/ai_and_lan_smoke_test.dart -d "$IPHONE_ID"
}

run_deploy() {
  run_fast

  echo "==> [deploy] build macOS Release"
  flutter build macos --release -t lib/src/main.dart

  echo "==> [deploy] restart JHenTai-Next.app"
  pkill -x "JHenTai-Next" || true
  sleep 1
  open "$ROOT_DIR/build/macos/Build/Products/Release/JHenTai-Next.app"
  sleep 2
  pgrep -fl JHenTai-Next || true

  echo "==> [deploy] build iOS Release"
  flutter build ios --release -t lib/src/main.dart

  echo "==> [deploy] install on iPhone ($IPHONE_ID)"
  if ! xcrun devicectl device install app \
    --device "$IPHONE_ID" \
    "$ROOT_DIR/build/ios/iphoneos/Runner.app"; then
    echo "==> [deploy] install failed once, retrying..."
    sleep 2
    xcrun devicectl device install app \
      --device "$IPHONE_ID" \
      "$ROOT_DIR/build/ios/iphoneos/Runner.app"
  fi
}

case "$MODE" in
  --fast)
    run_fast
    ;;
  --smoke)
    run_smoke
    ;;
  --smoke-ios)
    run_smoke_ios
    ;;
  --deploy)
    run_deploy
    ;;
  --all)
    run_fast
    run_smoke
    run_deploy
    ;;
  *)
    echo "Usage: $0 [--fast|--smoke|--smoke-ios|--deploy|--all]" >&2
    exit 1
    ;;
esac
