# Phase 0 pKVM I/O Baseline

This directory contains the Phase 0 benchmark harness for the pKVM host:

- `run_matrix.sh`: launches M1/M2/M3 guests with fixed presets.
- `run_profile_and_collect.sh`: launches one split-test profile, collects fio JSON, and extracts guest logs.
- `run_vmexit_profile.sh`: runs a single protected workload with pKVM vmexit tracing enabled and stores the trace next to the benchmark output.
- `guest/`: scripts copied into the guest rootfs.
- `fio/`: fio job files used inside the guest.

Current matrix:

- `M1`: pKVM host + unprotected guest
- `M2`: pKVM host + protected guest
- `M3`: pKVM host + protected guest + runtime tuning

Phase 0 intentionally excludes the plain-host baseline.

Recommended split-test focus after the first M1/M2/M3 pass:

- Re-run `m1-baseline` and `m2-baseline` at `--cpus 4` so the protected baseline and unprotected baseline are directly comparable at the target CPU count.
- Treat `m2-data-direct` and `m2-data-direct-uring` as "host page-cache bypass" experiments. These can reduce double-caching because fio already uses `direct=1` inside the guest, but may also regress due to O_DIRECT alignment and backend behavior.
- Treat `m2-data-uring` as a host async backend experiment. It only helps if crosvm's io_uring path is cheaper than the default backend for this protected virtio-blk path.
- Treat `m2-data-workers` as a host-side parallelism experiment. It is more likely to help when queue count and backend parallelism are high enough.
- Treat `m2-data-packed` as a virtqueue format experiment. Packed rings can reduce virtqueue bookkeeping overhead, but can also regress depending on the specific host/guest implementation.
- Treat `m2-guest-numq` as a guest virtio-blk queue-count experiment. On some setups this may be a no-op if the device is already queue-limited by vCPU count or by the offered virtqueue count.
- Treat `m2-guest-poll1` as a busy-poll experiment. This may reduce latency on the right workload, but can burn a whole vCPU budget on small guests and heavily regress throughput.
- Treat `m2-guest-numq-poll1` as the guest-side half of the old M3 bundle.
- Treat `m2-data-all` as the "data disk only" version of M3. This is the most relevant combined test because fio targets `/dev/vdb`, not the rootfs disk.
- Treat `m3-legacy` as the exact old M3 bundle for regression comparison only.
