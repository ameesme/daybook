#!/bin/sh
# Runs the iCloud UI tests with a pretend iCloud, on a simulator of its own: it removes daybook from it first.
set -e
cd "$(dirname "$0")"
sim="${SIM:?name a simulator to use}"
id=$(xcrun simctl list devices available | grep -F "    $sim (" | grep -oE '[0-9A-F-]{36}' | tail -1)
shots=$(mktemp -d)
xcrun simctl boot "$id" 2>/dev/null || true
xcrun simctl bootstatus "$id" -b > /dev/null
xcrun simctl uninstall "$id" me.amees.daybook 2>/dev/null || true
xcrun simctl keychain "$id" reset
xcodegen generate > /dev/null
TEST_RUNNER_CLOUD_SHOTS="$shots" xcodebuild test -project daybook.xcodeproj -scheme daybook -destination "platform=iOS Simulator,id=$id" \
  -derivedDataPath build -only-testing:daybookUITests/CloudFlowTests 2>&1 | grep -E "error:|passed|failed|\*\* TEST" || true
echo "screenshots: $shots"
