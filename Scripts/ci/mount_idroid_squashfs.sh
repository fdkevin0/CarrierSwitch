#!/usr/bin/env bash
# Build, verify, mount, and cleanly tear down stacked read-only SquashFS + OverlayFS
# root filesystems for headless tiann/iDroid execution on ARM64 Linux runners.
set -euo pipefail

usage() {
  cat <<'EOF' >&2
Usage:
  mount_idroid_squashfs.sh build <src-dir> <out-sqsh> [--block-size 256K] [--zstd-level 6] [--checksum-file <path>]
  mount_idroid_squashfs.sh mount --mount-root <dir> --macos-sqsh <path> [--xcode-sqsh <path>] [--lockfile <sha256-file>] [--workspace <host-dir>] [--guest-workspace-rel <rel>]
  mount_idroid_squashfs.sh umount --mount-root <dir> [--clean]
EOF
  exit 2
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "error: required command not found: $1" >&2
    exit 1
  }
}

cmd_build() {
  local src_dir="${1:?missing <src-dir>}"
  local out_sqsh="${2:?missing <out-sqsh>}"
  shift 2

  local block_size="${SQSH_BLOCK_SIZE:-256K}"
  local zstd_level="${SQSH_ZSTD_LEVEL:-6}"
  local checksum_file=""

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --block-size) block_size="$2"; shift 2 ;;
      --zstd-level) zstd_level="$2"; shift 2 ;;
      --checksum-file) checksum_file="$2"; shift 2 ;;
      *) echo "error: unknown build option: $1" >&2; usage ;;
    esac
  done

  if [[ ! "$block_size" =~ ^(128K|256K|512K|1M)$ ]]; then
    echo "error: unsupported SquashFS block size '$block_size' (expected 128K, 256K, 512K, or 1M)" >&2
    exit 2
  fi
  [ -d "$src_dir" ] || { echo "error: source directory does not exist: $src_dir" >&2; exit 1; }
  require_cmd mksquashfs
  require_cmd sha256sum

  mkdir -p "$(dirname "$out_sqsh")"
  local tmp_sqsh="${out_sqsh}.tmp.$$"
  # Use an EXIT trap with a script-scoped variable instead of a RETURN trap:
  # Bash RETURN traps outlive local variable scope under `set -u`.
  _MOUNT_IDROID_TMP_SQSH="$tmp_sqsh"
  trap 'rm -f -- "${_MOUNT_IDROID_TMP_SQSH:-}"' EXIT

  local procs
  procs="$(nproc 2>/dev/null || echo 4)"
  echo "[squashfs] packing ${src_dir} -> ${out_sqsh} (-comp zstd -Xcompression-level ${zstd_level} -b ${block_size}, ${procs} threads)"
  mksquashfs "$src_dir" "$tmp_sqsh" \
    -comp zstd \
    -Xcompression-level "$zstd_level" \
    -b "$block_size" \
    -noappend \
    -no-progress \
    -processors "$procs"
  mv -f "$tmp_sqsh" "$out_sqsh"
  _MOUNT_IDROID_TMP_SQSH=""
  trap - EXIT

  local bytes sha
  bytes="$(stat -c '%s' "$out_sqsh")"
  sha="$(sha256sum "$out_sqsh" | awk '{print $1}')"
  echo "[squashfs] built ${out_sqsh}: ${bytes} bytes (sha256=${sha})"

  if [ -n "$checksum_file" ]; then
    mkdir -p "$(dirname "$checksum_file")"
    printf '%s  %s\n' "$sha" "$out_sqsh" > "$checksum_file"
  fi
}

