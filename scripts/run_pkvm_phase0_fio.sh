#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

if [[ -x "${REPO_ROOT}/out/tools/crosvm-fixedbuf-proto-min" ]]; then
    CROSVM="${REPO_ROOT}/out/tools/crosvm-fixedbuf-proto-min"
else
    CROSVM="${REPO_ROOT}/out/tools/crosvm"
fi

KERNEL="${REPO_ROOT}/out/guest-pkvm/arch/x86/boot/bzImage"
ROOTFS_TREE="${REPO_ROOT}/out/ubuntu-rootfs/rootfs-tree"
DATA_DISK="${REPO_ROOT}/out/bench-data/fio-data.img"
MODE="without-firmware"
SUDO_MODE="auto"
MEM_MIB=2048
CPUS=2
ROOTFS_SIZE_MIB=2048
TIMEOUT_SECS=240
ASYNC_EXECUTOR=""
BLOCK_ASYNC_EXECUTOR=""
DATA_BLOCK_DIRECT=0
FIXED_BUFFER_REGIONS=""
FIXED_BUFFER_SOURCE=""
FIXED_BUFFER_TARGET="data"
FIXED_BUFFER_CHUNK_SIZE=""
FIXED_BUFFER_AUTO_PROBE=0
FIXED_BUFFER_RUNTIME_REGISTER=0
FIXED_BUFFER_RUNTIME_WAIT_SECS=8
RESET_STATS_AT_FIO_START=0
FIO_READY_WAIT_SECS=3
PREPARE_READ_FILES=0
PREWARM_SWIOTLB_BEFORE_FIO=0
SHADOW_EPT_PREWARM_BEFORE_FIO=0
SHADOW_EPT_PREWARM_WAIT_SECS=15
RESET_EPT_FAULT_TRACE_AT_FIO_START=0
MEMLOCK_LIMIT=""
URING_DEBUG=0
BLOCK_PROFILE=0
DROP_HOST_CACHES=0
FIO_RUNTIME=15
FIO_RAMP_TIME=3
FIO_DIRECT=""
JOB_SPEC="randread-4k,read-128k"
LABEL=""
EXTRA_PARAMS=()
TIMESTAMP="$(date -u +%Y%m%dT%H%M%SZ)"
RUN_ID="phase0-fio-${TIMESTAMP}"
RESULT_DIR="${REPO_ROOT}/out/results/phase0-fio/${RUN_ID}"

usage() {
    cat <<EOF
Usage:
  $(basename "$0") [options]

Options:
  --crosvm PATH               crosvm binary path
  --kernel PATH               guest kernel bzImage
  --rootfs-tree PATH          source rootfs tree
  --data-disk PATH            benchmark data disk image
  --result-dir PATH           result directory
  --run-id ID                 guest-visible run identifier
  --label NAME                suffix added to the default run id
  --mode MODE                 without-firmware or unprotected
  --sudo MODE                 auto, always, or never
  --mem MiB                   guest memory in MiB
  --cpus N                    guest vcpu count
  --rootfs-size MiB           generated rootfs image size
  --timeout SECONDS           VM runtime timeout
  --jobs LIST                 comma-separated fio jobs
  --fio-runtime SECONDS       fio runtime per job
  --fio-ramp-time SECONDS     fio ramp_time per job
  --fio-direct 0|1            override fio direct= setting in copied job files
  --async-executor KIND       global crosvm async executor
  --block-async-executor KIND per-block async executor
  --data-block-direct         open the fio data disk with O_DIRECT on the host
  --fixed-buffer-regions SPEC export PKVM_CROSVM_FIXED_BUFFER_REGIONS=SPEC
  --fixed-buffer-source KIND `regions` or `guest-memory`
                              note: `guest-memory` currently requires a
                              tagged static SWIOTLB region and is not the
                              recommended x86 path; prefer `--fixed-buffer-auto-probe`
  --fixed-buffer-target KIND  all, root, or data
  --fixed-buffer-chunk-size N export PKVM_CROSVM_FIXED_BUFFER_CHUNK_SIZE=N
  --fixed-buffer-auto-probe   probe guest SWIOTLB metadata first and derive
                              fixed-buffer region automatically
  --fixed-buffer-runtime-register
                              derive SWIOTLB metadata from the same guest boot
                              and register it through the crosvm control socket
  --fixed-buffer-runtime-wait-secs N
                              guest-side wait before fio when using runtime
                              registration (default: ${FIXED_BUFFER_RUNTIME_WAIT_SECS})
  --reset-stats-at-fio-start  reset crosvm fixed-buffer/profile counters after
                              disk prep and immediately before fio
  --fio-ready-wait-secs N     guest-side wait after the fio-ready marker when
                              using --reset-stats-at-fio-start
  --prepare-read-files        pre-create read/randread fio target files inside
                              the guest before fio starts, so read benchmarks
                              do not spend measured time creating a fresh file
  --swiotlb-prewarm-before-fio
                              ask the guest to pre-touch the protected SWIOTLB
                              pool immediately before fio starts
  --shadow-ept-prewarm-before-fio
                              wait for guest SWIOTLB metadata/FIO_READY, then
                              ask host pKVM debugfs to batch prewarm the same
                              GPA range into shadow EPT before fio starts
  --shadow-ept-prewarm-wait-secs N
                              guest-side wait after FIO_READY when using
                              --shadow-ept-prewarm-before-fio (default:
                              ${SHADOW_EPT_PREWARM_WAIT_SECS})
  --reset-ept-fault-trace-at-fio-start
                              reset host /sys/kernel/debug/pkvm EPT fault
                              tracing counters at the guest FIO_READY point
  --memlock LIMIT             launch crosvm via prlimit with LIMIT bytes (or
                              unlimited); requires sudo access to prlimit
  --uring-debug               export PKVM_URING_DEBUG=1 for crosvm
  --block-profile             export PKVM_CROSVM_BLOCK_PROFILE=1 for crosvm
  --drop-host-caches          run sync + drop_caches=3 before launching crosvm
  --param VALUE               append one extra guest kernel parameter
EOF
}

