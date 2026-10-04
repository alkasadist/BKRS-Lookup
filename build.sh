#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP="BKRS Lookup.app"
BIN="BKRSLookup"
ARCH="$(uname -m)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

xcrun --sdk macosx swiftc -O -parse-as-library \
    -target "$ARCH-apple-macos14.0" \
    BKRSLookup.swift -o "$APP/Contents/MacOS/$BIN"

cp Info.plist "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP"

echo "Готово: $APP ($ARCH)"
