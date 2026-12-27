#!/usr/bin/env bash
# Boot ikernel ONCE over stacked SquashFS + OverlayFS as uid 501 (darwin), running:
#   1. uid 501 identity & patched chmod 000 EACCES enforcement check
#   2. ./Scripts/format.sh --check
#   3. FORCE_SOFTWARE_RENDERER=1 xcodebuild build -sdk iphoneos (Release, .build/idroid-dd)
#   4. swift test --package-path Packages/CarrierSwitchCore --scratch-path .build/swiftpm
# Emits phase timings and verifies compiled CarrierSwitch.app outputs.
set -euo pipefail

MERGED_ROOT="${IDROID_MERGED_ROOT:-/tmp/idroid-mount/merged}"
IKERNEL="${IDROID_IKERNEL:-/tmp/idroid-cache/bin/ikernel}"
TIMEOUT="${GUEST_TIMEOUT_SEC:-420}"
BOOT_TIMEOUT_SEC="${GUEST_BOOT_TIMEOUT_SEC:-25}"
MAX_BOOT_ATTEMPTS="${GUEST_MAX_BOOT_ATTEMPTS:-3}"
METRICS_FILE="${CI_METRICS_FILE:-}"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --merged-root) MERGED_ROOT="$2"; shift 2 ;;
    --ikernel) IKERNEL="$2"; shift 2 ;;
    --timeout) TIMEOUT="$2"; shift 2 ;;
    --metrics-out) METRICS_FILE="$2"; shift 2 ;;
    *) echo "error: unknown argument: $1" >&2; exit 2 ;;
  esac
done

[ -d "$MERGED_ROOT" ] || { echo "error: merged rootfs missing: $MERGED_ROOT" >&2; exit 1; }
[ -x "$IKERNEL" ] || { echo "error: ikernel binary missing: $IKERNEL" >&2; exit 1; }

# Accept Xcode license once as root before booting headless uid 501 launchd.
"$IKERNEL" --root "$MERGED_ROOT" --panel-port 0 /bin/sh -c \
  'export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer HOME=/var/root; /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild -license accept || true'

GUEST_SCRIPT="${MERGED_ROOT}/Users/darwin/run.sh"
GUEST_LOG="${MERGED_ROOT}/Users/darwin/run.log"
GUEST_RC="${MERGED_ROOT}/Users/darwin/run.rc"
LAUNCHD_LOG="/tmp/ikernel-launchd.log"

cat <<'SCRIPT' > "$GUEST_SCRIPT"
#!/bin/bash
exec > /Users/darwin/run.log 2>&1
set -euo pipefail
umask 0022
export HOME=/Users/darwin
export USER=darwin
export LOGNAME=darwin
export TMPDIR=/private/tmp
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export NSUnbufferedIO=YES
export GIT_TERMINAL_PROMPT=0
export PATH=/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin:/Applications/Xcode.app/Contents/Developer/usr/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin

mkdir -p /Users/darwin/Library/Caches /Users/darwin/Library/Developer/Xcode
cd /Users/darwin/workspace

write_rc() {
  local rc=$?
  echo "$rc" > /Users/darwin/run.rc.tmp
  mv -f /Users/darwin/run.rc.tmp /Users/darwin/run.rc
}
trap write_rc EXIT

now_ts() {
  /Applications/Xcode.app/Contents/Developer/usr/bin/python3 -c "import time; print(round(time.time(), 3))" 2>/dev/null || /bin/date +%s
}

TS_FILE="/Users/darwin/workspace/.build/guest-phase-ts.txt"
mkdir -p /Users/darwin/workspace/.build
: > "$TS_FILE"
echo "guest_ready=$(now_ts)" >> "$TS_FILE"

# Phase 1: uid 501 identity, toolchain info, and patched chmod 000 EACCES enforcement.
echo "uid=$(id -u) gid=$(id -g) user=$(id -un) home=$HOME"
test "$(id -u)" -eq 501
sw_vers
xcodebuild -version
xcrun --sdk iphoneos --show-sdk-version

TMPD="$(mktemp -d /private/tmp/perm-check.XXXXXX)"
mkdir -p "$TMPD/sub"
touch "$TMPD/sub/file"
chmod 000 "$TMPD/sub"
if /bin/ls "$TMPD/sub" >/dev/null 2>&1; then
  echo "ERROR: open(O_RDONLY) succeeded on chmod 000 directory" >&2
  chmod 755 "$TMPD/sub"; rm -rf "$TMPD"; exit 1
