#!/usr/bin/env bash
# Build immutable xcode.sqsh + xcode.sqsh.sha256 for headless Xcode 27.3 iOS builds.
# Supports:
#   - probe-trimmed (default): pinned SHA-256 trimmed Xcode 27.3 toolchain tarball
#   - xcfetch: direct Apple Developer CDN download when XCFETCH_COOKIES_B64 is set
set -euo pipefail

ROOT_REPO="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
TOOLCHAIN_SOURCE="${TOOLCHAIN_SOURCE:-probe-trimmed}"
INCLUDE_METAL="${INCLUDE_METAL:-false}"
OUT_DIR="${IDROID_XCODE_DIR:-/tmp/idroid-cache/xcode}"
BLOCK_SIZE="${SQSH_BLOCK_SIZE:-256K}"
ZSTD_LEVEL="${SQSH_ZSTD_LEVEL:-6}"

XCODE_TRIMMED_URL="${XCODE_TRIMMED_URL:-https://github.com/owngoal-dev/xcodebuild-linux-action-arm64/releases/download/toolchain-xcode-27.3/xcode-27.3-trimmed.tar.zst}"
XCODE_TRIMMED_SHA256="${XCODE_TRIMMED_SHA256:-c04a30720cd197c880d288b67346fccc023b634e8106d0053c4f115c22db745d}"
XCODE_METAL_URL="${XCODE_METAL_URL:-https://github.com/owngoal-dev/xcodebuild-linux-action-arm64/releases/download/toolchain-xcode-27.3/xcode-27.3-metal.tar.zst}"
XCODE_METAL_SHA256="${XCODE_METAL_SHA256:-d3fcf4389ee0edd6821f0884a521d584800cf27ec87fbd7c8c39c7f52e9a3576}"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --source) TOOLCHAIN_SOURCE="$2"; shift 2 ;;
    --include-metal) INCLUDE_METAL="$2"; shift 2 ;;
    --out-dir) OUT_DIR="$2"; shift 2 ;;
    --block-size) BLOCK_SIZE="$2"; shift 2 ;;
    --zstd-level) ZSTD_LEVEL="$2"; shift 2 ;;
    *) echo "error: unknown argument: $1" >&2; exit 2 ;;
  esac
done

if [ "$TOOLCHAIN_SOURCE" = "auto" ]; then
  if [ -n "${XCFETCH_COOKIES_B64:-}" ] && [ -n "${XCFETCH_XCODE_URL:-}" ]; then
    TOOLCHAIN_SOURCE="xcfetch"
  else
    TOOLCHAIN_SOURCE="probe-trimmed"
  fi
fi

if ! command -v mksquashfs >/dev/null 2>&1 || ! command -v zstd >/dev/null 2>&1; then
  sudo apt-get update -qq
  sudo apt-get install -y -qq --no-install-recommends squashfs-tools zstd
fi

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/stage-xcode.XXXXXX")"
trap 'rm -rf -- "$STAGE"' EXIT
mkdir -p "$STAGE/root" "$OUT_DIR"

if [ "$TOOLCHAIN_SOURCE" = "probe-trimmed" ]; then
  echo "[xcode-sqsh] downloading pinned trimmed Xcode 27.3 toolchain..."
  curl -fsSL --retry 5 --retry-all-errors --retry-delay 2 "$XCODE_TRIMMED_URL" -o "$STAGE/xcode-trimmed.tar.zst"
  printf '%s  %s\n' "$XCODE_TRIMMED_SHA256" "$STAGE/xcode-trimmed.tar.zst" | sha256sum -c -
  zstd -d -T0 -c "$STAGE/xcode-trimmed.tar.zst" | tar -xf - -C "$STAGE/root"
  rm -f "$STAGE/xcode-trimmed.tar.zst"

  if [ "$INCLUDE_METAL" = "true" ]; then
    echo "[xcode-sqsh] downloading pinned Metal.xctoolchain..."
    curl -fsSL --retry 5 --retry-all-errors --retry-delay 2 "$XCODE_METAL_URL" -o "$STAGE/xcode-metal.tar.zst"
    printf '%s  %s\n' "$XCODE_METAL_SHA256" "$STAGE/xcode-metal.tar.zst" | sha256sum -c -
    zstd -d -T0 -c "$STAGE/xcode-metal.tar.zst" | tar -xf - -C "$STAGE/root"
    rm -f "$STAGE/xcode-metal.tar.zst"
    METAL_TC="$STAGE/root/Applications/Xcode.app/Contents/Developer/Toolchains/Metal.xctoolchain/usr"
    XCODE_TC="$STAGE/root/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr"
    if [ -d "$METAL_TC/bin" ] && [ -d "$XCODE_TC/bin" ]; then
      for bin in "$METAL_TC"/bin/metal*; do
        [ -e "$bin" ] || continue
        ln -sfn "../../../../Metal.xctoolchain/usr/bin/$(basename "$bin")" "$XCODE_TC/bin/$(basename "$bin")"
      done
    fi
  fi
