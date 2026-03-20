#!/usr/bin/env bash

set -euo pipefail

mount_syscall() {
    local source="$1"
    local target="$2"
    local fstype="$3"
    local flags="${4:-0}"
    local data="${5:-}"

    perl -e '
        my ($src, $dst, $type, $flags, $data) = @ARGV;
        my $ret = syscall(165, $src, $dst, $type, int($flags), $data);
        exit($ret == 0 ? 0 : 1);
    ' "$source" "$target" "$fstype" "$flags" "$data"
}

mkdir -p /proc /sys /run /tmp /mnt/fio

mount_syscall proc /proc proc 0 "" || true
mount_syscall sysfs /sys sysfs 0 "" || true

# Kernel command line tokens such as "nokaslr" may appear in init argv.
# The fio helper reads /proc/cmdline directly, so do not forward argv here.
exec /usr/local/bin/pkvm-phase0-run-fio.sh
