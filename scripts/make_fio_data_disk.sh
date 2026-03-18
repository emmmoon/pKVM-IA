#!/usr/bin/env bash

set -euo pipefail

SCRIPT_NAME="$(basename "$0")"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE_PATH="${REPO_ROOT}/out/bench-data/fio-data.img"
SIZE_GIB=8

usage() {
    cat <<'EOF'
Usage:
  make_fio_data_disk.sh [options]

Optional:
  --image PATH    Output raw disk image. Default: out/bench-data/fio-data.img
  --size-gib N    Raw image size in GiB. Default: 8
EOF
}

die() {
    echo "[$SCRIPT_NAME] $*" >&2
    exit 1
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --image)
            IMAGE_PATH="${2:-}"
            shift 2
            ;;
        --size-gib)
            SIZE_GIB="${2:-}"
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

[[ "$SIZE_GIB" =~ ^[0-9]+$ ]] || die "--size-gib must be an integer"

mkdir -p "$(dirname "$IMAGE_PATH")"
rm -f "$IMAGE_PATH"
truncate -s "${SIZE_GIB}G" "$IMAGE_PATH"

echo "[$SCRIPT_NAME] created raw fio data disk: $IMAGE_PATH (${SIZE_GIB} GiB)"
