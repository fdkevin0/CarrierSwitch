#!/usr/bin/env bash
# Build pinned tiann/iDroid ikernel (Release, stripped, with non-root R_OK/X_OK patch)
# and patched fwprep into /tmp/idroid-cache/bin + tools.sha256.
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
IDROID_SHA="${IDROID_SHA:-1a7bdada05131e92e64c99215f5cbeb6381c6528}"
OUT_DIR="${IDROID_BIN_DIR:-/tmp/idroid-cache/bin}"
PATCH_FILE="${ROOT}/Scripts/ci/patches/idroid-bsd-ro-perms.patch"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --out-dir) OUT_DIR="$2"; shift 2 ;;
    --sha) IDROID_SHA="$2"; shift 2 ;;
    --patch) PATCH_FILE="$2"; shift 2 ;;
    *) echo "error: unknown argument: $1" >&2; exit 2 ;;
  esac
done

[ -f "$PATCH_FILE" ] || { echo "error: missing patch file: $PATCH_FILE" >&2; exit 1; }

if ! command -v cmake >/dev/null 2>&1 || ! command -v ninja >/dev/null 2>&1 || ! command -v g++ >/dev/null 2>&1 || [ ! -f /usr/include/zlib.h ]; then
  sudo apt-get update -qq
  sudo apt-get install -y -qq --no-install-recommends cmake ninja-build g++ zlib1g-dev
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/idroid-tools-build.XXXXXX")"
trap 'rm -rf -- "$WORK"' EXIT

mkdir -p "$OUT_DIR" "$WORK/src"

echo "[idroid-tools] fetching tiann/iDroid @ ${IDROID_SHA}..."
git -C "$WORK/src" init -q
git -C "$WORK/src" remote add origin https://github.com/tiann/iDroid.git
git -C "$WORK/src" fetch --depth 1 origin "$IDROID_SHA"
git -C "$WORK/src" checkout -q FETCH_HEAD

# Apply guest non-root R_OK / X_OK enforcement patch strictly (zero fuzz).
git -C "$WORK/src" apply --check "$PATCH_FILE"
git -C "$WORK/src" apply "$PATCH_FILE"

echo "[idroid-tools] building ikernel (Release, stripped)..."
cmake -S "$WORK/src" -B "$WORK/cmake" -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build "$WORK/cmake" -j"$(nproc)"
strip "$WORK/cmake/ikernel"
install -m 0755 "$WORK/cmake/ikernel" "${OUT_DIR}/ikernel"

# Patch fwprep for headless macOS directory pruning and immediate .dmg.aea cleanup.
# Note: Keep System/Library/Templates during fwprep install (needed by fwprep data volume setup);
# build_macos_sqsh.sh prunes Templates immediately after fwprep finishes.
python3 - "$WORK/src/tools/fwprep/install.go" <<'PYEOF'
import pathlib, sys

p = pathlib.Path(sys.argv[1])
src = p.read_text()

t1 = '\tif system && dir == "" {\n\t\t\t// The APFS driver\'s placeholder does not belong in the root.\n\t\t\treturn slices.DeleteFunc(entries, func(e apfs.Entry) bool { return e.Name == ".file" })\n\t\t}'
r1 = t1 + '''
\t\tif system && os.Getenv("IDROID_HEADLESS_MACOS") == "1" {
\t\t\tif dir == "System" {
\t\t\t\tentries = slices.DeleteFunc(entries, func(e apfs.Entry) bool {
\t\t\t\t\tswitch e.Name {
\t\t\t\t\tcase "Applications", "iOSSupport", "x86Support", "DriverKit":
\t\t\t\t\t\treturn true
\t\t\t\t\t}
\t\t\t\t\treturn false
\t\t\t\t})
\t\t\t} else if dir == "System/Library" {
\t\t\t\tentries = slices.DeleteFunc(entries, func(e apfs.Entry) bool {
\t\t\t\t\tswitch e.Name {
\t\t\t\t\tcase "LinguisticData", "Fonts", "Extensions", "Desktop Pictures",
\t\t\t\t\t\t"Assistant", "Kernels", "Wallpapers", "OnBoardingBundles", "QuickLook",
\t\t\t\t\t\t"Automator", "DriverExtensions", "Speech", "Screen Savers", "AssetsV2",
\t\t\t\t\t\t"Video", "Audio", "PreferencePanes", "ScreenReader", "UserTemplate",
\t\t\t\t\t\t"Caches", "Media", "Sounds", "SpeechSynthesis", "Input Methods",
\t\t\t\t\t\t"ExtensionKit", "Components", "Perl", "Isp",
\t\t\t\t\t\t"SpeechBase", "ProductDocuments", "Photos", "UserNotifications",
\t\t\t\t\t\t"ScreenTime", "SetupAssistant",
\t\t\t\t\t\t"FlowTools", "HIDPlugins", "Tcl", "Spotlight",
\t\t\t\t\t\t"Accessibility", "Snippets", "Messages", "UnifiedAssetFramework":
\t\t\t\t\t\treturn true
\t\t\t\t\t}
\t\t\t\t\treturn false
\t\t\t\t})
\t\t\t}
\t\t}'''
assert t1 in src, "missing installEntries anchor in fwprep/install.go"
src = src.replace(t1, r1, 1)

t2 = '\tim.Close()\n\tif err != nil {\n\t\treturn fmt.Errorf("system volume: %w", err)\n\t}'
r2 = t2 + '\n\tif !*keep && !*local && *socket == "" {\n\t\t_ = os.Remove(filepath.Join(*firmware, systemImage))\n\t}'
assert t2 in src, "missing system volume close anchor in fwprep/install.go"
src = src.replace(t2, r2, 1)

t3 = '\t\tim.Close()\n\t\tif err != nil {\n\t\t\treturn fmt.Errorf("OS cryptex: %w", err)\n\t\t}'
r3 = t3 + '\n\t\tif !*keep && !*local && *socket == "" {\n\t\t\t_ = os.Remove(filepath.Join(*firmware, fw.cryptexImage))\n\t\t}'
assert t3 in src, "missing OS cryptex close anchor in fwprep/install.go"
src = src.replace(t3, r3, 1)

p.write_text(src)
PYEOF

echo "[idroid-tools] downloading Go toolchain and building fwprep..."
GO_VER="$(curl -fsSL 'https://go.dev/VERSION?m=text' | head -n1)"
curl -fsSL "https://go.dev/dl/${GO_VER}.linux-arm64.tar.gz" | tar -xz -C "$WORK"
export PATH="$WORK/go/bin:$PATH"
(
  cd "$WORK/src/tools/fwprep"
  CGO_ENABLED=1 ./with-apfs.sh build -trimpath -ldflags="-s -w" -o "${OUT_DIR}/fwprep" .
)

sha256sum "${OUT_DIR}/ikernel" "${OUT_DIR}/fwprep" > "${OUT_DIR}/tools.sha256"
ls -lh "${OUT_DIR}/ikernel" "${OUT_DIR}/fwprep"
cat "${OUT_DIR}/tools.sha256"
