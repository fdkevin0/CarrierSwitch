#!/usr/bin/env bash
# Build unsigned arm64 app and package three ad-hoc signed variants:
#   dist/CarrierSwitch.ipa               App Group (worse_query + hotd0g)
#   dist/CarrierSwitch-hotd0g-only.ipa   No App Group (hotd0g only)
#   dist/CarrierSwitch-trollstore.tipa   no-sandbox (TrollStore)
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

DIST="$ROOT/dist"
DERIVED="$ROOT/.build/DerivedData"
LOG="$ROOT/.build/build-release.log"
APP="$DERIVED/Build/Products/Release-iphoneos/CarrierSwitch.app"
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/CarrierSwitch-ipa-stage.XXXXXX")
trap 'rm -rf -- "$STAGE"' EXIT

mkdir -p "$ROOT/.build" "$DIST"

echo "› Building Release (arm64)..."
if ! xcodebuild -project CarrierSwitch.xcodeproj -scheme CarrierSwitch \
    -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
    -derivedDataPath "$DERIVED" CODE_SIGNING_ALLOWED=NO build > "$LOG" 2>&1; then
    tail -80 "$LOG" >&2
    exit 1
fi
[[ -x "$APP/CarrierSwitch" ]] || { echo "Missing app executable" >&2; exit 1; }

package_variant() {
    local name=$1 entitlements=$2 output=$3
    local dir="$STAGE/$name" app="$STAGE/$name/Payload/CarrierSwitch.app"
    mkdir -p "$dir/Payload"
    cp -R "$APP" "$dir/Payload/"
    xattr -cr "$app"
    codesign --force --sign - --timestamp=none --entitlements "$ROOT/CarrierSwitch/$entitlements" "$app" >/dev/null
    codesign --verify --deep --strict "$app"
    rm -f "$DIST/$output"
    (cd "$dir" && zip -qry -X "$DIST/$output" Payload)
    unzip -tqq "$DIST/$output"
}

package_variant standard   CarrierSwitch.entitlements            CarrierSwitch.ipa
package_variant hotdog     CarrierSwitch-NoGroup.entitlements    CarrierSwitch-hotd0g-only.ipa
package_variant trollstore CarrierSwitch-TrollStore.entitlements CarrierSwitch-trollstore.tipa

# Verify critical entitlements on each staged bundle before cleanup.
entitlements_of() { codesign -d --entitlements :- "$STAGE/$1/Payload/CarrierSwitch.app" 2>/dev/null; }
grep -q 'group.com.aaron.carrierswitch'            <<<"$(entitlements_of standard)"
! grep -q 'com.apple.private.security.no-sandbox'  <<<"$(entitlements_of standard)"
! grep -q 'com.apple.security.application-groups'  <<<"$(entitlements_of hotdog)"
grep -q 'com.apple.private.security.no-sandbox'    <<<"$(entitlements_of trollstore)"
grep -q 'platform-application'                     <<<"$(entitlements_of trollstore)"
grep -q 'CSWITCH000.com.aaron.carrierswitch'       <<<"$(entitlements_of trollstore)"

version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Info.plist")
build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Info.plist")
min_ios=$(/usr/libexec/PlistBuddy -c 'Print :MinimumOSVersion' "$APP/Info.plist")
{
    printf 'CarrierSwitch %s (%s)\nBundle ID: com.aaron.carrierswitch\nBuilt: %s\nMinimum iOS: %s\nArchitecture: arm64\n\n' \
        "$version" "$build" "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$min_ios"
    (cd "$ROOT" && shasum -a 256 dist/CarrierSwitch.ipa dist/CarrierSwitch-hotd0g-only.ipa dist/CarrierSwitch-trollstore.tipa)
} > "$DIST/BUILD-INFO.txt"

ls -lh "$DIST"/CarrierSwitch*.{ipa,tipa}
cat "$DIST/BUILD-INFO.txt"
