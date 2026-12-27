#!/usr/bin/env bash
# Download Apple CDN macOS 27.2.1 (26B131) IPSW members via verified parallel range
# requests, install rootfs with fwprep, safely prune unused non-CLI assets to target
# macos.sqsh <= 5.5 GiB, configure headless uid 501 (darwin) launchd, and pack
# macos.sqsh (zstd-6, 256K blocks) + macos.sqsh.sha256.
set -euo pipefail

ROOT_REPO="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
IPSW_URL="${IPSW_URL:-https://updates.cdn-apple.com/2026FallFCS/c202a724-db7e-4d56-917b-110aa0226507/UniversalMac_27.2.1_26B131_Restore.ipsw}"
IPSW_DEVICETREE_SHA256="${IPSW_DEVICETREE_SHA256:-aa3a1ddf14eee9a41004aeb785dab659ae6349bfbc91495a8e6fee233f59ea5d}"
BIN_DIR="${IDROID_BIN_DIR:-/tmp/idroid-cache/bin}"
OUT_DIR="${IDROID_MACOS_DIR:-/tmp/idroid-cache/macos}"
BLOCK_SIZE="${SQSH_BLOCK_SIZE:-256K}"
ZSTD_LEVEL="${SQSH_ZSTD_LEVEL:-6}"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --bin-dir) BIN_DIR="$2"; shift 2 ;;
    --out-dir) OUT_DIR="$2"; shift 2 ;;
    --block-size) BLOCK_SIZE="$2"; shift 2 ;;
    --zstd-level) ZSTD_LEVEL="$2"; shift 2 ;;
    *) echo "error: unknown argument: $1" >&2; exit 2 ;;
  esac
done

[ -x "${BIN_DIR}/ikernel" ] || { echo "error: missing ikernel in ${BIN_DIR}" >&2; exit 1; }
[ -x "${BIN_DIR}/fwprep" ] || { echo "error: missing fwprep in ${BIN_DIR}" >&2; exit 1; }

# Free disk headroom on GitHub-hosted ARM64 runners before extracting ~19 GiB rootfs.
sudo rm -rf /usr/share/dotnet /usr/local/lib/android /opt/ghc /opt/hostedtoolcache/CodeQL /usr/local/.ghcup || true

if ! command -v mksquashfs >/dev/null 2>&1 || ! command -v zstd >/dev/null 2>&1; then
  sudo apt-get update -qq
  sudo apt-get install -y -qq --no-install-recommends squashfs-tools zstd
fi

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/stage-macos.XXXXXX")"
trap 'rm -rf -- "$STAGE"' EXIT
FW="${STAGE}/fw"
ROOT="${STAGE}/root"
mkdir -p "$FW" "$ROOT" "$OUT_DIR"

python3 - "$IPSW_URL" "$FW" "$IPSW_DEVICETREE_SHA256" <<'PYEOF'
import collections, concurrent.futures, hashlib, os, struct, subprocess, sys, zlib

url, out_dir, devicetree_sha256 = sys.argv[1], sys.argv[2], sys.argv[3]
# Pinned macOS 27.2.1 (26B131) IPSW member metadata verified against Apple CDN ZIP CD.
MEMBERS = {
    "Firmware/all_flash/DeviceTree.j313ap.im4p": ("DeviceTree.j313ap.im4p", 43208, 0xbbc170e3),
    "141-12233-179.dmg": ("141-12233-179.dmg", 54525952, 0x14289136),
    "141-12293-176.dmg.aea": ("141-12293-176.dmg.aea", 2415919104, 0xc49342c8),
    "141-12228-174.dmg.aea": ("141-12228-174.dmg.aea", 11274289152, 0x8906fe31),
}

