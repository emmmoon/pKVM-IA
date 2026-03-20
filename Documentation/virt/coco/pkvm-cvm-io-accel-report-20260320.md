# SPDX-License-Identifier: GPL-2.0-only

# pKVM CVM Virtio I/O Acceleration Report (2026-03-20)

## Scope

This report summarizes the current pKVM/CVM virtio-blk I/O acceleration
prototype, the concrete code changes already in place, the runtime test matrix
rerun on 2026-03-19/20 with a `4 GiB` guest and `4 vCPU`, and the current
conclusion on whether the scheme is reliable enough to claim end-to-end I/O
acceleration.

The prototype under evaluation is:

- keep the pKVM/CVM data path unchanged
- identify the guest SWIOTLB bounce/shared pool
- let crosvm register that pool as host `io_uring` fixed buffers
- submit `READ_FIXED` / `WRITE_FIXED` when a virtio-blk request fully maps to
  the registered bounce pool
- fall back to the existing vectored path for all other requests

This is intentionally narrower than a full new guest-to-host control plane.

## Implemented Changes

Current prototype changes already present in the tree:

- guest kernel:
  export `/proc/pkvm_swiotlb_info` so the guest SWIOTLB pool base/size/geometry
  can be observed from a protected VM
- guest benchmark side:
  `scripts/pkvm_phase0_run_fio.sh` can emit
  `PKVM_SWIOTLB_REGION start=... bytes=...` and supports clean fio-phase-only
  measurement helpers
- host benchmark side:
  `scripts/run_pkvm_phase0_fio.sh` can launch protected fio runs, pre-create
  read files, reset crosvm-side counters at fio start, enable crosvm block
  profiling, enable `O_DIRECT` on the data disk, auto-probe SWIOTLB metadata,
  and launch crosvm with a controlled `memlock`
- crosvm `io_uring` layer:
  fixed-buffer registration support and `READ_FIXED` / `WRITE_FIXED` helpers
  were added alongside the existing `READV` / `WRITEV` path
- crosvm virtio-blk layer:
  queue startup can register explicit guest ranges as fixed buffers, target the
  data disk only, and emit fixed-buffer hit/miss counters
- crosvm lookup path:
  contiguous guest ranges are merged before lookup, and miss accounting is
  split into `segmented_misses`, `guest_range_misses`, and
  `host_lookup_misses`

## Scheme Variants

The three compared schemes use the same protected guest, guest fio jobs, and
host data image. The only intended difference is the crosvm backend I/O path.

### 1. `baseline`

Chain:

- guest `fio` uses guest-side `io_uring`
- guest kernel serves virtio-blk requests through the normal pKVM path
- crosvm block backend uses the default async path (no host uring executor)
- no host fixed-buffer registration is attempted

Practical meaning:

- this is the protected-guest control without host-side crosvm `io_uring`

### 2. `uring-only`

Chain:

- guest `fio` still uses guest-side `io_uring`
- guest kernel and SWIOTLB behavior are unchanged
- crosvm runs with `--async-executor uring`
- block devices run with `async-executor=uring`
- host-side requests use `READV` / `WRITEV`
- no host fixed-buffer registration is attempted

Practical meaning:

- this isolates the gain from enabling crosvm/host `io_uring` itself

### 3. `register`

Chain:

- same as `uring-only` up to the crosvm block worker
- before fio starts, the guest SWIOTLB window is auto-probed from a protected
  guest boot
- crosvm registers that SWIOTLB window as fixed buffers through
  `io_uring_register_buffers()`
- if a virtio-blk request fully falls inside the registered bounce pool,
  crosvm submits `READ_FIXED` / `WRITE_FIXED`
- otherwise it falls back to `READV` / `WRITEV`

Practical meaning:

- this is the current concrete implementation of the registration scheme

## Test Configuration

All main comparison runs used:

- guest memory: `4096 MiB`
- vCPUs: `4`
- guest kernel param: `nokaslr`
- fio runtime / ramp: `15s / 3s`
- one workload per VM run
- `--prepare-read-files` so read workloads do not create `fio.dat` inside the
  measured phase
