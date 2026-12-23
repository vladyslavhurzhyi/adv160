#!/usr/bin/env bash
# Build unsigned IPA for signing/installing with Sideloadly on macOS.
set -euo pipefail
cd "$(dirname "$0")"
if [[ "$(uname -s)" != Darwin ]]; then
  echo 'Requires macOS with full Xcode and XcodeGen.' >&2
  exit 1
fi
command -v xcodebuild >/dev/null
command -v xcodegen >/dev/null || { echo 'Install XcodeGen first: brew install xcodegen' >&2; exit 1; }
xcodegen generate
xcodebuild -project ScooterLink.xcodeproj -scheme ScooterLink \
  -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath "$PWD/build/adv160" CODE_SIGNING_ALLOWED=NO build
APP="$PWD/build/adv160/Build/Products/Release-iphoneos/ScooterLink.app"
[[ -d "$APP" ]] || { echo 'Built app missing' >&2; exit 1; }
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
mkdir "$STAGE/Payload"
ditto "$APP" "$STAGE/Payload/ScooterLink.app"
mkdir -p "$PWD/build"
OUTPUT="$PWD/build/ADV160-Link-0.4-build6-unsigned.ipa"
ditto -c -k --keepParent "$STAGE/Payload" "$OUTPUT"
unzip -tq "$OUTPUT"
echo "Unsigned IPA (sign with Sideloadly): $OUTPUT"
