#!/usr/bin/env bash

set -euo pipefail

SCRIPT_NAME="$(basename "$0")"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

usage() {
    cat <<'EOF'
Usage:
  run_pkvm_guest.sh --kernel PATH [options]

Required:
  --kernel PATH              Guest kernel image, usually bzImage.

Optional:
  --crosvm PATH              Path to crosvm binary.
  --initrd PATH              Guest initramfs/initrd.
  --rootfs PATH              Guest rootfs/block image. The script passes it as a
                             virtio-blk root device.
  --mode MODE                Guest protection mode:
                               unprotected       Runs a normal KVM guest on
                                                 the current host kernel
                               without-firmware  Default. Uses
                                                 --protected-vm-without-firmware
                               host-firmware     Uses --protected-vm
                                                 Requires host booted with pvmfw=
                               custom-firmware   Uses --protected-vm-with-firmware
                                                 Requires --firmware PATH
  --firmware PATH            Custom pVM firmware for custom-firmware mode.
  --rootfs-opts STRING       Extra comma-separated crosvm block options
                             appended to the rootfs disk.
  --data-disk PATH           Optional extra virtio-blk disk for benchmarks.
  --data-disk-opts STRING    Extra comma-separated crosvm block options
                             appended to --data-disk.
  --mem MiB                  Guest memory in MiB. Default: 2048
  --cpus N                   Guest vCPU count. Default: 2
  --params STRING            Extra kernel cmdline. Can be given multiple times.
  --serial STRING            Extra crosvm --serial option. Can be given multiple times.
  --sudo never|auto|always   Whether to wrap crosvm with sudo. Default: auto
  --dry-run                  Print the final command and exit.
  -h, --help                 Show this help.

Examples:
  scripts/run_pkvm_guest.sh \
    --kernel /path/to/guest/bzImage \
    --rootfs /path/to/rootfs.img \
    --params "console=ttyS0 root=/dev/vda rw"

  scripts/run_pkvm_guest.sh \
    --kernel /path/to/guest/bzImage \
    --mode host-firmware
EOF
}

die() {
    echo "[$SCRIPT_NAME] $*" >&2
    exit 1
}

resolve_crosvm() {
    local candidate

    if [[ -n "${CROSVM_BIN:-}" ]]; then
        [[ -x "$CROSVM_BIN" ]] || die "CROSVM_BIN is not executable: $CROSVM_BIN"
        printf '%s\n' "$CROSVM_BIN"
        return
    fi

    for candidate in \
        "${REPO_ROOT}/out/tools/crosvm" \
        "${REPO_ROOT}/../crosvm/target/release/crosvm" \
        "${REPO_ROOT}/../crosvm/target/debug/crosvm" \
        "/tmp/crosvm/target/release/crosvm" \
        "/tmp/crosvm/target/debug/crosvm"
    do
        if [[ -x "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return
        fi
    done

    if command -v crosvm >/dev/null 2>&1; then
        command -v crosvm
        return
    fi

    die "crosvm binary not found. Pass --crosvm PATH or set CROSVM_BIN."
}

KERNEL_IMAGE=""
INITRD_IMAGE=""
ROOTFS_IMAGE=""
ROOTFS_OPTS=""
DATA_DISK_IMAGE=""
DATA_DISK_OPTS=""
FIRMWARE_IMAGE=""
MODE="without-firmware"
MEM_MIB=2048
CPU_COUNT=2
SUDO_MODE="auto"
DRY_RUN=0

declare -a EXTRA_PARAMS=()
declare -a EXTRA_SERIAL=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        --kernel)
            KERNEL_IMAGE="${2:-}"
            shift 2
            ;;
        --crosvm)
            CROSVM_BIN="${2:-}"
            shift 2
            ;;
        --initrd)
            INITRD_IMAGE="${2:-}"
            shift 2
            ;;
        --rootfs)
            ROOTFS_IMAGE="${2:-}"
            shift 2
            ;;
        --rootfs-opts)
            ROOTFS_OPTS="${2:-}"
            shift 2
            ;;
        --data-disk)
            DATA_DISK_IMAGE="${2:-}"
            shift 2
            ;;
        --data-disk-opts)
            DATA_DISK_OPTS="${2:-}"
            shift 2
            ;;
        --mode)
            MODE="${2:-}"
            shift 2
            ;;
        --firmware)
            FIRMWARE_IMAGE="${2:-}"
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
        --params)
            EXTRA_PARAMS+=("${2:-}")
            shift 2
            ;;
        --serial)
            EXTRA_SERIAL+=("${2:-}")
            shift 2
            ;;
        --sudo)
            SUDO_MODE="${2:-}"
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

[[ -n "$KERNEL_IMAGE" ]] || die "--kernel is required"
[[ -f "$KERNEL_IMAGE" ]] || die "kernel image not found: $KERNEL_IMAGE"
[[ -z "$INITRD_IMAGE" || -f "$INITRD_IMAGE" ]] || die "initrd not found: $INITRD_IMAGE"
[[ -z "$ROOTFS_IMAGE" || -f "$ROOTFS_IMAGE" ]] || die "rootfs not found: $ROOTFS_IMAGE"
[[ -z "$DATA_DISK_IMAGE" || -f "$DATA_DISK_IMAGE" ]] || die "data disk not found: $DATA_DISK_IMAGE"
[[ -z "$FIRMWARE_IMAGE" || -f "$FIRMWARE_IMAGE" ]] || die "firmware not found: $FIRMWARE_IMAGE"
[[ "$MEM_MIB" =~ ^[0-9]+$ ]] || die "--mem must be an integer"
[[ "$CPU_COUNT" =~ ^[0-9]+$ ]] || die "--cpus must be an integer"

