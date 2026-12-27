#!/usr/bin/env bash
# Build (macOS) or take a prebuilt (--app-path / PREBUILT_APP_PATH) unsigned arm64 app
# and package three ad-hoc signed variants:
#   dist/CarrierSwitch.ipa               App Group (worse_query + hotd0g)
#   dist/CarrierSwitch-hotd0g-only.ipa   No App Group (hotd0g only)
#   dist/CarrierSwitch-trollstore.tipa   no-sandbox (TrollStore)
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

HOST_OS=$(uname -s)
case "$HOST_OS" in
    Darwin|Linux) ;;
    *)
        echo "Unsupported host OS: $HOST_OS (expected Darwin or Linux)" >&2
        exit 1
        ;;
esac

PREBUILT_APP_PATH="${PREBUILT_APP_PATH:-}"
RCODESIGN_BIN="${RCODESIGN_BIN:-rcodesign}"
[[ -n "${FORCE_SOFTWARE_RENDERER:-}" ]] && export FORCE_SOFTWARE_RENDERER

while [[ $# -gt 0 ]]; do
    case "$1" in
        --app-path)
            [[ $# -ge 2 ]] || { echo "Missing value for --app-path" >&2; exit 2; }
            PREBUILT_APP_PATH=$2
            shift 2
            ;;
        --app-path=*)
            PREBUILT_APP_PATH=${1#*=}
            shift
            ;;
        -h|--help)
            cat <<EOF
Usage: $0 [--app-path <path-to-CarrierSwitch.app>]

Environment variables:
  PREBUILT_APP_PATH         Use an already-built unsigned CarrierSwitch.app (required on Linux).
  RCODESIGN_BIN             Path to rcodesign binary on Linux (default: rcodesign).
  FORCE_SOFTWARE_RENDERER   Preserved for headless ikernel xcodebuild runs when set.
EOF
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

DIST="$ROOT/dist"
DERIVED="$ROOT/.build/DerivedData"
LOG="$ROOT/.build/build-release.log"
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/CarrierSwitch-ipa-stage.XXXXXX")
trap 'rm -rf -- "$STAGE"' EXIT

mkdir -p "$ROOT/.build" "$DIST"

resolve_xcconfig_settings() {
    python3 - "$ROOT/Config/Signing.xcconfig" <<'PY'
import os, re, sys
from pathlib import Path

def parse_xcconfig(path: Path, seen: set[Path], env: dict[str, str]) -> None:
    resolved = path.resolve()
    if resolved in seen:
        return
    seen.add(resolved)
    for raw_line in resolved.read_text(encoding="utf-8").splitlines():
        line = re.sub(r"//.*$", "", raw_line).strip()
        if not line:
            continue
        inc = re.match(r'^#include(\?)?\s+"([^"]+)"$', line)
        if inc:
            optional, rel = bool(inc.group(1)), inc.group(2)
            target = resolved.parent / rel
            if target.is_file():
                parse_xcconfig(target, seen, env)
            elif not optional:
                sys.exit(f"Missing required xcconfig include: {target}")
            continue
        m = re.match(r"^([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)$", line)
        if m:
            env[m.group(1)] = m.group(2).strip()

def expand(val: str, env: dict[str, str]) -> str:
    for _ in range(10):
        nxt = re.sub(r"\$\(([A-Za-z_][A-Za-z0-9_]*)\)", lambda m: env.get(m.group(1), ""), val)
        if nxt == val:
            return nxt
        val = nxt
    return val

values: dict[str, str] = {}
parse_xcconfig(Path(sys.argv[1]), set(), values)
for key in ("CARRIERSWITCH_BUNDLE_ID", "CARRIERSWITCH_APP_GROUP", "CARRIERSWITCH_TROLLSTORE_TEAM_ID"):
    if os.environ.get(key):
        values[key] = os.environ[key]
for key in ("CARRIERSWITCH_BUNDLE_ID", "CARRIERSWITCH_APP_GROUP", "CARRIERSWITCH_TROLLSTORE_TEAM_ID"):
    print(expand(values.get(key, ""), values))
PY
}

# Resolve signing identifiers from Config/Signing.xcconfig (and optional Signing.local.xcconfig).
if [[ "$HOST_OS" == "Darwin" && -z "$PREBUILT_APP_PATH" ]]; then
    BUILD_SETTINGS=$(xcodebuild -project CarrierSwitch.xcodeproj -scheme CarrierSwitch \
        -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
        -showBuildSettings 2>/dev/null)
    read_setting() {
        awk -v key="$1" '$1 == key && $2 == "=" { print $3; exit }' <<<"$BUILD_SETTINGS"
    }
    BUNDLE_ID=$(read_setting CARRIERSWITCH_BUNDLE_ID)
    APP_GROUP=$(read_setting CARRIERSWITCH_APP_GROUP)
    TROLLSTORE_TEAM_ID=$(read_setting CARRIERSWITCH_TROLLSTORE_TEAM_ID)
else
    XCCONFIG_VALUES=()
    while IFS= read -r line; do
        XCCONFIG_VALUES+=("$line")
    done < <(resolve_xcconfig_settings)
    BUNDLE_ID="${XCCONFIG_VALUES[0]:-}"
    APP_GROUP="${XCCONFIG_VALUES[1]:-}"
    TROLLSTORE_TEAM_ID="${XCCONFIG_VALUES[2]:-}"
fi
TROLLSTORE_APP_ID="${TROLLSTORE_TEAM_ID}.${BUNDLE_ID}"

[[ -n "$BUNDLE_ID" && -n "$APP_GROUP" && -n "$TROLLSTORE_TEAM_ID" ]] || {
    echo "Failed to resolve signing identifiers from Config/Signing.xcconfig" >&2
    exit 1
}

if [[ -n "$PREBUILT_APP_PATH" ]]; then
    APP="${PREBUILT_APP_PATH%/}"
    [[ -d "$APP" && -f "$APP/CarrierSwitch" && -f "$APP/Info.plist" ]] || {
        echo "Invalid prebuilt app bundle: $APP" >&2
        exit 1
    }
    echo "› Packaging prebuilt app (${HOST_OS}) for ${BUNDLE_ID}: ${APP}"
else
    if [[ "$HOST_OS" == "Linux" ]]; then
        echo "Linux packaging requires --app-path <path> or PREBUILT_APP_PATH=<path>" >&2
        exit 1
    fi
    APP="$DERIVED/Build/Products/Release-iphoneos/CarrierSwitch.app"
    echo "› Building Release (arm64) for ${BUNDLE_ID}..."
    if ! xcodebuild -project CarrierSwitch.xcodeproj -scheme CarrierSwitch \
        -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
        -derivedDataPath "$DERIVED" CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO build > "$LOG" 2>&1; then
        tail -80 "$LOG" >&2
        exit 1
    fi
    [[ -x "$APP/CarrierSwitch" ]] || { echo "Missing app executable" >&2; exit 1; }
fi

if [[ "$HOST_OS" == "Linux" ]]; then
    command -v "$RCODESIGN_BIN" >/dev/null 2>&1 || {
        echo "Missing rcodesign binary: $RCODESIGN_BIN (set RCODESIGN_BIN or add to PATH)" >&2
        exit 1
    }
fi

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
    cp -R "$APP" "$app"
    render_entitlements "$ROOT/CarrierSwitch/$entitlements" "$resolved_ent"
    if [[ "$HOST_OS" == "Darwin" ]]; then
        xattr -cr "$app"
        codesign --force --sign - --timestamp=none --entitlements "$resolved_ent" "$app" >/dev/null
        codesign --verify --deep --strict "$app"
    else
        rm -rf "$app/_CodeSignature"
        chmod +x "$app/CarrierSwitch"
        # rcodesign reads RCODESIGN_* env vars as figment config keys and rejects unknown fields.
        (
            rcodesign_bin="$RCODESIGN_BIN"
            for var in "${!RCODESIGN_@}"; do
                unset "$var"
            done
            exec "$rcodesign_bin" sign --entitlements-xml-file "$resolved_ent" "$app" >/dev/null
        )
    fi
    rm -f "$DIST/$output"
    (cd "$dir" && zip -qry -X "$DIST/$output" Payload)
    unzip -tqq "$DIST/$output"
}

package_variant standard   CarrierSwitch.entitlements            CarrierSwitch.ipa
package_variant hotdog     CarrierSwitch-NoGroup.entitlements    CarrierSwitch-hotd0g-only.ipa
package_variant trollstore CarrierSwitch-TrollStore.entitlements CarrierSwitch-trollstore.tipa

# Verify critical entitlements via Apple codesign on macOS before cleanup.
if [[ "$HOST_OS" == "Darwin" ]]; then
    entitlements_of() { codesign -d --entitlements :- "$STAGE/$1/Payload/CarrierSwitch.app" 2>/dev/null; }
    grep -q "$APP_GROUP"                                <<<"$(entitlements_of standard)"
    ! grep -q 'com.apple.private.security.no-sandbox'   <<<"$(entitlements_of standard)"
    ! grep -q 'com.apple.security.application-groups'   <<<"$(entitlements_of hotdog)"
    grep -q 'com.apple.private.security.no-sandbox'     <<<"$(entitlements_of trollstore)"
    grep -q 'platform-application'                      <<<"$(entitlements_of trollstore)"
    grep -q "$TROLLSTORE_APP_ID"                        <<<"$(entitlements_of trollstore)"
fi

# Independent cryptographic Mach-O / DER / CodeResources verification on both macOS and Linux.
python3 "$ROOT/Scripts/verify_ipa.py" \
    --variant standard \
    --bundle-id "$BUNDLE_ID" \
    --app-group "$APP_GROUP" \
    "$DIST/CarrierSwitch.ipa"
python3 "$ROOT/Scripts/verify_ipa.py" \
    --variant hotdog \
    --bundle-id "$BUNDLE_ID" \
    "$DIST/CarrierSwitch-hotd0g-only.ipa"
python3 "$ROOT/Scripts/verify_ipa.py" \
    --variant trollstore \
    --bundle-id "$BUNDLE_ID" \
    --trollstore-app-id "$TROLLSTORE_APP_ID" \
    "$DIST/CarrierSwitch-trollstore.tipa"

read_plist_key() {
    python3 - "$1" "$2" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    data = plistlib.load(f)
val = data.get(sys.argv[2])
if val is None:
    sys.exit(f"Missing key {sys.argv[2]} in {sys.argv[1]}")
print(val)
PY
}

sha256_files() {
    if command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$@"
    elif command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$@"
    else
        python3 - "$@" <<'PY'
import hashlib, sys
for path in sys.argv[1:]:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    print(f"{h.hexdigest()}  {path}")
PY
    fi
}

version=$(read_plist_key "$APP/Info.plist" CFBundleShortVersionString)
build=$(read_plist_key "$APP/Info.plist" CFBundleVersion)
min_ios=$(read_plist_key "$APP/Info.plist" MinimumOSVersion)
{
    printf 'CarrierSwitch %s (%s)\nBundle ID: %s\nBuilt: %s\nMinimum iOS: %s\nArchitecture: arm64\n\n' \
        "$version" "$build" "$BUNDLE_ID" "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$min_ios"
    (cd "$ROOT" && sha256_files dist/CarrierSwitch.ipa dist/CarrierSwitch-hotd0g-only.ipa dist/CarrierSwitch-trollstore.tipa)
} > "$DIST/BUILD-INFO.txt"

ls -lh "$DIST"/CarrierSwitch*.{ipa,tipa}
cat "$DIST/BUILD-INFO.txt"