extract_swiotlb_region() {
    local serial_log="$1"

    awk '
        BEGIN {
            in_section = 0
        }
        {
            sub(/\r$/, "", $0)
        }
        /^=== \/proc\/pkvm_swiotlb_info ===$/ {
            in_section = 1
            next
        }
        /^=== / {
            if (in_section) {
                exit
            }
        }
        in_section && $1 == "start" {
            start = $2
        }
        in_section && $1 == "bytes" {
            bytes = $2
        }
        END {
            if (start != "" && bytes != "") {
                printf "%s:%s\n", start, bytes
            }
        }
    ' "$serial_log"
}

extract_runtime_swiotlb_region() {
    local serial_log="$1"

    awk '
        {
            sub(/\r$/, "", $0)
        }
        /^PKVM_SWIOTLB_REGION / {
            for (i = 1; i <= NF; ++i) {
                if ($i ~ /^start=/) {
                    start = substr($i, 7)
                } else if ($i ~ /^bytes=/) {
                    bytes = substr($i, 7)
                }
            }
            if (start != "" && bytes != "") {
                printf "%s:%s\n", start, bytes
                exit
            }
        }
    ' "$serial_log"
}

has_fio_ready_marker() {
    local serial_log="$1"
    rg -q '^PKVM_FIO_READY\r?$' "$serial_log"
}

read_pkvm_debugfs_last_shadow_vm_handle() {
    local path="/sys/kernel/debug/pkvm/last_shadow_vm_handle"

    if [[ -r "$path" ]]; then
        cat "$path"
    elif [[ "$SUDO_MODE" != "never" ]]; then
        sudo -n cat "$path"
    else
        return 1
    fi
}

