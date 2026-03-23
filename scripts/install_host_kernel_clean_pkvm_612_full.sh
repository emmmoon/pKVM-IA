#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
WORKTREE="${REPO_ROOT}/out/clean-host-src"
BUILD_DIR="${REPO_ROOT}/out/clean-host-build-full"
LOCALVERSION="-clean-pkvm-full-20260323"

pick_base_config() {
    local candidates=(
        "/boot/config-6.12.0-notify-hcall-20260322"
        "/boot/config-6.19.7-200.fc43.x86_64"
        "/boot/config-6.17.1-300.fc43.x86_64"
        "/boot/config-$(uname -r)"
        "${REPO_ROOT}/.config"
    )

    local cfg
    for cfg in "${candidates[@]}"; do
        if [[ -r "${cfg}" ]]; then
            printf '%s\n' "${cfg}"
            return 0
        fi
    done

    return 1
}

require_config() {
    local mode="$1"
    local symbol="$2"

    case "${mode}" in
        y) "${WORKTREE}/scripts/config" --file "${BUILD_DIR}/.config" -e "${symbol}" ;;
        m) "${WORKTREE}/scripts/config" --file "${BUILD_DIR}/.config" -m "${symbol}" ;;
        n) "${WORKTREE}/scripts/config" --file "${BUILD_DIR}/.config" -d "${symbol}" ;;
        *)
            echo "unsupported config mode: ${mode}" >&2
            exit 1
            ;;
    esac
}

cd "${REPO_ROOT}"

if [[ ! -d "${WORKTREE}/.git" && ! -f "${WORKTREE}/.git" ]]; then
    git worktree add --detach "${WORKTREE}" RFC-v6.12
fi

mkdir -p "${BUILD_DIR}"

BASE_CONFIG="$(pick_base_config)" || {
    echo "[install-clean-host-kernel-full] failed to find a readable base config" >&2
    exit 1
}

echo "[install-clean-host-kernel-full] using base config: ${BASE_CONFIG}"
cp "${BASE_CONFIG}" "${BUILD_DIR}/.config"

make -C "${WORKTREE}" O="${BUILD_DIR}" \
    CC="${REPO_ROOT}/gcc-force-gnu11" \
    LOCALVERSION="${LOCALVERSION}" LOCALVERSION_AUTO=n \
    olddefconfig >/dev/null

# Keep the host kernel relatively complete. The goal here is not minimum size.
require_config y KVM
require_config y KVM_INTEL
require_config y NET
require_config y NETDEVICES
require_config m TUN
require_config y PCI
require_config y PCIEPORTBUS
require_config y DEVTMPFS
require_config y TMPFS
require_config y BLK_DEV_INITRD
require_config y EXT4_FS
require_config y SCSI
require_config y ATA
require_config y VIRTIO
require_config y VIRTIO_PCI
require_config y VIRTIO_BLK
require_config y SERIAL_8250
require_config y EFI
require_config y EFI_STUB
require_config y IKCONFIG
require_config y IKCONFIG_PROC
require_config m NVME_CORE

make -C "${WORKTREE}" O="${BUILD_DIR}" \
    CC="${REPO_ROOT}/gcc-force-gnu11" \
    LOCALVERSION="${LOCALVERSION}" LOCALVERSION_AUTO=n \
    olddefconfig >/dev/null

version="$(make -s -C "${WORKTREE}" O="${BUILD_DIR}" \
    LOCALVERSION="${LOCALVERSION}" LOCALVERSION_AUTO=n kernelrelease)"

echo "[install-clean-host-kernel-full] building ${version}"
make -C "${WORKTREE}" O="${BUILD_DIR}" \
    CC="${REPO_ROOT}/gcc-force-gnu11" \
    LOCALVERSION="${LOCALVERSION}" LOCALVERSION_AUTO=n \
    -j"$(nproc)" bzImage modules

echo "[install-clean-host-kernel-full] installing modules for ${version}"
sudo make -C "${WORKTREE}" O="${BUILD_DIR}" \
    LOCALVERSION="${LOCALVERSION}" LOCALVERSION_AUTO=n modules_install
sudo depmod -a "${version}"

echo "[install-clean-host-kernel-full] refreshing boot artifacts for ${version}"
sudo install -m 0644 "${BUILD_DIR}/arch/x86/boot/bzImage" "/boot/vmlinuz-${version}"
sudo install -m 0644 "${BUILD_DIR}/System.map" "/boot/System.map-${version}"
sudo install -m 0644 "${BUILD_DIR}/.config" "/boot/config-${version}"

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

echo "[install-clean-host-kernel-full] installed:"
ls -lh "/boot/vmlinuz-${version}" "/boot/initramfs-${version}.img" \
       "/boot/System.map-${version}" "/boot/config-${version}"
echo "[install-clean-host-kernel-full] reboot and choose: Linux ${version}"
