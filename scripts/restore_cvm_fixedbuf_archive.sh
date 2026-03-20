#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

ARCHIVE_REF="archive-cvm-fixedbuf-proto-20260320"
ARCHIVE_ROOT="Documentation/virt/coco/archive/cvm-fixedbuf-proto-20260320"
CROSVM_ROOT="${REPO_ROOT}/out/crosvm-src"
RESULTS_OUT="${REPO_ROOT}/out/results/archive-cvm-fixedbuf-proto-20260320"
RESTORE_CROSVM=1
RESTORE_MAIN_TREE=0
EXPORT_RESULTS=0
PRINT_ONLY=0

usage() {
    cat <<EOF
Usage:
  $(basename "$0") [options]

Options:
  --ref REF               archive git ref (default: ${ARCHIVE_REF})
  --crosvm-root PATH      restore crosvm snapshot into PATH
                          (default: ${CROSVM_ROOT})
  --results-out PATH      export archived result tables into PATH
                          (default: ${RESULTS_OUT})
  --restore-main-tree     restore tracked pKVM guest/scripts/docs files from
                          the archive ref into the current working tree
  --no-restore-crosvm     do not restore crosvm snapshot files
  --export-results        export archived result tables to --results-out
  --print-only            print planned actions without modifying files
  -h, --help              show this help

Typical examples:
  # 1) Only restore archived crosvm prototype files into out/crosvm-src
  bash scripts/restore_cvm_fixedbuf_archive.sh

  # 2) Restore tracked guest/scripts/docs files as well
  bash scripts/restore_cvm_fixedbuf_archive.sh --restore-main-tree

  # 3) Restore into a separate clean crosvm checkout
  bash scripts/restore_cvm_fixedbuf_archive.sh --crosvm-root ~/Project/crosvm-pkvm-io
EOF
}

die() {
    echo "[$(basename "$0")] $*" >&2
    exit 1
}

run_cmd() {
    if [[ "${PRINT_ONLY}" == "1" ]]; then
        printf '+'
        printf ' %q' "$@"
        printf '\n'
    else
        "$@"
    fi
}

git_cat_to_file() {
    local ref="$1"
    local src="$2"
    local dst="$3"

    run_cmd mkdir -p "$(dirname "$dst")"
    if [[ "${PRINT_ONLY}" == "1" ]]; then
        printf '+ git show %q:%q > %q\n' "$ref" "$src" "$dst"
    else
        git show "${ref}:${src}" >"$dst"
    fi
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --ref)
            ARCHIVE_REF="$2"
            shift 2
            ;;
        --crosvm-root)
            CROSVM_ROOT="$2"
            shift 2
            ;;
        --results-out)
            RESULTS_OUT="$2"
            shift 2
            ;;
        --restore-main-tree)
            RESTORE_MAIN_TREE=1
            shift
            ;;
        --no-restore-crosvm)
            RESTORE_CROSVM=0
            shift
            ;;
        --export-results)
            EXPORT_RESULTS=1
            shift
            ;;
        --print-only)
            PRINT_ONLY=1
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

git rev-parse --verify "${ARCHIVE_REF}" >/dev/null 2>&1 || \
    die "archive ref not found: ${ARCHIVE_REF}"

crosvm_files=(
    "cros_async/src/io_source.rs"
    "cros_async/src/sys/linux/uring_executor.rs"
    "devices/src/virtio/block/asynchronous.rs"
    "disk/src/disk.rs"
    "io_uring/src/bindings.rs"
    "io_uring/src/uring.rs"
    "src/crosvm/cmdline.rs"
    "src/main.rs"
    "vm_control/src/lib.rs"
)

main_tree_files=(
    "Documentation/virt/coco/pkvm-cvm-io-accel-plan.md"
    "Documentation/virt/coco/pkvm-cvm-io-accel-report-20260320-zh.md"
    "Documentation/virt/coco/pkvm-cvm-io-accel-report-20260320.md"
    "Documentation/virt/coco/pkvm-cvm-io-benchmark-runbook-zh.md"
    "arch/x86/coco/pkvm/pkvm.c"
    "scripts/pkvm-phase0/fio/fsync-4k.fio"
    "scripts/pkvm-phase0/fio/randread-4k.fio"
    "scripts/pkvm-phase0/fio/randwrite-4k.fio"
    "scripts/pkvm-phase0/fio/read-128k.fio"
    "scripts/pkvm-phase0/fio/write-128k.fio"
    "scripts/pkvm_phase0_init.sh"
    "scripts/pkvm_phase0_prepare_disk.sh"
    "scripts/pkvm_phase0_run_fio.sh"
    "scripts/pkvm_swiotlb_probe_init.sh"
    "scripts/run_pkvm_phase0_fio.sh"
    "scripts/run_pkvm_swiotlb_probe.sh"
)

result_files=(
    "results/strict-matrix-20260320.tsv"
    "results/strict-matrix-20260320-agg.tsv"
)

echo "archive ref: ${ARCHIVE_REF}"
echo "archive root: ${ARCHIVE_ROOT}"

if [[ "${RESTORE_CROSVM}" == "1" ]]; then
    echo "restoring archived crosvm snapshot into: ${CROSVM_ROOT}"
    for rel in "${crosvm_files[@]}"; do
        src="${ARCHIVE_ROOT}/crosvm-src/out/crosvm-src/${rel}"
        dst="${CROSVM_ROOT}/${rel}"
        git_cat_to_file "${ARCHIVE_REF}" "${src}" "${dst}"
    done
fi

if [[ "${RESTORE_MAIN_TREE}" == "1" ]]; then
    echo "restoring tracked guest/scripts/docs files from archive ref"
    for rel in "${main_tree_files[@]}"; do
        git_cat_to_file "${ARCHIVE_REF}" "${rel}" "${REPO_ROOT}/${rel}"
    done
fi

if [[ "${EXPORT_RESULTS}" == "1" ]]; then
    echo "exporting archived result tables into: ${RESULTS_OUT}"
    for rel in "${result_files[@]}"; do
        src="${ARCHIVE_ROOT}/${rel}"
        dst="${RESULTS_OUT}/$(basename "$rel")"
        git_cat_to_file "${ARCHIVE_REF}" "${src}" "${dst}"
    done
fi

cat <<EOF

Next steps after restoring crosvm snapshot:
  1. Ensure ${CROSVM_ROOT} is a clean crosvm source tree.
  2. Rebuild crosvm from ${CROSVM_ROOT}:
       cd ${CROSVM_ROOT}
       ./tools/dev_container --no-interactive cargo build --release --no-default-features
  3. Copy the rebuilt binary back to out/tools:
       podman ps --format '{{.ID}} {{.Names}}'
       podman cp <container-id>:/scratch/cargo_target/release/crosvm ${REPO_ROOT}/out/tools/crosvm-fixedbuf-proto-min
  4. Restore cap_ipc_lock on the rebuilt binary:
       sudo setcap cap_ipc_lock=+ep ${REPO_ROOT}/out/tools/crosvm-fixedbuf-proto-min
       getcap ${REPO_ROOT}/out/tools/crosvm-fixedbuf-proto-min

If you also need the archived tracked pKVM guest/scripts/docs state:
  rerun this helper with --restore-main-tree

EOF
