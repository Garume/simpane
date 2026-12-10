#!/bin/sh
# Runs the e2e.com suite (e2e/) against a throwaway iPhone 17, which it creates and deletes.
# simpane sends the touches and keys; e2e checks the result in Settings, with no AI model.
#
#   tools/e2ecom.sh [path/to/simpane]     default: .build/release/simpane
#
# Needs Node 22.22.3+ or 24.8+ and `npm ci` in e2e/. agent-device keeps its own state in a
# temporary folder, so a daemon another tool runs from ~/.agent-device is left alone.
set -eu
cd "$(dirname "$0")/.."
root=$PWD
binary="${1:-$PWD/.build/release/simpane}"
[ -x "$binary" ] || { echo "Build first: swift build -c release" >&2; exit 1; }
runtime=$(xcrun simctl list runtimes | awk '/^iOS/ && !/unavailable/ && $NF !~ /-iPhone[0-9]/ { id = $NF } END { print id }')
udid=$(xcrun simctl create simpane-e2ecom com.apple.CoreSimulator.SimDeviceType.iPhone-17 "$runtime")
state=$(mktemp -d)
cleanup() {
    (cd "$root/e2e" && AGENT_DEVICE_HOME="$state" AGENT_DEVICE_STATE_DIR="$state" npx agent-device daemon stop >/dev/null 2>&1) || true
    xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
    xcrun simctl delete "$udid" >/dev/null 2>&1 || true
    [ -n "${KEEP_STATE:-}" ] && echo "agent-device state kept in $state" || rm -rf "$state"
}
trap cleanup EXIT INT TERM
# English before the first boot: a new simulator follows the Mac's language, and the checks find
# rows by their English names. (It takes the Mac's keyboard all the same; see the typing test.)
prefs="$HOME/Library/Developer/CoreSimulator/Devices/$udid/data/Library/Preferences/.GlobalPreferences.plist"
mkdir -p "$(dirname "$prefs")"
defaults write "$prefs" AppleLanguages -array en
defaults write "$prefs" AppleLocale en_US
echo "Booting a throwaway iPhone 17 ($runtime)…"
xcrun simctl boot "$udid"
xcrun simctl bootstatus "$udid" -b >/dev/null
until xcrun simctl launch "$udid" com.apple.Preferences >/dev/null 2>&1; do sleep 2; done
xcrun simctl terminate "$udid" com.apple.Preferences >/dev/null 2>&1 || true
sleep 3
cd e2e
SIMPANE_BINARY="$binary" SIMPANE_UDID="$udid" AGENT_DEVICE_HOME="$state" AGENT_DEVICE_STATE_DIR="$state" E2E_TELEMETRY_DISABLED=1 \
    npx e2e run --target ios --device "$udid"
