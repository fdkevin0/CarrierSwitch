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

# Resolve signing identifiers from Config/Signing.xcconfig (and optional Signing.local.xcconfig).
BUILD_SETTINGS=$(xcodebuild -project CarrierSwitch.xcodeproj -scheme CarrierSwitch \
    -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
    -showBuildSettings 2>/dev/null)
read_setting() {
    awk -v key="$1" '$1 == key && $2 == "=" { print $3; exit }' <<<"$BUILD_SETTINGS"
}

BUNDLE_ID=$(read_setting CARRIERSWITCH_BUNDLE_ID)
APP_GROUP=$(read_setting CARRIERSWITCH_APP_GROUP)
TROLLSTORE_TEAM_ID=$(read_setting CARRIERSWITCH_TROLLSTORE_TEAM_ID)
TROLLSTORE_APP_ID="${TROLLSTORE_TEAM_ID}.${BUNDLE_ID}"

[[ -n "$BUNDLE_ID" && -n "$APP_GROUP" && -n "$TROLLSTORE_TEAM_ID" ]] || {
    echo "Failed to resolve signing identifiers from Config/Signing.xcconfig" >&2
    exit 1
}

echo "› Building Release (arm64) for ${BUNDLE_ID}..."
if ! xcodebuild -project CarrierSwitch.xcodeproj -scheme CarrierSwitch \
    -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
    -derivedDataPath "$DERIVED" CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO build > "$LOG" 2>&1; then
    tail -80 "$LOG" >&2
    exit 1
fi
[[ -x "$APP/CarrierSwitch" ]] || { echo "Missing app executable" >&2; exit 1; }

render_entitlements() {
    local template=$1 dest=$2
    sed \
        -e "s|\$(CARRIERSWITCH_APP_GROUP)|${APP_GROUP}|g" \
        -e "s|\$(CARRIERSWITCH_TROLLSTORE_TEAM_ID)|${TROLLSTORE_TEAM_ID}|g" \
        -e "s|\$(CARRIERSWITCH_BUNDLE_ID)|${BUNDLE_ID}|g" \
        "$template" > "$dest"
}

package_variant() {
    local name=$1 entitlements=$2 output=$3
    local dir="$STAGE/$name" app="$STAGE/$name/Payload/CarrierSwitch.app"
    local resolved_ent="$STAGE/$name.entitlements"
    mkdir -p "$dir/Payload"
    cp -R "$APP" "$dir/Payload/"
    xattr -cr "$app"
    render_entitlements "$ROOT/CarrierSwitch/$entitlements" "$resolved_ent"
    codesign --force --sign - --timestamp=none --entitlements "$resolved_ent" "$app" >/dev/null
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
grep -q "$APP_GROUP"                                <<<"$(entitlements_of standard)"
! grep -q 'com.apple.private.security.no-sandbox'   <<<"$(entitlements_of standard)"
! grep -q 'com.apple.security.application-groups'   <<<"$(entitlements_of hotdog)"
grep -q 'com.apple.private.security.no-sandbox'     <<<"$(entitlements_of trollstore)"
grep -q 'platform-application'                      <<<"$(entitlements_of trollstore)"
grep -q "$TROLLSTORE_APP_ID"                        <<<"$(entitlements_of trollstore)"

version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Info.plist")
build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Info.plist")
min_ios=$(/usr/libexec/PlistBuddy -c 'Print :MinimumOSVersion' "$APP/Info.plist")
{
    printf 'CarrierSwitch %s (%s)\nBundle ID: %s\nBuilt: %s\nMinimum iOS: %s\nArchitecture: arm64\n\n' \
        "$version" "$build" "$BUNDLE_ID" "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$min_ios"
    (cd "$ROOT" && shasum -a 256 dist/CarrierSwitch.ipa dist/CarrierSwitch-hotd0g-only.ipa dist/CarrierSwitch-trollstore.tipa)
} > "$DIST/BUILD-INFO.txt"

ls -lh "$DIST"/CarrierSwitch*.{ipa,tipa}
cat "$DIST/BUILD-INFO.txt"