def http_range(start: int, end: int | None = None, tail: int | None = None) -> bytes:
    rng = f"-{tail}" if tail is not None else f"{start}-{end}"
    return subprocess.check_output([
        "curl", "-fsSL",
        "--retry", "5", "--retry-all-errors", "--retry-delay", "2",
        "--connect-timeout", "30", "--max-time", "180",
        "-A", "CarrierSwitch-CI/1.0",
        "-H", f"Range: bytes={rng}",
        url,
    ])

tail = http_range(0, tail=65536)
eocd = tail.rfind(b"PK\x05\x06")
assert eocd >= 0, "ZIP EOCD not found"
cd_size, cd_off = struct.unpack_from("<II", tail, eocd + 12)
if cd_off == 0xFFFFFFFF or cd_size == 0xFFFFFFFF:
    z64 = struct.unpack_from("<Q", tail, eocd - 20 + 8)[0]
    rec = http_range(z64, z64 + 55)
    cd_size, cd_off = struct.unpack_from("<QQ", rec, 40)

cd = http_range(cd_off, cd_off + cd_size - 1)
pos = 0
entries = {}
while pos < len(cd):
    assert cd[pos:pos + 4] == b"PK\x01\x02"
    method, _, _, crc32, csize, usize, nlen, elen, clen = struct.unpack_from("<HHHIIIHHH", cd, pos + 10)
    lh_off = struct.unpack_from("<I", cd, pos + 42)[0]
    name = cd[pos + 46:pos + 46 + nlen].decode("utf-8", "replace")
    extra = cd[pos + 46 + nlen:pos + 46 + nlen + elen]
    ep = 0
    while ep + 4 <= len(extra):
        eid, esz = struct.unpack_from("<HH", extra, ep)
        ep += 4
        if eid == 0x0001:
            ed = extra[ep:ep + esz]
            idx = 0
            if usize == 0xFFFFFFFF:
                usize = struct.unpack_from("<Q", ed, idx)[0]; idx += 8
            if csize == 0xFFFFFFFF:
                csize = struct.unpack_from("<Q", ed, idx)[0]; idx += 8
            if lh_off == 0xFFFFFFFF:
                lh_off = struct.unpack_from("<Q", ed, idx)[0]; idx += 8
        ep += esz
    if name in MEMBERS:
        entries[name] = (method, crc32, csize, usize, lh_off)
    pos += 46 + nlen + elen + clen

for name, (dst_name, exp_size, exp_crc) in MEMBERS.items():
    assert name in entries, f"missing IPSW member {name}"
    method, crc32, csize, usize, lh_off = entries[name]
    assert usize == exp_size, f"{name} size mismatch: {usize} != {exp_size}"
    assert crc32 == exp_crc, f"{name} crc32 mismatch: {crc32:08x} != {exp_crc:08x}"
    lh = http_range(lh_off, lh_off + 29)
    ln, le = struct.unpack_from("<HH", lh, 26)
    data_off = lh_off + 30 + ln + le
    dst = os.path.join(out_dir, dst_name)
    h_sha = hashlib.sha256()
    calc_crc = 0
    written = 0
    chunk_sz = 32 * 1024 * 1024
    print(f"[ipsw] downloading {dst_name} ({csize / 1e6:.1f} MB, method={method})...", flush=True)
    if method == 0:
        ranges = [
            (data_off + off, data_off + min(off + chunk_sz, csize) - 1)
            for off in range(0, csize, chunk_sz)
        ]
        max_workers = 6
        with open(dst, "wb") as f, concurrent.futures.ThreadPoolExecutor(max_workers=max_workers) as pool:
            pending = collections.deque()
            it = iter(ranges)
            for _ in range(max_workers):
                r = next(it, None)
                if r is None:
                    break
                pending.append(pool.submit(http_range, r[0], r[1]))
            while pending:
                buf = pending.popleft().result()
                f.write(buf)
                h_sha.update(buf)
                calc_crc = zlib.crc32(buf, calc_crc)
                written += len(buf)
                r = next(it, None)
                if r is not None:
                    pending.append(pool.submit(http_range, r[0], r[1]))
    elif method == 8:
        comp = http_range(data_off, data_off + csize - 1)
        raw = zlib.decompress(comp, -15)
        with open(dst, "wb") as f:
            f.write(raw)
        h_sha.update(raw)
        calc_crc = zlib.crc32(raw, calc_crc)
        written = len(raw)
    else:
        raise RuntimeError(f"unsupported ZIP method {method}")
    assert written == exp_size, f"{dst_name} short write {written} != {exp_size}"
    assert (calc_crc & 0xFFFFFFFF) == exp_crc, f"{dst_name} CRC32 verification failed"
    digest = h_sha.hexdigest()
    if dst_name == "DeviceTree.j313ap.im4p":
        assert digest == devicetree_sha256, f"DeviceTree SHA-256 mismatch: {digest}"
    print(f"[ipsw] verified {dst_name}: {written} bytes, crc32={exp_crc:08x}, sha256={digest}", flush=True)
