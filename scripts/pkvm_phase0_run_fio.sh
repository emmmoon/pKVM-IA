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
EMIT_SWIOTLB_INFO=0
FIXEDBUF_WAIT_SECS=0
EMIT_FIO_READY=0
FIO_READY_WAIT_SECS=0
PREPARE_READ_FILES=0
PREWARM_SWIOTLB_BEFORE_FIO=0
SHADOW_EPT_PREWARM_WAIT_SECS=0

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
        pkvm_fixedbuf_emit_swiotlb=1)
            EMIT_SWIOTLB_INFO=1
            ;;
        pkvm_fixedbuf_wait_secs=*)
            FIXEDBUF_WAIT_SECS="${token#pkvm_fixedbuf_wait_secs=}"
            ;;
        pkvm_fixedbuf_emit_fio_ready=1)
            EMIT_FIO_READY=1
            ;;
        pkvm_fixedbuf_fio_ready_wait_secs=*)
            FIO_READY_WAIT_SECS="${token#pkvm_fixedbuf_fio_ready_wait_secs=}"
            ;;
        pkvm_fio_prepare_read_files=1)
            PREPARE_READ_FILES=1
            ;;
        pkvm_swiotlb_prewarm_before_fio=1)
            PREWARM_SWIOTLB_BEFORE_FIO=1
            ;;
        pkvm_shadow_ept_prewarm_wait_secs=*)
            SHADOW_EPT_PREWARM_WAIT_SECS="${token#pkvm_shadow_ept_prewarm_wait_secs=}"
            ;;
    esac
done

if [[ -n "$JOB_SPEC" ]]; then
    IFS=',' read -r -a JOBS <<<"$JOB_SPEC"
else
    JOBS=("${DEFAULT_JOBS[@]}")
fi

mkdir -p "$RESULT_DIR"

parse_fio_size_bytes() {
    local value="$1"

    if [[ "$value" =~ ^([0-9]+)([KkMmGgTt]?)$ ]]; then
        local count="${BASH_REMATCH[1]}"
        local unit="${BASH_REMATCH[2]}"
        case "$unit" in
            "")
                echo "$count"
                ;;
            [Kk])
                echo $((count * 1024))
                ;;
            [Mm])
                echo $((count * 1024 * 1024))
                ;;
            [Gg])
                echo $((count * 1024 * 1024 * 1024))
                ;;
            [Tt])
                echo $((count * 1024 * 1024 * 1024 * 1024))
                ;;
        esac
        return 0
    fi

    return 1
}

fio_job_value() {
    local key="$1"
    local job_file="$2"

    awk -F= -v wanted="$key" '
        $1 == wanted {
            value = $2
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", value)
        }
        END {
            if (value != "") {
                print value
            }
        }
    ' "$job_file"
}

prepare_read_files_if_needed() {
    local -A prepared=()
    local job job_file rw filename size bytes target count_mb current_size

    for job in "${JOBS[@]}"; do
        [[ -n "$job" ]] || continue
        job_file="${SUITE_DIR}/${job}.fio"
        [[ -f "$job_file" ]] || continue

        rw="$(fio_job_value rw "$job_file")"
        case "$rw" in
            read|randread)
                ;;
            *)
                continue
                ;;
        esac

        filename="$(fio_job_value filename "$job_file")"
        size="$(fio_job_value size "$job_file")"
        if [[ -z "$filename" || -z "$size" ]]; then
            echo "[${SCRIPT_NAME}] missing filename/size in ${job_file}" >&2
            exit 1
        fi

        bytes="$(parse_fio_size_bytes "$size")" || {
            echo "[${SCRIPT_NAME}] unsupported fio size '${size}' in ${job_file}" >&2
            exit 1
        }

        target="${MOUNTPOINT}/${filename}"
        if [[ -n "${prepared["$target"]:-}" ]]; then
            continue
        fi

        if [[ -f "$target" ]]; then
            current_size="$(stat -c %s "$target" 2>/dev/null || true)"
            if [[ "$current_size" == "$bytes" ]]; then
                prepared["$target"]=1
                continue
            fi
            rm -f "$target"
        fi

        count_mb=$(((bytes + 1048575) / 1048576))
        echo "[${SCRIPT_NAME}] pre-creating ${target} (${size}) before fio"
        dd if=/dev/zero of="$target" bs=1M count="$count_mb" conv=fsync status=none
        truncate -s "$bytes" "$target"
        sync
        prepared["$target"]=1
    done
}

if [[ "$EMIT_SWIOTLB_INFO" == "1" && -r /proc/pkvm_swiotlb_info ]]; then
    swiotlb_start="$(awk '$1 == "start" { print $2 }' /proc/pkvm_swiotlb_info)"
    swiotlb_bytes="$(awk '$1 == "bytes" { print $2 }' /proc/pkvm_swiotlb_info)"
    if [[ -n "$swiotlb_start" && -n "$swiotlb_bytes" ]]; then
        echo "PKVM_SWIOTLB_REGION start=${swiotlb_start} bytes=${swiotlb_bytes}"
    fi
fi

if [[ "${SHADOW_EPT_PREWARM_WAIT_SECS}" =~ ^[0-9]+$ ]] && [[ "$SHADOW_EPT_PREWARM_WAIT_SECS" != "0" ]]; then
    echo "[${SCRIPT_NAME}] waiting ${SHADOW_EPT_PREWARM_WAIT_SECS}s for host shadow EPT prewarm"
    sleep "$SHADOW_EPT_PREWARM_WAIT_SECS"
fi

if [[ "${FIXEDBUF_WAIT_SECS}" =~ ^[0-9]+$ ]] && [[ "$FIXEDBUF_WAIT_SECS" != "0" ]]; then
    echo "[${SCRIPT_NAME}] waiting ${FIXEDBUF_WAIT_SECS}s for host fixed-buffer registration"
    sleep "$FIXEDBUF_WAIT_SECS"
fi

if ! mountpoint -q "$MOUNTPOINT"; then
    /usr/local/bin/pkvm-phase0-prepare-disk.sh "$DEVICE" "$MOUNTPOINT"
fi

if [[ "$PREPARE_READ_FILES" == "1" ]]; then
    prepare_read_files_if_needed
fi

if [[ "$PREWARM_SWIOTLB_BEFORE_FIO" == "1" ]]; then
    if [[ ! -w /proc/pkvm_swiotlb_prewarm ]]; then
        echo "[${SCRIPT_NAME}] /proc/pkvm_swiotlb_prewarm is unavailable" >&2
        exit 1
    fi
    echo "[${SCRIPT_NAME}] prewarming SWIOTLB pool before fio"
    echo 1 >/proc/pkvm_swiotlb_prewarm
fi

if [[ "$EMIT_FIO_READY" == "1" ]]; then
    echo "PKVM_FIO_READY"
fi

if [[ "${FIO_READY_WAIT_SECS}" =~ ^[0-9]+$ ]] && [[ "$FIO_READY_WAIT_SECS" != "0" ]]; then
    echo "[${SCRIPT_NAME}] waiting ${FIO_READY_WAIT_SECS}s for host stats reset"
    sleep "$FIO_READY_WAIT_SECS"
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