- `--reset-stats-at-fio-start` so crosvm counters only cover the fio phase
- `--block-profile`
- `--data-block-direct` so the host data-disk path uses `O_DIRECT`

This means the reported pure-read runs all have `write_bytes=0` on the data
disk block profile.

Main commands used:

```bash
# baseline
bash scripts/run_pkvm_phase0_fio.sh \
  --sudo auto \
  --crosvm out/tools/crosvm-fixedbuf-proto-min \
  --mem 4096 \
  --cpus 4 \
  --jobs randread-4k \
  --fio-runtime 15 \
  --fio-ramp-time 3 \
  --prepare-read-files \
  --reset-stats-at-fio-start \
  --data-block-direct \
  --block-profile \
  --param nokaslr

# uring-only
bash scripts/run_pkvm_phase0_fio.sh \
  --sudo auto \
  --crosvm out/tools/crosvm-fixedbuf-proto-min \
  --mem 4096 \
  --cpus 4 \
  --jobs randread-4k \
  --fio-runtime 15 \
  --fio-ramp-time 3 \
  --async-executor uring \
  --block-async-executor uring \
  --prepare-read-files \
  --reset-stats-at-fio-start \
  --data-block-direct \
  --block-profile \
  --param nokaslr

# register
bash scripts/run_pkvm_phase0_fio.sh \
  --sudo auto \
  --crosvm out/tools/crosvm-fixedbuf-proto-min \
  --mem 4096 \
  --cpus 4 \
  --jobs randread-4k \
  --fio-runtime 15 \
  --fio-ramp-time 3 \
  --async-executor uring \
  --block-async-executor uring \
  --prepare-read-files \
  --reset-stats-at-fio-start \
  --fixed-buffer-auto-probe \
  --fixed-buffer-target data \
  --memlock 268435456 \
  --uring-debug \
  --data-block-direct \
  --block-profile \
  --param nokaslr
```

Important configuration observation from this rerun:

- with `4 GiB` guest memory, the protected guest now reports a default SWIOTLB
  pool of `256 MiB` at `0xc0000000-0xd0000000`
- therefore a `128 MiB` memlock only covers half of the bounce pool
- the main report below uses the corrected `--memlock 268435456` register runs

## Main Result Set

Main result directories:

- baseline `randread-4k`:
  `out/results/phase0-fio/phase0-fio-20260319T163529Z-rpt20260320-baseline-randread4k`
- baseline `read-128k`:
  `out/results/phase0-fio/phase0-fio-20260319T163710Z-rpt20260320-baseline-read128k-rerun`
- uring-only `randread-4k`:
  `out/results/phase0-fio/phase0-fio-20260319T163807Z-rpt20260320-uring-only-randread4k`
- uring-only `read-128k`:
  `out/results/phase0-fio/phase0-fio-20260319T163848Z-rpt20260320-uring-only-read128k`
- register `randread-4k`:
  `out/results/phase0-fio/phase0-fio-20260319T164233Z-rpt20260320-register256m-autoprobe-randread4k`
- register `read-128k`:
  `out/results/phase0-fio/phase0-fio-20260319T164413Z-rpt20260320-register256m-autoprobe-read128k`

### Throughput Summary

| workload | baseline KiB/s | uring-only KiB/s | register KiB/s | register vs uring-only |
| --- | ---: | ---: | ---: | ---: |
| `randread-4k` | 43465 | 270132 | 248847 | -7.88% |
| `read-128k` | 559712 | 1750373 | 1790660 | +2.30% |

### Detailed Runtime Data

| workload | scheme | read_iops | backend_read_avg_ns | execute_avg_ns | chain_avg_ns | hits | misses | hit_rate_pct | guest_range_misses |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `randread-4k` | baseline | 10862.19 | 89273 | 89423 | 92079 | - | - | - | - |
| `randread-4k` | uring-only | 67528.96 | 608440 | 608623 | 610221 | - | - | - | - |
| `randread-4k` | register | 62207.85 | 665616 | 665839 | 667837 | 1146482 | 97452 | 92 | 97452 |
| `read-128k` | baseline | 4368.62 | 248948 | 249256 | 253402 | - | - | - | - |
| `read-128k` | uring-only | 13670.66 | 1001330 | 1001781 | 1006785 | - | - | - | - |
| `read-128k` | register | 13985.40 | 980143 | 980593 | 985776 | 183785 | 363328 | 33 | 363328 |

