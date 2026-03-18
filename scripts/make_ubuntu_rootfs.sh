#!/usr/bin/env bash

set -euo pipefail

SCRIPT_NAME="$(basename "$0")"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

RELEASE_CODENAME="noble"
ARCH="amd64"
IMAGE_SIZE_MIB=2048
WORK_DIR="${REPO_ROOT}/out/ubuntu-rootfs"
IMAGE_PATH="${WORK_DIR}/ubuntu-${RELEASE_CODENAME}-${ARCH}.img"
HOSTNAME="pkvm-guest"
ROOT_PASSWORD="root"
DRY_RUN=0

usage() {
    cat <<'EOF'
Usage:
  make_ubuntu_rootfs.sh [options]

Optional:
  --release CODENAME    Ubuntu release codename. Default: noble
  --arch ARCH           Architecture. Default: amd64
  --size MiB            Rootfs image size in MiB. Default: 2048
  --work-dir PATH       Working directory. Default: out/ubuntu-rootfs
  --image PATH          Output ext4 image path.
  --hostname NAME       Guest hostname. Default: pkvm-guest
  --root-password PASS  Root password for serial console autologin fallback.
                        Default: root
  --dry-run             Print actions and exit.
  -h, --help            Show this help.

Notes:
  - Downloads the latest ubuntu-base tarball for the selected release.
  - Produces an ext4 rootfs image suitable for use as a crosvm virtio-blk disk.
  - Enables serial console login on ttyS0 and configures root autologin.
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
        --release)
            RELEASE_CODENAME="${2:-}"
            shift 2
            ;;
        --arch)
            ARCH="${2:-}"
            shift 2
            ;;
        --size)
            IMAGE_SIZE_MIB="${2:-}"
            shift 2
            ;;
        --work-dir)
            WORK_DIR="${2:-}"
            shift 2
            ;;
        --image)
            IMAGE_PATH="${2:-}"
            shift 2
            ;;
        --hostname)
            HOSTNAME="${2:-}"
            shift 2
            ;;
        --root-password)
            ROOT_PASSWORD="${2:-}"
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

[[ "$IMAGE_SIZE_MIB" =~ ^[0-9]+$ ]] || die "--size must be an integer"

need_cmd curl
need_cmd wget
need_cmd sha256sum
need_cmd mkfs.ext4
need_cmd tune2fs
need_cmd openssl
need_cmd tar

BASE_URL="https://cdimage.ubuntu.com/ubuntu-base/releases/${RELEASE_CODENAME}/release"
INDEX_HTML="${WORK_DIR}/index.html"
SHA_FILE="${WORK_DIR}/SHA256SUMS"
ROOTFS_DIR="${WORK_DIR}/rootfs-tree"
TMP_DIR="${WORK_DIR}/tmp"

mkdir -p "$WORK_DIR" "$TMP_DIR"

run curl -fsSL "$BASE_URL/" -o "$INDEX_HTML"

TARBALL_NAME="$(
    grep -Eo "ubuntu-base-[0-9.]+-base-${ARCH}\.tar\.gz" "$INDEX_HTML" \
        | sort -Vu \
        | tail -n 1
)"

[[ -n "$TARBALL_NAME" ]] || die "failed to resolve ubuntu-base tarball from $BASE_URL/"

TARBALL_PATH="${WORK_DIR}/${TARBALL_NAME}"

run wget -O "$TARBALL_PATH" "${BASE_URL}/${TARBALL_NAME}"
run wget -O "$SHA_FILE" "${BASE_URL}/SHA256SUMS"

if [[ "$DRY_RUN" -eq 0 ]]; then
    (
        cd "$WORK_DIR"
        grep "[ *]${TARBALL_NAME}\$" "$SHA_FILE" | sha256sum -c -
    )
fi

run rm -rf "$ROOTFS_DIR"
run mkdir -p "$ROOTFS_DIR"
run tar --xattrs --acls --numeric-owner --no-same-owner -xpf "$TARBALL_PATH" -C "$ROOTFS_DIR"

PASSWORD_HASH="$(
    openssl passwd -6 "$ROOT_PASSWORD"
)"

SHADOW_TMP="${TMP_DIR}/shadow"
HOSTS_TMP="${TMP_DIR}/hosts"
HOSTNAME_TMP="${TMP_DIR}/hostname"
SECURETTY_TMP="${TMP_DIR}/securetty"
AUTOLOGIN_TMP="${TMP_DIR}/autologin.conf"
RESOLV_TMP="${TMP_DIR}/resolv.conf"

