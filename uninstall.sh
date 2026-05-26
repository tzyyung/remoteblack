#!/bin/bash
set -e

APP_NAME="RemoteBlack"
INSTALL_PATH="/Applications/$APP_NAME.app"

killall "$APP_NAME" 2>/dev/null || true

if [ -d "$INSTALL_PATH" ]; then
    rm -rf "$INSTALL_PATH"
    echo "Removed $INSTALL_PATH"
else
    echo "$INSTALL_PATH not present, nothing to remove."
fi
