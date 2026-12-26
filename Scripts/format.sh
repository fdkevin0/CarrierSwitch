#!/usr/bin/env bash
# Format and lint Swift source files using the toolchain's standard `swift format`.
# Usage:
#   ./Scripts/format.sh          # Format in place and run strict lint
#   ./Scripts/format.sh --check  # Verify formatting and strict lint without modifying files
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

CONFIG="$ROOT/.swift-format"
TARGETS=(
    CarrierSwitch
    Tests
    Packages/CarrierSwitchCore/Package.swift
    Packages/CarrierSwitchCore/Sources
    Packages/CarrierSwitchCore/Tests
    Packages/WQAccess/Package.swift
)

case "${1:-}" in
    "")
        swift format --configuration "$CONFIG" --in-place --recursive "${TARGETS[@]}"
        swift format lint --configuration "$CONFIG" --strict --recursive "${TARGETS[@]}"
        ;;
    --check)
        swift format lint --configuration "$CONFIG" --strict --recursive "${TARGETS[@]}"
        DIFF_FAILURES=0
        while IFS= read -r -d '' file; do
            if ! diff -u "$file" <(swift format --configuration "$CONFIG" "$file"); then
                DIFF_FAILURES=1
            fi
        done < <(find "${TARGETS[@]}" -name '*.swift' -print0)
        if [[ "$DIFF_FAILURES" -ne 0 ]]; then
            echo "Swift formatting drift detected. Run ./Scripts/format.sh" >&2
            exit 1
        fi
        ;;
    *)
        echo "Usage: $0 [--check]" >&2
        exit 2
        ;;
esac
