#!/usr/bin/env bash

set -euo pipefail

SCRIPT_NAME="$(basename "$0")"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FIO_REPO_URL="https://github.com/axboe/fio.git"
FIO_TARBALL_URL="https://codeload.github.com/axboe/fio/tar.gz/refs/heads/master"
SRC_DIR="${REPO_ROOT}/out/fio-src"
OUT_BIN="${REPO_ROOT}/out/tools/fio"
TARBALL_PATH="${REPO_ROOT}/out/fio-master.tar.gz"
JOBS="$(nproc)"

usage() {
    cat <<'EOF'
Usage:
  build_guest_fio.sh [options]

Optional:
  --src-dir PATH   fio source checkout directory. Default: out/fio-src
  --out PATH       Output fio binary path. Default: out/tools/fio
  --tarball URL    Source tarball URL. Default: codeload GitHub master tarball
  --jobs N         Parallel build jobs. Default: nproc
EOF
}

die() {
    echo "[$SCRIPT_NAME] $*" >&2
    exit 1
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --src-dir)
            SRC_DIR="${2:-}"
            shift 2
            ;;
        --out)
            OUT_BIN="${2:-}"
            shift 2
            ;;
        --tarball)
            FIO_TARBALL_URL="${2:-}"
            shift 2
            ;;
        --jobs)
            JOBS="${2:-}"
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

[[ "$JOBS" =~ ^[0-9]+$ ]] || die "--jobs must be an integer"

need_cmd() {
    command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"
}

need_cmd curl
need_cmd tar
need_cmd make

mkdir -p "$(dirname "$OUT_BIN")"
mkdir -p "$SRC_DIR"

curl -L "$FIO_TARBALL_URL" -o "$TARBALL_PATH"
tar -xzf "$TARBALL_PATH" -C "$SRC_DIR" --strip-components=1

make -C "$SRC_DIR" distclean >/dev/null 2>&1 || true
(
    cd "$SRC_DIR"
    ./configure --disable-tcmalloc
    make -j"$JOBS"
)

install -m 0755 "${SRC_DIR}/fio" "$OUT_BIN"

echo "[$SCRIPT_NAME] guest fio binary built at: $OUT_BIN"
