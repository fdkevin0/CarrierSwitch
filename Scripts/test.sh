#!/usr/bin/env bash
# Unified test runner for CarrierSwitch.
# Usage:
#   ./Scripts/test.sh unit      # Fast native macOS unit tests via swift test (CarrierSwitchCoreTests)
#   ./Scripts/test.sh sim-unit  # iOS Simulator Unit Test Plan (CarrierSwitchCoreTests)
#   ./Scripts/test.sh ui        # iOS Simulator UI Tests only (CarrierSwitchUITests)
#   ./Scripts/test.sh all       # iOS Simulator Full Test Plan (CarrierSwitchCoreTests + CarrierSwitchUITests)
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

MODE=${1:-all}
TEST_PLAN=""
ONLY_UI=0

case "$MODE" in
    unit)
        echo "› Running native unit tests (Packages/CarrierSwitchCore)..."
        exec swift test --package-path "$ROOT/Packages/CarrierSwitchCore"
        ;;
    sim-unit)
        TEST_PLAN="Unit"
        ;;
    ui)
        TEST_PLAN="Full"
        ONLY_UI=1
        ;;
    all)
        TEST_PLAN="Full"
        ;;
    *)
        echo "Usage: $0 [unit|sim-unit|ui|all]" >&2
        exit 2
        ;;
esac

resolve_simulator_udid() {
    if [[ -n "${SIMULATOR_UDID:-}" ]]; then
        echo "$SIMULATOR_UDID"
        return
    fi
    xcrun simctl list devices available -j | python3 -c '
import json, sys
data = json.load(sys.stdin)
booted, fallback = None, None
for runtime, devices in sorted(data["devices"].items(), reverse=True):
    if "iOS" not in runtime:
        continue
    for d in devices:
        if not d.get("isAvailable", True) or "iPhone" not in d.get("name", ""):
            continue
        if d.get("state") == "Booted" and booted is None:
            booted = d["udid"]
        if fallback is None:
            fallback = d["udid"]
print(booted or fallback or "")
'
}

UDID=$(resolve_simulator_udid)
if [[ -z "$UDID" ]]; then
    echo "No available iPhone simulator runtime found." >&2
    exit 1
fi

XCODEBUILD_ARGS=(
    test
    -project CarrierSwitch.xcodeproj
    -scheme CarrierSwitch
    -testPlan "$TEST_PLAN"
    -destination "platform=iOS Simulator,id=$UDID"
    -derivedDataPath "$ROOT/.build/DerivedData"
    CODE_SIGNING_ALLOWED=NO
)

if [[ "$ONLY_UI" -eq 1 ]]; then
    XCODEBUILD_ARGS+=(-only-testing:CarrierSwitchUITests)
fi

if [[ "${CI:-}" == "true" ]]; then
    echo "› Waiting for simulator $UDID to finish booting..."
    xcrun simctl boot "$UDID" >/dev/null 2>&1 || true
    xcrun simctl bootstatus "$UDID" -b >/dev/null 2>&1 || true
fi

if [[ "${CI:-}" == "true" || "${XCODEBUILD_FAST:-0}" == "1" ]]; then
    XCODEBUILD_ARGS+=(
        -enableCodeCoverage NO
        COMPILER_INDEX_STORE_ENABLE=NO
        DEBUG_INFORMATION_FORMAT=dwarf
    )
fi

if [[ "${CI:-}" == "true" ]]; then
    XCODEBUILD_ARGS+=(
        -retry-tests-on-failure
        -test-iterations 2
    )
fi

echo "› Running Xcode Test Plan '$TEST_PLAN' ($MODE) on simulator $UDID..."
xcodebuild "${XCODEBUILD_ARGS[@]}"