prewarm_pkvm_shadow_ept_range() {
    local shadow_vm_handle="$1"
    local region="$2"
    local path="/sys/kernel/debug/pkvm/prewarm_shadow_ept_range"
    local payload="${shadow_vm_handle} ${region%%:*} ${region##*:}"

    if [[ -w "$path" ]]; then
        printf '%s\n' "$payload" >"$path"
    elif [[ "$SUDO_MODE" != "never" ]]; then
        printf '%s\n' "$payload" | sudo -n tee "$path" >/dev/null
    else
        return 1
    fi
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
        --data-disk)
            DATA_DISK="$2"
            shift 2
            ;;
        --result-dir)
            RESULT_DIR="$2"
            shift 2
            ;;
        --run-id)
            RUN_ID="$2"
            shift 2
            ;;
        --label)
            LABEL="$2"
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
        --timeout)
            TIMEOUT_SECS="$2"
            shift 2
            ;;
        --jobs)
            JOB_SPEC="$2"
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
        --fio-direct)
            FIO_DIRECT="$2"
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
        --data-block-direct)
            DATA_BLOCK_DIRECT=1
            shift
            ;;
        --fixed-buffer-regions)
            FIXED_BUFFER_REGIONS="$2"
            shift 2
            ;;
        --fixed-buffer-source)
            FIXED_BUFFER_SOURCE="$2"
            shift 2
            ;;
        --fixed-buffer-target)
            FIXED_BUFFER_TARGET="$2"
            shift 2
            ;;
        --fixed-buffer-chunk-size)
            FIXED_BUFFER_CHUNK_SIZE="$2"
            shift 2
            ;;
        --fixed-buffer-auto-probe)
            FIXED_BUFFER_AUTO_PROBE=1
            shift
            ;;
        --fixed-buffer-runtime-register)
            FIXED_BUFFER_RUNTIME_REGISTER=1
            shift
            ;;
        --fixed-buffer-runtime-wait-secs)
            FIXED_BUFFER_RUNTIME_WAIT_SECS="$2"
            shift 2
            ;;
        --reset-stats-at-fio-start)
            RESET_STATS_AT_FIO_START=1
            shift
            ;;
        --fio-ready-wait-secs)
            FIO_READY_WAIT_SECS="$2"
            shift 2
            ;;
        --prepare-read-files)
            PREPARE_READ_FILES=1
            shift
            ;;
        --swiotlb-prewarm-before-fio)
            PREWARM_SWIOTLB_BEFORE_FIO=1
            shift
            ;;
        --shadow-ept-prewarm-before-fio)
            SHADOW_EPT_PREWARM_BEFORE_FIO=1
            shift
            ;;
        --shadow-ept-prewarm-wait-secs)
            SHADOW_EPT_PREWARM_WAIT_SECS="$2"
            shift 2
            ;;
        --reset-ept-fault-trace-at-fio-start)
            RESET_EPT_FAULT_TRACE_AT_FIO_START=1
            shift
            ;;
        --memlock)
            MEMLOCK_LIMIT="$2"
            shift 2
            ;;
        --uring-debug)
            URING_DEBUG=1
            shift
            ;;
        --block-profile)
            BLOCK_PROFILE=1
            shift
            ;;
        --drop-host-caches)
            DROP_HOST_CACHES=1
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

if [[ -n "$LABEL" ]]; then
    RUN_ID="${RUN_ID}-${LABEL}"
fi

if [[ "$RESULT_DIR" == "${REPO_ROOT}/out/results/phase0-fio/phase0-fio-${TIMESTAMP}" ]]; then
    RESULT_DIR="${REPO_ROOT}/out/results/phase0-fio/${RUN_ID}"
fi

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

if [[ "$FIXED_BUFFER_RUNTIME_REGISTER" == "1" ]]; then
    if [[ "$FIXED_BUFFER_AUTO_PROBE" == "1" ]]; then
        echo "--fixed-buffer-runtime-register conflicts with --fixed-buffer-auto-probe" >&2
        exit 1
    fi
    if [[ -n "$FIXED_BUFFER_REGIONS" ]]; then
        echo "--fixed-buffer-runtime-register conflicts with --fixed-buffer-regions" >&2
        exit 1
    fi
    if [[ -n "$FIXED_BUFFER_SOURCE" && "$FIXED_BUFFER_SOURCE" != "regions" ]]; then
        echo "--fixed-buffer-runtime-register only supports the regions source" >&2
        exit 1
    fi
    case "$FIXED_BUFFER_TARGET" in
        root|data|all)
            ;;
        *)
            echo "unsupported --fixed-buffer-target for runtime registration: ${FIXED_BUFFER_TARGET}" >&2
            exit 1
            ;;
    esac
fi

if [[ "$PREWARM_SWIOTLB_BEFORE_FIO" == "1" && "$SHADOW_EPT_PREWARM_BEFORE_FIO" == "1" ]]; then
    echo "--swiotlb-prewarm-before-fio conflicts with --shadow-ept-prewarm-before-fio" >&2
    exit 1