PYEOF

IDROID_HEADLESS_MACOS=1 "${BIN_DIR}/fwprep" install \
  -firmware "$FW" \
  -root "$ROOT" \
  -ikernel "${BIN_DIR}/ikernel" \
  -device MacBookAir10,1

echo "[prune] trimming unused GUI, hardware firmware, ML/GPU/AR assets..."
rm -rf "$FW" \
  "${ROOT}/System/DriverKit" \
  "${ROOT}/System/Cryptexes/OS/System/Library/Extensions" \
  "${ROOT}/System/Library/Templates" \
  "${ROOT}/System/Library/ExtensionKit" \
  "${ROOT}/System/Library/Components" \
  "${ROOT}/System/Library/Perl" \
  "${ROOT}/System/Library/Isp" \
  "${ROOT}/System/Library/SpeechBase" \
  "${ROOT}/System/Library/ProductDocuments" \
  "${ROOT}/System/Library/Photos" \
  "${ROOT}/System/Library/UserNotifications" \
  "${ROOT}/System/Library/ScreenTime" \
  "${ROOT}/System/Library/SetupAssistant" \
  "${ROOT}/System/Library/FlowTools" \
  "${ROOT}/System/Library/HIDPlugins" \
  "${ROOT}/System/Library/Tcl" \
  "${ROOT}/System/Library/Spotlight" \
  "${ROOT}/System/Library/Accessibility" \
  "${ROOT}/System/Library/Snippets" \
  "${ROOT}/System/Library/Messages" \
  "${ROOT}/System/Library/UnifiedAssetFramework" \
  "${ROOT}/usr/standalone" \
  "${ROOT}/usr/share/firmware" \
  "${ROOT}/usr/share/tokenizer" \
  "${ROOT}/usr/share/morphun" \
  "${ROOT}/usr/share/langid" \
  "${ROOT}/usr/share/germantok" \
  "${ROOT}/usr/share/cups" \
  "${ROOT}/usr/share/httpd" \
  "${ROOT}/usr/share/snmp" \
  "${ROOT}/usr/share/examples" \
  "${ROOT}/usr/share/doc" \
  "${ROOT}/usr/share/man" \
  "${ROOT}/usr/share/vim" \
  "${ROOT}/usr/share/mecabra" \
  "${ROOT}/usr/share/dict" \
  "${ROOT}/Library/Desktop Pictures" \
  "${ROOT}/Library/Audio" \
  "${ROOT}/Library/Printers" \
  "${ROOT}/Library/Input Methods" \
  "${ROOT}/Library/User Pictures" \
  "${ROOT}/Library/Screen Savers" \
  "${ROOT}/Library/Documentation" \
  "${ROOT}/Library/Speech" \
  "${ROOT}/System/Library/CoreServices/Finder.app" \
  "${ROOT}/System/Library/CoreServices/Dock.app" \
  "${ROOT}/System/Library/CoreServices/Spotlight.app" \
  "${ROOT}/System/Library/CoreServices/Setup Assistant.app" \
  "${ROOT}/System/Library/CoreServices/ControlCenter.app" \
  "${ROOT}/System/Library/CoreServices/NotificationCenter.app" \
  "${ROOT}/System/Library/CoreServices/WallpaperAgent.app" \
  "${ROOT}/System/Library/CoreServices/Tips.app" \
  "${ROOT}/System/Library/CoreServices/Siri.app" \
  "${ROOT}/System/Library/CoreServices"/Photos*.app \
  "${ROOT}/System/Library/CoreServices/ScreenSaverEngine.app" \
  "${ROOT}/System/Library/CoreServices/SystemUIServer.app" \
  "${ROOT}/System/Library/CoreServices/BluetoothUIService.app" \
  "${ROOT}/System/Library/CoreServices/MenuBarAgent.app" \
  "${ROOT}/System/Library/CoreServices/WindowManager.app" \
  "${ROOT}/System/Library/CoreServices/ManagedClient.app" \
  "${ROOT}/System/Library/CoreServices/Certificate Assistant.app" \
  "${ROOT}/System/Library/CoreServices/AVB Configuration.app" \
  "${ROOT}/System/Library/CoreServices/UniversalControl.app" \
  "${ROOT}/System/Library/CoreServices/Applications" \
  "${ROOT}/System/Library/CoreServices/RemoteManagement" \
  "${ROOT}/System/Library/CoreServices/RawCameraSupport.bundle"

