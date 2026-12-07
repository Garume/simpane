#!/bin/sh
# Runs the end-to-end suites against a throwaway simulator, which it creates and deletes.
# They send touches and keys, so they must never run against a simulator you are using.
#
#   tools/e2e.sh [path/to/simpane]     default: .build/release/simpane
#   SUITES="interact scroll" tools/e2e.sh   runs only those suites
set -eu
cd "$(dirname "$0")/.."
binary="${1:-$PWD/.build/release/simpane}"
[ -x "$binary" ] || { echo "Build first: swift build -c release" >&2; exit 1; }
runtime=$(xcrun simctl list runtimes | awk '/^iOS/ && !/unavailable/ { id = $NF } END { print id }')
[ -n "$runtime" ] || { echo "No iOS simulator runtime is installed." >&2; exit 1; }
output=$(mktemp -d)
udid=$(xcrun simctl create simpane-e2e com.apple.CoreSimulator.SimDeviceType.iPhone-17 "$runtime")
trap 'xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true; xcrun simctl delete "$udid" >/dev/null 2>&1 || true; rm -rf "$output"' EXIT INT TERM
status=0
suites="${SUITES:-power interact features e2e scroll}"
# The power suite wants the simulator shut down, and leaves it so: run it before the boot.
case " $suites " in *" power "*)
    echo "== power"
    python3 tools/e2e_power.py "$binary" "$udid" "$output/power" || status=1
    suites=$(echo " $suites " | sed 's/ power / /') ;;
esac
echo "Booting a throwaway iPhone 17 ($runtime)…"
xcrun simctl boot "$udid"
xcrun simctl bootstatus "$udid" -b >/dev/null
sleep 5
for suite in $suites; do
    echo "== $suite"
    case "$suite" in
        features|scroll) python3 "tools/$suite.py" "$binary" "$udid" || status=1 ;;
        *) python3 "tools/$suite.py" "$binary" "$udid" "$output/$suite" || status=1 ;;
    esac
done
exit $status
