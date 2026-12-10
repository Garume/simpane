#!/bin/sh
# Runs the end-to-end suites against a throwaway simulator, which it creates and deletes.
# They send touches and keys, so they must never run against a simulator you are using.
#
#   tools/e2e.sh [path/to/simpane]     default: .build/release/simpane
#   SUITES="interact scroll" tools/e2e.sh   runs only those suites (power interact features e2e scroll duo)
set -eu
cd "$(dirname "$0")/.."
binary="${1:-$PWD/.build/release/simpane}"
[ -x "$binary" ] || { echo "Build first: swift build -c release" >&2; exit 1; }
# The newest iOS runtime, skipping ones made for a single device (Xcode 27 ships iOS-27-2-iPhone19-4).
runtime=$(xcrun simctl list runtimes | awk '/^iOS/ && !/unavailable/ && $NF !~ /-iPhone[0-9]/ { id = $NF } END { print id }')
[ -n "$runtime" ] || { echo "No iOS simulator runtime is installed." >&2; exit 1; }
output=$(mktemp -d)
udid=$(xcrun simctl create simpane-e2e com.apple.CoreSimulator.SimDeviceType.iPhone-17 "$runtime")
duo_udid=""
trap 'for u in "$udid" $duo_udid; do xcrun simctl shutdown "$u" >/dev/null 2>&1 || true; xcrun simctl delete "$u" >/dev/null 2>&1 || true; done; rm -rf "$output"' EXIT INT TERM
# Waits until SpringBoard can start apps: bootstatus returns before it can (22 s early on Xcode 26,
# longer in a VM), and until then URLs time out and the first touches are lost.
wait_ready() {
    tries=0
    until xcrun simctl launch "$1" com.apple.Preferences >/dev/null 2>&1; do
        tries=$((tries + 1)); [ $tries -lt 90 ] || { echo "The simulator never became ready." >&2; exit 1; }
        sleep 2
    done
    xcrun simctl terminate "$1" com.apple.Preferences >/dev/null 2>&1 || true
    sleep 3
}
status=0
suites="${SUITES:-power interact features e2e scroll duo}"
# The iPhone Duo suite needs its own device (Xcode 27): run it last, on a second throwaway simulator.
duo=0
case " $suites " in *" duo "*) duo=1; suites=$(echo " $suites " | sed 's/ duo / /') ;; esac
# The power suite wants the simulator shut down, and leaves it so: run it before the boot.
case " $suites " in *" power "*)
    echo "== power"
    python3 tools/e2e_power.py "$binary" "$udid" "$output/power" || status=1
    suites=$(echo " $suites " | sed 's/ power / /') ;;
esac
echo "Booting a throwaway iPhone 17 ($runtime)…"
xcrun simctl boot "$udid"
xcrun simctl bootstatus "$udid" -b >/dev/null
wait_ready "$udid"
for suite in $suites; do
    echo "== $suite"
    case "$suite" in
        features|scroll) python3 "tools/$suite.py" "$binary" "$udid" || status=1 ;;
        *) python3 "tools/$suite.py" "$binary" "$udid" "$output/$suite" || status=1 ;;
    esac
done
if [ $duo = 1 ]; then
    echo "== duo"
    duo_runtime=$(xcrun simctl list runtimes | awk '/^iOS/ && !/unavailable/ && $NF ~ /-iPhone[0-9]/ { id = $NF } END { print id }')
    if xcrun simctl list devicetypes | grep -q 'SimDeviceType.iPhone-Duo' && [ -n "$duo_runtime" ]; then
        xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
        duo_udid=$(xcrun simctl create simpane-e2e-duo com.apple.CoreSimulator.SimDeviceType.iPhone-Duo "$duo_runtime")
        echo "Booting a throwaway iPhone Duo ($duo_runtime)…"
        xcrun simctl boot "$duo_udid"
        xcrun simctl bootstatus "$duo_udid" -b >/dev/null
        wait_ready "$duo_udid"
        sleep 15   # a first boot keeps SpringBoard busy a while longer (widgets, indexing)
        python3 tools/e2e_duo.py "$binary" "$duo_udid" "$output/duo" || status=1
    else
        echo "skipped: this Xcode has no iPhone Duo (it came with Xcode 27)"
    fi
fi
exit $status
