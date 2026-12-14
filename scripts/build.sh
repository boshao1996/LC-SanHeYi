#!/bin/bash
# Builds dylibs WITHOUT icon grid and WITHOUT LCSwitcher: updater,
# LCNoGridCompat.m providing the symbols the grid module used to export, and the
# LCAnimeTheme module (LCAT*, from 123huaiyy/LCAnimeTheme v1.4.1 base +
# selectively synced v1.4.2/v1.4.3 items 2,4-7, MIT; item 3 native-settings entry removed as duplicate fallback; no host bridge class).
# Prefixes do not overlap, so no symbols collide.
#
# Batch mask LC_BATCH_MASK (undefined defaults to 0): bit 1 = first-use
# popup update notes, 2 = download progress, 4 = source capsule blink,
# Source logic: 8 = refresh bypass, 16 = version-first, 32 = no
# intermediate snapshot. Bit 64 = common guards added after V3
# (thread formatters, prepare lock, grid generation, tab/header/
# bounds/copy/main-thread guards) -- present in ALL S0-S3 packages,
# which all failed on device, so they are now isolated too.
# V1 (mask 1, popup only) is normal on device; V2 (mask 3,
# popup+download progress) crashes. Download-progress split, all
# on the V1 base (no capsule-blink/source-logic/guards bits):
#   _D0 = mask 1            control (= V1, download batch off)
#   _D1 = mask 3, variant 0 service/cell path only, manager inert
#         (traversal caps, snapshot read, autoReplace, deferred
#          bar watch, cell observers; no ring, no capsule)
#   _D2 = mask 3, variant 1 manager polling + card ring only
#   _D3 = mask 3, variant 2 manager polling + bottom capsule only
# Full both-UI build (variant 3) is the known-crashing V2, omitted.
# D1 crash = service/cell path; D2 only = ring; D3 only =
# capsule; D2+D3 crash with D1 normal = manager polling common.
# Device: D1-D3 all crash, D0 normal. E batch push was declined;
# WU then asked: compile the new settings layout (long-press +
# idle-fade moved into 悬浮球管理 as switch-style cards, both
# default 3s; blink options 0.5-3.0s default 1.5; orb size
# options 36/48/72 default 72; reset-defaults follows) plus the
# remaining two items, and one more build with download progress
# added as the contrast. Settings layout is in every package;
# common-guards bit 64 OFF everywhere:
#   _F0 = mask 1                 control (popup + new settings)
#   _F1 = mask 1|4|8|16|32 = 61 F0 + capsule blink + source logic
#   _F2 = mask 63, variant 3     F1 + download progress (ring+capsule)
# F1 crash = capsule/source-logic; F1 normal + F2 crash = download.
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"
mkdir -p logs build dist

build_one() {
  # $1 = LC_BATCH_MASK value, $2 = output file base name,
  # $3 = LC_DL_VARIANT (default 3 = ring+capsule)
  local MASK="$1" OUT_NAME="$2" DL_VARIANT="${3:-3}"
  local OUTPUT="$PROJECT_DIR/build/${OUT_NAME}.dylib"
  echo "=== BUILD ${OUT_NAME} (LC_BATCH_MASK=${MASK}, LC_DL_VARIANT=${DL_VARIANT}) ==="
  set -x
  xcrun --sdk iphoneos clang -target arm64-apple-ios16.0 -isysroot "$SDK_PATH" \
    -DLC_TOP_VARIANT=${TOP_VARIANT_NUM} \
    -DLC_BATCH_MASK=${MASK} -DLC_DL_VARIANT=${DL_VARIANT} \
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
  # F1 confirmed normal on device, F2 (download progress) crashes and
  # WU said do not change download progress: ship mask 61 only
  # (popup + capsule blink + source logic, no download progress),
  # plus Update All fix and accumulated settings. Formal v2.7 first,
  # then test v2.8.
  build_one 61 "${NAME}"
  ln -sfn "${NAME}.dylib" dist/LC-SanHeYi.dylib
  ls -l dist/
}

main 2>&1 | tee logs/build.log

# formal v2.7 build retry