# Keep CoreTypes.bundle/Contents/Info.plist (UTI definitions), prune Finder .icns icons (~200 MiB).
rm -f "${ROOT}/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/"*.icns

# Prune bulk non-CLI PrivateFrameworks (all linked dylibs reside in dyld_shared_cache_arm64e;
# SFSymbols, FontServices, CoreUI, IconServices, CoreSVG, QuartzCore, CoreImage stay intact).
PRUNE_PRIVATE_FRAMEWORKS=(
  CoreRE.framework
  GPUCompiler.framework
  FRC.framework
  CoreFP.framework
  CVNLP.framework
  TextToSpeechMauiSupport.framework
  CoreMLOdie.framework
  GESS.framework
  VisualLookUp.framework
  HomeKitDaemonLegacy.framework
  MediaAnalysis.framework
  AvatarKitContent.framework
  Vista.framework
  CoreSceneUnderstanding.framework
  EmbeddingCore.framework
  VisionCore.framework
  CoreHandwriting.framework
  TextRecognition.framework
  VoiceServices.framework
  VideoProcessing.framework
  CoreUSDEdit.framework
  Slideshows.framework
  SpotlightResources.framework
  ToneLibrary.framework
  SiriUI.framework
  SiriTTSService.framework
  SiriSetup.framework
  AppleDepth.framework
  TuriCore.framework
  CoreLSKD.framework
  CoreKE.framework
  AMPDevices.framework
  ScreenReader.framework
  GameStoreKit.framework
  GeoKit.framework
  MXI.framework
  RemoteCompositorServices.framework
)
for fw in "${PRUNE_PRIVATE_FRAMEWORKS[@]}"; do
  rm -rf "${ROOT}/System/Library/PrivateFrameworks/${fw}"
done

# Prune heavy ML/GPU/audio framework resources & legacy Ruby (keep framework bundles & Info.plist).
rm -rf "${ROOT}/System/Library/Frameworks/Ruby.framework"
PRUNE_FRAMEWORK_RESOURCES=(
  Vision.framework
  MetalPerformanceShaders.framework
  MetalPerformancePrimitives.framework
  CreateML.framework
  CreateMLComponents.framework
  PHASE.framework
  SoundAnalysis.framework
  MusicUnderstanding.framework
  OpenCL.framework
)
for fw in "${PRUNE_FRAMEWORK_RESOURCES[@]}"; do
  rm -rf "${ROOT}/System/Library/Frameworks/${fw}/Versions/A/Resources" \
         "${ROOT}/System/Library/Frameworks/${fw}/Versions/A/Frameworks"