fi

for path in \
    "$CROSVM" \
    "$KERNEL" \
    "$ROOTFS_TREE" \
    "$DATA_DISK" \
    "${REPO_ROOT}/scripts/pkvm_phase0_init.sh" \
    "${REPO_ROOT}/scripts/pkvm_phase0_prepare_disk.sh" \
    "${REPO_ROOT}/scripts/pkvm_phase0_run_fio.sh" \
    "${REPO_ROOT}/scripts/pkvm-phase0/fio"
do
    [[ -e "$path" ]] || {
        echo "missing required path: ${path}" >&2
        exit 1
    }
done

effective_fixed_buffer_source="${FIXED_BUFFER_SOURCE:-regions}"

PROBE_RESULT_DIR=""
if [[ "$effective_fixed_buffer_source" == "regions" && -z "$FIXED_BUFFER_REGIONS" && "$FIXED_BUFFER_AUTO_PROBE" == "1" ]]; then
    probe_cmd=(
        bash
        "${REPO_ROOT}/scripts/run_pkvm_swiotlb_probe.sh"
        --crosvm "$CROSVM"
        --kernel "$KERNEL"
        --rootfs-tree "$ROOTFS_TREE"
        --mode "$MODE"
        --sudo "$SUDO_MODE"
        --mem "$MEM_MIB"
        --cpus "$CPUS"
    )

    if [[ -n "$ASYNC_EXECUTOR" ]]; then
        probe_cmd+=(--async-executor "$ASYNC_EXECUTOR")
    fi

    if [[ -n "$BLOCK_ASYNC_EXECUTOR" ]]; then
        probe_cmd+=(--block-async-executor "$BLOCK_ASYNC_EXECUTOR")
    fi

    for extra_param in "${EXTRA_PARAMS[@]}"; do
        probe_cmd+=(--param "$extra_param")
    done

    probe_output="$("${probe_cmd[@]}")"
    printf '%s\n' "$probe_output"

    PROBE_RESULT_DIR="$(printf '%s\n' "$probe_output" | sed -n 's/^result_dir=//p' | tail -n 1)"
    if [[ -z "$PROBE_RESULT_DIR" ]]; then
        echo "failed to locate swiotlb probe result_dir" >&2
        exit 1
    fi

    probe_serial_log="${PROBE_RESULT_DIR}/serial.log"
    [[ -f "$probe_serial_log" ]] || {
        echo "missing swiotlb probe serial log: ${probe_serial_log}" >&2
        exit 1
    }

    FIXED_BUFFER_REGIONS="$(extract_swiotlb_region "$probe_serial_log")"
    if [[ -z "$FIXED_BUFFER_REGIONS" ]]; then
        echo "failed to derive SWIOTLB region from ${probe_serial_log}" >&2
        exit 1
    fi
fi

mkdir -p "$RESULT_DIR"

ROOTFS_COPY="${RESULT_DIR}/rootfs-tree"
ROOTFS_IMG="${RESULT_DIR}/rootfs.img"
SERIAL_LOG="${RESULT_DIR}/serial.log"
COMMAND_LOG="${RESULT_DIR}/command.txt"
MKFS_LOG="${RESULT_DIR}/mkfs-ext4.log"
EXPORT_LOG="${RESULT_DIR}/debugfs-export.log"
SUMMARY_TSV="${RESULT_DIR}/summary.tsv"
FIXEDBUF_STATS="${RESULT_DIR}/fixed-buffer-stats.txt"
GUEST_RESULTS_ROOT="${RESULT_DIR}/guest-results"
GUEST_RUN_DIR="${GUEST_RESULTS_ROOT}/${RUN_ID}"
CONTROL_SOCKET="/tmp/${RUN_ID}.sock"
NEED_CONTROL_SOCKET=0
NEED_SERIAL_ACTIONS=0

if [[ "$FIXED_BUFFER_RUNTIME_REGISTER" == "1" || "$RESET_STATS_AT_FIO_START" == "1" ]]; then
    NEED_CONTROL_SOCKET=1
    rm -f "$CONTROL_SOCKET"
fi
if [[ "$FIXED_BUFFER_RUNTIME_REGISTER" == "1" || "$RESET_STATS_AT_FIO_START" == "1" || "$SHADOW_EPT_PREWARM_BEFORE_FIO" == "1" || "$RESET_EPT_FAULT_TRACE_AT_FIO_START" == "1" ]]; then
    NEED_SERIAL_ACTIONS=1
