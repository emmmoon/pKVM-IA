#!/usr/bin/env bash

set -euo pipefail

SCRIPT_NAME="$(basename "$0")"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PROFILE_RUNNER="${REPO_ROOT}/bench/phase0/run_profile_and_collect.sh"
SUDO_CMD=(sudo -n)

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
declare -a FIO_JOBS=()

usage() {
    cat <<'EOF'
Usage:
  run_vmexit_profile.sh --profile NAME --kernel PATH --rootfs PATH --data-disk PATH --fio-job NAME [options]

This helper:
1. enables pKVM vmexit tracing via debugfs
2. runs a single-workload protected guest benchmark
3. dumps vmexit trace output next to the benchmark results

Supported profiles:
  m2-baseline
  m2-data-direct
  m2-data-uring
  m2-data-direct-uring
  m2-data-workers
  m2-data-packed
  m2-guest-numq
  m2-guest-poll1
  m2-guest-numq-poll1
  m2-data-all
  m3-legacy

Options:
  --result-root PATH    Host-side output root. Default: out/results/phase0
  --crosvm PATH         Explicit crosvm binary
  --mem MiB             Guest memory. Default: 4096
  --cpus N              Guest vCPU count. Default: 4
  --timeout SECS        End-to-end timeout. Default: 480
  --sudo MODE           Passed through to run_profile_and_collect.sh. Default: auto
  --fio-job NAME        Single fio workload to run. May be repeated.
EOF
}

die() {
    echo "[$SCRIPT_NAME] $*" >&2
    exit 1
}

sanitize_token() {
    printf '%s' "$1" | tr ',/' '__'
}

run_with_log() {
    printf '[%s] +' "$SCRIPT_NAME"
    for arg in "$@"; do
        printf ' %q' "$arg"
    done
    printf '\n'
    "$@"
}

run_sudo_with_log() {
    run_with_log "${SUDO_CMD[@]}" "$@"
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

[[ -x "$PROFILE_RUNNER" ]] || die "profile runner not found: $PROFILE_RUNNER"
[[ -n "$PROFILE_NAME" ]] || die "--profile is required"
[[ -f "$KERNEL_IMAGE" ]] || die "kernel image not found: $KERNEL_IMAGE"
[[ -f "$ROOTFS_IMAGE" ]] || die "rootfs not found: $ROOTFS_IMAGE"
[[ -f "$DATA_DISK_IMAGE" ]] || die "data disk not found: $DATA_DISK_IMAGE"
[[ ${#FIO_JOBS[@]} -gt 0 ]] || die "at least one --fio-job is required"

case "$PROFILE_NAME" in
    m2-*|m3-legacy)
        ;;
    *)
        die "vmexit profiling is only meaningful for protected profiles"
        ;;
esac

JOB_LABEL="$(sanitize_token "$(IFS=,; printf '%s' "${FIO_JOBS[*]}")")"
RUN_ID="$(printf '%s-vmexit-%s-c%s-%s' \
    "$PROFILE_NAME" "$JOB_LABEL" "$CPU_COUNT" "$(date -u +%Y%m%dT%H%M%SZ)")"
HOST_RESULT_DIR="${RESULT_ROOT}/${RUN_ID}"
TRACE_LOG="${HOST_RESULT_DIR}/vmexit-trace.txt"

mkdir -p "$HOST_RESULT_DIR"

cleanup() {
    set +e
    "${SUDO_CMD[@]}" sh -c 'echo 0 > /sys/kernel/debug/pkvm/set_vmexit_trace' >/dev/null 2>&1
}

trap cleanup EXIT

if ! "${SUDO_CMD[@]}" true >/dev/null 2>&1; then
    die "non-interactive sudo is required to access /sys/kernel/debug/pkvm"
fi

run_sudo_with_log sh -c 'echo 0 > /sys/kernel/debug/pkvm/set_vmexit_trace'
run_sudo_with_log sh -c 'echo 1 > /sys/kernel/debug/pkvm/set_vmexit_trace'

declare -a CMD=(
    "$PROFILE_RUNNER"
    --profile "$PROFILE_NAME"
    --kernel "$KERNEL_IMAGE"
    --rootfs "$ROOTFS_IMAGE"
    --data-disk "$DATA_DISK_IMAGE"
    --result-root "$RESULT_ROOT"
    --mem "$MEM_MIB"
    --cpus "$CPU_COUNT"
    --timeout "$TIMEOUT_SECS"
    --sudo "$SUDO_MODE"
    --run-id "$RUN_ID"
)

if [[ -n "$CROSVM_BIN" ]]; then
    CMD+=(--crosvm "$CROSVM_BIN")
fi

for job in "${FIO_JOBS[@]}"; do
    CMD+=(--fio-job "$job")
done

run_with_log "${CMD[@]}"
run_sudo_with_log sh -c "cat /sys/kernel/debug/pkvm/dump_vmexit_trace | tee '$TRACE_LOG'"
run_sudo_with_log sh -c 'echo 0 > /sys/kernel/debug/pkvm/set_vmexit_trace'

echo "[$SCRIPT_NAME] vmexit trace written to ${TRACE_LOG}"
