#!/usr/bin/env bash

set -euo pipefail

SCRIPT_NAME="$(basename "$0")"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MATRIX_RUNNER="${REPO_ROOT}/bench/phase0/run_matrix.sh"

MODE_NAME=""
KERNEL_IMAGE=""
ROOTFS_IMAGE=""
DATA_DISK_IMAGE=""
RESULT_ROOT="${REPO_ROOT}/out/results/phase0"
CROSVM_BIN=""
MEM_MIB=4096
CPU_COUNT=4
TIMEOUT_SECS=480
SUDO_MODE="auto"

usage() {
    cat <<'EOF'
Usage:
  bench/phase0/run_mode_and_collect.sh --mode M1|M2|M3 --kernel PATH --rootfs PATH --data-disk PATH [options]

This helper:
1. clones the benchmark rootfs image for the selected mode
2. boots the guest with init=/usr/local/bin/pkvm-phase0-run-fio.sh
3. waits for the guest to power off after the fio suite
4. extracts /var/log/pkvm-phase0/<run_id> from the rootfs image into out/results/phase0

Optional:
  --result-root PATH   Host-side output root. Default: out/results/phase0
  --crosvm PATH        Explicit crosvm binary
  --mem MiB            Guest memory. Default: 4096
  --cpus N             Guest vCPU count. Default: 4
  --timeout SECS       End-to-end timeout. Default: 480
  --sudo MODE          Passed through to run_matrix.sh. Default: auto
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
        --result-root)
            RESULT_ROOT="${2:-}"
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
        --timeout)
            TIMEOUT_SECS="${2:-}"
            shift 2
            ;;
        --sudo)
            SUDO_MODE="${2:-}"
            shift 2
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

[[ -x "$MATRIX_RUNNER" ]] || die "matrix runner not found: $MATRIX_RUNNER"
[[ -n "$MODE_NAME" ]] || die "--mode is required"
[[ -f "$KERNEL_IMAGE" ]] || die "kernel image not found: $KERNEL_IMAGE"
[[ -f "$ROOTFS_IMAGE" ]] || die "rootfs not found: $ROOTFS_IMAGE"
[[ -f "$DATA_DISK_IMAGE" ]] || die "data disk not found: $DATA_DISK_IMAGE"
[[ "$TIMEOUT_SECS" =~ ^[0-9]+$ ]] || die "--timeout must be an integer"

RUN_ID="$(printf '%s-%s' "${MODE_NAME,,}" "$(date -u +%Y%m%dT%H%M%SZ)")"
HOST_RESULT_DIR="${RESULT_ROOT}/${RUN_ID}"
GUEST_RESULT_DIR="/var/log/pkvm-phase0/${RUN_ID}"
ROOTFS_CLONE="${HOST_RESULT_DIR}/rootfs.img"
SERIAL_LOG="${HOST_RESULT_DIR}/serial.log"

mkdir -p "$HOST_RESULT_DIR"
cp --reflink=auto "$ROOTFS_IMAGE" "$ROOTFS_CLONE"

declare -a CMD=(
    "$MATRIX_RUNNER"
    --mode "$MODE_NAME"
    --kernel "$KERNEL_IMAGE"
    --rootfs "$ROOTFS_CLONE"
    --data-disk "$DATA_DISK_IMAGE"
    --mem "$MEM_MIB"
    --cpus "$CPU_COUNT"
    --sudo "$SUDO_MODE"
    --param "init=/usr/local/bin/pkvm-phase0-init.sh"
    --param "pkvm_fio_run_id=${RUN_ID}"
    --param "pkvm_fio_poweroff=1"
)

if [[ -n "$CROSVM_BIN" ]]; then
    CMD+=(--crosvm "$CROSVM_BIN")
fi

printf '[%s] run id: %s\n' "$SCRIPT_NAME" "$RUN_ID"
printf '[%s] host result dir: %s\n' "$SCRIPT_NAME" "$HOST_RESULT_DIR"
printf '[%s] guest result dir: %s\n' "$SCRIPT_NAME" "$GUEST_RESULT_DIR"

{
    printf '[%s] command:' "$SCRIPT_NAME"
    for arg in "${CMD[@]}"; do
        printf ' %q' "$arg"
    done
    printf '\n'
} | tee "$SERIAL_LOG"

printf -v RUN_CMD_STR '%q ' "${CMD[@]}"
printf -v SERIAL_LOG_Q '%q' "$SERIAL_LOG"
PIPE_CMD="${RUN_CMD_STR}2>&1 | tee -a ${SERIAL_LOG_Q}"

timeout "${TIMEOUT_SECS}s" sh -c "$PIPE_CMD"

mkdir -p "${HOST_RESULT_DIR}/guest-results"
debugfs -R "rdump ${GUEST_RESULT_DIR} ${HOST_RESULT_DIR}/guest-results" "$ROOTFS_CLONE" >/dev/null 2>&1

if [[ ! -d "${HOST_RESULT_DIR}/guest-results/${RUN_ID}" ]]; then
    die "failed to extract guest results from ${ROOTFS_CLONE}"
fi

echo "[$SCRIPT_NAME] extracted guest results to ${HOST_RESULT_DIR}/guest-results/${RUN_ID}"
