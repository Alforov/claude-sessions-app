#!/bin/bash
# Builds "Claude Sessions.app" into dist/, ad-hoc signs it and zips it.
#
#   scripts/build.sh            build dist/Claude Sessions.app and dist/ClaudeSessions-<version>.zip
#   scripts/build.sh --install  …then copy it to /Applications and launch it
#
# Needs only the Xcode Command Line Tools.
set -euo pipefail

# ---- App identity: change these in one place ---------------------------------
APP_NAME="Claude Sessions"
BUNDLE_ID="${BUNDLE_ID:-com.claudesessions.app}"
VERSION="${VERSION:-1.0.0}"
MIN_MACOS="13.0"
EXECUTABLE="ClaudeSessions"
# -------------------------------------------------------------------------------

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
DIST="$ROOT/dist"
APP="$DIST/$APP_NAME.app"
ZIP="$DIST/ClaudeSessions-$VERSION.zip"
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
[ "$BUILD_NUMBER" = "0" ] && BUILD_NUMBER=1

step() { printf '\n==> %s\n' "$*"; }

# ---- 1. Compile ---------------------------------------------------------------
build_arch() { # $1 = arm64 | x86_64
  swift build -c release \
    --triple "$1-apple-macosx$MIN_MACOS" \
    --scratch-path "$ROOT/.build/$1" >&2
  echo "$ROOT/.build/$1/release/$EXECUTABLE"
}

step "Compiling (release)"
BINARY="$ROOT/.build/universal/$EXECUTABLE"
mkdir -p "$ROOT/.build/universal"
if ARM=$(build_arch arm64) && X86=$(build_arch x86_64); then
  lipo -create "$ARM" "$X86" -output "$BINARY"
  ARCHS="universal (arm64 + x86_64)"
else
  echo "Universal build not available with this toolchain; building for this Mac only." >&2
  swift build -c release >&2
  cp "$ROOT/.build/release/$EXECUTABLE" "$BINARY"
  ARCHS="$(uname -m) only"
fi
echo "Architecture: $ARCHS  ($(lipo -archs "$BINARY"))"

# ---- 2. Icon (generated once, then kept in Resources/) -----------------------
ICNS="$ROOT/Resources/AppIcon.icns"
if [ ! -f "$ICNS" ]; then
  step "Generating app icon"
  WORK="$ROOT/.build/icon"
  rm -rf "$WORK" && mkdir -p "$WORK/AppIcon.iconset"
  swiftc -O "$ROOT/scripts/make-icon.swift" -o "$WORK/make-icon" 2>&1 | grep -v 'search path' >&2 || true
  "$WORK/make-icon" "$WORK/icon-1024.png"
  for spec in 16:16x16 32:16x16@2x 32:32x32 64:32x32@2x 128:128x128 256:128x128@2x \
              256:256x256 512:256x256@2x 512:512x512 1024:512x512@2x; do
    px=${spec%%:*}; name=${spec#*:}
    sips -z "$px" "$px" "$WORK/icon-1024.png" --out "$WORK/AppIcon.iconset/icon_$name.png" >/dev/null
  done
  iconutil -c icns "$WORK/AppIcon.iconset" -o "$ICNS"
fi

# ---- 3. Bundle ----------------------------------------------------------------
step "Assembling $APP_NAME.app (version $VERSION, build $BUILD_NUMBER, $BUNDLE_ID)"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/$EXECUTABLE"
cp "$ROOT/Resources/claude-sessions-hook.sh" "$APP/Contents/Resources/"
chmod 755 "$APP/Contents/Resources/claude-sessions-hook.sh"
cp "$ICNS" "$APP/Contents/Resources/AppIcon.icns"
sed -e "s|__APP_NAME__|$APP_NAME|g" \
    -e "s|__EXECUTABLE__|$EXECUTABLE|g" \
    -e "s|__BUNDLE_ID__|$BUNDLE_ID|g" \
    -e "s|__VERSION__|$VERSION|g" \
    -e "s|__BUILD_NUMBER__|$BUILD_NUMBER|g" \
    -e "s|__MIN_MACOS__|$MIN_MACOS|g" \
    "$ROOT/Resources/Info.plist" > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# ---- 4. Sign (ad hoc) and zip -------------------------------------------------
step "Signing (ad hoc)"
codesign --force --deep -s - "$APP"
codesign --verify --deep --strict "$APP"

step "Zipping"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

echo
echo "Built:  $APP"
echo "Zip:    $ZIP ($(du -h "$ZIP" | cut -f1 | tr -d ' '))"
echo "Arch:   $ARCHS"

# ---- 5. Optional: install and launch ------------------------------------------
if [ "${1:-}" = "--install" ]; then
  step "Installing to /Applications"
  pkill -x "$EXECUTABLE" 2>/dev/null && sleep 1 || true
  rm -rf "/Applications/$APP_NAME.app"
  ditto "$APP" "/Applications/$APP_NAME.app"
  open "/Applications/$APP_NAME.app"
  echo "Launched /Applications/$APP_NAME.app"
fi
