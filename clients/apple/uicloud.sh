#!/bin/sh
# Runs the iCloud UI tests with a pretend iCloud, on a simulator of its own: it removes daybook from it first.
set -e
cd "$(dirname "$0")"
sim="${SIM:?name a simulator to use}"
shots=$(mktemp -d)
xcrun simctl boot "$sim" 2>/dev/null || true
xcrun simctl bootstatus "$sim" -b > /dev/null
xcrun simctl uninstall "$sim" me.amees.daybook 2>/dev/null || true
xcrun simctl keychain "$sim" reset
xcodegen generate > /dev/null
TEST_RUNNER_CLOUD_SHOTS="$shots" xcodebuild test -project daybook.xcodeproj -scheme daybook -destination "platform=iOS Simulator,name=$sim" \
  -derivedDataPath build -only-testing:daybookUITests/CloudFlowTests 2>&1 | grep -E "error:|passed|failed|\*\* TEST" || true
echo "screenshots: $shots"
