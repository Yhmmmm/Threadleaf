#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
output="${1:-dist}"
app="$output/Threadleaf.app"
icons=.build/Threadleaf.iconset
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$icons"
swift Tools/Icon.swift "$icons"
iconutil -c icns "$icons" -o "$app/Contents/Resources/Threadleaf.icns"
cp Tools/Info.plist "$app/Contents/Info.plist"
ditto Sources/Threadleaf/Marked "$app/Contents/Resources/Marked"
cp .build/release/Threadleaf "$app/Contents/MacOS/Threadleaf"
strip -S -x "$app/Contents/MacOS/Threadleaf"
codesign --force --sign - "$app"
codesign --verify --strict --verbose=2 "$app"
ditto -c -k --keepParent "$app" "$output/Threadleaf.zip"