run python3 - "$ROOTFS_DIR/etc/shadow" "$PASSWORD_HASH" "$SHADOW_TMP" <<'PY'
import pathlib
import sys

shadow_path = pathlib.Path(sys.argv[1])
password_hash = sys.argv[2]
output_path = pathlib.Path(sys.argv[3])

lines = shadow_path.read_text().splitlines()
updated = False
new_lines = []
for line in lines:
    if line.startswith("root:"):
        parts = line.split(":")
        parts[1] = password_hash
        if len(parts) > 2 and parts[2] in ("", "!", "*"):
            parts[2] = "19793"
        new_lines.append(":".join(parts))
        updated = True
    else:
        new_lines.append(line)

if not updated:
    raise SystemExit("root entry not found in /etc/shadow")

output_path.write_text("\n".join(new_lines) + "\n")
PY

cat >"$HOSTS_TMP" <<EOF
127.0.0.1 localhost
127.0.1.1 ${HOSTNAME}
EOF

printf '%s\n' "$HOSTNAME" >"$HOSTNAME_TMP"

if [[ -f "${ROOTFS_DIR}/etc/securetty" ]]; then
    run sudo cp "${ROOTFS_DIR}/etc/securetty" "$SECURETTY_TMP"
else
    : >"$SECURETTY_TMP"
fi
if ! grep -qx 'ttyS0' "$SECURETTY_TMP"; then
    printf 'ttyS0\n' >>"$SECURETTY_TMP"
fi

cat >"$AUTOLOGIN_TMP" <<'EOF'
[Service]
ExecStart=
ExecStart=-/sbin/agetty --autologin root --keep-baud 115200,57600,38400,9600 %I $TERM
Type=idle
EOF

cat >"$RESOLV_TMP" <<'EOF'
nameserver 1.1.1.1
nameserver 8.8.8.8
EOF

run install -m 0640 "$SHADOW_TMP" "${ROOTFS_DIR}/etc/shadow"
run install -m 0644 "$HOSTS_TMP" "${ROOTFS_DIR}/etc/hosts"
run install -m 0644 "$HOSTNAME_TMP" "${ROOTFS_DIR}/etc/hostname"
run install -m 0644 "$SECURETTY_TMP" "${ROOTFS_DIR}/etc/securetty"
run install -m 0644 "$RESOLV_TMP" "${ROOTFS_DIR}/etc/resolv.conf"

run mkdir -p "${ROOTFS_DIR}/etc/systemd/system/getty.target.wants"
run mkdir -p "${ROOTFS_DIR}/etc/systemd/system/serial-getty@ttyS0.service.d"

if [[ "$DRY_RUN" -eq 0 ]]; then
    if [[ ! -e "${ROOTFS_DIR}/etc/systemd/system/getty.target.wants/serial-getty@ttyS0.service" ]]; then
        ln -s /lib/systemd/system/serial-getty@.service \
            "${ROOTFS_DIR}/etc/systemd/system/getty.target.wants/serial-getty@ttyS0.service"
    fi
else
    printf '[%s] + ln -s /lib/systemd/system/serial-getty@.service %q\n' \
        "$SCRIPT_NAME" "${ROOTFS_DIR}/etc/systemd/system/getty.target.wants/serial-getty@ttyS0.service"
fi

run install -m 0644 "$AUTOLOGIN_TMP" \
    "${ROOTFS_DIR}/etc/systemd/system/serial-getty@ttyS0.service.d/autologin.conf"

run touch "${ROOTFS_DIR}/etc/machine-id"

mkdir -p "$(dirname "$IMAGE_PATH")"
run rm -f "$IMAGE_PATH"
run fallocate -l "${IMAGE_SIZE_MIB}M" "$IMAGE_PATH"
run mkfs.ext4 -F -L cloudimg-rootfs -d "$ROOTFS_DIR" "$IMAGE_PATH"
run tune2fs -U random "$IMAGE_PATH"

echo "[$SCRIPT_NAME] ubuntu rootfs image created: $IMAGE_PATH"
echo "[$SCRIPT_NAME] root password: $ROOT_PASSWORD"
echo "[$SCRIPT_NAME] guest serial autologin: enabled on ttyS0"
