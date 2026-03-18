#!/usr/bin/env bash

set -euo pipefail

SCRIPT_NAME="$(basename "$0")"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOTFS_TREE="${REPO_ROOT}/out/ubuntu-rootfs/rootfs-tree"
OUTPUT_IMAGE="${REPO_ROOT}/out/ubuntu-rootfs/ubuntu-noble-amd64-bench.img"
IMAGE_SIZE_MIB=2048
SKIP_APT=0
DRY_RUN=0
FIO_BINARY=""
PACKAGES=(
    fio
    e2fsprogs
    util-linux
    procps
)

usage() {
    cat <<'EOF'
Usage:
  prepare_pkvm_bench_rootfs.sh [options]

Optional:
  --rootfs-tree PATH   Existing unpacked Ubuntu rootfs tree.
                       Default: out/ubuntu-rootfs/rootfs-tree
  --output-image PATH  Output benchmark image path.
                       Default: out/ubuntu-rootfs/ubuntu-noble-amd64-bench.img
  --size MiB           Output image size in MiB. Default: 2048
  --fio-binary PATH    Copy a prebuilt fio binary into /usr/local/bin/fio.
                       This is the preferred rootless path for benchmark images.
  --skip-apt           Do not run apt install inside the rootfs tree. Useful
                       after the first successful provisioning.
  --dry-run            Print actions and exit.
EOF
}

die() {
    echo "[$SCRIPT_NAME] $*" >&2
    exit 1
}

need_cmd() {
    command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"
}

run() {
    printf '[%s] +' "$SCRIPT_NAME"
    for arg in "$@"; do
        printf ' %q' "$arg"
    done
    printf '\n'

    if [[ "$DRY_RUN" -eq 0 ]]; then
        "$@"
    fi
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --rootfs-tree)
            ROOTFS_TREE="${2:-}"
            shift 2
            ;;
        --output-image)
            OUTPUT_IMAGE="${2:-}"
            shift 2
            ;;
        --size)
            IMAGE_SIZE_MIB="${2:-}"
            shift 2
            ;;
        --fio-binary)
            FIO_BINARY="${2:-}"
            shift 2
            ;;
        --skip-apt)
            SKIP_APT=1
            shift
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

[[ -d "$ROOTFS_TREE" ]] || die "rootfs tree not found: $ROOTFS_TREE"
[[ "$IMAGE_SIZE_MIB" =~ ^[0-9]+$ ]] || die "--size must be an integer"
[[ -z "$FIO_BINARY" || -x "$FIO_BINARY" ]] || die "fio binary not found or not executable: $FIO_BINARY"

need_cmd install
need_cmd mkfs.ext4
need_cmd tune2fs
need_cmd fallocate

if [[ "$SKIP_APT" -eq 0 ]]; then
    need_cmd sudo
    need_cmd mount
    need_cmd umount
    need_cmd chroot
fi

readonly GUEST_BIN_DIR="${ROOTFS_TREE}/usr/local/bin"
readonly GUEST_SHARE_DIR="${ROOTFS_TREE}/usr/local/share/pkvm-phase0/fio"
readonly RESOLV_CONF="${ROOTFS_TREE}/etc/resolv.conf"

cleanup() {
    local target

    for target in \
        "${ROOTFS_TREE}/dev/pts" \
        "${ROOTFS_TREE}/dev" \
        "${ROOTFS_TREE}/sys" \
        "${ROOTFS_TREE}/proc"
    do
        if mountpoint -q "$target"; then
            sudo umount "$target"
        fi
    done
}

trap cleanup EXIT

run mkdir -p "$GUEST_BIN_DIR" "$GUEST_SHARE_DIR"
run install -m 0755 \
    "${REPO_ROOT}/bench/phase0/guest/pkvm-phase0-prepare-disk.sh" \
    "${GUEST_BIN_DIR}/pkvm-phase0-prepare-disk.sh"
run install -m 0755 \
    "${REPO_ROOT}/bench/phase0/guest/pkvm-phase0-run-fio.sh" \
    "${GUEST_BIN_DIR}/pkvm-phase0-run-fio.sh"
run install -m 0755 \
    "${REPO_ROOT}/bench/phase0/guest/pkvm-phase0-init.sh" \
    "${GUEST_BIN_DIR}/pkvm-phase0-init.sh"
run install -m 0644 \
    "${REPO_ROOT}/bench/phase0/fio/randread-4k.fio" \
    "${GUEST_SHARE_DIR}/randread-4k.fio"
run install -m 0644 \
    "${REPO_ROOT}/bench/phase0/fio/randwrite-4k.fio" \
    "${GUEST_SHARE_DIR}/randwrite-4k.fio"
run install -m 0644 \
    "${REPO_ROOT}/bench/phase0/fio/read-128k.fio" \
    "${GUEST_SHARE_DIR}/read-128k.fio"
run install -m 0644 \
    "${REPO_ROOT}/bench/phase0/fio/write-128k.fio" \
    "${GUEST_SHARE_DIR}/write-128k.fio"
run install -m 0644 \
    "${REPO_ROOT}/bench/phase0/fio/fsync-4k.fio" \
    "${GUEST_SHARE_DIR}/fsync-4k.fio"

if [[ -n "$FIO_BINARY" ]]; then
    run install -m 0755 "$FIO_BINARY" "${GUEST_BIN_DIR}/fio"
fi

if [[ "$SKIP_APT" -eq 0 ]]; then
    run sudo mount --bind /proc "${ROOTFS_TREE}/proc"
    run sudo mount --bind /sys "${ROOTFS_TREE}/sys"
    run sudo mount --bind /dev "${ROOTFS_TREE}/dev"
    run sudo mount --bind /dev/pts "${ROOTFS_TREE}/dev/pts"
    run sudo install -m 0644 /etc/resolv.conf "$RESOLV_CONF"
    run sudo chroot "$ROOTFS_TREE" /usr/bin/env DEBIAN_FRONTEND=noninteractive apt-get update
    run sudo chroot "$ROOTFS_TREE" /usr/bin/env DEBIAN_FRONTEND=noninteractive \
        apt-get install -y --no-install-recommends "${PACKAGES[@]}"
    run sudo chroot "$ROOTFS_TREE" apt-get clean
fi

run rm -f "$OUTPUT_IMAGE"
run fallocate -l "${IMAGE_SIZE_MIB}M" "$OUTPUT_IMAGE"
run mkfs.ext4 -F -L pkvm-bench-rootfs -d "$ROOTFS_TREE" "$OUTPUT_IMAGE"
run tune2fs -U random "$OUTPUT_IMAGE"

echo "[$SCRIPT_NAME] benchmark rootfs image created: $OUTPUT_IMAGE"
