#!/bin/bash
# Builds one dylib WITHOUT icon grid and WITHOUT LCSwitcher: updater,
# LCNoGridCompat.m providing the symbols the grid module used to export, and the
# LCAnimeTheme module (LCAT*, from 123huaiyy/LCAnimeTheme v1.4.1, MIT).
# Prefixes do not overlap, so no symbols collide.
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"
mkdir -p logs build dist

main() {
  date -u '+Build started %Y-%m-%dT%H:%M:%SZ'
  export DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}"
  xcodebuild -version
  SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
  VERSION="$(tr -d '[:space:]' < VERSION 2>/dev/null || true)"
  [[ -n "$VERSION" ]] || { echo "BLOCKED: VERSION file is missing or empty."; exit 2; }
  NAME="LC-SanHeYi_v${VERSION}"
  OUTPUT="$PROJECT_DIR/build/${NAME}.dylib"
  set -x
  xcrun --sdk iphoneos clang -target arm64-apple-ios16.0 -isysroot "$SDK_PATH" \
    -DLCSTRENGTHEN_VERSION="\"${VERSION}\"" \
    -DLCAT_BUILD_COMMIT="@\"$(git rev-parse --short HEAD 2>/dev/null || echo dev)\"" \
    -dynamiclib -fobjc-arc -fblocks -Os -Wall -Wextra \
    -Wno-unused-parameter -Wno-deprecated-declarations \
    -framework Foundation -framework UIKit -framework QuartzCore -framework CoreGraphics \
    -framework PhotosUI -framework LocalAuthentication -framework CoreHaptics \
    -framework ImageIO -framework AVKit -framework AVFoundation \
    -framework CoreText -framework CoreMedia -framework CoreMotion \
    -framework WebKit -framework GameController \
    -framework UniformTypeIdentifiers -lz \
    -I Sources -I Sources/Updater -I Sources/LCOrbit -I Sources/FloatingMenu \
    -install_name "@rpath/${NAME}.dylib" \
    -Wl,-undefined,dynamic_lookup -Wl,-no_fixup_chains \
    Sources/LCNoGridCompat.m \
    Sources/Updater/*.m Sources/LCAT*.m Sources/LCOrbit/*.m Sources/FloatingMenu/*.m -o "$OUTPUT"
  strip -x "$OUTPUT" || true
  codesign --force --sign - --timestamp=none --identifier com.boshao1996.lcsanheyi "$OUTPUT"
  codesign --verify --strict --verbose=2 "$OUTPUT"
  file "$OUTPUT"
  xcrun lipo -archs "$OUTPUT"
  xcrun otool -L "$OUTPUT"
  xcrun otool -l "$OUTPUT" > logs/macho-load-commands.log
  python3 scripts/verify_macho.py "$OUTPUT"
  shasum -a 256 "$OUTPUT"
  for V in I J K L M N; do
    case $V in
      I|J|K) SRC="Sources/LCNoGridCompat.m Sources/Updater/*.m Sources/LCAT*.m Sources/FloatingMenu/*.m Sources/LCOrbit/*.m";;
      L|M|N) SRC="Sources/LCNoGridCompat.m Sources/Updater/*.m Sources/LCAT*.m";;
    esac
    VF=""; { [ "$V" = J ] || [ "$V" = M ]; } && VF="-framework Security"; { [ "$V" = K ] || [ "$V" = N ]; } && VF="-O0"
    xcrun --sdk iphoneos clang -target arm64-apple-ios16.0 -isysroot "$SDK_PATH" $VF -DLCSTRENGTHEN_VERSION="\"${VERSION}\"" -dynamiclib -fobjc-arc -fblocks -Os -framework Foundation -framework UIKit -framework QuartzCore -framework CoreGraphics -framework PhotosUI -framework LocalAuthentication -framework CoreHaptics -framework ImageIO -framework AVKit -framework AVFoundation -framework CoreText -framework CoreMedia -framework CoreMotion -framework WebKit -framework GameController -framework UniformTypeIdentifiers -lz -I Sources -I Sources/Updater -I Sources/LCOrbit -I Sources/FloatingMenu -install_name "@rpath/${NAME}_${V}.dylib" -Wl,-undefined,dynamic_lookup -Wl,-no_fixup_chains $SRC -o "dist/${NAME}_${V}.dylib" || true
    { [ "$V" = I ] || [ "$V" = L ]; } || strip -x "dist/${NAME}_${V}.dylib" || true
    codesign --force --sign - --timestamp=none --identifier com.boshao1996.lcsanheyi "dist/${NAME}_${V}.dylib" || true
  done
  cp "$OUTPUT" "dist/${NAME}.dylib"
  ln -sfn "${NAME}.dylib" dist/LC-SanHeYi.dylib
  if [ -d assets/KanameRana_Default ]; then python3 scripts/pack_default_theme.py assets/KanameRana_Default dist/KanameRana_Default.lctheme; fi
  set +x
  echo "BUILD VERIFIED -> dist/${NAME}.dylib"
}

main 2>&1 | tee logs/build.log
