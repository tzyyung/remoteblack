#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

APP_NAME="RemoteBlack"
BUILD_DIR="$SCRIPT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"

echo "=== Building $APP_NAME ==="

# 1. SPM release build
swift build -c release

# 2. Recreate .app bundle skeleton
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

# 3. Copy Info.plist
cp "$SCRIPT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"

# 4. Copy icon if present
if [ -f "$SCRIPT_DIR/Resources/AppIcon.icns" ]; then
    cp "$SCRIPT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/"
fi

# 5. PkgInfo
echo -n "APPL????" > "$APP_BUNDLE/Contents/PkgInfo"

# 6. Move the binary into the bundle
BIN_PATH="$(swift build -c release --show-bin-path)/$APP_NAME"
if [ ! -f "$BIN_PATH" ]; then
    echo "ERROR: binary not found at $BIN_PATH"
    exit 1
fi
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

# 7. Codesign with a stable identity if available, so TCC grants survive
#    rebuilds. Try the stable identity directly; fall back to ad-hoc if it
#    fails or doesn't exist. We skip a `--dryrun` probe because it triggers
#    the same Keychain "allow codesign to use this key?" prompt as the real
#    signing — doing it twice just doubles the prompts.
SIGN_IDENTITY="RemoteBlack Self-Signed"
SIGN_OK=0
if security find-certificate -c "$SIGN_IDENTITY" >/dev/null 2>&1; then
    echo "Signing with stable identity: $SIGN_IDENTITY"
    if codesign -s "$SIGN_IDENTITY" \
        --entitlements "$SCRIPT_DIR/Resources/RemoteBlack.entitlements" \
        --force --deep \
        "$APP_BUNDLE" 2>&1; then
        SIGN_OK=1
    else
        echo "Stable signing failed — falling back to ad-hoc."
    fi
fi

if [ "$SIGN_OK" -eq 0 ]; then
    codesign -s "-" \
        --entitlements "$SCRIPT_DIR/Resources/RemoteBlack.entitlements" \
        --force --deep \
        "$APP_BUNDLE"
fi

echo ""
echo "Built: $APP_BUNDLE"
echo ""
echo "Next: open \"$APP_BUNDLE\"  (or ./install.sh to install to /Applications)"
