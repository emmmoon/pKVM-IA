#!/usr/bin/env bash

set -euo pipefail

SCRIPT_NAME="$(basename "$0")"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${REPO_ROOT}/out/guest-pkvm"
JOBS="$(nproc)"
DEFCONFIG_SOURCE="${REPO_ROOT}/.config"
CLEAN_SRC=""
CC_WRAPPER=""
USE_WORKING_TREE=0

usage() {
    cat <<'EOF'
Usage:
  build_pkvm_guest_kernel.sh [options]

Optional:
  --out-dir PATH       Output directory. Default: out/guest-pkvm
  --src-config PATH    Source .config to clone. Default: .config
  --jobs N             Parallel build jobs. Default: nproc
  --use-working-tree   Build from the current source tree instead of a clean
                       detached git worktree at HEAD.
  --olddefconfig-only  Only refresh guest config, do not build bzImage
  -h, --help           Show this help.
EOF
}

die() {
    echo "[$SCRIPT_NAME] $*" >&2
    exit 1
}

BUILD_IMAGE=1

while [[ $# -gt 0 ]]; do
    case "$1" in
        --out-dir)
            OUT_DIR="${2:-}"
            shift 2
            ;;
        --src-config)
            DEFCONFIG_SOURCE="${2:-}"
            shift 2
            ;;
        --jobs)
            JOBS="${2:-}"
            shift 2
            ;;
        --use-working-tree)
            USE_WORKING_TREE=1
            shift
            ;;
        --olddefconfig-only)
            BUILD_IMAGE=0
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            die "unknown option: $1"
            ;;
    esac
done

[[ -f "$DEFCONFIG_SOURCE" ]] || die "source config not found: $DEFCONFIG_SOURCE"
[[ "$JOBS" =~ ^[0-9]+$ ]] || die "--jobs must be an integer"
[[ -x "${REPO_ROOT}/scripts/config" ]] || die "scripts/config not found or not executable"

if [[ -x "${REPO_ROOT}/gcc-force-gnu11" ]]; then
    CC_WRAPPER="${REPO_ROOT}/gcc-force-gnu11"
fi

mkdir -p "$OUT_DIR"
cp "$DEFCONFIG_SOURCE" "${OUT_DIR}/.config"

if git -C "$REPO_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    if [[ "$USE_WORKING_TREE" -eq 1 ]]; then
        CLEAN_SRC="$REPO_ROOT"
    else
        CLEAN_SRC="${OUT_DIR}/src-tree"
        if [[ ! -d "$CLEAN_SRC" ]]; then
            git -C "$REPO_ROOT" worktree add --detach "$CLEAN_SRC" HEAD
        fi
    fi
else
    CLEAN_SRC="$REPO_ROOT"
fi

"${REPO_ROOT}/scripts/config" --file "${OUT_DIR}/.config" \
    -d PKVM_INTEL \
    -d PKVM_INTEL_DEBUG \
    -e PKVM_GUEST \
    -e BLK_DEV_INITRD \
    -e DEVTMPFS \
    -e TMPFS \
    -e EXT4_FS \
    -e VIRTIO \
    -e VIRTIO_PCI \
    -e VIRTIO_BLK \
    -e SERIAL_8250 \
    -e SERIAL_8250_CONSOLE

declare -a MAKE_ENV=()
if [[ -n "$CC_WRAPPER" ]]; then
    MAKE_ENV+=("CC=$CC_WRAPPER" "HOSTCC=$CC_WRAPPER")
fi

make -C "$CLEAN_SRC" O="$OUT_DIR" "${MAKE_ENV[@]}" olddefconfig

if [[ "$BUILD_IMAGE" -eq 1 ]]; then
    make -C "$CLEAN_SRC" O="$OUT_DIR" "${MAKE_ENV[@]}" -j"$JOBS" bzImage
fi

echo "[$SCRIPT_NAME] guest kernel output: ${OUT_DIR}/arch/x86/boot/bzImage"
