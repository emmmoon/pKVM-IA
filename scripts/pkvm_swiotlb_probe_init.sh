#!/usr/bin/env bash

set -euo pipefail

mount_syscall() {
    local source="$1"
    local target="$2"
    local fstype="$3"
    local flags="${4:-0}"
    local data="${5:-}"

    /usr/bin/perl -e '
        my ($src, $dst, $type, $flags, $data) = @ARGV;
        my $ret = syscall(165, $src, $dst, $type, int($flags), $data);
        exit($ret == 0 ? 0 : 1);
    ' "$source" "$target" "$fstype" "$flags" "$data"
}

print_section() {
    local title="$1"
    local path="$2"

    echo "=== ${title} ==="
    if [[ -r "$path" ]]; then
        /usr/bin/cat "$path"
    else
        echo "missing: ${path}"
    fi
}

mkdir -p /proc /sys /run /tmp

mount_syscall proc /proc proc 0 "" || true
mount_syscall sysfs /sys sysfs 0 "" || true

echo "[pkvm-swiotlb-probe] begin"
/usr/bin/uname -a || true
print_section "/proc/cmdline" "/proc/cmdline"
print_section "/proc/pkvm_swiotlb_info" "/proc/pkvm_swiotlb_info"
print_section "/proc/iomem" "/proc/iomem"
print_section "/proc/meminfo" "/proc/meminfo"
echo "[pkvm-swiotlb-probe] end"

/usr/bin/sync
echo o >/proc/sysrq-trigger
sleep 2
