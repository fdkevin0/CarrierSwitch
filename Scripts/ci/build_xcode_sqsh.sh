#!/usr/bin/env bash
# Build immutable xcode.sqsh + xcode.sqsh.sha256 from the pinned SHA-256 trimmed
# Xcode 27.3 toolchain tarball for headless iOS builds.
set -euo pipefail

ROOT_REPO="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT_DIR="${IDROID_XCODE_DIR:-/tmp/idroid-cache/xcode}"
BLOCK_SIZE="${SQSH_BLOCK_SIZE:-256K}"
ZSTD_LEVEL="${SQSH_ZSTD_LEVEL:-6}"

XCODE_TRIMMED_URL="${XCODE_TRIMMED_URL:-https://github.com/owngoal-dev/xcodebuild-linux-action-arm64/releases/download/toolchain-xcode-27.3/xcode-27.3-trimmed.tar.zst}"
XCODE_TRIMMED_SHA256="${XCODE_TRIMMED_SHA256:-c04a30720cd197c880d288b67346fccc023b634e8106d0053c4f115c22db745d}"

if ! command -v mksquashfs >/dev/null 2>&1 || ! command -v zstd >/dev/null 2>&1; then
  sudo apt-get update -qq
  sudo apt-get install -y -qq --no-install-recommends squashfs-tools zstd
fi

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/stage-xcode.XXXXXX")"
trap 'rm -rf -- "$STAGE"' EXIT
mkdir -p "$STAGE/root" "$OUT_DIR"

echo "[xcode-sqsh] downloading pinned trimmed Xcode 27.3 toolchain..."
curl -fsSL --retry 5 --retry-all-errors --retry-delay 2 "$XCODE_TRIMMED_URL" -o "$STAGE/xcode-trimmed.tar.zst"
printf '%s  %s\n' "$XCODE_TRIMMED_SHA256" "$STAGE/xcode-trimmed.tar.zst" | sha256sum -c -
zstd -d -T0 -c "$STAGE/xcode-trimmed.tar.zst" | tar -xf - -C "$STAGE/root"
rm -f "$STAGE/xcode-trimmed.tar.zst"

[ -x "$STAGE/root/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild" ] || {
  echo "error: extracted Xcode tree missing xcodebuild binary" >&2
  exit 1
}

"${ROOT_REPO}/Scripts/ci/mount_idroid_squashfs.sh" build "$STAGE/root" "${OUT_DIR}/xcode.sqsh" \
  --block-size "$BLOCK_SIZE" \
  --zstd-level "$ZSTD_LEVEL" \
  --checksum-file "${OUT_DIR}/xcode.sqsh.sha256"

df -h /