fi

cp -a "$ROOTFS_TREE" "$ROOTFS_COPY"
install -d "${ROOTFS_COPY}/usr/local/bin" "${ROOTFS_COPY}/usr/local/share/pkvm-phase0/fio"
install -m 0755 \
    "${REPO_ROOT}/scripts/pkvm_phase0_init.sh" \
    "${ROOTFS_COPY}/usr/local/bin/pkvm-phase0-init.sh"
install -m 0755 \
    "${REPO_ROOT}/scripts/pkvm_phase0_prepare_disk.sh" \
    "${ROOTFS_COPY}/usr/local/bin/pkvm-phase0-prepare-disk.sh"
install -m 0755 \
    "${REPO_ROOT}/scripts/pkvm_phase0_run_fio.sh" \
    "${ROOTFS_COPY}/usr/local/bin/pkvm-phase0-run-fio.sh"
install -m 0644 \
    "${REPO_ROOT}/scripts/pkvm-phase0/fio/"*.fio \
    "${ROOTFS_COPY}/usr/local/share/pkvm-phase0/fio/"

for fio_job in "${ROOTFS_COPY}"/usr/local/share/pkvm-phase0/fio/*.fio; do
    sed_args=(
        -e "s/^runtime=.*/runtime=${FIO_RUNTIME}/"
        -e "s/^ramp_time=.*/ramp_time=${FIO_RAMP_TIME}/"
    )
    if [[ -n "$FIO_DIRECT" ]]; then
        sed_args+=(-e "s/^direct=.*/direct=${FIO_DIRECT}/")
    fi
    sed -i "${sed_args[@]}" "$fio_job"
done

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

if [[ "$NEED_CONTROL_SOCKET" == "1" ]]; then
    cmd+=(--socket "$CONTROL_SOCKET")
fi

if [[ -n "$ASYNC_EXECUTOR" ]]; then
    cmd+=(--async-executor "$ASYNC_EXECUTOR")
fi

if [[ "$MODE" == "without-firmware" ]]; then
    cmd+=(--protected-vm-without-firmware)
fi

rootfs_block_arg="${ROOTFS_IMG},root=true,ro=false"
data_block_arg="${DATA_DISK}"

if [[ -n "$BLOCK_ASYNC_EXECUTOR" ]]; then
    rootfs_block_arg+=",async-executor=${BLOCK_ASYNC_EXECUTOR}"
    data_block_arg+=",async-executor=${BLOCK_ASYNC_EXECUTOR}"
fi

if [[ "$DATA_BLOCK_DIRECT" == "1" ]]; then
    data_block_arg+=",direct=true"
fi

cmd+=(
    --block "$rootfs_block_arg"
    --block "$data_block_arg"
    --params "console=ttyS0"
    --params "earlyprintk=serial"
    --params "root=/dev/vda"
    --params "rw"
    --params "init=/usr/local/bin/pkvm-phase0-init.sh"
    --params "pkvm_fio_run_id=${RUN_ID}"
    --params "pkvm_fio_poweroff=1"
    --params "pkvm_fio_jobs=${JOB_SPEC}"
)

if [[ "$FIXED_BUFFER_RUNTIME_REGISTER" == "1" ]]; then
    cmd+=(--params "pkvm_fixedbuf_emit_swiotlb=1")
    cmd+=(--params "pkvm_fixedbuf_wait_secs=${FIXED_BUFFER_RUNTIME_WAIT_SECS}")
fi
if [[ "$RESET_STATS_AT_FIO_START" == "1" ]]; then
    cmd+=(--params "pkvm_fixedbuf_emit_fio_ready=1")
    cmd+=(--params "pkvm_fixedbuf_fio_ready_wait_secs=${FIO_READY_WAIT_SECS}")
fi
if [[ "$SHADOW_EPT_PREWARM_BEFORE_FIO" == "1" ]]; then
    cmd+=(--params "pkvm_fixedbuf_emit_swiotlb=1")
    cmd+=(--params "pkvm_shadow_ept_prewarm_wait_secs=${SHADOW_EPT_PREWARM_WAIT_SECS}")
