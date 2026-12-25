#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP="BKRS Lookup.app"
BIN="BKRSLookup"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/$APP/Contents/MacOS" "$TMP/$APP/Contents/Resources"
for arch in arm64 x86_64; do
    xcrun --sdk macosx swiftc -O -parse-as-library -target "$arch-apple-macos14.0" \
        BKRSLookup.swift ImageLookup.swift -o "$TMP/$arch"
done
xcrun lipo -create "$TMP/arm64" "$TMP/x86_64" -output "$TMP/$APP/Contents/MacOS/$BIN"
cp Info.plist "$TMP/$APP/Contents/Info.plist"
cp AppIcon.icns "$TMP/$APP/Contents/Resources/"
codesign --force --sign "${SIGN_ID:--}" "$TMP/$APP"
codesign --verify --strict --all-architectures "$TMP/$APP"
rm -rf "$APP"
mv "$TMP/$APP" "$APP"
echo "Готово: $APP"
