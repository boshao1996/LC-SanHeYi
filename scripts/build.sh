#!/bin/bash
# Builds dylibs WITHOUT icon grid and WITHOUT LCSwitcher: updater,
# LCNoGridCompat.m providing the symbols the grid module used to export, and the
# LCAnimeTheme module (LCAT*, from 123huaiyy/LCAnimeTheme v1.4.1 base +
# selectively synced v1.4.2/v1.4.3 items 2,4-7, MIT; item 3 native-settings entry removed as duplicate fallback; no host bridge class).
# Prefixes do not overlap, so no symbols collide.
#
# Download-progress crash isolation batch: besides the normal
# dist/LC-SanHeYi_v<VERSION>.dylib (ring + capsule), this also
# builds labeled variants for one round of device testing:
#   _A = no progress UI, _B = card ring only, _C = capsule only
# (LC_DL_VARIANT in Sources/Updater/LCDownloadProgressUI.h).
# Remove the variant builds once the crash is isolated.
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"
mkdir -p logs build dist

build_one() {
  # $1 = LC_DL_VARIANT number, $2 = output file base name
  local DL_NUM="$1" OUT_NAME="$2"
  local OUTPUT="$PROJECT_DIR/build/${OUT_NAME}.dylib"
  echo "=== BUILD ${OUT_NAME} (LC_DL_VARIANT=${DL_NUM}) ==="
  set -x
  xcrun --sdk iphoneos clang -target arm64-apple-ios16.0 -isysroot "$SDK_PATH" \
    -DLC_TOP_VARIANT=${TOP_VARIANT_NUM} \
    -DLC_DL_VARIANT=${DL_NUM} \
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
    -install_name "@rpath/${OUT_NAME}.dylib" \
    -Wl,-undefined,dynamic_lookup -Wl,-no_fixup_chains -Wl,-dead_strip -Wl,-dead_strip_dylibs \
    Sources/LCNoGridCompat.m \
    Sources/Updater/*.m Sources/LCAT*.m Sources/LCOrbit/*.m Sources/FloatingMenu/*.m -o "$OUTPUT"
  strip -S -x "$OUTPUT" || true
  codesign --force --sign - --timestamp=none --identifier com.boshao1996.lcsanheyi "$OUTPUT"
  codesign --verify --strict --verbose=2 "$OUTPUT"
  file "$OUTPUT"
  xcrun lipo -archs "$OUTPUT"
  xcrun otool -L "$OUTPUT"
  xcrun otool -l "$OUTPUT" > "logs/macho-load-commands-${OUT_NAME}.log"
  python3 scripts/verify_macho.py "$OUTPUT"
  shasum -a 256 "$OUTPUT"
  cp "$OUTPUT" "dist/${OUT_NAME}.dylib"
  set +x
  echo "BUILD VERIFIED -> dist/${OUT_NAME}.dylib"
}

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
  export SDK_PATH VERSION TOP_VARIANT_NUM
  # Isolation variants first, normal build last (workflow checks
  # dist/${NAME}.dylib and its SHA).
  build_one 0 "${NAME}_A"
  build_one 1 "${NAME}_B"
  build_one 2 "${NAME}_C"
  build_one 3 "${NAME}"
  ln -sfn "${NAME}.dylib" dist/LC-SanHeYi.dylib
  ls -l dist/
}

main 2>&1 | tee logs/build.log