fi
if /usr/bin/stat "$TMPD/sub/file" >/dev/null 2>&1; then
  echo "ERROR: lstat succeeded inside chmod 000 parent directory" >&2
  chmod 755 "$TMPD/sub"; rm -rf "$TMPD"; exit 1
fi
/usr/bin/stat "$TMPD/sub" >/dev/null
chmod 755 "$TMPD/sub"
rm -rf "$TMPD"
echo "[guest] uid 501 + chmod 000 EACCES verified"
echo "env_check_end=$(now_ts)" >> "$TS_FILE"

# Phase 2: Swift formatting & lint check.
echo "[guest] phase 2: format.sh --check"
./Scripts/format.sh --check
echo "format_end=$(now_ts)" >> "$TS_FILE"

# Phase 3: Release iOS app build (software renderer, incremental DerivedData).
echo "[guest] phase 3: xcodebuild Release arm64"
FORCE_SOFTWARE_RENDERER=1 xcodebuild build \
  -project CarrierSwitch.xcodeproj \
  -scheme CarrierSwitch \
  -configuration Release \
  -sdk iphoneos \
  -destination "generic/platform=iOS" \
  -derivedDataPath .build/idroid-dd \
  CODE_SIGNING_ALLOWED=NO \
  COMPILER_INDEX_STORE_ENABLE=NO
echo "xcodebuild_end=$(now_ts)" >> "$TS_FILE"

# Phase 4: SwiftPM CarrierSwitchCore unit tests as guest uid 501.
echo "[guest] phase 4: swift test CarrierSwitchCore"
test "$(id -u)" -eq 501
swift test --package-path Packages/CarrierSwitchCore --scratch-path .build/swiftpm
echo "unit_tests_end=$(now_ts)" >> "$TS_FILE"
SCRIPT

chmod 755 "$GUEST_SCRIPT"

IK_PID=""
cleanup_ikernel() {
  if [ -n "${IK_PID:-}" ]; then
    kill -TERM -"$IK_PID" 2>/dev/null || true
    sleep 0.2
    kill -KILL -"$IK_PID" 2>/dev/null || true
    wait "$IK_PID" 2>/dev/null || true
    IK_PID=""
  fi
}
trap cleanup_ikernel EXIT

RC=""
for ((attempt = 1; attempt <= MAX_BOOT_ATTEMPTS; attempt++)); do
  rm -f "$GUEST_LOG" "$GUEST_RC" "${GUEST_RC}.tmp"
  T_HOST_START="$(date +%s.%N)"
  setsid "$IKERNEL" --root "$MERGED_ROOT" --panel-port 0 /sbin/launchd > "$LAUNCHD_LOG" 2>&1 &
  IK_PID=$!

  LAST_LINES=0
  START_TS="$(date +%s)"
  GUEST_BOOTED=0
  BOOT_RETRY=0
  while true; do
    NOW="$(date +%s)"
    ELAPSED=$((NOW - START_TS))
    if [ -f "$GUEST_LOG" ]; then
      GUEST_BOOTED=1
      CUR_LINES="$(wc -l < "$GUEST_LOG" || echo 0)"
      if [ "$CUR_LINES" -gt "$LAST_LINES" ]; then
        sed -n "$((LAST_LINES + 1)),${CUR_LINES}p" "$GUEST_LOG"
        LAST_LINES="$CUR_LINES"
      fi
    fi
    if [ -f "$GUEST_RC" ]; then
      if [ -f "$GUEST_LOG" ]; then
        CUR_LINES="$(wc -l < "$GUEST_LOG" || echo 0)"
        if [ "$CUR_LINES" -gt "$LAST_LINES" ]; then
          sed -n "$((LAST_LINES + 1)),${CUR_LINES}p" "$GUEST_LOG"
        fi
      fi
      RC="$(cat "$GUEST_RC")"
      echo "[run_guest_ci] guest exited with status ${RC} after ${ELAPSED}s"
      break
    fi
    if ! kill -0 "$IK_PID" 2>/dev/null; then
      if [ "$GUEST_BOOTED" -eq 0 ] && [ "$attempt" -lt "$MAX_BOOT_ATTEMPTS" ]; then
        echo "[run_guest_ci] launchd boot attempt ${attempt}/${MAX_BOOT_ATTEMPTS} stalled (no guest log; ikernel exited after ${ELAPSED}s); retrying..." >&2
        BOOT_RETRY=1
        break
      fi
      echo "[run_guest_ci] ERROR: ikernel exited unexpectedly after ${ELAPSED}s" >&2
      echo "[run_guest_ci] --- launchd.log tail ---" >&2
      tail -n 60 "$LAUNCHD_LOG" >&2 || true
      exit 1
    fi
    if [ "$GUEST_BOOTED" -eq 0 ] && [ "$ELAPSED" -ge "$BOOT_TIMEOUT_SEC" ]; then
      if [ "$attempt" -lt "$MAX_BOOT_ATTEMPTS" ]; then
        echo "[run_guest_ci] launchd boot attempt ${attempt}/${MAX_BOOT_ATTEMPTS} stalled (no guest log after ${BOOT_TIMEOUT_SEC}s); retrying..." >&2
        BOOT_RETRY=1
        break
      fi
      echo "[run_guest_ci] ERROR: launchd boot stalled on all ${MAX_BOOT_ATTEMPTS} attempts (no guest log after ${BOOT_TIMEOUT_SEC}s)" >&2
      echo "[run_guest_ci] --- active processes ---" >&2
      ps -eo pid,ppid,pgid,stat,etimes,comm --sort=pid 2>/dev/null | tail -n 80 >&2 || true
      echo "[run_guest_ci] --- launchd.log tail ---" >&2
      tail -n 60 "$LAUNCHD_LOG" >&2 || true
      exit 124
    fi
    if [ "$ELAPSED" -ge "$TIMEOUT" ]; then
      echo "[run_guest_ci] ERROR: timed out after ${TIMEOUT}s" >&2
      echo "[run_guest_ci] --- active processes ---" >&2
      ps -eo pid,ppid,pgid,stat,etimes,comm --sort=pid 2>/dev/null | tail -n 80 >&2 || true
      echo "[run_guest_ci] --- launchd.log tail ---" >&2
      tail -n 60 "$LAUNCHD_LOG" >&2 || true
      if [ -f "$GUEST_LOG" ]; then
        echo "[run_guest_ci] --- run.log tail ---" >&2
        tail -n 40 "$GUEST_LOG" >&2 || true
      fi
      exit 124
    fi
    sleep 0.2
  done

  cleanup_ikernel
  if [ "$BOOT_RETRY" -eq 1 ]; then
    continue
  fi
  break
