# SPDX-License-Identifier: GPL-2.0-only

# pKVM CVM Virtio I/O Acceleration Plan

## Goal

Evaluate and prototype a virtio-blk acceleration path for pKVM/CVM by allowing
host-side `io_uring` to reuse registered buffers for guest I/O traffic without
breaking the current protected-memory model.

## Implementation Status

Current branch: `dev-cvm-io-accel`

Completed:

- repository split into a profiling snapshot branch and a clean development
  branch
- local artifact policy documented and large outputs kept out of Git
- guest-side groundwork started by exporting default SWIOTLB pool metadata via a
  stable kernel helper and a pKVM guest `/proc/pkvm_swiotlb_info` view
- local crosvm prototype work started in `out/crosvm-src/io_uring/` by adding
  fixed-buffer registration and `READ_FIXED/WRITE_FIXED` low-level helpers
  plus narrow tests for single-buffer fixed I/O

Next:

- validate the guest-side metadata path in a protected guest build
- decide whether crosvm will consume this metadata directly or through a small
  collection helper in the benchmark flow
- begin crosvm-side fixed-buffer plumbing

## Validation Constraints

- The current host is temporarily booted into a non-pKVM kernel.
- Protected-guest and host-side runtime validation is therefore deferred until
  after rebooting back into the pKVM host kernel.
- Current execution focus is limited to source changes, local compile checks,
  and low-level crosvm prototype work.

## Current Source-Derived Constraints

- pKVM guest forces restricted memory access and SWIOTLB-backed DMA.
- virtio-blk data is carried through SWIOTLB bounce/shared buffers rather than
  guest private pages.
- current crosvm async block I/O submits `READV/WRITEV`, not fixed-buffer
  requests.
- current pKVM guest hypercalls do not naturally deliver control messages to
  userspace crosvm.

The practical implication is that the first prototype should target
SWIOTLB bounce/shared buffers, not arbitrary guest private buffers.

## Strategy

Use a staged approach:

1. Preserve profiling work on a snapshot branch.
2. Re-establish a clean benchmark baseline on a non-profiled host and guest.
3. Add crosvm fixed-buffer infrastructure with fallback.
4. Export stable bounce-pool metadata from the guest side.
5. Connect virtio-blk requests to fixed-buffer fast paths only when a request
   fully maps to the registered bounce pool.
6. Re-measure and decide whether a richer control plane is justified.

## Initial Implementation Target

The first implementation target is intentionally narrow:

- register a stable SWIOTLB bounce/shared pool in crosvm
- teach crosvm `io_uring` backend to submit fixed-buffer I/O when possible
- retain the existing `READV/WRITEV` path as fallback
- avoid host kernel control-plane changes unless they become strictly necessary

Success criteria for the first target:

- correctness is unchanged with fallback enabled
- a measurable subset of virtio-blk requests hits the registered-buffer path
- the registered-buffer path shows lower backend overhead than the baseline path

## Phase Breakdown

### Phase 0: Clean Baseline Recovery

Objectives:

- isolate profiling code on a snapshot branch
- create a clean development branch from `upstream/RFC-v6.12`
- rebuild host kernel, guest kernel, rootfs, and crosvm without profiling-only
  instrumentation
- reproduce baseline `fio` runs

Deliverables:

- clean branch and repeatable build/run steps
- baseline `read-128k` and `randread-4k` numbers on clean kernels

### Phase 1: crosvm Fixed-Buffer Infrastructure

Objectives:

- add buffer registration support to the local crosvm `io_uring` wrapper
- add fixed-buffer submission helpers alongside existing vectored helpers
- keep explicit fallback to current vectored I/O for unsupported requests

Primary code areas:

- `out/crosvm-src/io_uring/src/uring.rs`
- `out/crosvm-src/cros_async/src/sys/linux/uring_executor.rs`
- `out/crosvm-src/devices/src/virtio/block/asynchronous.rs`
- `out/crosvm-src/devices/src/virtio/descriptor_utils.rs`

Expected complexity:

- highest implementation effort in the overall plan

### Phase 2: Guest Bounce-Pool Metadata Export

Objectives:

- identify and export a stable description of the guest SWIOTLB bounce/shared
  pool
- define how pool base, size, and slot geometry map to crosvm-visible memory
- provide enough metadata for crosvm to build a deterministic
  registered-buffer table

Primary code areas:

- `kernel/dma/swiotlb.c`
- `arch/x86/mm/mem_encrypt.c`
- optional guest-side control or metadata interface code

Expected complexity:

- medium

### Phase 3: Fast-Path Wiring

Objectives:

- detect when a virtio-blk data payload fully falls within registered bounce
  buffers
- submit fixed-buffer I/O for those requests
- fall back for multi-segment or unsupported layouts

Notes:

- this phase should start with the simplest high-confidence hit case
- multi-SG expansion is deferred until the narrow path is validated

### Phase 4: Measurement and Decision

Objectives:

- measure fixed-buffer hit rate
- compare backend and end-to-end deltas against the clean baseline
- decide whether the path is worth expanding

Required outputs:

- hit-rate statistics
- backend timing deltas
- end-to-end `fio` comparison

## Follow-On Targets

If the narrow prototype demonstrates useful gains, the next targets are:

- improve multi-SG coverage
- reduce registration management overhead
- refine or redesign the guest-to-VMM control plane
- evaluate whether any host kernel mediation is truly required

## Host / Guest / crosvm Change Budget

### Guest kernel

Expected first-pass scope:

- medium
- export or define stable bounce-pool metadata
- avoid broad changes to the virtio data path in the first prototype

### Host kernel

Expected first-pass scope:

- minimal or zero if crosvm can infer enough from existing memory layout
- add control-plane changes only if clean userspace plumbing is impossible

### crosvm

Expected first-pass scope:

- largest portion of the work
- owns registration mechanics, fixed-buffer submission, and fallback handling

## Development Rules

- use clean kernels for all optimization validation
- keep profiling kernels only for diagnosis and historical comparison
- do not commit `out/` artifacts
- keep fallback paths intact until fixed-buffer behavior is fully validated