fi
if [[ "$PREPARE_READ_FILES" == "1" ]]; then
    cmd+=(--params "pkvm_fio_prepare_read_files=1")
fi
if [[ "$PREWARM_SWIOTLB_BEFORE_FIO" == "1" ]]; then
    cmd+=(--params "pkvm_swiotlb_prewarm_before_fio=1")
fi

for extra_param in "${EXTRA_PARAMS[@]}"; do
    cmd+=(--params "$extra_param")
done

cmd+=("$KERNEL")

launcher_prefix=()
if [[ -n "$MEMLOCK_LIMIT" ]]; then
    launcher_prefix=(sudo -n prlimit --memlock="${MEMLOCK_LIMIT}:${MEMLOCK_LIMIT}" --)
elif [[ "$SUDO_MODE" == "always" ]] || [[ "$SUDO_MODE" == "auto" && ! -w /dev/kvm ]]; then
    launcher_prefix=(sudo -n)
fi

control_prefix=()
if [[ -n "$MEMLOCK_LIMIT" ]]; then
    control_prefix=(sudo -n prlimit --memlock="${MEMLOCK_LIMIT}:${MEMLOCK_LIMIT}" --)
elif [[ "$SUDO_MODE" == "always" ]] || [[ "$SUDO_MODE" == "auto" && ! -w /dev/kvm ]]; then
    control_prefix=(sudo -n)
fi

env_prefix=()
if [[ -n "$FIXED_BUFFER_SOURCE" ]]; then
    env_prefix+=(PKVM_CROSVM_FIXED_BUFFER_SOURCE="$FIXED_BUFFER_SOURCE")
fi
if [[ -n "$FIXED_BUFFER_CHUNK_SIZE" ]]; then
    env_prefix+=(PKVM_CROSVM_FIXED_BUFFER_CHUNK_SIZE="$FIXED_BUFFER_CHUNK_SIZE")
fi
if [[ -n "$FIXED_BUFFER_REGIONS" ]]; then
    env_prefix+=(PKVM_CROSVM_FIXED_BUFFER_REGIONS="$FIXED_BUFFER_REGIONS")
    env_prefix+=(PKVM_CROSVM_FIXED_BUFFER_TARGET="$FIXED_BUFFER_TARGET")
elif [[ -n "$FIXED_BUFFER_SOURCE" ]]; then
    env_prefix+=(PKVM_CROSVM_FIXED_BUFFER_TARGET="$FIXED_BUFFER_TARGET")
fi
if [[ "$URING_DEBUG" == "1" ]]; then
    env_prefix+=(PKVM_URING_DEBUG=1)
fi
if [[ "$BLOCK_PROFILE" == "1" ]]; then
    env_prefix+=(PKVM_CROSVM_BLOCK_PROFILE=1)
fi