elif [ "$TOOLCHAIN_SOURCE" = "xcfetch" ]; then
  if [ -z "${XCFETCH_COOKIES_B64:-}" ]; then
    echo "error: XCFETCH_COOKIES_B64 secret must be set when TOOLCHAIN_SOURCE=xcfetch" >&2
    exit 1
  fi
  if [ -z "${XCFETCH_XCODE_URL:-}" ]; then
    echo "error: XCFETCH_XCODE_URL must be set to the Apple Developer Xcode .xip URL when TOOLCHAIN_SOURCE=xcfetch" >&2
    exit 1
  fi

  if ! command -v cpio >/dev/null 2>&1 || ! command -v xz >/dev/null 2>&1; then
    sudo apt-get update -qq
    sudo apt-get install -y -qq --no-install-recommends cpio xz-utils
  fi

  COOKIES_FILE="$STAGE/apple-cookies.txt"
  (
    umask 077
    printf '%s' "$XCFETCH_COOKIES_B64" | base64 -d > "$COOKIES_FILE"
  )

  XIP_PATH="$STAGE/Xcode.xip"
  echo "[xcode-sqsh] downloading Xcode .xip from Apple CDN via xcfetch cookies..."
  HTTP_CODE="$(curl -fsSL -w '%{http_code}' -b "$COOKIES_FILE" -o "$XIP_PATH" "$XCFETCH_XCODE_URL")"
  rm -f "$COOKIES_FILE"
  if [ "$HTTP_CODE" != "200" ] || [ ! -s "$XIP_PATH" ]; then
    echo "error: Apple CDN download failed (HTTP ${HTTP_CODE}); verify XCFETCH_COOKIES_B64 is fresh" >&2
    exit 1
  fi
  if [ -n "${XCFETCH_XCODE_SHA256:-}" ]; then
    printf '%s  %s\n' "$XCFETCH_XCODE_SHA256" "$XIP_PATH" | sha256sum -c -
  fi

  # Extract only the headless iOS build subset from the XAR/PBZX archive.
  mkdir -p "$STAGE/root/Applications"
  python3 - "$XIP_PATH" "$STAGE/root/Applications" <<'PYEOF'
import os, pathlib, struct, subprocess, sys, xml.etree.ElementTree as ET, zlib

xip_path, out_dir = sys.argv[1], sys.argv[2]

with open(xip_path, "rb") as f:
    hdr = f.read(28)
    magic, hdr_size, version, toc_csize, toc_usize, _cksum = struct.unpack(">4sHHQQI", hdr)
    if magic != b"xar!":
        sys.exit("error: downloaded file is not a valid XAR/XIP archive (cookies may have expired)")
    f.seek(hdr_size)
    toc_xml = zlib.decompress(f.read(toc_csize))
    heap_off = hdr_size + toc_csize

    root = ET.fromstring(toc_xml)
    content = None
    for elem in root.findall("./toc/file"):
        name_el = elem.find("name")
        if name_el is not None and name_el.text == "Content":
            data_el = elem.find("data")
            content = (
                heap_off + int(data_el.find("offset").text),
                int(data_el.find("length").text),
            )
            break
    if content is None:
        sys.exit("error: Content PBZX stream not found inside XIP archive")

    # Stream PBZX chunks directly into cpio, extracting only headless iOS build paths.
    patterns = [
        "Xcode*.app/Contents/Info.plist",
        "Xcode*.app/Contents/version.plist",
        "Xcode*.app/Contents/Frameworks/*",
        "Xcode*.app/Contents/SharedFrameworks/*",
        "Xcode*.app/Contents/OtherFrameworks/*",
        "Xcode*.app/Contents/PlugIns/*",
        "Xcode*.app/Contents/Developer/usr/*",
        "Xcode*.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/*",
        "Xcode*.app/Contents/Developer/Platforms/iPhoneOS.platform/Info.plist",
        "Xcode*.app/Contents/Developer/Platforms/iPhoneOS.platform/version.plist",
        "Xcode*.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/*",
        "Xcode*.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/usr/*",
        "Xcode*.app/Contents/Developer/Platforms/MacOSX.platform/Info.plist",
        "Xcode*.app/Contents/Developer/Platforms/MacOSX.platform/version.plist",
        "Xcode*.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/*",
        "Xcode*.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/*",
    ]
    cpio = subprocess.Popen(
        ["cpio", "-idmu", "--quiet", *patterns],
        cwd=out_dir,
        stdin=subprocess.PIPE,
    )
    assert cpio.stdin is not None
    f.seek(content[0])
    if f.read(4) != b"pbzx":
        sys.exit("error: unexpected PBZX header magic")
    _flags = struct.unpack(">Q", f.read(8))[0]
    end_off = content[0] + content[1]
    while f.tell() < end_off:
        chunk_hdr = f.read(16)
        if len(chunk_hdr) < 16:
            break
        u_len, c_len = struct.unpack(">QQ", chunk_hdr)
        payload = f.read(c_len)
        if c_len == u_len:
            cpio.stdin.write(payload)
        else:
            cpio.stdin.write(subprocess.check_output(["xz", "-dc"], input=payload))
    cpio.stdin.close()
    rc = cpio.wait()
    if rc != 0:
        sys.exit(f"error: cpio extraction failed with status {rc}")

apps = sorted(pathlib.Path(out_dir).glob("Xcode*.app"))
if not apps:
    sys.exit("error: no Xcode.app extracted from XIP")
if apps[0].name != "Xcode.app":
    apps[0].rename(pathlib.Path(out_dir) / "Xcode.app")
PYEOF
  rm -f "$XIP_PATH"
else
  echo "error: unsupported TOOLCHAIN_SOURCE: ${TOOLCHAIN_SOURCE} (expected probe-trimmed, xcfetch, or auto)" >&2
  exit 2
fi

[ -x "$STAGE/root/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild" ] || {
  echo "error: extracted Xcode tree missing xcodebuild binary" >&2
  exit 1
}

"${ROOT_REPO}/Scripts/ci/mount_idroid_squashfs.sh" build "$STAGE/root" "${OUT_DIR}/xcode.sqsh" \
  --block-size "$BLOCK_SIZE" \
  --zstd-level "$ZSTD_LEVEL" \
  --checksum-file "${OUT_DIR}/xcode.sqsh.sha256"

df -h /
