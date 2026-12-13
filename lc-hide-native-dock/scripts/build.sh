#!/bin/bash
# Builds LC-HideNativeDock.dylib (standalone LC native-dock blocker).
# When merged into the LC-SanHeYi repo this lives under lc-hide-native-dock/
# and builds independently of the SanHeYi dylib.
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"
mkdir -p logs build dist

main() {
  date -u '+Build started %Y-%m-%dT%H:%M:%SZ'
  export DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}"
  xcodebuild -version
  SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
  VARIANT="${VARIANT:-A}"
  case "$VARIANT" in
    A) VNUM=1 ;; B) VNUM=2 ;; C) VNUM=3 ;;
    *) echo "VARIANT must be A/B/C" >&2; exit 1 ;;
  esac
  NAME="LC-HideNativeDock_${VARIANT}"
  OUTPUT="$PROJECT_DIR/build/${NAME}.dylib"
  set -x
  # -needed_framework Security: keep the Security load command even though
  # no Security symbols are referenced; without it LC injection signing
  # fails with -67045 (learned on LC-SanHeYi Build #118/#119).
  xcrun --sdk iphoneos clang -target arm64-apple-ios16.0 -isysroot "$SDK_PATH" \
    -dynamiclib -fobjc-arc -fblocks -Oz -fvisibility=hidden -g0 \
    -ffunction-sections -fdata-sections -Wl,-needed_framework,Security \
    -DLCHND_VARIANT=$VNUM -Wall -Wextra -Wno-unused-parameter \
    -framework Foundation -framework UIKit -framework QuartzCore \
    -install_name "@rpath/${NAME}.dylib" \
    -Wl,-undefined,dynamic_lookup -Wl,-no_fixup_chains \
    -Wl,-dead_strip -Wl,-dead_strip_dylibs \
    Sources/LCHideNativeDock.m -o "$OUTPUT"
  strip -S -x "$OUTPUT" || true
  codesign --force --sign - --timestamp=none \
    --identifier com.boshao1996.lchidenativedock.$(echo $VARIANT | tr A-Z a-z) "$OUTPUT"
  codesign --verify --strict --verbose=2 "$OUTPUT"
  file "$OUTPUT"
  xcrun lipo -archs "$OUTPUT"
  xcrun otool -L "$OUTPUT"
  python3 scripts/verify_macho.py "$OUTPUT"
  shasum -a 256 "$OUTPUT" | tee dist/SHA256SUMS.txt
  cp "$OUTPUT" "dist/${NAME}.dylib"
  set +x
  echo "BUILD VERIFIED -> dist/${NAME}.dylib"
}

main 2>&1 | tee logs/build.log
