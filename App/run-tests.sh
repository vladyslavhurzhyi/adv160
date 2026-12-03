#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ "$(uname -s)" != Darwin ]]; then
  echo 'Protocol tests require macOS/Xcode (Apple Security, SwiftUI and AVFoundation).' >&2
  exit 1
fi
TEST_DIR=$(mktemp -d)
trap 'rm -rf "$TEST_DIR"' EXIT
xcrun swiftc Sources/SABProtocol.swift Sources/SABCrypto.swift Sources/DashScreen.swift \
  Sources/MediaControl.swift Sources/VolumeStep.swift Sources/DashManeuver.swift Sources/RideState.swift Sources/ReconnectPolicy.swift Tests/main.swift -o "$TEST_DIR/protocol-tests"
"$TEST_DIR/protocol-tests"
