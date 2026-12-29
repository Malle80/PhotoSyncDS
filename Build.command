#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
trap 'echo "Build fehlgeschlagen. Bitte die Meldung darüber prüfen."; read -r -p "Enter zum Beenden"' ERR
app="Build/PhotoSync DS.app"
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/"
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macosx14.0" Sources/*.swift -o "$app/Contents/MacOS/PhotoSync DS"
codesign --force --sign - "$app"
codesign --verify "$app"
open "$app"