launch_cmd=("${cmd[@]}")
if [[ ${#env_prefix[@]} -gt 0 ]]; then
    launch_cmd=(env "${env_prefix[@]}" "${launch_cmd[@]}")
fi
stream_prefix=(stdbuf -oL -eL)

{
    printf '# run_id=%s\n' "$RUN_ID"
    printf '# result_dir=%s\n' "$RESULT_DIR"
    if [[ -n "$PROBE_RESULT_DIR" ]]; then
        printf '# fixed_buffer_probe_result_dir=%s\n' "$PROBE_RESULT_DIR"
    fi
    if [[ "$FIXED_BUFFER_RUNTIME_REGISTER" == "1" ]]; then
        printf '# fixed_buffer_runtime_register=1\n'
    fi
    if [[ "$RESET_STATS_AT_FIO_START" == "1" ]]; then
        printf '# reset_stats_at_fio_start=1\n'
        printf '# fio_ready_wait_secs=%s\n' "$FIO_READY_WAIT_SECS"
    fi
    if [[ "$PREPARE_READ_FILES" == "1" ]]; then
        printf '# prepare_read_files=1\n'
    fi
    if [[ "$PREWARM_SWIOTLB_BEFORE_FIO" == "1" ]]; then
        printf '# swiotlb_prewarm_before_fio=1\n'
    fi
    if [[ "$SHADOW_EPT_PREWARM_BEFORE_FIO" == "1" ]]; then
        printf '# shadow_ept_prewarm_before_fio=1\n'
        printf '# shadow_ept_prewarm_wait_secs=%s\n' "$SHADOW_EPT_PREWARM_WAIT_SECS"
    fi
    if [[ "$RESET_EPT_FAULT_TRACE_AT_FIO_START" == "1" ]]; then
        printf '# reset_ept_fault_trace_at_fio_start=1\n'
    fi
    if [[ "$DATA_BLOCK_DIRECT" == "1" ]]; then
        printf '# data_block_direct=1\n'
    fi
    if [[ "$DROP_HOST_CACHES" == "1" ]]; then
        printf '# drop_host_caches=1\n'
    fi
    if [[ "$NEED_CONTROL_SOCKET" == "1" ]]; then
        printf '# control_socket=%s\n' "$CONTROL_SOCKET"
    fi
    if [[ ${#env_prefix[@]} -gt 0 ]]; then
        printf 'env '
        printf '%q ' "${env_prefix[@]}"
    fi
    printf '%q ' timeout "${TIMEOUT_SECS}s" "${launcher_prefix[@]}" "${stream_prefix[@]}" "${launch_cmd[@]}"
    printf '\n'
} >"$COMMAND_LOG"

if [[ "$DROP_HOST_CACHES" == "1" ]]; then
    if [[ "$SUDO_MODE" == "never" ]]; then
        echo "--drop-host-caches requires sudo access" >&2
        exit 1
    fi
    if [[ -x /usr/local/bin/pkvm-drop-caches ]]; then
        sudo -n /usr/local/bin/pkvm-drop-caches
    else
        sudo -n sh -c 'sync; echo 3 > /proc/sys/vm/drop_caches'
    fi
fi

if [[ "$NEED_SERIAL_ACTIONS" == "1" ]]; then
    timeout "${TIMEOUT_SECS}s" "${launcher_prefix[@]}" "${stream_prefix[@]}" "${launch_cmd[@]}" \
        >"$SERIAL_LOG" 2>&1 &
    vm_pid=$!
    pending_runtime_register="$FIXED_BUFFER_RUNTIME_REGISTER"
    pending_reset_stats="$RESET_STATS_AT_FIO_START"
    pending_shadow_prewarm="$SHADOW_EPT_PREWARM_BEFORE_FIO"
    pending_reset_ept_fault_trace="$RESET_EPT_FAULT_TRACE_AT_FIO_START"
    runtime_region=""
    shadow_vm_handle=""
    runtime_deadline=$((SECONDS + FIXED_BUFFER_RUNTIME_WAIT_SECS + 30))
    ready_deadline=$((SECONDS + TIMEOUT_SECS))
    prewarm_deadline=$((SECONDS + SHADOW_EPT_PREWARM_WAIT_SECS + 30))

    action_disk_indices=()
    case "$FIXED_BUFFER_TARGET" in
        root)
            action_disk_indices=(0)
            ;;
        data)
            action_disk_indices=(1)
            ;;
        all)
            action_disk_indices=(0 1)
            ;;
        *)
            action_disk_indices=(1)
            ;;
    esac

    while kill -0 "$vm_pid" 2>/dev/null; do
        if [[ "$pending_runtime_register" == "1" ]]; then
            runtime_region="$(extract_runtime_swiotlb_region "$SERIAL_LOG")"
            if [[ -n "$runtime_region" ]]; then
                for disk_index in "${action_disk_indices[@]}"; do
                    "${control_prefix[@]}" "$CROSVM" disk register-fixed-buffers \
                        "$disk_index" \
                        "$runtime_region" \
                        "$CONTROL_SOCKET"
                done
                pending_runtime_register=0
            elif (( SECONDS >= runtime_deadline )); then
                break
            fi
        fi

        if [[ "$pending_reset_stats" == "1" ]]; then
            if has_fio_ready_marker "$SERIAL_LOG"; then
                for disk_index in "${action_disk_indices[@]}"; do
                    "${control_prefix[@]}" "$CROSVM" disk reset-stats \
                        "$disk_index" \
                        "$CONTROL_SOCKET"
                done
                pending_reset_stats=0
            elif (( SECONDS >= ready_deadline )); then
                break
            fi
        fi

        if [[ "$pending_shadow_prewarm" == "1" ]]; then
            if [[ -z "$runtime_region" ]]; then
                runtime_region="$(extract_runtime_swiotlb_region "$SERIAL_LOG")"
            fi

            if [[ -n "$runtime_region" ]]; then
                shadow_vm_handle="$(read_pkvm_debugfs_last_shadow_vm_handle 2>/dev/null || true)"
                if [[ "$shadow_vm_handle" =~ ^[0-9]+$ ]] && [[ "$shadow_vm_handle" != "0" ]]; then
                    prewarm_pkvm_shadow_ept_range "$shadow_vm_handle" "$runtime_region"
                    pending_shadow_prewarm=0
                fi
            elif (( SECONDS >= prewarm_deadline )); then
                break
            fi
        fi

        if [[ "$pending_reset_ept_fault_trace" == "1" ]]; then
            if has_fio_ready_marker "$SERIAL_LOG"; then
                printf '1\n' > /sys/kernel/debug/pkvm/set_ept_fault_trace
                pending_reset_ept_fault_trace=0
            elif (( SECONDS >= ready_deadline )); then
                break
            fi
        fi

        if [[ "$pending_runtime_register" == "0" && "$pending_reset_stats" == "0" && "$pending_shadow_prewarm" == "0" && "$pending_reset_ept_fault_trace" == "0" ]]; then
            break
        fi
        sleep 1
    done

    if [[ "$pending_runtime_register" == "1" ]]; then
        kill "$vm_pid" 2>/dev/null || true
        wait "$vm_pid" || true
        cat "$SERIAL_LOG"
        echo "failed to discover runtime SWIOTLB metadata from guest serial log" >&2
        exit 1
    fi

    if [[ "$pending_reset_stats" == "1" ]]; then
        kill "$vm_pid" 2>/dev/null || true
        wait "$vm_pid" || true
        cat "$SERIAL_LOG"
        echo "failed to observe PKVM_FIO_READY marker before fio start" >&2
        exit 1
    fi

    if [[ "$pending_shadow_prewarm" == "1" ]]; then
        kill "$vm_pid" 2>/dev/null || true
        wait "$vm_pid" || true
        cat "$SERIAL_LOG"
        echo "failed to prewarm shadow EPT range before fio start" >&2
        exit 1
    fi

    if [[ "$pending_reset_ept_fault_trace" == "1" ]]; then
        kill "$vm_pid" 2>/dev/null || true
        wait "$vm_pid" || true
        cat "$SERIAL_LOG"
        echo "failed to reset EPT fault trace at fio start" >&2
        exit 1
    fi

    wait "$vm_pid"
    cat "$SERIAL_LOG"
else
    set -o pipefail
    timeout "${TIMEOUT_SECS}s" "${launcher_prefix[@]}" "${stream_prefix[@]}" "${launch_cmd[@]}" \
        2>&1 | tee "$SERIAL_LOG"
fi

mkdir -p "$GUEST_RESULTS_ROOT"
debugfs -R "rdump /var/log/pkvm-phase0/${RUN_ID} ${GUEST_RESULTS_ROOT}" "$ROOTFS_IMG" \
    >"$EXPORT_LOG" 2>&1

if [[ -f "$SERIAL_LOG" ]]; then
    rg "fixed-buffer io_uring stats|registered [0-9]+ fixed buffer region|capping requested fixed buffer registration|skipping fixed buffer registration|swiotlb buffer is full" \
        "$SERIAL_LOG" >"$FIXEDBUF_STATS" || true
fi

{
    printf 'job\tread_bw_kib\tread_iops\twrite_bw_kib\twrite_iops\n'
    shopt -s nullglob
    for json_file in "${GUEST_RUN_DIR}"/*.json; do
        job="$(basename "$json_file" .json)"
        jq -r --arg job "$job" '
            [
                $job,
                (.jobs[0].read.bw // 0),
                (.jobs[0].read.iops // 0),
                (.jobs[0].write.bw // 0),
                (.jobs[0].write.iops // 0)
            ] | @tsv
        ' "$json_file"
    done | sort
} >"$SUMMARY_TSV"

printf 'run_id=%s\nresult_dir=%s\nguest_results=%s\nsummary=%s\n' \
    "$RUN_ID" \
    "$RESULT_DIR" \
    "$GUEST_RUN_DIR" \
    "$SUMMARY_TSV"
