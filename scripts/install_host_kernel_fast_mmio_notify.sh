#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
LOCALVERSION="-fast-mmio-notify-20260322"

cd "${REPO_ROOT}"

version="$(make -s LOCALVERSION="${LOCALVERSION}" LOCALVERSION_AUTO=n kernelrelease)"

echo "[install-host-kernel] building ${version}"
make CC="${REPO_ROOT}/gcc-force-gnu11" \
    LOCALVERSION="${LOCALVERSION}" LOCALVERSION_AUTO=n \
    -j"$(nproc)" bzImage modules

echo "[install-host-kernel] installing modules for ${version}"
sudo make LOCALVERSION="${LOCALVERSION}" LOCALVERSION_AUTO=n modules_install
sudo depmod -a "${version}"

echo "[install-host-kernel] refreshing boot artifacts for ${version}"
sudo install -m 0644 "arch/x86/boot/bzImage" "/boot/vmlinuz-${version}"
sudo install -m 0644 "System.map" "/boot/System.map-${version}"
sudo install -m 0644 ".config" "/boot/config-${version}"

if command -v dracut >/dev/null 2>&1; then
    sudo dracut --force "/boot/initramfs-${version}.img" "${version}"
fi

if command -v grubby >/dev/null 2>&1; then
    sudo grubby --remove-kernel="/boot/vmlinuz-${version}" >/dev/null 2>&1 || true
    sudo grubby \
        --add-kernel="/boot/vmlinuz-${version}" \
        --initrd="/boot/initramfs-${version}.img" \
        --title="Linux ${version}" \
        --copy-default
fi

echo "[install-host-kernel] installed:"
ls -lh "/boot/vmlinuz-${version}" "/boot/initramfs-${version}.img" "/boot/System.map-${version}" "/boot/config-${version}"
echo "[install-host-kernel] reboot and choose: Linux ${version}"
