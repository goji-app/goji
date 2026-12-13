#!/usr/bin/env bash
# Package for re-signing with an Apple profile that permits Network Extensions and App Groups.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/build/sideload"
if [[ $# == 0 ]]; then
  bash Scripts/bootstrap.sh
  xcodebuild -project GojiVPN.xcodeproj -scheme GojiVPN -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$out/device" \
    CODE_SIGNING_ALLOWED=NO build
  set -- "$out/device/Build/Products/Release-iphoneos/GojiVPN.app"
fi
[[ $# == 1 && -d "$1/PlugIns/PacketTunnel.appex" ]] || {
  echo "Usage: $0 [path/to/unsigned/GojiVPN.app]" >&2
  exit 2
}

mkdir -p "$out"
stage=$(mktemp -d "$out/package.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
app="$stage/Payload/GojiVPN.app"
extension="$app/PlugIns/PacketTunnel.appex"
mkdir "$stage/Payload"
ditto "$1" "$app"

for bundle in "$app" "$extension"; do
  [[ ! -e "$bundle/embedded.mobileprovision" ]] || {
    echo "Expected an unsigned input bundle: $bundle" >&2
    exit 2
  }
done

app_group=$(plutil -extract GojiAppGroup raw -o - "$app/Info.plist")
for target in PacketTunnel GojiVPN; do
  bundle="$app"
  [[ $target == PacketTunnel ]] && bundle="$extension"
  entitlements="$stage/$target.entitlements"
  python3 - "Config/$target.entitlements" "$entitlements" "$app_group" <<'PY'
import plistlib
import sys
from pathlib import Path

source, output, group = sys.argv[1:]
entitlements = plistlib.loads(Path(source).read_bytes())
entitlements["com.apple.security.application-groups"] = [group]
Path(output).write_bytes(plistlib.dumps(entitlements))
PY
  # Re-signing tools read these entitlements from the executable's ad-hoc signature.
  codesign --force --sign - --generate-entitlement-der --entitlements "$entitlements" "$bundle"
done
codesign --verify --deep --strict "$app"

version=$(plutil -extract CFBundleShortVersionString raw -o - "$app/Info.plist")
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
archive="Goji-$version.ipa"
ditto -c -k --norsrc --keepParent "$stage/Payload" "$stage/$archive"
mv -f "$stage/$archive" "$out/$archive"
shasum -a 256 "$out/$archive"
