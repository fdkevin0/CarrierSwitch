#!/usr/bin/env bash
# Compile and run the Swift file engine + ObjC primitive tests with the macOS SDK.
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"
OUT="$ROOT/.build/host-tests"
mkdir -p "$OUT"

SDK=$(xcrun --sdk macosx --show-sdk-path)
CLANG_FLAGS=(
    -fobjc-arc -fmodules -fmodules-cache-path="$OUT/module-cache"
    -isysroot "$SDK" -Wall -Wextra -Werror
    -I"$ROOT/CarrierSwitch/Engine" -I"$ROOT/Vendor/WQAccess"
)

xcrun --sdk macosx clang "${CLANG_FLAGS[@]}" -c "$ROOT/CarrierSwitch/Engine/CarrierTelephony.m" -o "$OUT/CarrierTelephony.o"
xcrun --sdk macosx clang "${CLANG_FLAGS[@]}" -c "$ROOT/Vendor/WQAccess/WQAccess.m" -o "$OUT/WQAccess.o"
xcrun --sdk macosx clang "${CLANG_FLAGS[@]}" -c "$ROOT/Vendor/WQAccess/WQHotdog.m" -o "$OUT/WQHotdog.o"

xcrun --sdk macosx swiftc \
    -sdk "$SDK" \
    -parse-as-library \
    -import-objc-header "$ROOT/CarrierSwitch/CarrierSwitch-Bridging-Header.h" \
    -I "$ROOT/CarrierSwitch/Engine" \
    -I "$ROOT/Vendor/WQAccess" \
    "$ROOT/CarrierSwitch/Engine/CarrierEngine.swift" \
    "$ROOT/Tests/CarrierEngineTests.swift" \
    "$OUT/CarrierTelephony.o" \
    "$OUT/WQAccess.o" \
    "$OUT/WQHotdog.o" \
    -framework Foundation \
    -o "$OUT/CarrierEngineTests"

"$OUT/CarrierEngineTests"
