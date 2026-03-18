#!/usr/bin/env bash

set -euo pipefail

SCRIPT_NAME="$(basename "$0")"
DEVICE="${PKVM_FIO_DEVICE:-/dev/vdb}"
MOUNTPOINT="${PKVM_FIO_MOUNTPOINT:-/mnt/fio}"
RESULT_ROOT="${PKVM_FIO_RESULT_ROOT:-/var/log/pkvm-phase0}"
SUITE_DIR="${PKVM_FIO_SUITE_DIR:-/usr/local/share/pkvm-phase0/fio}"
TIMESTAMP="${PKVM_FIO_TIMESTAMP:-$(date -u +%Y%m%dT%H%M%SZ)}"
RESULT_DIR="${RESULT_ROOT}/${TIMESTAMP}"
POWER_OFF="${PKVM_FIO_POWER_OFF:-0}"
JOB_SPEC="${PKVM_FIO_JOBS:-}"
CMDLINE="$(cat /proc/cmdline 2>/dev/null || true)"
PROFILE_FILE="/proc/pkvm_guest_profile"

DEFAULT_JOBS=(
    randread-4k
    randwrite-4k
    read-128k
    write-128k
    fsync-4k
)

declare -a JOBS=()

usage() {
    cat <<'EOF'
Usage:
  pkvm-phase0-run-fio.sh [--device /dev/vdb] [--mountpoint /mnt/fio] [--result-dir DIR]

This helper prepares the benchmark disk if needed, runs all fio jobs in
/usr/local/share/pkvm-phase0/fio, and stores JSON+ outputs plus environment
metadata under /var/log/pkvm-phase0/<timestamp>.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --device)
            DEVICE="${2:-}"
            shift 2
            ;;
        --mountpoint)
            MOUNTPOINT="${2:-}"
            shift 2
            ;;
        --result-dir)
            RESULT_DIR="${2:-}"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "[$SCRIPT_NAME] unknown option: $1" >&2
            exit 1
            ;;
    esac
done

for token in $CMDLINE; do
    case "$token" in
        pkvm_fio_run_id=*)
            if [[ -z "${PKVM_FIO_TIMESTAMP:-}" ]]; then
                TIMESTAMP="${token#pkvm_fio_run_id=}"
                RESULT_DIR="${RESULT_ROOT}/${TIMESTAMP}"
            fi
            ;;
        pkvm_fio_poweroff=1)
            POWER_OFF=1
            ;;
        pkvm_fio_jobs=*)
            if [[ -z "${PKVM_FIO_JOBS:-}" ]]; then
                JOB_SPEC="${token#pkvm_fio_jobs=}"
            fi
            ;;
    esac
done

if [[ -n "$JOB_SPEC" ]]; then
    IFS=',' read -r -a JOBS <<<"$JOB_SPEC"
else
    JOBS=("${DEFAULT_JOBS[@]}")
fi

mkdir -p "$RESULT_DIR"

if ! mountpoint -q "$MOUNTPOINT"; then
    /usr/local/bin/pkvm-phase0-prepare-disk.sh "$DEVICE" "$MOUNTPOINT"
fi

uname -a >"${RESULT_DIR}/uname.txt"
cat /proc/cmdline >"${RESULT_DIR}/cmdline.txt"
lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINT >"${RESULT_DIR}/lsblk.txt"
mount >"${RESULT_DIR}/mount.txt"

if [[ -r "$PROFILE_FILE" ]]; then
    cat "$PROFILE_FILE" >"${RESULT_DIR}/pkvm-guest-profile.initial.txt"
fi

for job in "${JOBS[@]}"; do
    [[ -n "$job" ]] || continue
    [[ -f "${SUITE_DIR}/${job}.fio" ]] || {
        echo "[${SCRIPT_NAME}] fio job not found: ${SUITE_DIR}/${job}.fio" >&2
        exit 1
    }

    if [[ -w "$PROFILE_FILE" ]]; then
        printf 'reset\n' >"$PROFILE_FILE"
    fi

    fio \
        --directory="$MOUNTPOINT" \
        --output-format=json+ \
        --output "${RESULT_DIR}/${job}.json" \
        "${SUITE_DIR}/${job}.fio"

    if [[ -r "$PROFILE_FILE" ]]; then
        cat "$PROFILE_FILE" >"${RESULT_DIR}/${job}.pkvm-guest-profile.txt"
    fi
done

echo "[${SCRIPT_NAME}] fio results written to ${RESULT_DIR}"

if [[ "$POWER_OFF" == "1" ]]; then
    sync
    echo o >/proc/sysrq-trigger
fi
