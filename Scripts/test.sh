#!/usr/bin/env bash
# Unified test runner for CarrierSwitch.
# Usage:
#   ./Scripts/test.sh unit   # WQAccess package tests + iOS Simulator Unit Test Plan
#   ./Scripts/test.sh all    # WQAccess package tests + Full Test Plan (Unit + UI, en + zh-Hans)
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

MODE=${1:-all}
case "$MODE" in
    unit) TEST_PLAN="Unit" ;;
    all)  TEST_PLAN="Full" ;;
    *)
        echo "Usage: $0 [unit|all]" >&2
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

echo "› Running WQAccess package tests..."
swift test --package-path Packages/WQAccess

UDID=$(resolve_simulator_udid)
if [[ -z "$UDID" ]]; then
    echo "No available iPhone simulator runtime found." >&2
    exit 1
fi

echo "› Running Xcode Test Plan '$TEST_PLAN' on simulator $UDID..."
xcodebuild test \
    -project CarrierSwitch.xcodeproj \
    -scheme CarrierSwitch \
    -testPlan "$TEST_PLAN" \
    -destination "platform=iOS Simulator,id=$UDID" \
    -derivedDataPath "$ROOT/.build/DerivedData" \
    CODE_SIGNING_ALLOWED=NO
