#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
SIGN_ID=- ./build.sh
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "BKRS Lookup.app" "$STAGE/BKRS Lookup.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -ov -volname "BKRS Lookup" -srcfolder "$STAGE" \
    -fs HFS+ -format UDZO "BKRS-Lookup.dmg"
hdiutil verify "BKRS-Lookup.dmg"
