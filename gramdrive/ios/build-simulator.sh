#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
xcodebuild -project GramDrive.xcodeproj -scheme GramDrive \
  -configuration Debug -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$PWD/build" CODE_SIGNING_ALLOWED=NO build
app="$PWD/build/Build/Products/Debug-iphonesimulator/GramDrive.app"
test -x "$app/GramDrive"
ditto -c -k --keepParent "$app" "$PWD/build/GramDrive-iPhone-simulator.zip"
