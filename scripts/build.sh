#!/bin/bash
# LC三合一：悬浮微珠（dompling/LCFloatingMenu）+ 更新与源管理
# （RainHuih/LCAppUpdater）+ 主题美化
# （123huaiyy/LCAnimeTheme）融合为一个 dylib。下载进度 UI 已放弃，
# 只保留惰性桩。产物 ad hoc 签名，需在 LC 内用当前证书重签。
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"
mkdir -p logs build dist
rm -rf dist build
mkdir -p build dist

build_one() {
  # $1 = output file base name
  local OUT_NAME="$1"
  local OUTPUT="$PROJECT_DIR/build/${OUT_NAME}.dylib"
  echo "=== BUILD ${OUT_NAME} ==="
  set -x
  xcrun --sdk iphoneos clang -target arm64-apple-ios16.0 -isysroot "$SDK_PATH" \
    -DLC_TOP_VARIANT=${TOP_VARIANT_NUM} \
    -DLCSTRENGTHEN_VERSION="\"${VERSION}\"" \
    -DFM_BUILD_COMMIT="@\"$(git rev-parse --short HEAD 2>/dev/null || echo dev)\"" \
    -DLCAT_BUILD_COMMIT="@\"$(git rev-parse --short HEAD 2>/dev/null || echo dev)\"" \
    -dynamiclib -fobjc-arc -fblocks -Oz -fvisibility=hidden -fvisibility-inlines-hidden -g0 -ffunction-sections -fdata-sections -Wl,-needed_framework,Security -Wall -Wextra \
    -Wno-unused-parameter -Wno-deprecated-declarations \
    -framework Foundation -framework UIKit -framework QuartzCore -framework CoreGraphics \
    -framework PhotosUI -framework LocalAuthentication \
    -framework ImageIO -framework AVFoundation -framework CoreMotion \
    -framework CoreText -framework CoreMedia \
    -framework GameController -framework UserNotifications \
    -framework UniformTypeIdentifiers -lz -lcompression \
    -I Sources -I Sources/Updater -I Sources/LCOrbit -I Sources/FloatingMenu \
    -install_name "@rpath/${OUT_NAME}.dylib" \
    -Wl,-undefined,dynamic_lookup -Wl,-no_fixup_chains -Wl,-dead_strip -Wl,-dead_strip_dylibs \
    Sources/LCNoGridCompat.m \
    Sources/Updater/*.m Sources/LCAT*.m Sources/LCOrbit/*.m Sources/FloatingMenu/*.m -o "$OUTPUT"
  # 微珠 1.0.52：strip 前后核对导出符号一致，签名复验。
  EXPORTS_BEFORE="$(xcrun dyld_info -exports "$OUTPUT" 2>/dev/null || xcrun nm -gU "$OUTPUT" 2>/dev/null || true)"; echo "strip前导出: ${EXPORTS_BEFORE:-（空）}"
  strip -S -x "$OUTPUT"
  codesign --force --sign - --timestamp=none --identifier com.boshao1996.lcsanheyi "$OUTPUT"
  codesign --verify --strict --verbose=2 "$OUTPUT"
  EXPORTS_AFTER="$(xcrun dyld_info -exports "$OUTPUT" 2>/dev/null || xcrun nm -gU "$OUTPUT" 2>/dev/null || true)"; echo "strip后导出: ${EXPORTS_AFTER:-（空）}"
  if [ "$EXPORTS_BEFORE" != "$EXPORTS_AFTER" ]; then
    echo "BLOCKED: 剥离前后导出符号不一致。"; exit 1
  fi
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
  build_one "${NAME}"
  ls -l dist/
}

main 2>&1 | tee logs/build.log