done
trap - EXIT

if [ "$RC" != "0" ]; then
  exit "$RC"
fi

T_HOST_END="$(date +%s.%N)"
python3 - "$T_HOST_START" "$T_HOST_END" .build/guest-phase-ts.txt "$METRICS_FILE" <<'PYEOF'
import json, pathlib, sys

t_start, t_end = float(sys.argv[1]), float(sys.argv[2])
ts_path = pathlib.Path(sys.argv[3])
metrics_path = pathlib.Path(sys.argv[4]) if sys.argv[4] else None

ts = {}
if ts_path.exists():
    for line in ts_path.read_text().splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            ts[k.strip()] = float(v.strip())

phases = {"guest_total": max(0.0, round(t_end - t_start, 3))}
if "guest_ready" in ts:
    phases["launchd_boot"] = max(0.0, round(ts["guest_ready"] - t_start, 3))
if "guest_ready" in ts and "env_check_end" in ts:
    phases["env_check"] = max(0.0, round(ts["env_check_end"] - ts["guest_ready"], 3))
if "env_check_end" in ts and "format_end" in ts:
    phases["format"] = max(0.0, round(ts["format_end"] - ts["env_check_end"], 3))
if "format_end" in ts and "xcodebuild_end" in ts:
    phases["xcodebuild"] = max(0.0, round(ts["xcodebuild_end"] - ts["format_end"], 3))
if "xcodebuild_end" in ts and "unit_tests_end" in ts:
    phases["unit_tests"] = max(0.0, round(ts["unit_tests_end"] - ts["xcodebuild_end"], 3))

print("[timing] " + " ".join(f"{k}={v}s" for k, v in phases.items()), flush=True)

if metrics_path is not None:
    data = json.loads(metrics_path.read_text()) if metrics_path.exists() else {}
    data.setdefault("phases_sec", {}).update(phases)
    metrics_path.parent.mkdir(parents=True, exist_ok=True)
    metrics_path.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n")
PYEOF

APP=".build/idroid-dd/Build/Products/Release-iphoneos/CarrierSwitch.app"
test -x "$APP/CarrierSwitch"
test -s "$APP/Assets.car"
test -s "$APP/AppIcon60x60@2x.png"
test -s "$APP/AppIcon76x76@2x~ipad.png"
ls -lh "$APP/CarrierSwitch" "$APP/Assets.car" "$APP"/AppIcon*.png
