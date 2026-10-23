#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP="BKRS Lookup.app"
BIN="BKRSLookup"
TARGET="$(uname -m)-apple-macos14.0"
SIGN_ID="${SIGN_ID:-$(security find-identity -p codesigning | grep -o '"Apple Development: [^"]*"' | head -1 | tr -d '"')}"
SIGN_ID="${SIGN_ID:--}"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

xcrun --sdk macosx swiftc -O -parse-as-library -target "$TARGET" \
    BKRSLookup.swift -o "$APP/Contents/MacOS/$BIN"

cp Info.plist "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign "$SIGN_ID" "$APP"

echo "Готово: $APP (подпись: $SIGN_ID)"
