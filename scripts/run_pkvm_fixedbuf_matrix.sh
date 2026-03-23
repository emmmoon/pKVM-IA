#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

CROSVM="${REPO_ROOT}/out/tools/crosvm-fixedbuf-proto-min"
MEM_MIB=4096
CPUS=4
FIO_RUNTIME=60
FIO_RAMP_TIME=10
REPS=2
JOB_SPEC="randread-4k,read-128k"
DROP_HOST_CACHES=1
LABEL_PREFIX="strict"
FIXED_BUFFER_MAX_IO_BYTES=""
EXTRA_ARGS=()

usage() {
    cat <<EOF
Usage:
  $(basename "$0") [options]

Options:
  --crosvm PATH          crosvm binary path
  --mem MiB              guest memory in MiB (default: ${MEM_MIB})
  --cpus N               guest vCPU count (default: ${CPUS})
  --fio-runtime SEC      fio runtime in seconds (default: ${FIO_RUNTIME})
  --fio-ramp-time SEC    fio ramp time in seconds (default: ${FIO_RAMP_TIME})
  --jobs LIST            comma-separated job list (default: ${JOB_SPEC})
  --reps N               repetition count per scheme/job (default: ${REPS})
  --label-prefix PREFIX  run label prefix (default: ${LABEL_PREFIX})
  --fixed-buffer-max-io-bytes N
                         limit fixed-buffer fast path to requests no larger
                         than N bytes
  --keep-host-caches     do not drop host caches before each run
  --extra-arg ARG        extra argument forwarded to run_pkvm_phase0_fio.sh
  -h, --help             show this help

This helper runs the archived fixed-buffer comparison matrix with the current
recommended default of 2 repetitions:
  baseline / uring-only / register
  x randread-4k / read-128k
EOF
}

run_one() {
    local scheme="$1"
    local job="$2"
    local rep="$3"
    local label="${LABEL_PREFIX}-r${rep}-${scheme}-${job}"
    local -a args=(
        --sudo auto
        --crosvm "$CROSVM"
        --mem "$MEM_MIB"
        --cpus "$CPUS"
        --jobs "$job"
        --fio-runtime "$FIO_RUNTIME"
        --fio-ramp-time "$FIO_RAMP_TIME"
        --prepare-read-files
        --reset-stats-at-fio-start
        --data-block-direct
        --block-profile
        --param nokaslr
        --label "$label"
    )

    if [[ "$DROP_HOST_CACHES" == "1" ]]; then
        args+=(--drop-host-caches)
    fi

    case "$scheme" in
        baseline)
            ;;
        uring-only)
            args+=(--async-executor uring --block-async-executor uring)
            ;;
        register)
            args+=(
                --async-executor uring
                --block-async-executor uring
                --fixed-buffer-auto-probe
                --fixed-buffer-target data
                --uring-debug
            )
            if [[ -n "${FIXED_BUFFER_MAX_IO_BYTES}" ]]; then
                args+=(--fixed-buffer-max-io-bytes "${FIXED_BUFFER_MAX_IO_BYTES}")
            fi
            ;;
        *)
            echo "unknown scheme: ${scheme}" >&2
            return 2
            ;;
    esac

    args+=("${EXTRA_ARGS[@]}")

    printf 'START rep=%s scheme=%s job=%s %s\n' \
        "$rep" "$scheme" "$job" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    bash "${REPO_ROOT}/scripts/run_pkvm_phase0_fio.sh" "${args[@]}"
    printf 'END   rep=%s scheme=%s job=%s %s\n' \
        "$rep" "$scheme" "$job" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --crosvm)
            CROSVM="$2"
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
        --fio-runtime)
            FIO_RUNTIME="$2"
            shift 2
            ;;
        --fio-ramp-time)
            FIO_RAMP_TIME="$2"
            shift 2
            ;;
        --jobs)
            JOB_SPEC="$2"
            shift 2
            ;;
        --reps)
            REPS="$2"
            shift 2
            ;;
        --label-prefix)
            LABEL_PREFIX="$2"
            shift 2
            ;;
        --fixed-buffer-max-io-bytes)
            FIXED_BUFFER_MAX_IO_BYTES="$2"
            shift 2
            ;;
        --keep-host-caches)
            DROP_HOST_CACHES=0
            shift
            ;;
        --extra-arg)
            EXTRA_ARGS+=("$2")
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

IFS=',' read -r -a jobs <<<"$JOB_SPEC"

for rep in $(seq 1 "$REPS"); do
    for job in "${jobs[@]}"; do
        [[ -n "$job" ]] || continue
        run_one baseline "$job" "$rep"
        run_one uring-only "$job" "$rep"
        run_one register "$job" "$rep"
    done
done
