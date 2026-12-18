#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="Video ThumbGrid Maker"
DIST_DIR="$ROOT_DIR/dist"
DIST_APP="$DIST_DIR/$APP_NAME.app"
ARCH="$(uname -m)"

echo "Building $APP_NAME ($ARCH) in release mode..."
swift build -c release --arch "$ARCH"

BIN_DIR="$(swift build -c release --arch "$ARCH" --show-bin-path)"
EXEC_NAME="$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "Resources/Info.plist")"
EXEC_SRC="$BIN_DIR/$EXEC_NAME"

if [ ! -f "$EXEC_SRC" ]; then
  EXEC_SRC="$(find .build -type f -name "$EXEC_NAME" -perm +111 | head -n 1)"
fi

rm -rf "$DIST_APP"
mkdir -p "$DIST_APP/Contents/MacOS" "$DIST_APP/Contents/Resources/zh-Hans.lproj"

cp -f "$EXEC_SRC" "$DIST_APP/Contents/MacOS/$EXEC_NAME"
chmod +x "$DIST_APP/Contents/MacOS/$EXEC_NAME"
cp -f "Resources/Info.plist" "$DIST_APP/Contents/Info.plist"

if [ -f "Resources/AppIcon.icns" ]; then
  cp -f "Resources/AppIcon.icns" "$DIST_APP/Contents/Resources/AppIcon.icns"
fi
if [ -d "Resources/Tools" ]; then
  cp -R "Resources/Tools" "$DIST_APP/Contents/Resources/"
fi
find "$BIN_DIR" -maxdepth 1 -name "*.bundle" -exec cp -R {} "$DIST_APP/Contents/Resources/" \; 2>/dev/null || true

rm -rf "/tmp/$APP_NAME.app"
ditto --norsrc "$DIST_APP" "/tmp/$APP_NAME.app"
xattr -cr "/tmp/$APP_NAME.app"
codesign --force --deep --sign - "/tmp/$APP_NAME.app"
rm -rf "$DIST_APP"
cp -R "/tmp/$APP_NAME.app" "$DIST_APP"
rm -rf "/tmp/$APP_NAME.app"

echo "✓ Packaged successfully at: $DIST_APP"
