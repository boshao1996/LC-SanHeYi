#!/bin/bash
# Builds one dylib WITHOUT icon grid and WITHOUT LCSwitcher: updater,
# LCNoGridCompat.m providing the symbols the grid module used to export, and the
# LCAnimeTheme module (LCAT*, from 123huaiyy/LCAnimeTheme v1.4.1 base +
# selectively synced v1.4.2/v1.4.3 items 2,4-7, MIT; item 3 native-settings entry removed as duplicate fallback; no host bridge class).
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
  # Top-blank isolation: TOP_VARIANT=A / B / C (default C, window-bar removal).
  # See LC_TOP_VARIANT in Sources/LCOrbit/LCOrbitMultitaskUI.m.
  case "${TOP_VARIANT:-C}" in
    A) TOP_VARIANT_NUM=0 ;;
    B) TOP_VARIANT_NUM=1 ;;
    C) TOP_VARIANT_NUM=2 ;;
    *) echo "BLOCKED: TOP_VARIANT must be A, B or C."; exit 2 ;;
  esac
  echo "TOP_VARIANT=${TOP_VARIANT:-C} (${TOP_VARIANT_NUM})"
  OUTPUT="$PROJECT_DIR/build/${NAME}.dylib"
  set -x
  xcrun --sdk iphoneos clang -target arm64-apple-ios16.0 -isysroot "$SDK_PATH" \
    -DLC_TOP_VARIANT=${TOP_VARIANT_NUM} \
    -DLCSTRENGTHEN_VERSION="\"${VERSION}\"" \
    -DLCAT_BUILD_COMMIT="@\"$(git rev-parse --short HEAD 2>/dev/null || echo dev)\"" \
    -dynamiclib -fobjc-arc -fblocks -Oz -fvisibility=hidden -fvisibility-inlines-hidden -g0 -ffunction-sections -fdata-sections -Wl,-needed_framework,Security -Wall -Wextra \
    -Wno-unused-parameter -Wno-deprecated-declarations \
    -framework Foundation -framework UIKit -framework QuartzCore -framework CoreGraphics \
    -framework PhotosUI -framework LocalAuthentication \
    -framework ImageIO -framework AVFoundation -framework CoreMotion \
    -framework CoreText -framework CoreMedia \
    -framework GameController \
    -framework UniformTypeIdentifiers -lz \
    -I Sources -I Sources/Updater -I Sources/LCOrbit -I Sources/FloatingMenu \
    -install_name "@rpath/${NAME}.dylib" \
    -Wl,-undefined,dynamic_lookup -Wl,-no_fixup_chains -Wl,-dead_strip -Wl,-dead_strip_dylibs \
    Sources/LCNoGridCompat.m \
    Sources/Updater/*.m Sources/LCAT*.m Sources/LCOrbit/*.m Sources/FloatingMenu/*.m -o "$OUTPUT"
  strip -S -x "$OUTPUT" || true
  codesign --force --sign - --timestamp=none --identifier com.boshao1996.lcsanheyi "$OUTPUT"
  codesign --verify --strict --verbose=2 "$OUTPUT"
  file "$OUTPUT"
  xcrun lipo -archs "$OUTPUT"
  xcrun otool -L "$OUTPUT"
  xcrun otool -l "$OUTPUT" > logs/macho-load-commands.log
  python3 scripts/verify_macho.py "$OUTPUT"
  shasum -a 256 "$OUTPUT"
  cp "$OUTPUT" "dist/${NAME}.dylib"
  ln -sfn "${NAME}.dylib" dist/LC-SanHeYi.dylib
  if [ -d assets/KanameRana_Default ]; then python3 scripts/pack_default_theme.py assets/KanameRana_Default dist/KanameRana_Default.lctheme; fi
  set +x
  echo "BUILD VERIFIED -> dist/${NAME}.dylib"
}

main 2>&1 | tee logs/build.log
