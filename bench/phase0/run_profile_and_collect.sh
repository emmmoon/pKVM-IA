#!/usr/bin/env bash

set -euo pipefail

SCRIPT_NAME="$(basename "$0")"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RUNNER="${REPO_ROOT}/scripts/run_pkvm_guest.sh"

PROFILE_NAME=""
KERNEL_IMAGE=""
ROOTFS_IMAGE=""
DATA_DISK_IMAGE=""
RESULT_ROOT="${REPO_ROOT}/out/results/phase0"
CROSVM_BIN=""
MEM_MIB=4096
CPU_COUNT=4
TIMEOUT_SECS=480
SUDO_MODE="auto"
RUN_ID=""
declare -a FIO_JOBS=()

usage() {
    cat <<'EOF'
Usage:
  bench/phase0/run_profile_and_collect.sh --profile NAME --kernel PATH --rootfs PATH --data-disk PATH [options]

This helper clones the benchmark rootfs, boots a guest for one benchmark profile,
waits for the guest to power off after fio, and extracts /var/log/pkvm-phase0/<run_id>.

Profiles:
  m1-baseline           Unprotected KVM guest baseline.
  m2-baseline           Protected guest baseline.
  m2-data-direct        Protected guest, data disk only, O_DIRECT on host image.
  m2-data-uring         Protected guest, data disk only, crosvm uring executor.
  m2-data-direct-uring  Protected guest, data disk only, direct + uring.
  m2-data-workers       Protected guest, data disk only, multiple block workers.
  m2-data-packed        Protected guest, data disk only, packed virtqueue.
  m2-guest-numq         Protected guest, guest virtio_blk.num_request_queues=<cpus>.
  m2-guest-poll1        Protected guest, guest virtio_blk.poll_queues=1.
  m2-guest-numq-poll1   Protected guest, guest queue-count + poll queue together.
  m2-data-all           Protected guest, data disk only, full data-path bundle.
  m3-legacy             Historical M3 bundle: rootfs + data disk + guest queue tuning.

Options:
  --result-root PATH    Host-side output root. Default: out/results/phase0
  --crosvm PATH         Explicit crosvm binary
  --mem MiB             Guest memory. Default: 4096
  --cpus N              Guest vCPU count. Default: 4
  --timeout SECS        End-to-end timeout. Default: 480
  --sudo MODE           Passed through to run_pkvm_guest.sh. Default: auto
  --run-id STRING       Override the auto-generated run id.
  --fio-job NAME        Run a single fio workload inside the guest. Can be
                        given multiple times.
EOF
}

die() {
    echo "[$SCRIPT_NAME] $*" >&2
    exit 1
}

join_csv() {
    local first=1
    local item

    for item in "$@"; do
        if [[ $first -eq 1 ]]; then
            printf '%s' "$item"
            first=0
        else
            printf ',%s' "$item"
        fi
    done
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --profile)
            PROFILE_NAME="${2:-}"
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
        --run-id)
            RUN_ID="${2:-}"
            shift 2
            ;;
        --fio-job)
            FIO_JOBS+=("${2:-}")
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

[[ -x "$RUNNER" ]] || die "run script not found: $RUNNER"
[[ -n "$PROFILE_NAME" ]] || die "--profile is required"
[[ -f "$KERNEL_IMAGE" ]] || die "kernel image not found: $KERNEL_IMAGE"
[[ -f "$ROOTFS_IMAGE" ]] || die "rootfs not found: $ROOTFS_IMAGE"
[[ -f "$DATA_DISK_IMAGE" ]] || die "data disk not found: $DATA_DISK_IMAGE"
[[ "$CPU_COUNT" =~ ^[0-9]+$ ]] || die "--cpus must be an integer"
[[ "$TIMEOUT_SECS" =~ ^[0-9]+$ ]] || die "--timeout must be an integer"

if [[ -z "$RUN_ID" ]]; then
    RUN_ID="$(printf '%s-c%s-%s' "${PROFILE_NAME}" "${CPU_COUNT}" "$(date -u +%Y%m%dT%H%M%SZ)")"
fi
HOST_RESULT_DIR="${RESULT_ROOT}/${RUN_ID}"
GUEST_RESULT_DIR="/var/log/pkvm-phase0/${RUN_ID}"
ROOTFS_CLONE="${HOST_RESULT_DIR}/rootfs.img"
SERIAL_LOG="${HOST_RESULT_DIR}/serial.log"

mkdir -p "$HOST_RESULT_DIR" "${HOST_RESULT_DIR}/guest-results"
cp --reflink=auto "$ROOTFS_IMAGE" "$ROOTFS_CLONE"

MODE_NAME=""
ROOTFS_OPTS=""
DATA_DISK_OPTS=""
declare -a EXTRA_PARAMS=()
declare -a DATA_OPT_LIST=()

