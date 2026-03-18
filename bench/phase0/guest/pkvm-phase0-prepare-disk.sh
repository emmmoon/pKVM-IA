#!/usr/bin/env bash

set -euo pipefail

DEVICE="${1:-/dev/vdb}"
MOUNTPOINT="${2:-/mnt/fio}"
MOUNT_FLAGS="${MOUNT_FLAGS:-1024}"

mount_syscall() {
    local source="$1"
    local target="$2"
    local fstype="$3"
    local flags="$4"
    local data="${5:-}"

    perl -e '
        my ($src, $dst, $type, $flags, $data) = @ARGV;
        my $ret = syscall(165, $src, $dst, $type, int($flags), $data);
        exit($ret == 0 ? 0 : 1);
    ' "$source" "$target" "$fstype" "$flags" "$data"
}

if [[ ! -b "$DEVICE" ]]; then
    echo "[pkvm-phase0-prepare-disk] block device not found: $DEVICE" >&2
    exit 1
fi

mkfs.ext4 -F -E lazy_itable_init=0,lazy_journal_init=0 "$DEVICE"
mkdir -p "$MOUNTPOINT"
mount_syscall "$DEVICE" "$MOUNTPOINT" ext4 "$MOUNT_FLAGS" ""

echo "[pkvm-phase0-prepare-disk] mounted $DEVICE at $MOUNTPOINT"
