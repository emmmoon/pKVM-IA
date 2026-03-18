#!/usr/bin/env bash

set -euo pipefail

SCRIPT_NAME="$(basename "$0")"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RUNNER="${REPO_ROOT}/scripts/run_pkvm_guest.sh"

MODE_NAME=""
KERNEL_IMAGE=""
ROOTFS_IMAGE=""
DATA_DISK_IMAGE=""
CROSVM_BIN=""
MEM_MIB=4096
CPU_COUNT=4
SUDO_MODE="auto"
DRY_RUN=0
declare -a EXTRA_PARAMS=()

usage() {
    cat <<'EOF'
Usage:
  bench/phase0/run_matrix.sh --mode M1|M2|M3 --kernel PATH --rootfs PATH --data-disk PATH [options]

Matrix presets:
  M1  pKVM host + unprotected guest
  M2  pKVM host + protected guest
  M3  pKVM host + protected guest + phase0 runtime tuning

Optional:
  --crosvm PATH    Explicit crosvm binary
  --mem MiB        Guest memory. Default: 4096
  --cpus N         Guest vCPU count. Default: 4
  --sudo MODE      Passed through to run_pkvm_guest.sh. Default: auto
  --param STRING   Extra guest kernel cmdline parameter. Can be given multiple times.
  --dry-run        Print the generated command and exit
EOF
}

die() {
    echo "[$SCRIPT_NAME] $*" >&2
    exit 1
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --mode)
            MODE_NAME="${2:-}"
            shift 2
            ;;
        --kernel)
            KERNEL_IMAGE="${2:-}"
            shift 2
            ;;
        --rootfs)
            ROOTFS_IMAGE="${2:-}"
            shift 2
            ;;
        --data-disk)
            DATA_DISK_IMAGE="${2:-}"
            shift 2
            ;;
        --crosvm)
            CROSVM_BIN="${2:-}"
            shift 2
            ;;
        --mem)
            MEM_MIB="${2:-}"
            shift 2
            ;;
        --cpus)
            CPU_COUNT="${2:-}"
            shift 2
            ;;
        --sudo)
            SUDO_MODE="${2:-}"
            shift 2
            ;;
        --param)
            EXTRA_PARAMS+=("${2:-}")
            shift 2
            ;;
        --dry-run)
            DRY_RUN=1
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

[[ -x "$RUNNER" ]] || die "run script not found: $RUNNER"
[[ -n "$MODE_NAME" ]] || die "--mode is required"
[[ -f "$KERNEL_IMAGE" ]] || die "kernel image not found: $KERNEL_IMAGE"
[[ -f "$ROOTFS_IMAGE" ]] || die "rootfs not found: $ROOTFS_IMAGE"
[[ -f "$DATA_DISK_IMAGE" ]] || die "data disk not found: $DATA_DISK_IMAGE"

declare -a CMD=(
    "$RUNNER"
    --kernel "$KERNEL_IMAGE"
    --rootfs "$ROOTFS_IMAGE"
    --data-disk "$DATA_DISK_IMAGE"
    --mem "$MEM_MIB"
    --cpus "$CPU_COUNT"
    --sudo "$SUDO_MODE"
)

if [[ -n "$CROSVM_BIN" ]]; then
    CMD+=(--crosvm "$CROSVM_BIN")
fi

case "$MODE_NAME" in
    M1|m1)
        CMD+=(--mode unprotected)
        CMD+=(--params "console=ttyS0")
        CMD+=(--params "root=/dev/vda")
        CMD+=(--params "rw")
        ;;
    M2|m2)
        CMD+=(--mode without-firmware)
        CMD+=(--params "console=ttyS0")
        CMD+=(--params "earlyprintk=serial")
        CMD+=(--params "root=/dev/vda")
        CMD+=(--params "rw")
        ;;
    M3|m3)
        TUNED_BLOCK_OPTS="direct=true,async-executor=uring,multiple-workers=true,packed-queue=true"
        CMD+=(--mode without-firmware)
        CMD+=(--rootfs-opts "$TUNED_BLOCK_OPTS")
        CMD+=(--data-disk-opts "$TUNED_BLOCK_OPTS")
        CMD+=(--params "console=ttyS0")
        CMD+=(--params "earlyprintk=serial")
        CMD+=(--params "root=/dev/vda")
        CMD+=(--params "rw")
        CMD+=(--params "virtio_blk.num_request_queues=${CPU_COUNT}")
        CMD+=(--params "virtio_blk.poll_queues=1")
        ;;
    *)
        die "--mode must be one of: M1, M2, M3"
        ;;
esac

if [[ "$DRY_RUN" -eq 1 ]]; then
    CMD+=(--dry-run)
fi

for param in "${EXTRA_PARAMS[@]}"; do
    CMD+=(--params "$param")
done

exec "${CMD[@]}"