case "$PROFILE_NAME" in
    m1-baseline)
        MODE_NAME="unprotected"
        EXTRA_PARAMS+=("console=ttyS0" "root=/dev/vda" "rw")
        ;;
    m2-baseline)
        MODE_NAME="without-firmware"
        EXTRA_PARAMS+=("console=ttyS0" "earlyprintk=serial" "root=/dev/vda" "rw")
        ;;
    m2-data-direct)
        MODE_NAME="without-firmware"
        DATA_OPT_LIST+=("direct=true")
        EXTRA_PARAMS+=("console=ttyS0" "earlyprintk=serial" "root=/dev/vda" "rw")
        ;;
    m2-data-uring)
        MODE_NAME="without-firmware"
        DATA_OPT_LIST+=("async-executor=uring")
        EXTRA_PARAMS+=("console=ttyS0" "earlyprintk=serial" "root=/dev/vda" "rw")
        ;;
    m2-data-direct-uring)
        MODE_NAME="without-firmware"
        DATA_OPT_LIST+=("direct=true" "async-executor=uring")
        EXTRA_PARAMS+=("console=ttyS0" "earlyprintk=serial" "root=/dev/vda" "rw")
        ;;
    m2-data-workers)
        MODE_NAME="without-firmware"
        DATA_OPT_LIST+=("multiple-workers=true")
        EXTRA_PARAMS+=("console=ttyS0" "earlyprintk=serial" "root=/dev/vda" "rw")
        ;;
    m2-data-packed)
        MODE_NAME="without-firmware"
        DATA_OPT_LIST+=("packed-queue=true")
        EXTRA_PARAMS+=("console=ttyS0" "earlyprintk=serial" "root=/dev/vda" "rw")
        ;;
    m2-guest-numq)
        MODE_NAME="without-firmware"
        EXTRA_PARAMS+=(
            "console=ttyS0"
            "earlyprintk=serial"
            "root=/dev/vda"
            "rw"
            "virtio_blk.num_request_queues=${CPU_COUNT}"
        )
        ;;
    m2-guest-poll1)
        MODE_NAME="without-firmware"
        EXTRA_PARAMS+=(
            "console=ttyS0"
            "earlyprintk=serial"
            "root=/dev/vda"
            "rw"
            "virtio_blk.poll_queues=1"
        )
        ;;
    m2-guest-numq-poll1)
        MODE_NAME="without-firmware"
        EXTRA_PARAMS+=(
            "console=ttyS0"
            "earlyprintk=serial"
            "root=/dev/vda"
            "rw"
            "virtio_blk.num_request_queues=${CPU_COUNT}"
            "virtio_blk.poll_queues=1"
        )
        ;;
    m2-data-all)
        MODE_NAME="without-firmware"
        DATA_OPT_LIST+=(
            "direct=true"
            "async-executor=uring"
            "multiple-workers=true"
            "packed-queue=true"
        )
        EXTRA_PARAMS+=(
            "console=ttyS0"
            "earlyprintk=serial"
            "root=/dev/vda"
            "rw"
            "virtio_blk.num_request_queues=${CPU_COUNT}"
            "virtio_blk.poll_queues=1"
        )
        ;;
    m3-legacy)
        MODE_NAME="without-firmware"
        ROOTFS_OPTS="$(join_csv direct=true async-executor=uring multiple-workers=true packed-queue=true)"
        DATA_DISK_OPTS="$ROOTFS_OPTS"
        EXTRA_PARAMS+=(
            "console=ttyS0"
            "earlyprintk=serial"
            "root=/dev/vda"
            "rw"
            "virtio_blk.num_request_queues=${CPU_COUNT}"
            "virtio_blk.poll_queues=1"
        )
        ;;
    *)
        die "unknown profile: $PROFILE_NAME"
        ;;
esac

if [[ ${#DATA_OPT_LIST[@]} -gt 0 ]]; then
    DATA_DISK_OPTS="$(join_csv "${DATA_OPT_LIST[@]}")"
fi

declare -a CMD=(
    "$RUNNER"
    --mode "$MODE_NAME"
    --kernel "$KERNEL_IMAGE"
    --rootfs "$ROOTFS_CLONE"
    --data-disk "$DATA_DISK_IMAGE"
    --mem "$MEM_MIB"
    --cpus "$CPU_COUNT"
    --sudo "$SUDO_MODE"
)

if [[ -n "$CROSVM_BIN" ]]; then
    CMD+=(--crosvm "$CROSVM_BIN")
fi

if [[ -n "$ROOTFS_OPTS" ]]; then
    CMD+=(--rootfs-opts "$ROOTFS_OPTS")
fi

if [[ -n "$DATA_DISK_OPTS" ]]; then
    CMD+=(--data-disk-opts "$DATA_DISK_OPTS")
fi

EXTRA_PARAMS+=(
    "init=/usr/local/bin/pkvm-phase0-init.sh"
    "pkvm_fio_run_id=${RUN_ID}"
    "pkvm_fio_poweroff=1"
)

if [[ ${#FIO_JOBS[@]} -gt 0 ]]; then
    EXTRA_PARAMS+=("pkvm_fio_jobs=$(join_csv "${FIO_JOBS[@]}")")
fi

for param in "${EXTRA_PARAMS[@]}"; do
    CMD+=(--params "$param")
done

printf '[%s] profile: %s\n' "$SCRIPT_NAME" "$PROFILE_NAME"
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

set +e
debugfs -R "rdump ${GUEST_RESULT_DIR} ${HOST_RESULT_DIR}/guest-results" "$ROOTFS_CLONE" >/dev/null 2>&1
DEBUGFS_STATUS=$?
set -e

if [[ ! -d "${HOST_RESULT_DIR}/guest-results/${RUN_ID}" ]]; then
    die "failed to extract guest results from ${ROOTFS_CLONE} (debugfs status: ${DEBUGFS_STATUS})"
fi

echo "[$SCRIPT_NAME] extracted guest results to ${HOST_RESULT_DIR}/guest-results/${RUN_ID}"