Observed facts from the main data:

- `uring-only` is the dominant uplift over baseline for both workloads
- on `randread-4k`, the register path is slower than `uring-only`
- on `read-128k`, the register path is slightly faster than `uring-only`
- `randread-4k` achieves high fixed-buffer coverage (`92%`) but still loses to
  `uring-only`
- `read-128k` gains only modestly over `uring-only`, and its fixed-buffer
  coverage is much lower (`33%`)
- in both register runs, misses are almost entirely `guest_range_misses`, not
  `segmented_misses` and not `host_lookup_misses`

## Configuration Sensitivity Note

Before the corrected `256 MiB` memlock rerun, the same `4 GiB` guest was also
measured once with only `128 MiB` memlock:

- `randread-4k`:
  `phase0-fio-20260319T163941Z-rpt20260320-register-autoprobe-randread4k`
  `256349 KiB/s`, `hit_rate_pct=48`
- `read-128k`:
  `phase0-fio-20260319T164029Z-rpt20260320-register-autoprobe-read128k`
  `1817625 KiB/s`, `hit_rate_pct=19`

This confirms:

- the register path is highly sensitive to matching `memlock` to the actual
  SWIOTLB pool size
- with `4 GiB` guest memory, older `128 MiB` assumptions are no longer
  sufficient

## Current Interpretation

The current evidence supports the following statements.

### What is already proven

- the registration-based optimization is implemented end-to-end
- the registered object is the guest SWIOTLB bounce/shared pool, not arbitrary
  guest private memory
- crosvm does successfully call `io_uring_register_buffers()` on that pool
- virtio-blk requests do hit the `READ_FIXED` / `WRITE_FIXED` path in runtime
- the fallback path remains intact
- the current prototype is source-derived and behaviorally correct enough for
  comparative evaluation

### What is not yet proven

- the current register path does **not** yet show a reliable end-to-end win
  against `uring-only` across workloads on this host
- high hit-rate alone is not a sufficient success signal:
  `randread-4k` reached `92%` hit-rate in the corrected `256 MiB` run and still
  underperformed `uring-only`
- the current prototype therefore cannot yet be presented as
  "reliably accelerates pKVM guest I/O" in the end-to-end sense

### Most likely explanation of the remaining gap

The data is most consistent with this interpretation:

- enabling host-side crosvm `io_uring` is a large optimization
- adding fixed-buffer registration on top of that changes only a narrow part of
  the host backend submission path
- on the current host/workloads, that narrow saving is not yet large enough to
  dominate the remaining costs in the full path
- for `read-128k`, the register path may still save a small amount in the host
  backend (`backend_read_avg_ns` and `chain_avg_ns` both dropped slightly),
  which matches the small throughput gain
- for `randread-4k`, the register path currently does not improve the backend
  timing on this host and therefore also does not improve throughput

## Reliability Assessment

Current assessment for a status report:

- implementation reliability: **medium-high**
  the prototype works, the chain is understood, the counters are meaningful,
  and the test harness is now clean enough to evaluate it
- performance reliability as an acceleration claim: **not yet sufficient**
  current data does not justify claiming a stable end-to-end I/O speedup over
  `uring-only`

## Recommended Reporting Position

The safest externally-facing conclusion at this stage is:

1. The pKVM/CVM fixed-buffer registration prototype is functionally complete
   enough to evaluate.
2. The prototype successfully registers the guest SWIOTLB bounce pool into
   host-side `io_uring` and exercises `READ_FIXED` / `WRITE_FIXED` in runtime.
3. On the current `4 GiB / 4 vCPU` rerun, the scheme does not yet deliver a
   workload-independent improvement over `uring-only`.
4. The optimization should therefore be described as a working prototype with
   mixed performance results, not as a fully validated acceleration win.
