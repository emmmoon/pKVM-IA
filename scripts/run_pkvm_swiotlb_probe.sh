#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

CROSVM="${REPO_ROOT}/out/tools/crosvm"
KERNEL="${REPO_ROOT}/out/guest-pkvm/arch/x86/boot/bzImage"
ROOTFS_TREE="${REPO_ROOT}/out/ubuntu-rootfs/rootfs-tree"
MODE="without-firmware"
SUDO_MODE="auto"
MEM_MIB=2048
CPUS=2
ROOTFS_SIZE_MIB=512
ASYNC_EXECUTOR=""
BLOCK_ASYNC_EXECUTOR=""
FIXED_BUFFER_REGIONS=""
URING_DEBUG=0
EXTRA_PARAMS=()
TIMESTAMP="$(date -u +%Y%m%dT%H%M%SZ)"
RESULT_DIR="${REPO_ROOT}/out/results/swiotlb-probe/${TIMESTAMP}"

usage() {
    cat <<EOF
Usage:
  $(basename "$0") [options]

Options:
  --crosvm PATH         crosvm binary path
  --kernel PATH         guest kernel bzImage
  --rootfs-tree PATH    source rootfs tree
  --result-dir PATH     result directory
  --mode MODE           without-firmware or unprotected
  --sudo MODE           auto, always, or never
  --mem MiB             guest memory in MiB
  --cpus N              guest vcpu count
  --rootfs-size MiB     probe rootfs image size
  --async-executor KIND global crosvm async executor, e.g. epoll or uring
  --block-async-executor KIND
                        per-block async executor, e.g. epoll or uring
  --fixed-buffer-regions SPEC
                        export PKVM_CROSVM_FIXED_BUFFER_REGIONS=SPEC
  --uring-debug         export PKVM_URING_DEBUG=1 for crosvm
  --param VALUE         append one extra guest kernel parameter
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --crosvm)
            CROSVM="$2"
            shift 2
            ;;
        --kernel)
            KERNEL="$2"
            shift 2
            ;;
        --rootfs-tree)
            ROOTFS_TREE="$2"
            shift 2
            ;;
        --result-dir)
            RESULT_DIR="$2"
            shift 2
            ;;
        --mode)
            MODE="$2"
            shift 2
            ;;
        --sudo)
            SUDO_MODE="$2"
            shift 2
            ;;
        --mem)
            MEM_MIB="$2"
            shift 2
            ;;
        --cpus)
            CPUS="$2"
            shift 2
            ;;
        --rootfs-size)
            ROOTFS_SIZE_MIB="$2"
            shift 2
            ;;
        --async-executor)
            ASYNC_EXECUTOR="$2"
            shift 2
            ;;
        --block-async-executor)
            BLOCK_ASYNC_EXECUTOR="$2"
            shift 2
            ;;
        --fixed-buffer-regions)
            FIXED_BUFFER_REGIONS="$2"
            shift 2
            ;;
        --uring-debug)
            URING_DEBUG=1
            shift
            ;;
        --param)
            EXTRA_PARAMS+=("$2")
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

case "$MODE" in
    without-firmware|unprotected)
        ;;
    *)
        echo "unsupported mode: ${MODE}" >&2
        exit 1
        ;;
esac

case "$SUDO_MODE" in
    auto|always|never)
        ;;
    *)
        echo "unsupported sudo mode: ${SUDO_MODE}" >&2
        exit 1
        ;;
esac

for path in "$CROSVM" "$KERNEL" "$ROOTFS_TREE" "${REPO_ROOT}/scripts/pkvm_swiotlb_probe_init.sh"; do
    [[ -e "$path" ]] || {
        echo "missing required path: ${path}" >&2
        exit 1
    }
done

mkdir -p "$RESULT_DIR"

ROOTFS_COPY="${RESULT_DIR}/rootfs-tree"
ROOTFS_IMG="${RESULT_DIR}/rootfs.img"
SERIAL_LOG="${RESULT_DIR}/serial.log"
COMMAND_LOG="${RESULT_DIR}/command.txt"
MKFS_LOG="${RESULT_DIR}/mkfs-ext4.log"

rm -rf "$ROOTFS_COPY"
cp -a "$ROOTFS_TREE" "$ROOTFS_COPY"
install -m 0755 \
    "${REPO_ROOT}/scripts/pkvm_swiotlb_probe_init.sh" \
    "${ROOTFS_COPY}/usr/local/bin/pkvm-swiotlb-probe-init.sh"

truncate -s "${ROOTFS_SIZE_MIB}M" "$ROOTFS_IMG"
mkfs.ext4 -q -F -d "$ROOTFS_COPY" "$ROOTFS_IMG" >"$MKFS_LOG" 2>&1

cmd=(
    "$CROSVM"
    run
    --disable-sandbox
    --no-usb
    --unmap-guest-memory-on-fork
    --mem "$MEM_MIB"
    --cpus "$CPUS"
    --serial "type=stdout,hardware=serial,num=1"
)

if [[ -n "$ASYNC_EXECUTOR" ]]; then
    cmd+=(--async-executor "$ASYNC_EXECUTOR")
fi

if [[ "$MODE" == "without-firmware" ]]; then
    cmd+=(--protected-vm-without-firmware)
fi

block_arg="${ROOTFS_IMG},root=true,ro=false"
if [[ -n "$BLOCK_ASYNC_EXECUTOR" ]]; then
    block_arg+=",async-executor=${BLOCK_ASYNC_EXECUTOR}"
fi

cmd+=(
    --block "$block_arg"
    --params "console=ttyS0"
    --params "earlyprintk=serial"
    --params "root=/dev/vda"
    --params "rw"
    --params "init=/usr/local/bin/pkvm-swiotlb-probe-init.sh"
)

for extra_param in "${EXTRA_PARAMS[@]}"; do
    cmd+=(--params "$extra_param")
done

cmd+=("$KERNEL")

prefix=()
if [[ "$SUDO_MODE" == "always" ]] || [[ "$SUDO_MODE" == "auto" && ! -w /dev/kvm ]]; then
    prefix=(sudo)
fi

env_prefix=()
if [[ -n "$FIXED_BUFFER_REGIONS" ]]; then
    env_prefix+=(PKVM_CROSVM_FIXED_BUFFER_REGIONS="$FIXED_BUFFER_REGIONS")
fi
if [[ "$URING_DEBUG" == "1" ]]; then
    env_prefix+=(PKVM_URING_DEBUG=1)
fi

{
    if [[ ${#env_prefix[@]} -gt 0 ]]; then
        printf 'env '
        printf '%q ' "${env_prefix[@]}"
    fi
    printf '%q ' "${prefix[@]}" "${cmd[@]}"
    printf '\n'
} >"$COMMAND_LOG"

set -o pipefail
env "${env_prefix[@]}" "${prefix[@]}" "${cmd[@]}" 2>&1 | tee "$SERIAL_LOG"

printf 'result_dir=%s\nserial_log=%s\n' \
    "$RESULT_DIR" \
    "$SERIAL_LOG"