case "$MODE" in
    unprotected|without-firmware|host-firmware|custom-firmware)
        ;;
    *)
        die "--mode must be one of: unprotected, without-firmware, host-firmware, custom-firmware"
        ;;
esac

if [[ "$MODE" == "custom-firmware" && -z "$FIRMWARE_IMAGE" ]]; then
    die "--firmware is required when --mode custom-firmware is used"
fi

if [[ "$MODE" != "custom-firmware" && -n "$FIRMWARE_IMAGE" ]]; then
    die "--firmware is only valid with --mode custom-firmware"
fi

CROSVM_BIN="$(resolve_crosvm)"
[[ -e /dev/kvm ]] || die "/dev/kvm is missing"

declare -a CMD_PREFIX=()
case "$SUDO_MODE" in
    never)
        ;;
    auto)
        if [[ "${EUID}" -ne 0 && ! -w /dev/kvm ]]; then
            CMD_PREFIX=(sudo)
        fi
        ;;
    always)
        CMD_PREFIX=(sudo)
        ;;
    *)
        die "--sudo must be one of: never, auto, always"
        ;;
esac

declare -a CMD=(
    "$CROSVM_BIN"
    run
    --disable-sandbox
    --no-usb
    --unmap-guest-memory-on-fork
    --mem "$MEM_MIB"
    --cpus "$CPU_COUNT"
    --serial "type=stdout,hardware=serial,num=1"
)

HOST_ONLINE_CPUS="$(getconf _NPROCESSORS_ONLN 2>/dev/null || true)"
if [[ -n "$HOST_ONLINE_CPUS" && "$HOST_ONLINE_CPUS" =~ ^[0-9]+$ && "$HOST_ONLINE_CPUS" -eq "$CPU_COUNT" ]]; then
    CMD+=(--host-cpu-topology)
fi

for serial in "${EXTRA_SERIAL[@]}"; do
    CMD+=(--serial "$serial")
done

case "$MODE" in
    unprotected)
        ;;
    without-firmware)
        CMD+=(--protected-vm-without-firmware)
        ;;
    host-firmware)
        CMD+=(--protected-vm)
        ;;
    custom-firmware)
        CMD+=(--protected-vm-with-firmware "$FIRMWARE_IMAGE")
        ;;
esac

if [[ -n "$INITRD_IMAGE" ]]; then
    CMD+=(--initrd "$INITRD_IMAGE")
fi

if [[ -n "$ROOTFS_IMAGE" ]]; then
    ROOTFS_BLOCK_SPEC="${ROOTFS_IMAGE},root=true,ro=false"
    if [[ -n "$ROOTFS_OPTS" ]]; then
        ROOTFS_BLOCK_SPEC+=",${ROOTFS_OPTS}"
    fi
    CMD+=(--block "$ROOTFS_BLOCK_SPEC")
fi

if [[ -n "$DATA_DISK_IMAGE" ]]; then
    DATA_BLOCK_SPEC="${DATA_DISK_IMAGE}"
    if [[ -n "$DATA_DISK_OPTS" ]]; then
        DATA_BLOCK_SPEC+=",${DATA_DISK_OPTS}"
    fi
    CMD+=(--block "$DATA_BLOCK_SPEC")
fi

if [[ "${#EXTRA_PARAMS[@]}" -eq 0 ]]; then
    EXTRA_PARAMS+=("console=ttyS0")
    EXTRA_PARAMS+=("earlyprintk=serial")
    if [[ -n "$ROOTFS_IMAGE" ]]; then
        EXTRA_PARAMS+=("root=/dev/vda")
        EXTRA_PARAMS+=("rw")
    fi
fi

for param in "${EXTRA_PARAMS[@]}"; do
    CMD+=(--params "$param")
done

CMD+=("$KERNEL_IMAGE")

printf '[%s] crosvm: %s\n' "$SCRIPT_NAME" "$CROSVM_BIN"
printf '[%s] mode: %s\n' "$SCRIPT_NAME" "$MODE"
printf '[%s] kernel: %s\n' "$SCRIPT_NAME" "$KERNEL_IMAGE"
if [[ -n "$ROOTFS_IMAGE" ]]; then
    printf '[%s] rootfs: %s\n' "$SCRIPT_NAME" "$ROOTFS_IMAGE"
fi
if [[ -n "$DATA_DISK_IMAGE" ]]; then
    printf '[%s] data-disk: %s\n' "$SCRIPT_NAME" "$DATA_DISK_IMAGE"
fi
if [[ -n "$INITRD_IMAGE" ]]; then
    printf '[%s] initrd: %s\n' "$SCRIPT_NAME" "$INITRD_IMAGE"
fi

printf '[%s] command:' "$SCRIPT_NAME"
for arg in "${CMD_PREFIX[@]}" "${CMD[@]}"; do
    printf ' %q' "$arg"
done
printf '\n'

if [[ "$DRY_RUN" -eq 1 ]]; then
    exit 0
fi

exec "${CMD_PREFIX[@]}" "${CMD[@]}"
