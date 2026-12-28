#!/usr/bin/env bash
set -eu

version=$(head -n 5 pubspec.yaml | tail -n 1 | cut -d ' ' -f 2)
app_path="build/macos/Build/Products/Release/JHenTai-Next.app"

# FLUTTER_BUILD_ARGS passes extra flutter build flags, e.g. a Lite edition
# --dart-define-from-file; DMG_SUFFIX renames the image (e.g. "-Lite") so a
# Lite pass does not overwrite the Full one. DMG_SKIP_BUILD=1 packages the
# app that is already on disk (e.g. built by scripts/build_edition.sh, whose
# Lite pass also swaps the pubspec to the zero-native stubs).
if [[ "${DMG_SKIP_BUILD:-}" != "1" ]]; then
  if [[ -z "${FLUTTER_BUILD_ARGS:-}" && "${JH_EDITION:-full}" != "lite" ]]; then
    FLUTTER_BUILD_ARGS="--dart-define-from-file=config/edition_full_metal.json"
  fi
  flutter build macos --release -t lib/src/main.dart ${FLUTTER_BUILD_ARGS:-}
fi

xattr -cr "$app_path"

# Bundle mihomo core and native Metal GPU runtimes (llama-server +
# audiocpp_server) inside Full macOS builds only. Lite keeps them optional /
# on-demand.
if [[ "${JH_EDITION:-full}" != "lite" && "${DMG_SUFFIX:-}" != *"Lite"* ]]; then
  case "$(uname -m)" in
    arm64|aarch64) mihomo_arch=arm64 ;;
    *) mihomo_arch=x64 ;;
  esac
  bash scripts/fetch_mihomo.sh macos "$mihomo_arch" "$app_path/Contents/Resources"
  if [[ "$mihomo_arch" == "arm64" ]]; then
    bash scripts/bundle_gpu_runtimes.sh macos arm64 metal "$app_path/Contents/Resources"
  fi
fi

# pub.dev tarballs flatten symlinks in prebuilt macOS frameworks (e.g.
# lib_llama_cpp_macos.framework), causing Apple's codesign/Gatekeeper to reject
# the app as "damaged" with "bundle format is ambiguous". Restore standard
# versioned macOS framework symlinks before re-signing.
for fw in "$app_path/Contents/Frameworks/"*.framework; do
  [ -d "$fw/Versions/A" ] || continue
  if [ ! -L "$fw/Versions/Current" ] || [ ! -L "$fw/Resources" ]; then
    rm -rf "$fw/Versions/A/_CodeSignature"
    rm -rf "$fw/Versions/Current"
    ln -s A "$fw/Versions/Current"
    for entry in Headers Modules Resources Helpers Library PlugIns XPCServices; do
      if [ -e "$fw/Versions/A/$entry" ]; then
        rm -rf "$fw/$entry"
        ln -s "Versions/Current/$entry" "$fw/$entry"
      fi
    done
    fw_bin=$(basename "$fw" .framework)
    if [ -e "$fw/Versions/A/$fw_bin" ]; then
      rm -rf "$fw/$fw_bin"
      ln -s "Versions/Current/$fw_bin" "$fw/$fw_bin"
    fi
  fi
done

# Thin universal Mach-O frameworks (e.g. lib_llama_cpp_macos.framework) to
# arm64 on Apple Silicon builds so we do not ship unused x86_64 slices.
if [ "$(uname -m)" = "arm64" ] && [ -d "$app_path/Contents/Frameworks" ]; then
  find "$app_path/Contents/Frameworks" -type f -perm -111 | while read -r bin; do
    if lipo -info "$bin" 2>/dev/null | grep -q "are:.*x86_64.*arm64\|are:.*arm64.*x86_64"; then
      echo "Thinning universal binary to arm64: $bin"
      lipo -thin arm64 "$bin" -output "${bin}.arm64" && mv "${bin}.arm64" "$bin"
    fi
  done
fi

find "$app_path/Contents" -type f \( -name "*.dylib" -o -name "*.so" -o -name "llama-server" -o -name "audiocpp_server" \) -exec codesign --force --sign - {} +
if [ -d "$app_path/Contents/Frameworks" ]; then
  find "$app_path/Contents/Frameworks" -type f -perm -111 -exec sh -c 'for f in "$@"; do file "$f" | grep -q "Mach-O" && codesign --force --sign - "$f"; done' _ {} +
fi
find "$app_path/Contents" -depth -type d \( -name "*.framework" -o -name "*.app" -o -name "*.xpc" \) -exec codesign --force --sign - {} +
codesign --force --entitlements macos/Runner/Release.entitlements --sign - "$app_path"
codesign --verify --deep --strict --verbose=2 "$app_path"

package_format="${PACKAGE_FORMAT:-zip}"
suffix="${DMG_SUFFIX:-}"
if [[ -z "$suffix" ]]; then
  if [[ "${JH_EDITION:-full}" == "lite" ]]; then
    suffix="-Lite"
  else
    suffix="-Metal"
  fi
fi

if [[ "$package_format" == "dmg" ]]; then
  command -v create-dmg >/dev/null 2>&1 || brew install create-dmg
  create-dmg \
    --volname "JHenTai-Next-${version}" \
    --window-pos 200 120 \
    --window-size 800 450 \
    --icon-size 100 \
    --app-drop-link 600 185 \
    "JHenTai-Next-${version}${suffix}.dmg" \
    "$app_path"
else
  out_zip="JHenTai-Next-${version}${suffix}.app.zip"
  rm -f "$out_zip"
  ditto -c -k --sequesterRsrc --keepParent "$app_path" "$out_zip"
  ls -lh "$out_zip"
fi