cmd_mount() {
  local mount_root=""
  local macos_sqsh=""
  local xcode_sqsh=""
  local lockfile=""
  local workspace=""
  local guest_workspace_rel="Users/darwin/workspace"

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --mount-root) mount_root="$2"; shift 2 ;;
      --macos-sqsh) macos_sqsh="$2"; shift 2 ;;
      --xcode-sqsh) xcode_sqsh="$2"; shift 2 ;;
      --lockfile) lockfile="$2"; shift 2 ;;
      --workspace) workspace="$2"; shift 2 ;;
      --guest-workspace-rel) guest_workspace_rel="${2#/}"; shift 2 ;;
      *) echo "error: unknown mount option: $1" >&2; usage ;;
    esac
  done

  : "${mount_root:?--mount-root is required}"
  : "${macos_sqsh:?--macos-sqsh is required}"
  [ -f "$macos_sqsh" ] || { echo "error: missing macOS SquashFS image: $macos_sqsh" >&2; exit 1; }
  if [ -n "$xcode_sqsh" ] && [ ! -f "$xcode_sqsh" ]; then
    echo "error: missing Xcode SquashFS image: $xcode_sqsh" >&2
    exit 1
  fi

  if [ -n "$lockfile" ]; then
    [ -f "$lockfile" ] || { echo "error: specified lockfile does not exist: $lockfile" >&2; exit 1; }
    require_cmd sha256sum
    echo "[squashfs] verifying SHA-256 lockfile: ${lockfile}"
    local t_sha_start t_sha_end
    t_sha_start="$(date +%s.%N)"
    sha256sum -c "$lockfile"
    t_sha_end="$(date +%s.%N)"
    awk -v s="$t_sha_start" -v e="$t_sha_end" 'BEGIN { printf "[squashfs] sha256_sec=%.3f\n", e - s }'
  fi

  local t_mnt_start
  t_mnt_start="$(date +%s.%N)"

  # Ensure kernel filesystem modules are available before mounting.
  sudo modprobe squashfs 2>/dev/null || true
  sudo modprobe overlay 2>/dev/null || true

  local lower_macos="${mount_root}/lower-macos"
  local lower_xcode="${mount_root}/lower-xcode"
  local upper="${mount_root}/upper"
  local work="${mount_root}/work"
  local merged="${mount_root}/merged"

  # Tear down any stale mounts at this mount_root before starting cleanly.
  cmd_umount --mount-root "$mount_root" --clean >/dev/null 2>&1 || true

  # Create upper/work as the unprivileged runner user so ikernel can copy-up and write without sudo.
  mkdir -p "$lower_macos" "$upper" "$work" "$merged"
  if [ -n "$xcode_sqsh" ]; then
    mkdir -p "$lower_xcode"
  fi

  sudo mount -t squashfs -o loop,ro "$macos_sqsh" "$lower_macos"
  local lowerdir="$lower_macos"
  if [ -n "$xcode_sqsh" ]; then
    sudo mount -t squashfs -o loop,ro "$xcode_sqsh" "$lower_xcode"
    # Leftmost lowerdir has highest precedence in Linux OverlayFS.
    lowerdir="${lower_xcode}:${lower_macos}"
  fi

  # redirect_dir=on prevents EXDEV on lowerdir directory renames; xino=on keeps stable st_dev/st_ino.
  sudo mount -t overlay overlay \
    -o "lowerdir=${lowerdir},upperdir=${upper},workdir=${work},redirect_dir=on,xino=on" \
    "$merged"

  mkdir -p "${merged}/private/tmp" "${merged}/Users/darwin" "${merged}/work"
  chmod 1777 "${merged}/private/tmp" 2>/dev/null || true

  if [ -n "$workspace" ]; then
    [ -d "$workspace" ] || { echo "error: workspace directory does not exist: $workspace" >&2; exit 1; }
    local guest_ws="${merged}/${guest_workspace_rel}"
    mkdir -p "$guest_ws"
    sudo mount --bind "$workspace" "$guest_ws"
    ln -sfn "/${guest_workspace_rel}" "${merged}/work/workspace"
  fi

  local t_mnt_end
  t_mnt_end="$(date +%s.%N)"
  awk -v s="$t_mnt_start" -v e="$t_mnt_end" 'BEGIN { printf "[squashfs] mount_sec=%.3f\n", e - s }'
  echo "[squashfs] mounted stacked OverlayFS rootfs at ${merged} (lowerdir=${lowerdir})"
}

unmount_if_mounted() {
  local target="$1"
  if mountpoint -q "$target" 2>/dev/null; then
    if ! sudo umount "$target" 2>/dev/null; then
      echo "[squashfs] busy mount at ${target}; attempting lazy unmount" >&2
      sudo umount -l "$target" 2>/dev/null || true
    fi
  fi
}

cmd_umount() {
  local mount_root=""
  local clean="0"

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --mount-root) mount_root="$2"; shift 2 ;;
      --clean) clean="1"; shift ;;
      *) echo "error: unknown umount option: $1" >&2; usage ;;
    esac
  done

  : "${mount_root:?--mount-root is required}"
  local merged="${mount_root}/merged"
  local lower_xcode="${mount_root}/lower-xcode"
  local lower_macos="${mount_root}/lower-macos"

  # Unmount any bind mounts under merged/ first (deepest path first).
  if [ -d "$merged" ]; then
    local submount
    while IFS= read -r submount; do
      [ -n "$submount" ] || continue
      unmount_if_mounted "$submount"
    done < <(awk -v prefix="${merged}/" 'index($2, prefix) == 1 { print $2 }' /proc/mounts 2>/dev/null | sort -r || true)
  fi

  unmount_if_mounted "$merged"
  unmount_if_mounted "$lower_xcode"
  unmount_if_mounted "$lower_macos"

  if [ "$clean" = "1" ]; then
    # OverlayFS creates work/work as root:root mode 0000, so cleanup requires sudo.
    sudo rm -rf -- "${mount_root}/upper" "${mount_root}/work"
    rmdir "$merged" "$lower_xcode" "$lower_macos" 2>/dev/null || true
  fi

  echo "[squashfs] unmounted ${mount_root}"
}

main() {
  [ "$#" -ge 1 ] || usage
  local sub="$1"
  shift
  case "$sub" in
    build) cmd_build "$@" ;;
    mount) cmd_mount "$@" ;;
    umount|unmount) cmd_umount "$@" ;;
    *) usage ;;
  esac
}

main "$@"
