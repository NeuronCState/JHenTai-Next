#!/usr/bin/env bash
set -eu

version=$(head -n 5 pubspec.yaml | tail -n 1 | cut -d ' ' -f 2)
app_path="build/macos/Build/Products/Release/JHenTai-Next.app"

flutter build macos --release -t lib/src/main.dart

xattr -cr "$app_path"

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

find "$app_path/Contents" -type f \( -name "*.dylib" -o -name "*.so" \) -exec codesign --force --sign - {} +
if [ -d "$app_path/Contents/Frameworks" ]; then
  find "$app_path/Contents/Frameworks" -type f -perm -111 -exec sh -c 'for f in "$@"; do file "$f" | grep -q "Mach-O" && codesign --force --sign - "$f"; done' _ {} +
fi
find "$app_path/Contents" -depth -type d \( -name "*.framework" -o -name "*.app" -o -name "*.xpc" \) -exec codesign --force --sign - {} +
codesign --force --entitlements macos/Runner/Release.entitlements --sign - "$app_path"
codesign --verify --deep --strict --verbose=2 "$app_path"

brew install create-dmg
create-dmg \
  --volname "JHenTai-Next-${version}" \
  --window-pos 200 120 \
  --window-size 800 450 \
  --icon-size 100 \
  --app-drop-link 600 185 \
  "JHenTai-Next-${version}.dmg" \
  "$app_path"
