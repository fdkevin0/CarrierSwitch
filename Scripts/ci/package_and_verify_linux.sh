#!/usr/bin/env bash
# Install (or verify cached) pinned SHA-256 rcodesign 0.29.0 on Linux ARM64,
# package all 3 CarrierSwitch .ipa/.tipa variants via Scripts/build_ipa.sh,
# and verify cryptographic signatures/entitlements via Scripts/verify_ipa.py.
set -euo pipefail

ROOT_REPO="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
RCODESIGN_VERSION="${RCODESIGN_VERSION:-0.29.0}"
RCODESIGN_URL="${RCODESIGN_URL:-https://github.com/indygreg/apple-platform-rs/releases/download/apple-codesign/0.29.0/apple-codesign-0.29.0-aarch64-unknown-linux-musl.tar.gz}"
RCODESIGN_SHA256="${RCODESIGN_SHA256:-4af92c87ddf52f5f2d1258a3b4e56c7dcb8f1b2468df744976c5f139e031961f}"
RCODESIGN_CACHE_DIR="${RCODESIGN_CACHE_DIR:-/tmp/idroid-cache/rcodesign}"
APP_PATH="${PREBUILT_APP_PATH:-${ROOT_REPO}/.build/idroid-dd/Build/Products/Release-iphoneos/CarrierSwitch.app}"
METRICS_FILE="${CI_METRICS_FILE:-}"
INSTALL_ONLY=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --rcodesign-dir) RCODESIGN_CACHE_DIR="$2"; shift 2 ;;
    --app-path) APP_PATH="$2"; shift 2 ;;
    --metrics-out) METRICS_FILE="$2"; shift 2 ;;
    --install-only) INSTALL_ONLY=1; shift ;;
    *) echo "error: unknown argument: $1" >&2; exit 2 ;;
  esac
done

install_rcodesign() {
  mkdir -p "$RCODESIGN_CACHE_DIR"
  local bin="${RCODESIGN_CACHE_DIR}/rcodesign"
  local stamp="${RCODESIGN_CACHE_DIR}/rcodesign.sha256"

  if [ -x "$bin" ] && [ -f "$stamp" ] && sha256sum -c "$stamp" >/dev/null 2>&1; then
    echo "[rcodesign] using verified cached binary (${RCODESIGN_VERSION}): ${bin}"
    return 0
  fi

  local tmp
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/rcodesign-dl.XXXXXX")"
  _RCODESIGN_TMP="$tmp"
  trap 'rm -rf -- "${_RCODESIGN_TMP:-}"' EXIT

  echo "[rcodesign] downloading pinned rcodesign ${RCODESIGN_VERSION}..."
  curl -fsSL --retry 5 --retry-all-errors --retry-delay 2 "$RCODESIGN_URL" -o "${tmp}/rcodesign.tar.gz"
  printf '%s  %s\n' "$RCODESIGN_SHA256" "${tmp}/rcodesign.tar.gz" | sha256sum -c -
  tar -xzf "${tmp}/rcodesign.tar.gz" -C "$tmp" --strip-components=1
  install -m 0755 "${tmp}/rcodesign" "$bin"
  sha256sum "$bin" > "$stamp"
  rm -rf -- "$tmp"
  _RCODESIGN_TMP=""
  trap - EXIT
  echo "[rcodesign] installed and pinned: $(cat "$stamp")"
}

T0="$(date +%s.%N)"
install_rcodesign

RCODESIGN_BIN="${RCODESIGN_CACHE_DIR}/rcodesign"
# Scrub RCODESIGN_* env vars before invoking rcodesign (figment rejects unknown RCODESIGN_* keys).
(
  bin="$RCODESIGN_BIN"
  for var in "${!RCODESIGN_@}"; do
    unset "$var"
  done
  exec "$bin" --version
)

if [ "$INSTALL_ONLY" -eq 1 ]; then
  exit 0
fi

[ -d "$APP_PATH" ] || { echo "error: prebuilt app bundle missing: $APP_PATH" >&2; exit 1; }

# Scripts/build_ipa.sh ad-hoc signs all 3 variants via rcodesign and verifies
# every variant cryptographically via Scripts/verify_ipa.py.
RCODESIGN_BIN="$RCODESIGN_BIN" PREBUILT_APP_PATH="$APP_PATH" "${ROOT_REPO}/Scripts/build_ipa.sh"

for pkg in CarrierSwitch.ipa CarrierSwitch-hotd0g-only.ipa CarrierSwitch-trollstore.tipa; do
  test -s "${ROOT_REPO}/dist/${pkg}"
done

T1="$(date +%s.%N)"
python3 - "$T0" "$T1" "$METRICS_FILE" <<'PYEOF'
import json, pathlib, sys

dt = max(0.0, round(float(sys.argv[2]) - float(sys.argv[1]), 3))
print(f"[timing] package_and_verify={dt}s", flush=True)
if sys.argv[3]:
    p = pathlib.Path(sys.argv[3])
    data = json.loads(p.read_text()) if p.exists() else {}
    data.setdefault("phases_sec", {})["package_and_verify"] = dt
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n")
PYEOF