done

# Prune remaining incompressible ML weights, non-English lproj dirs, and unused x86_64 dyld caches.
find "$ROOT" \( -type f -o -type l \) -name 'dyld_shared_cache_x86_64*' -delete
find "$ROOT/System/Library" \( \
  -name '*.mlmodelc' -o \
  -name '*.espresso.weights' -o \
  -name '*.espresso.net' -o \
  -name '*.espresso.shape' -o \
  -name '*.espresso.hwx' -o \
  -name '*.bnnsir' -o \
  -name '*.mil' -o \
  -name '*.rtlib' -o \
  -name '*.gguf' -o \
  -name '*.safetensors' \
\) -prune -exec rm -rf {} +
find "$ROOT/System/Library" -type d -name '*.lproj' \
  ! -name 'en.lproj' ! -name 'en_US.lproj' ! -name 'Base.lproj' \
  -prune -exec rm -rf {} +

echo "[prune] top directories under ${ROOT}:"
du -sh "$ROOT"/* 2>/dev/null | sort -hr | awk 'NR<=10' || true
echo "[prune] top directories under ${ROOT}/System/Library:"
du -sh "$ROOT/System/Library"/* 2>/dev/null | sort -hr | awk 'NR<=12' || true
echo "[prune] top directories under ${ROOT}/System/Library/PrivateFrameworks:"
du -sh "$ROOT/System/Library/PrivateFrameworks"/* 2>/dev/null | sort -hr | awk 'NR<=12' || true

# Configure headless launchd: disable WindowServer and register uid 501 (darwin) runner daemon.
mkdir -p "${ROOT}/System/Library/LaunchDaemons" "${ROOT}/Users/darwin" "${ROOT}/work" "${ROOT}/private/tmp"
cat <<'EOF' > "${ROOT}/System/Library/LaunchDaemons/dev.carrierswitch.runner.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>dev.carrierswitch.runner</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>/Users/darwin/run.sh</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>UserName</key>
  <string>darwin</string>
  <key>GroupName</key>
  <string>staff</string>
  <key>ProcessType</key>
  <string>Background</string>
</dict>
</plist>
EOF
chmod 444 "${ROOT}/System/Library/LaunchDaemons/dev.carrierswitch.runner.plist"

chmod u+w "${ROOT}/System/Library/xpc/launchd.plist"
python3 - "${ROOT}/System/Library/xpc/launchd.plist" <<'PYEOF'
import plistlib, sys

p = sys.argv[1]
with open(p, "rb") as f:
    d = plistlib.load(f)
ld = d.get("LaunchDaemons", {})
for k in list(ld.keys()):
    if "WindowServer" in k:
        del ld[k]
ld["/System/Library/LaunchDaemons/dev.carrierswitch.runner.plist"] = {
    "Label": "dev.carrierswitch.runner",
    "ProgramArguments": ["/bin/bash", "/Users/darwin/run.sh"],
    "RunAtLoad": True,
    "UserName": "darwin",
    "GroupName": "staff",
    "ProcessType": "Background",
}
d["LaunchDaemons"] = ld
d.pop("SystemLibraryTreeState", None)
with open(p, "wb") as f:
    plistlib.dump(d, f, fmt=plistlib.FMT_BINARY)
PYEOF
chmod 444 "${ROOT}/System/Library/xpc/launchd.plist"

"${ROOT_REPO}/Scripts/ci/mount_idroid_squashfs.sh" build "$ROOT" "${OUT_DIR}/macos.sqsh" \
  --block-size "$BLOCK_SIZE" \
  --zstd-level "$ZSTD_LEVEL" \
  --checksum-file "${OUT_DIR}/macos.sqsh.sha256"

df -h /
