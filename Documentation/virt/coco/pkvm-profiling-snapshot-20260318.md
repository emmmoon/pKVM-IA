# SPDX-License-Identifier: GPL-2.0-only

# pKVM Profiling Snapshot 2026-03-18

This document records the profiling-oriented source changes and the local-only
artifact layout that existed before the clean development branch was created.

## Purpose

The repository currently contains two kinds of profiling work:

- guest kernel instrumentation for pKVM guest DMA and SWIOTLB paths
- host kernel / hyp instrumentation for vmexit, guest hypercalls, host
  hypercalls, and L2 EPT stage breakdown

These source changes are preserved on the profiling snapshot branch. Large build
and benchmark artifacts remain local under `out/` and are intentionally not
tracked by Git.

## Source Snapshot Scope

The profiling snapshot branch preserves the current source and script changes in:

- `arch/x86/coco/pkvm/pkvm.c`
- `arch/x86/include/asm/pkvm.h`
- `arch/x86/kvm/vmx/pkvm/hyp/ept.c`
- `arch/x86/kvm/vmx/pkvm/hyp/nested.c`
- `arch/x86/kvm/vmx/pkvm/hyp/trace.c`
- `arch/x86/kvm/vmx/pkvm/hyp/trace.h`
- `arch/x86/kvm/vmx/pkvm/hyp/vmexit.c`
- `arch/x86/kvm/vmx/pkvm/include/pkvm_trace.h`
- `arch/x86/kvm/vmx/pkvm/pkvm_debugfs.c`
- `arch/x86/kvm/x86.c`
- `kernel/dma/swiotlb.c`
- `bench/phase0/*`

It also preserves helper scripts added for guest/rootfs/build/run flows:

- `scripts/build_guest_fio.sh`
- `scripts/build_pkvm_guest_kernel.sh`
- `scripts/make_fio_data_disk.sh`
- `scripts/make_ubuntu_rootfs.sh`
- `scripts/prepare_pkvm_bench_rootfs.sh`
- `scripts/run_pkvm_guest.sh`

## Local Artifact Policy

The following directories and files must remain local-only and must not be
committed to the repository:

- `out/`
- generated kernels, rootfs images, disk images, and crosvm build outputs
- raw benchmark result directories under `out/results/`

The local `out/` tree is currently about 18 GiB and contains build products and
benchmark results from the profiling study. It is retained on disk for reuse,
but excluded from Git.

## Key Local Result Paths

Important local result documents currently live under:

- `out/results/phase0/pkvm-guest-profiling-20260317.md`
- `out/results/phase0/fullchain-comparison-20260317.md`
- `out/results/phase0/vmexit-profiling-initial-20260317.md`
- `out/results/phase0/vmexit-source-breakdown-20260317.md`
- `out/results/phase0/fix2-profiling-smoke-20260318.md`
- `out/results/phase0/profiling-unified-20260318.md`
- `out/results/phase0/host-hotspot-nsio-breakdown-20260318.md`

Representative raw run directories currently live under:

- `out/results/phase0/fullchain-m2-read128k-profiled-20260317/`
- `out/results/phase0/fullchain-m2-randread4k-profiled-20260317/`
- `out/results/phase0/fullchain-m2-read128k-pkvmprof-fix2-20260318/`
- `out/results/phase0/fullchain-m2-read128k-pkvmprof-fix2-rerun-20260318/`
- `out/results/phase0/fullchain-m2-randread4k-pkvmprof-fix2-20260318/`

## Development Rule After Snapshot

After this snapshot:

- profiling-specific kernels remain available on the snapshot branch
- clean performance validation must use a non-profiled host kernel and guest
  kernel
- new I/O acceleration development proceeds from a clean branch based on
  `upstream/RFC-v6.12`
