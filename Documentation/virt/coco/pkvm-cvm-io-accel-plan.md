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
- protected guest probe automation added under `scripts/` to boot a pKVM guest,
  capture `/proc/pkvm_swiotlb_info`, `/proc/iomem`, and `/proc/meminfo`, and
  store timestamped results under `out/results/swiotlb-probe/`
- protected guest validation completed on the current pKVM host; guest SWIOTLB
  metadata is now observable and confirms a 128 MiB pool with 2 KiB slots and
  two areas
- local crosvm prototype work started in `out/crosvm-src/io_uring/` by adding
  fixed-buffer registration and `READ_FIXED/WRITE_FIXED` low-level helpers
  plus narrow tests for single-buffer fixed I/O
- local crosvm `cros_async` plumbing now supports explicit fixed-buffer
  registration on an `io_uring` source, allows `READ_FIXED` / `WRITE_FIXED`,
  and automatically falls back to `READV` / `WRITEV` for requests that do not
  hit a registered single-segment range
- local crosvm virtio-blk worker path now carries `GuestMemory` into
  `WorkerCmd::StartQueue` and attempts one-time fixed-buffer registration when
  the queue worker starts
- a narrow userspace control prototype is defined via
  `PKVM_CROSVM_FIXED_BUFFER_REGIONS=offset:size[,offset:size...]`, allowing
  crosvm to register known SWIOTLB-backed guest regions without introducing a
  new guest-to-host control plane yet
- `io_uring` fixed-buffer hit/miss counters are now tracked inside
  `cros_async` and emitted when the uring reactor drops, so end-to-end runs can
  measure coverage before deeper optimization work
- local Rust toolchain installed for host-side inspection and fallback builds
- crosvm dev-container flow validated with podman on this machine
- updated crosvm release artifact generated locally at
  `out/tools/crosvm-fixedbuf-proto`
- built a minimal runtime-friendly crosvm binary at
  `out/tools/crosvm-fixedbuf-proto-min` with unrelated default features removed,
  specifically to avoid gfxstream runtime dependencies during block-path
  validation
- `cargo check -p cros_async` passes for the new fixed-buffer plumbing on the
  host; `cargo test` still stops at link time on this machine without `libcap`
  development headers
- protected-guest boot validation with the new minimal crosvm binary succeeds
  on the current pKVM host when using the default epoll executor
- the old `out/tools/crosvm-fixedbuf-proto-min` artifact was later shown to be
  stale or otherwise mismatched: it failed during
  `Executor::set_default_executor_kind(uring)` with an mmap-related `EINVAL`,
  but a freshly rebuilt binary from `out/crosvm-src/` no longer reproduces that
  failure on the same pKVM host
- the current pKVM host does support the crosvm uring executor: a rebuilt
  minimal `device --async-executor uring block ...` path gets past uring
  initialization and waits for vhost-user connections, and a rebuilt protected
  `run --async-executor uring` path also gets past uring setup and kernel load
  before later failing for an unrelated guest-side virtualization warning
- the guest-side `kvm: enabling virtualization on CPU0 failed` warning is now
  confirmed to be non-fatal for this probe flow; the protected guest continues
  booting, runs the probe init script, and powers off cleanly
- `io_uring` restriction handling for fixed buffers has been corrected by
  explicitly allowing `REGISTER_BUFFERS` and `UNREGISTER_BUFFERS`, which removes
  the earlier `EPERM` failure from `io_uring_register()`
- the current host's `RLIMIT_MEMLOCK` is only 8192 KiB, so a full 128 MiB
  SWIOTLB registration fails with `ENOMEM` unless the request is trimmed
- crosvm now automatically caps fixed-buffer registration to the available
  memlock budget and retries on `ENOMEM`, allowing the prototype to keep
  working on this machine without manual region resizing
- with guest KASLR enabled, the SWIOTLB bounce pool base is not stable across
  boots, so a static preconfigured region can register successfully but still
  miss all I/O if the pool moves
- with `nokaslr`, the SWIOTLB base is stable again at `0x75800000` on this
  guest kernel, and the auto-capped 8 MiB fixed-buffer registration now records
  non-zero hits during boot (`hits=62 misses=315 total=377 hit_rate_pct=16`)
- repeatable phase0 benchmark helpers are now restored under `scripts/`,
  including guest-side `pkvm_phase0_{init,prepare_disk,run_fio}.sh`, fio job
  templates under `scripts/pkvm-phase0/fio/`, and a host-side
  `scripts/run_pkvm_phase0_fio.sh` launcher that injects them into a fresh
  rootfs image, boots a protected guest, exports `/var/log/pkvm-phase0/*`
  through `debugfs`, and summarizes JSON results into `summary.tsv`
- short end-to-end smoke benchmarks have now been rerun on the current pKVM
  host with a stable SWIOTLB base (`nokaslr`) and stored under
  `out/results/phase0-fio/`:
  baseline:
  `phase0-fio-20260318T163225Z-baseline-smoke2` (`randread-4k=180138 KiB/s`,
  `read-128k=4217076 KiB/s`)
  uring-only:
  `phase0-fio-20260318T163425Z-uring-smoke` (`randread-4k=1501928 KiB/s`,
  `read-128k=4457986 KiB/s`)
  uring+fixed-buffer:
  `phase0-fio-20260318T163525Z-fixedbuf-smoke`
  (`randread-4k=1526196 KiB/s`, `read-128k=4517820 KiB/s`,
  `hits=172 misses=616 total=788 hit_rate_pct=21`)
- crosvm virtio-blk fixed-buffer registration can now be scoped by disk role
  via `PKVM_CROSVM_FIXED_BUFFER_TARGET={all,root,data}`, and the phase0 runner
  defaults this to `data` whenever fixed-buffer regions are configured
- a rebuilt `target=data` run on the default 128 MiB guest SWIOTLB pool is now
  stored as `phase0-fio-20260319T083321Z-fixedbuf-target-data`; it confirms the
  root disk no longer consumes memlock budget, but it also shows why gains were
  still modest on this host:
  `randread-4k=1580432 KiB/s`, `read-128k=4659386 KiB/s`,
  `hits=259638 misses=4452145 total=4711783 hit_rate_pct=5`
- direct probing with `swiotlb=4096` confirms the pKVM guest honors an
  explicitly smaller SWIOTLB pool and stabilizes it at
  `0x7d000000-0x7d800000` (8 MiB) on this kernel when combined with
  `nokaslr`
- a follow-up protected smoke run with `swiotlb=4096`,
  `PKVM_CROSVM_FIXED_BUFFER_TARGET=data`, and a fully registered 8 MiB
  fixed-buffer window is now stored as
  `phase0-fio-20260319T084703Z-fixedbuf-target-data-swiotlb8m`; this reaches
  `randread-4k=1898210 KiB/s`, `read-128k=7024027 KiB/s`,
  `hits=4956905 misses=755140 total=5712045 hit_rate_pct=86`
- the 8 MiB SWIOTLB experiment also emits repeated
  `swiotlb buffer is full` warnings under the current fio shape, so it proves
  the coverage hypothesis but is not yet a production-ready guest sizing
  recommendation
- the phase0 fio runner now supports `--fixed-buffer-auto-probe`, which boots a
  short protected probe guest, parses `/proc/pkvm_swiotlb_info`, and derives
  `PKVM_CROSVM_FIXED_BUFFER_REGIONS` automatically for the following fio run
- the host-side validation flow now supports `--memlock`, which launches crosvm
  under `sudo -n prlimit --memlock=... -- ...` so fixed-buffer coverage can be
  tested without permanently changing the whole shell session
- a default-pool high-memlock run is now stored as
  `phase0-fio-20260319T091624Z-fixedbuf-target-data-memlock128m-envkeep`; with
  the guest left at the normal 128 MiB SWIOTLB pool but the crosvm process
  raised to a matching 128 MiB memlock budget, it reaches
  `randread-4k=1806272 KiB/s`, `read-128k=5488286 KiB/s`,
  `hits=4536319 misses=880029 total=5416348 hit_rate_pct=83`
- compared with the protected `uring-only` smoke, the current
  high-memlock/high-coverage fixed-buffer path improves
  `randread-4k` by about `20%` and `read-128k` by about `23%` on this host
- the crosvm uring fixed-buffer path now merges adjacent guest `MemRegion`
  fragments before fixed-buffer lookup, so contiguous multi-descriptor requests
  can use a single `READ_FIXED` / `WRITE_FIXED` instead of immediately falling
  back to `READV` / `WRITEV`
- fixed-buffer miss accounting is now split into
  `segmented_misses`, `guest_range_misses`, and `host_lookup_misses`, so
  follow-up work can distinguish "request not mergeable" from "request outside
  the registered guest range" from "host-side lookup bug"
- a follow-up short protected smoke with the merged-range prototype is now
  stored as `phase0-fio-20260319T094647Z-lookup-breakdown-smoke`; it reaches
  `randread-4k=1798892 KiB/s`, `read-128k=4623192 KiB/s`,
  `hits=4836670 misses=448353 total=5285023 hit_rate_pct=91`,
  `segmented_misses=132061`, `guest_range_misses=316292`,
  `host_lookup_misses=0`
- this confirms two things about the current prototype on this host:
  1. merging contiguous guest segments materially improves fixed-buffer
     coverage (from `83%` to about `91%` in the current short smoke)
  2. the remaining dominant miss reason is not host lookup failure; it is
     guest requests falling outside the currently registered guest range
- the phase0 fio runner now injects fixed-buffer environment variables after
  `sudo` / `prlimit --`, so validation no longer depends on host-local
  `sudoers env_keep` entries for new crosvm tuning knobs
- crosvm fixed-buffer registration now supports
  `PKVM_CROSVM_FIXED_BUFFER_SOURCE=guest-memory`, which derives candidate
  regions from `GuestMemory::regions()` instead of only taking an explicit
  SWIOTLB window
- a first naive `guest-memory` registration attempt failed with
  `io_uring_register(...)=EFAULT` when registering almost the full 2 GiB guest
  RAM as one large region, but smaller explicit probes proved the underlying
  memory is registerable:
  `0x100000:128MiB` and even the low `0x0:640KiB` legacy RAM region both
  register successfully on this host
- based on that result, guest-memory registration now splits large guest RAM
  ranges into 128 MiB fixed-buffer chunks before calling
  `io_uring_register_buffers()`
- a follow-up protected smoke with chunked guest-memory registration is now
  stored as `phase0-fio-20260319T102518Z-guestmem-chunked-smoke`; it registers
  `17` fixed-buffer regions covering `2147090432` bytes and reaches
  `hits=7102061 misses=609479 total=7711540 hit_rate_pct=92`, but it also
  exposes a new dominant miss class:
  `host_lookup_misses=463186`
- the host-side lookup path has therefore been extended with a guest-offset
  fallback: when the runtime host pointer no longer matches the originally
  registered host pointer, crosvm now reconstructs the registered buffer
  address from the stable guest offset and buffer metadata instead of
  immediately falling back to `READV` / `WRITEV`
- a follow-up protected smoke with both chunked guest-memory registration and
  guest-offset lookup is now stored as
  `phase0-fio-20260319T103148Z-guestmem-lookupfix-smoke`; it registers the same
  `17` regions and reaches:
  `hits=6261605 misses=166605 total=6428210 hit_rate_pct=97`,
  `segmented_misses=166532`, `guest_range_misses=73`,
  `host_lookup_misses=0`
- this means the fixed-buffer coverage problem is now largely solved in the
  current crosvm-only prototype: the dominant remaining miss class is again
  true segmentation (`segmented_misses`), not missing registration coverage
  and not host-side lookup failure
- the descriptor-chain read/write path now stops each async submission at the
  first non-contiguous guest-memory gap instead of forcing a whole-request
  fallback, so fixed-buffer misses are no longer dominated by mixed contiguous
  and non-contiguous virtio requests
- a follow-up protected smoke with the segmented-split change is now stored as
  `phase0-fio-20260319T115849Z-guestmem-segsplit-smoke`; it reaches
  `randread-4k=1401244 KiB/s`, `read-128k=4512635 KiB/s`,
  `hits=6485766 misses=93 total=6485859 hit_rate_pct=99`,
  `segmented_misses=0`, `guest_range_misses=93`, `host_lookup_misses=0`
- the phase0 fio runner now also supports `--block-profile` and
  `--fixed-buffer-chunk-size`, so protected benchmark runs can capture the
  crosvm-side async block timing summary and vary guest-memory registration
  chunking without rebuilding crosvm
- a fresh `uring-only` profiled smoke is now stored as
  `phase0-fio-20260319T120441Z-uring-blockprof`; it reaches
  `randread-4k=1406767 KiB/s`, `read-128k=4510243 KiB/s`, and reports
  `backend_read_avg_ns=185389`, `execute_avg_ns=196394`,
  `chain_avg_ns=197025` for the data disk
- a matching fixed-buffer profiled smoke with the segmented-split path is now
  stored as `phase0-fio-20260319T120529Z-guestmem-segsplit-blockprof`; it
  reaches `randread-4k=1238358 KiB/s`, `read-128k=4443706 KiB/s`,
  `hits=3922792 misses=81 total=3922873 hit_rate_pct=99`,
  `backend_read_avg_ns=182320`, `execute_avg_ns=188225`,
  `chain_avg_ns=188871`
- this is an important negative result: once misses are mostly removed, the
  fixed-buffer path does make the crosvm backend slightly cheaper, but that
  backend win does not currently translate into better end-to-end fio
  throughput on this host
- a further profiled smoke with larger 256 MiB guest-memory registration
  chunks is now stored as
  `phase0-fio-20260319T120652Z-guestmem-chunk256m-blockprof`; it registers
  `9` fixed-buffer regions, reaches
  `hits=4072484 misses=0 total=4072484 hit_rate_pct=100`,
  `segmented_misses=0`, `guest_range_misses=0`, `host_lookup_misses=0`, and
  lowers the data-disk crosvm timings further to
  `backend_read_avg_ns=133127`, `execute_avg_ns=138538`,
  `chain_avg_ns=139252`
- however, even that `100%` hit-rate / lower-overhead crosvm operating point
  only reaches `randread-4k=1323264 KiB/s`, `read-128k=4095398 KiB/s`, which
  strengthens the conclusion that the remaining dominant end-to-end bottleneck
  is outside the current crosvm fixed-buffer fast path
- a critical same-binary cross-check has now been rerun with the older
  SWIOTLB-specific operating point:
  `phase0-fio-20260319T121515Z-autoprobe-current`
- that run uses the same current crosvm binary but registers only the
  auto-probed SWIOTLB window
  (`PKVM_CROSVM_FIXED_BUFFER_REGIONS=0x75800000:134217728`) and reaches
  `randread-4k=1742837 KiB/s`, `read-128k=4589750 KiB/s`,
  `hits=4897920 misses=307369 total=5205289 hit_rate_pct=94`,
  `segmented_misses=0`, `guest_range_misses=307369`, `host_lookup_misses=0`
- this establishes that the earlier fixed-buffer win was not just a stale
  binary artifact: the SWIOTLB-specific path still improves `randread-4k`
  materially on the current binary, while the broad `guest-memory` path does
  not
- the source-level explanation is now clear on x86:
  `PKVM_CROSVM_FIXED_BUFFER_SOURCE=guest-memory` currently derives regions from
  `GuestMemory::regions()` and, on x86, `MemoryRegionPurpose` has no
  `StaticSwiotlbRegion` variant enabled; this means the guest-memory source is
  effectively registering ordinary guest RAM, not a tagged SWIOTLB-only pool
- therefore the recent miss-reduction work changed more than just coverage: it
  changed the *population* of requests that take the `READ_FIXED/WRITE_FIXED`
  fast path
- x86 crosvm now also supports same-boot runtime fixed-buffer registration via
  the existing disk control socket: the guest prints a machine-readable
  `PKVM_SWIOTLB_REGION start=... bytes=...` marker, the host runner parses it
  from the same VM boot, and crosvm registers the data-disk SWIOTLB window
  without a separate probe boot
- a first same-boot smoke is now stored as
  `phase0-fio-20260319T134752Z-runtime-reg-nosudo`; it confirms the runtime
  control path works end-to-end on this host and registers the expected
  memlock-capped `8 MiB` subset of the `128 MiB` SWIOTLB pool:
  `randread-4k=923082 KiB/s`,
  `hits=72928 misses=1167048 total=1239976 hit_rate_pct=5`
- the runtime flow also exposed one practical integration detail: the crosvm
  control socket path must stay short enough for `sun_path`, so the runner now
  places it under `/tmp/` instead of the long per-run result directory
- a same-binary cross-check with high memlock and the older two-boot path is
  now also stored as
  `phase0-fio-20260319T140840Z-autoprobe-memlock128m-rerun`; on the same
  current crosvm binary it reaches
  `randread-4k=760881 KiB/s`, `read-128k=3533480 KiB/s`,
  `hits=2291552 misses=309338 total=2600890 hit_rate_pct=88`
- compared with the matching same-binary same-boot runtime run
  (`phase0-fio-20260319T140654Z-runtime-reg-memlock128m-rerun`:
  `randread-4k=724332 KiB/s`, `read-128k=3135520 KiB/s`,
  `hits=2170900 misses=456828 total=2627728 hit_rate_pct=82`), the first
  impression was that runtime registration itself might be regressive
- that conclusion no longer holds after additional paired reruns:
  mixed `randread-4k,read-128k` samples on this host show large run-to-run
  variance even when the binary and runner options are fixed
- in particular, a later profiled pair flipped the ordering:
  `phase0-fio-20260319T141432Z-autoprobe-memlock128m-blockprof`
  reached `randread-4k=710325 KiB/s`, `read-128k=3566723 KiB/s`,
  `hits=2170212 misses=544411 total=2714623 hit_rate_pct=79`,
  while
  `phase0-fio-20260319T141544Z-runtime-reg-memlock128m-blockprof`
  reached `randread-4k=910139 KiB/s`, `read-128k=3253539 KiB/s`,
  `hits=2679105 misses=244601 total=2923706 hit_rate_pct=91`
- single-job paired reruns give a much cleaner picture:
  `randread-4k` is effectively identical between the two paths on the current
  binary
  (`phase0-fio-20260319T141732Z-autoprobe-randread4k-memlock128m-blockprof`:
  `917250 KiB/s`, `hit_rate_pct=93`;
  `phase0-fio-20260319T141825Z-runtime-reg-randread4k-memlock128m-blockprof`:
  `917148 KiB/s`, `hit_rate_pct=94`)
- the remaining measurable difference is concentrated in `read-128k`, where
  same-binary single-job runs are close but not identical:
  `phase0-fio-20260319T141925Z-autoprobe-read128k-memlock128m-blockprof`
  reaches `3516500 KiB/s`, `hit_rate_pct=80`,
  while
  `phase0-fio-20260319T142016Z-runtime-reg-read128k-memlock128m-blockprof`
  reaches `3363317 KiB/s`, `hit_rate_pct=70`
- the current source/data-backed conclusion is therefore narrower than before:
  same-boot runtime registration itself is not showing a meaningful
  `randread-4k` penalty on this host; any remaining gap is smaller, workload
  dependent, and currently most visible on `read-128k`
- the result is that hit-rate became a misleading metric:
  moving from `94%` SWIOTLB-local hits to `99-100%` whole-guest-memory hits
  made fio worse, which implies the additional non-SWIOTLB hits are not
  profitable on this host and can even be regressive
- fio's own latency stats line up with that interpretation:
  compared with the current `uring-only` run
  (`phase0-fio-20260319T120441Z-uring-blockprof`), the SWIOTLB-specific path
  lowers `randread-4k` mean `clat` from about `180018 ns` to `144963 ns`,
  while the whole-guest-memory paths raise it to about `180312-203152 ns`
  instead
- similarly, `randread-4k` mean `slat` stays near `1.7 us` for `uring-only`
  and SWIOTLB-only fixed buffers, but rises to roughly `2.1-3.3 us` for the
  whole-guest-memory fixed-buffer paths
- the current working theory is no longer "fixed buffers stopped helping";
  it is "fixed buffers still help when constrained to the SWIOTLB bounce pool,
  but broad x86 guest-memory registration pulls in requests/buffers that are
  outside that sweet spot and regresses end-to-end latency"

Next:

- keep the current high-coverage path available for experimentation, but stop
  treating fixed-buffer hit-rate alone as the success metric; the latest data
  shows that `99-100%` hit rate is not sufficient for end-to-end fio wins on
  this host
- move the prototype back toward SWIOTLB-specific registration on x86 instead
  of broad guest-RAM registration; the current data does not justify using the
  whole-guest-memory source as the x86 optimization target
- keep same-boot runtime registration as the preferred x86 validation path;
  keep the older two-boot probe as a fallback / debugging tool and as a
  control when checking for runner-induced noise
- rerun longer repeated paired samples with the same binary and explicit runner
  options, but split workloads by job instead of over-weighting the mixed
  `randread-4k,read-128k` summary:
  `uring-only`, `autoprobe SWIOTLB-only`, and `same-boot runtime SWIOTLB-only`
- focus the next comparison round on `read-128k`, because the latest single-job
  data shows `randread-4k` is already essentially matched between autoprobe and
  same-boot runtime registration on this host
- decide whether the next optimization round should move out of crosvm and into
  the remaining host/pKVM/guest wall-time slices that earlier profiling already
  suggested were dominant
- treat further miss-reduction work in crosvm as low priority for now:
  `segmented_misses` and `host_lookup_misses` are already zero, and even the
  current `guest_range_misses` can be driven to zero with 256 MiB registration
  chunks without improving end-to-end throughput
- the runner now supports fio-phase-only measurement by resetting crosvm
  fixed-buffer counters and block-profile state immediately after the guest
  emits `PKVM_FIO_READY` and immediately before fio starts
- that measurement path exposed two practical runner issues that are now fixed:
  crosvm serial output in the control-socket path must be line-buffered
  (`stdbuf -oL -eL`) so the host can see the guest markers before VM exit, and
  the serial log uses `CRLF`, so the host-side ready-marker matcher must accept
  `PKVM_FIO_READY\r`
- the corrected fio-phase-only autoprobe run is now stored as
  `phase0-fio-20260319T150458Z-autoprobe-read128k-resetstats-final`; it reaches
  `read-128k=1331153 KiB/s`,
  `hits=114155 misses=21061 total=135216 hit_rate_pct=84`,
  `backend_read_avg_ns=1352647`, `execute_avg_ns=1652708`
- the corrected fio-phase-only same-boot runtime run is now stored as
  `phase0-fio-20260319T150606Z-runtime-read128k-resetstats-final`; it reaches
  `read-128k=1314036 KiB/s`,
  `hits=92177 misses=21794 total=113971 hit_rate_pct=80`,
  `backend_read_avg_ns=1436603`, `execute_avg_ns=1738959`
- this narrows the earlier autoprobe-vs-runtime concern substantially:
  once boot / mkfs / mount traffic is excluded, the runtime path is only about
  `1.3%` below autoprobe on `read-128k` (`1314036` vs `1331153 KiB/s`), so the
  previously observed larger gap was mostly measurement contamination rather
  than a fundamental runtime-registration penalty
- a matching corrected fio-phase-only `uring-only` control is now stored as
  `phase0-fio-20260319T150750Z-uring-only-read128k-resetstats-final`; it
  reaches `read-128k=1512288 KiB/s` with
  `backend_read_avg_ns=921204`, `execute_avg_ns=1257553`
- the new corrected comparison is therefore more negative for this workload
  than the earlier lifetime-aggregated summaries suggested:
  on this short ext4 `read-128k` fio phase, both SWIOTLB-only fixed-buffer
  paths are currently slower than `uring-only` on the same host and binary
- the current working interpretation is that the old apparent `read-128k`
  gain included a meaningful amount of pre-fio traffic where SWIOTLB-scoped
  fixed buffers were beneficial, while the fio phase itself still does not
  show an end-to-end win on this host
- the immediate x86 feasibility conclusion remains unchanged:
  SWIOTLB-scoped registration and same-boot runtime registration both work
  end-to-end and are practical prototype paths; the open problem is no longer
  control-plane feasibility, but turning that mechanism into a net fio win on
  the target workload
- because the `reset-stats` flow changed the measurement window, the old
  non-`reset-stats` single-job runner path has now been rechecked directly with
  the same option set as the earlier positive runs:
  `--fio-runtime 10 --fio-ramp-time 2 --async-executor uring
  --block-async-executor uring --block-profile --param nokaslr`
  plus, for fixed-buffer runs,
  `--fixed-buffer-auto-probe --fixed-buffer-target data --memlock 134217728
  --uring-debug` or
  `--fixed-buffer-runtime-register --fixed-buffer-target data
  --memlock 134217728 --uring-debug`
- first recheck batch on `2026-03-19`:
  `randread-4k`
  `phase0-fio-20260319T152509Z-recheck-uring-only-randread4k=638794 KiB/s`
  `phase0-fio-20260319T152615Z-recheck-autoprobe-randread4k=587617 KiB/s`
  `phase0-fio-20260319T152842Z-recheck-runtime-randread4k=542684 KiB/s`
  with autoprobe fixed-buffer
  `hits=1474255 misses=156308 total=1630563 hit_rate_pct=90`
  and runtime fixed-buffer
  `hits=1362047 misses=98679 total=1460726 hit_rate_pct=93`
- the same first recheck batch on `read-128k` produced the opposite ordering:
  `phase0-fio-20260319T152947Z-recheck-uring-only-read128k=1476389 KiB/s`
  `phase0-fio-20260319T153028Z-recheck-autoprobe-read128k=1786472 KiB/s`
  `phase0-fio-20260319T153120Z-recheck-runtime-read128k=1231267 KiB/s`
  with autoprobe fixed-buffer
  `hits=176424 misses=15883 total=192307 hit_rate_pct=91`
  and runtime fixed-buffer
  `hits=98670 misses=26274 total=124944 hit_rate_pct=78`
- to reduce simple run-order concerns, a second old-style paired batch was
  then run with autoprobe before `uring-only`
- second paired batch on `randread-4k`:
  `phase0-fio-20260319T153234Z-recheck2-autoprobe-randread4k=639841 KiB/s`
  `phase0-fio-20260319T153343Z-recheck2-uring-only-randread4k=595623 KiB/s`
  with fixed-buffer
  `hits=1604808 misses=115641 total=1720449 hit_rate_pct=93`
- second paired batch on `read-128k`:
  `phase0-fio-20260319T153430Z-recheck2-autoprobe-read128k=1175742 KiB/s`
  `phase0-fio-20260319T153512Z-recheck2-uring-only-read128k=1493934 KiB/s`
  with fixed-buffer
  `hits=105711 misses=21812 total=127523 hit_rate_pct=82`
- this reliability recheck changes the practical conclusion:
  the old SWIOTLB-scoped fixed-buffer path is still technically valid and can
  register / submit correctly, but its end-to-end fio benefit is not currently
  stable across repeated batches on this host
- more concretely:
  `runtime-register` is consistently behind and should not be treated as the
  main validation path right now
  `autoprobe` still shows historical wins and can beat `uring-only` in some
  batches, but it also loses in other same-config batches for both
  `randread-4k` and `read-128k`
  fixed-buffer hit rate in the `82-93%` range is therefore not sufficient to
  predict a throughput win on the current host
- the current safe statement is now:
  1. historical data demonstrates that SWIOTLB-scoped fixed buffers *can*
     improve fio on this project
  2. current repeated validation does *not* yet show that the same path
     reliably improves fio on every batch in the present environment
  3. any further optimization work should therefore be judged against fresh
     paired reruns, not against the older one-off positive runs alone
- code/config inspection now explains a large part of that instability in the
  benchmark harness itself:
  `scripts/pkvm_phase0_prepare_disk.sh` reformats the data disk on every boot,
  and `scripts/pkvm_phase0_run_fio.sh` then runs the read workloads against a
  fresh filesystem where `fio.dat` does not exist yet
- the data-disk block profiles confirm that even nominal read workloads include
  about `4299649024` bytes of writes per run while fio creates/populates
  `fio.dat` on the new filesystem; examples include
  `phase0-fio-20260319T142946Z-uring-only-read128k-blockprof`,
  `phase0-fio-20260319T141925Z-autoprobe-read128k-memlock128m-blockprof`,
  `phase0-fio-20260319T152947Z-recheck-uring-only-read128k`, and
  `phase0-fio-20260319T153028Z-recheck-autoprobe-read128k`
- this means the older "read" and "randread" measurements were not pure read
  phases: they mixed guest ext4 allocation/journaling plus a 4 GiB file-create
  write burst into the measured fio run, which can easily mask or invert the
  fixed-buffer effect
- a second harness issue was also identified in
  `scripts/pkvm-phase0/fio/randread-4k.fio`: it used
  `norandommap=1` with `randrepeat=0`, so each run exercised a different
  random access sequence
- the runner has now been hardened accordingly:
  `randread-4k.fio` and `randwrite-4k.fio` now use a fixed random seed
  (`randrepeat=1`, `randseed=1`)
  and `scripts/run_pkvm_phase0_fio.sh` now supports `--prepare-read-files`,
  which asks the guest to pre-create the target read file before fio begins
- the intended next validation mode is therefore:
  use `--prepare-read-files` for `read-128k` and `randread-4k`, and prefer
  combining it with `--reset-stats-at-fio-start` when the crosvm-side
  fixed-buffer/block-profile counters must also exclude file preparation
- the harness has now also grown two cache-control aids in
  `scripts/run_pkvm_phase0_fio.sh`:
  `--data-block-direct` adds `direct=true` to the fio data disk so the host
  data path bypasses page cache
  `--drop-host-caches` issues `sync; echo 3 > /proc/sys/vm/drop_caches` before
  launch when sudo policy allows it
- this matters because the current default crosvm block arguments do **not**
  set `direct=true`, so older "end-to-end" fio batches were still subject to
  host page-cache state even after fixing guest-side file preparation
- first controlled `randread-4k` reruns with `--data-block-direct` on
  2026-03-19 showed:
  `phase0-fio-20260319T160539Z-odirect1-uring-only-randread4k=289975 KiB/s`
  `phase0-fio-20260319T160642Z-odirect1-autoprobe-randread4k=269663 KiB/s`
  `phase0-fio-20260319T160749Z-odirect2-autoprobe-randread4k=273467 KiB/s`
  `phase0-fio-20260319T160828Z-odirect2-uring-only-randread4k=243455 KiB/s`
- these controlled runs change the interpretation again:
  the very large earlier swings were indeed strongly coupled to host cache
  state, but once the data path bypasses host page cache the fixed-buffer path
  no longer shows a clean repeatable throughput win
  `autoprobe` throughput stayed near `270 MiB/s` across both O_DIRECT runs,
  while `uring-only` still drifted between about `243-290 MiB/s`; therefore the
  remaining variance is smaller than the old buffered-path artifact, but still
  too large to claim a reliable end-to-end speedup today
- practical consequence:
  old positive buffered-path batches should now be treated as suggestive only
  until they are revalidated either with host cache explicitly controlled or on
  a configuration where host page cache is intentionally part of the target
  deployment model

## Validation Constraints

- The host is now back on a pKVM-capable kernel, so protected-guest validation
  is available again.
- Current runtime validation now includes short end-to-end protected-guest
  `fio` smoke runs for baseline, uring-only, and uring+fixed-buffer. Longer
  steady-state runs and repeated samples still need to be rerun on the current
  code before drawing final conclusions.
- `io_uring` runtime tests inside the podman dev container currently fail with
  `Setup(38)` (`ENOSYS`) during ring creation, so container runs are suitable
  for build validation but not for proving runtime `io_uring` behavior.
- A direct host-side `cargo test` still stops without additional system
  packages, and host-native crosvm checking is currently blocked later in
  `minijail-sys` bindgen by a missing `libclang.so`; authoritative crosvm
  builds still need the podman dev container on this machine.
- The earlier conclusion that the current pKVM host kernel could not initialize
  crosvm's uring executor was incorrect. That failure was reproduced only with a
  stale `out/tools/crosvm-fixedbuf-proto-min` artifact
  (`sha256=d15d90f5bed1cb9e98f84383788c854529f30b2abd6b7ef702012de1e92247bd`).
- A freshly rebuilt minimal binary from `out/crosvm-src/crosvm-fixedbuf-proto-min`
  (`sha256=5ee77e4c63e9274325700e7edd6bb86aae0812538f406ac9268179f8b41bdc37`)
  succeeds through uring initialization on the same host, both in the narrow
  `device --async-executor uring block ...` path and in the full protected
  `run --async-executor uring ...` path.
- Current runtime blocker is no longer host `io_uring` setup. The latest full
  protected `run --async-executor uring ...` attempt reaches guest kernel boot,
  emits a non-fatal guest-side warning
  (`kvm: enabling virtualization on CPU0 failed`), then continues to userspace
  and completes the probe.
- The next practical runtime constraints are:
  1. fixed-buffer registration size is bounded by host `RLIMIT_MEMLOCK`
  2. a static region specification is only reliable when the guest SWIOTLB base
     is stable across boots
  3. with `PKVM_CROSVM_FIXED_BUFFER_TARGET=data`, the earlier cross-disk
     memlock contention is removed, so the remaining dominant limiter on this
     host is fixed-buffer coverage, not multi-disk registration interference
  4. with the default 128 MiB guest SWIOTLB pool and an 8 MiB host memlock
     budget, the measured fixed-buffer hit rate settles near the expected
     coverage ceiling (`5%` observed vs. `6.25%` ideal)
  5. shrinking the guest SWIOTLB pool to 8 MiB raises fixed-buffer hit rate to
     `86%` and improves fio throughput substantially, but triggers repeated
     guest-side `swiotlb buffer is full` warnings under the current workload
  6. raising the crosvm process memlock to match the default 128 MiB SWIOTLB
     pool also raises hit rate sharply (`83%`) without shrinking the guest pool,
     which confirms host memlock was the dominant limiter on the default setup
  7. after adding contiguous-range merging in crosvm, the same default-pool +
     high-memlock operating point now reaches about `91%` hit rate in a short
     smoke, so part of the earlier residual miss rate was caused by
     multi-descriptor requests that were contiguous in guest memory but not yet
     merged for fixed-buffer lookup
  8. the latest miss breakdown shows `host_lookup_misses=0`; the remaining miss
     bulk is `guest_range_misses`, which implies the residual misses are now
     dominated by requests outside the registered guest range, not by an
     incorrect host-side fixed-buffer mapping
  9. `--drop-host-caches` currently depends on host sudo policy; on this
     machine the scripted `sudo -n sh -c 'sync; echo 3 > /proc/sys/vm/drop_caches'`
     still requests a password, so the preferred no-interaction fallback for
     controlled reruns is `--data-block-direct`

## Host io_uring Status

Status as of 2026-03-19 on the currently booted pKVM host:

- plain host-side `io_uring_setup + mmap` probe succeeds
- Rust `URingContext::new()` probe succeeds
- Rust `Executor::set_default_executor_kind(uring)` probe succeeds
- rebuilt crosvm `device --async-executor uring ...` succeeds through uring
  setup
- rebuilt crosvm `run --async-executor uring ...` succeeds through uring setup

Conclusion:

- current evidence does not support "pKVM host breaks io_uring"
- the earlier `EINVAL` was caused by a stale or mismatched crosvm artifact, not
  by the host kernel alone
- future uring validation must use freshly rebuilt binaries, not previously
  copied artifacts in `out/tools/` without hash/provenance checks
- the current prototype path is end-to-end functional on this host once
  register-op allowlisting and memlock-aware registration fallback are in place

## Operational Patterns

Build / artifact handling:

- treat `out/crosvm-src/` as the source of truth for crosvm rebuilds
- build crosvm through the dev container because host-native full builds still
  hit missing system headers on this machine
- if `tools/dev_container` appears to hang without output, prefer talking to
  the already-started podman container directly via `podman exec
  crosvm_dev_<user>_<hash> ...`; this avoids opaque wrapper behavior and gives
  direct cargo output
- on this machine, the stable crosvm build pattern is:
  1. ensure the dev container exists
  2. run `podman exec <container> cargo fmt --all`
  3. run `podman exec <container> cargo build --release --no-default-features`
  4. copy `/scratch/cargo_target/release/crosvm` out of the container
- copy release artifacts from `/scratch/cargo_target/...`, not from a package
  local `target/` path
- after a successful rebuild, sync the validated binary into `out/tools/` and
  record its hash if it will be reused later
- host-native `cargo check` is still useful for quick feedback, but on this
  machine it should not be treated as authoritative for crosvm because it
  still stops at `minijail-sys` bindgen when `libclang.so` is unavailable

Runtime validation:

- do not trust sandbox-only runtime results for `io_uring`, podman, or full VM
  launch
- use escalated host execution for podman-based crosvm builds, host-side uring
  probes, and protected-VM launch
- invoke repo-local helper scripts as `bash scripts/<name>.sh ...`; in this
  environment direct execution of the same file path may still fail even when
  the executable bit is set
- for guest/rootfs command validation, prefer baking helper scripts into a
  fresh per-run rootfs image and collecting outputs back through `debugfs`
  rather than trying to interactively log into the guest; the current phase0
  flow already follows that pattern
- when a guest-side validation only needs structured metadata, print a single
  machine-readable marker to the serial console and parse it from the host
  runner; the current same-boot SWIOTLB handoff uses
  `PKVM_SWIOTLB_REGION start=... bytes=...`
- triage uring failures in three steps: direct probe, minimal crosvm
  `device --async-executor uring ...`, then full `run --async-executor uring`
- when fixed-buffer registration fails, distinguish `EPERM` from `ENOMEM`
  because they point to different problems:
  `EPERM` implied missing register-op allowlisting, while `ENOMEM` reflected the
  host memlock budget
- once `PKVM_CROSVM_FIXED_BUFFER_TARGET=data` is available, prefer it over
  registering both root and data disks during fio validation, otherwise rootfs
  boot traffic can consume the whole memlock budget before the benchmark disk
  starts
- when fixed-buffer gains look too small, compare the registered byte count
  against the guest SWIOTLB pool size before chasing other causes; on this host
  `8 MiB / 128 MiB` predicted the observed `~5%` hit rate closely
- once the memlock ceiling is raised enough to cover the whole SWIOTLB pool,
  the next useful question is no longer "did registration size cap us?" but
  "what fraction of requests still land outside the registered guest range?";
  the current miss counters now answer that directly
- `swiotlb=<slots>` is a practical short-term knob for coverage experiments in
  the protected guest because specifying it disables the CoCo auto-growth path
  that otherwise expands the pool to roughly 6% of guest memory
- `scripts/run_pkvm_phase0_fio.sh` now supports `--fixed-buffer-auto-probe`
  and `--memlock`, which is the current easiest way to exercise the
  high-coverage path on this machine
- the same runner now also supports `--fixed-buffer-runtime-register`, which is
  the current cleanest x86 path to avoid a separate probe boot
- when runtime registration uses the crosvm control socket, keep the socket
  path short (the current runner uses `/tmp/<run-id>.sock`) or crosvm fails
  with `Input path size should be less than the length of sun_path`
- when crosvm is launched under `sudo -n prlimit`, rely on the runner's current
  `sudo -n prlimit -- env ... crosvm ...` form; fixed-buffer environment
  variables no longer depend on a host-local `sudoers env_keep` policy
- on this machine, same-boot runtime registration works without sudo, but
  runtime validation with `--memlock` still depends on passwordless
  `sudo -n prlimit`; otherwise the runner fails before guest boot with
  `sudo: a password is required`
- if `/dev/kvm` is not writable, prefer `--sudo auto` so the runner can decide
  whether crosvm itself needs privilege elevation; when sudo is required in
  automation, use `sudo -n`, not plain `sudo`, so failures are immediate and
  non-interactive
- when using `init=/usr/local/bin/pkvm-phase0-init.sh`, do not forward init
  argv into the fio helper because kernel parameters such as `nokaslr` may show
  up there and break shell option parsing; the fio helper should read
  `/proc/cmdline` directly instead

Privilege setup that would reduce friction:

- passwordless `sudo -n prlimit --memlock=... -- <crosvm ...>` so high-coverage
  runtime fixed-buffer validation can run non-interactively
- passwordless `sudo -n` for crosvm launch if `/dev/kvm` access is not directly
  available to the current user
- host-side `libclang` and related clang development libraries so local
  `cargo check` / `cargo build` no longer stop in `minijail-sys` bindgen while
  looking for `libclang.so`
- working podman access outside the sandbox; once that is available, direct
  `podman exec` is the most reliable build/debug path on this machine

Known good commands:

- probe: `./out/crosvm-src/uring-rs-probe-bin`
- minimal crosvm uring path:
  `timeout 5s out/crosvm-src/crosvm-fixedbuf-proto-min device --async-executor uring block --socket-path /tmp/pkvm-crosvm-test.sock --file /etc/hosts:read-only`
- full protected uring path:
  `timeout 90s env PKVM_URING_DEBUG=1 out/crosvm-src/crosvm-fixedbuf-proto-min run --async-executor uring --disable-sandbox --no-usb --unmap-guest-memory-on-fork --mem 2048 --cpus 2 --serial type=stdout,hardware=serial,num=1 --protected-vm-without-firmware --block <rootfs.img>,root=true,ro=false,async-executor=uring --params console=ttyS0 --params earlyprintk=serial --params root=/dev/vda --params rw --params init=/usr/local/bin/pkvm-swiotlb-probe-init.sh <bzImage>`
- current repeatable fixed-buffer validation path on this host:
  `timeout 240s ./scripts/run_pkvm_swiotlb_probe.sh --sudo auto --crosvm <crosvm-fixedbuf-proto-min> --async-executor uring --block-async-executor uring --fixed-buffer-regions 0x75800000:0x8000000 --param nokaslr`
- current repeatable short fio smoke path on this host:
  `bash scripts/run_pkvm_phase0_fio.sh --sudo auto --jobs randread-4k,read-128k --fio-runtime 10 --fio-ramp-time 2 --async-executor uring --block-async-executor uring --fixed-buffer-regions 0x75800000:0x8000000 --uring-debug --param nokaslr`
- current repeatable auto-probed high-memlock fio path on this host:
  `bash scripts/run_pkvm_phase0_fio.sh --sudo auto --jobs randread-4k,read-128k --fio-runtime 10 --fio-ramp-time 2 --async-executor uring --block-async-executor uring --fixed-buffer-auto-probe --fixed-buffer-target data --memlock 134217728 --uring-debug --param nokaslr`
- current repeatable same-boot runtime-registration smoke path on this host:
  `bash scripts/run_pkvm_phase0_fio.sh --sudo never --jobs randread-4k --fio-runtime 5 --fio-ramp-time 1 --async-executor uring --block-async-executor uring --fixed-buffer-runtime-register --fixed-buffer-target data --uring-debug --param nokaslr`
- current paired single-job comparison paths on this host:
  `bash scripts/run_pkvm_phase0_fio.sh --sudo auto --jobs randread-4k --fio-runtime 10 --fio-ramp-time 2 --async-executor uring --block-async-executor uring --fixed-buffer-auto-probe --fixed-buffer-target data --memlock 134217728 --uring-debug --block-profile --param nokaslr`
  and
  `bash scripts/run_pkvm_phase0_fio.sh --sudo auto --jobs randread-4k --fio-runtime 10 --fio-ramp-time 2 --async-executor uring --block-async-executor uring --fixed-buffer-runtime-register --fixed-buffer-target data --memlock 134217728 --uring-debug --block-profile --param nokaslr`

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

Current reset point:

- the optimization target on x86 is now explicitly narrowed back to the guest
  SWIOTLB bounce pool
- "register as much guest RAM as possible" is considered a completed but
  rejected experiment, not an active direction
- future work should optimize "which requests take the fixed-buffer path", not
  just "how many requests can be counted as hits"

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

Status:

- completed
- protected-guest `baseline`, `uring-only`, and multiple fixed-buffer fio
  runners are repeatable on the current host
- crosvm rebuild / artifact handling / host-side uring validation is stable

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

Current state:

- low-level registration helpers compile into a release crosvm binary
- `cros_async` now exposes explicit fixed-buffer registration and a narrow
  single-region `READ_FIXED` / `WRITE_FIXED` fast path with automatic fallback
- virtio-blk now invokes that registration path from `BlockAsync::start_queue()`
  through the worker thread, which keeps registration on the executor thread
  that owns the uring source
- the current prototype expects pre-known regions through
  `PKVM_CROSVM_FIXED_BUFFER_REGIONS`; no guest hypercall or host-kernel control
  plane has been added yet
- crate-level compile validation passes via `cargo check -p cros_async`
- full runtime validation of the new `io_uring` helpers still needs either a
  host test binary with the right system libraries or integration through the
  existing crosvm runtime path

Validated conclusions:

- completed and validated
- `READ_FIXED` / `WRITE_FIXED` plumbing works end-to-end on the current pKVM
  host
- fixed-buffer registration must remain memlock-aware
- `segmented_misses` and `host_lookup_misses` have already been driven to zero
  in the current prototype, so they are no longer the main limiter
- broad x86 `guest-memory` registration is not a good optimization target even
  though it improves hit-rate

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

Current state:

- guest metadata export is validated in a protected VM
- latest probe result is stored under
  `out/results/swiotlb-probe/20260318T143841Z/`

Validated conclusions:

- completed for the current prototype needs
- auto-probing the guest SWIOTLB pool is sufficient to recover a stable
  bounce-pool window on this host for benchmarking
- the current SWIOTLB-specific path is still the only fixed-buffer mode that
  shows a robust `randread-4k` win on the current binary
- a richer whole-guest-memory metadata path is not justified by current
  results

### Phase 3: Fast-Path Wiring

Objectives:

- detect when a virtio-blk data payload fully falls within registered bounce
  buffers
- submit fixed-buffer I/O for those requests
- fall back for multi-segment or unsupported layouts

Notes:

- this phase should start with the simplest high-confidence hit case
- multi-SG expansion is deferred until the narrow path is validated
- the current narrow hit case is a single-segment virtio-blk data request whose
  host virtual address lies fully inside a pre-registered SWIOTLB-backed region

Status:

- partially completed, then over-extended, now reset
- the narrow SWIOTLB-backed fast path works and remains the reference design
- the later whole-guest-memory expansion improved hit-rate but worsened
  end-to-end latency, so that branch should not be treated as forward progress
- the next implementation goal is to keep the fast path SWIOTLB-scoped while
  increasing profitable coverage inside that scope

### Phase 4: Measurement and Decision

Objectives:

- measure fixed-buffer hit rate
- compare backend and end-to-end deltas against the clean baseline
- decide whether the path is worth expanding

Required outputs:

- hit-rate statistics
- backend timing deltas
- end-to-end `fio` comparison

Current interpretation:

- completed for short smoke runs, still open for longer runs
- hit-rate alone is not a sufficient success metric
- on this host, the meaningful success signal is improved fio latency /
  throughput at the same binary and same benchmark settings
- the current evidence supports "SWIOTLB-scoped fixed buffers help" and
  rejects "whole-guest-memory fixed buffers help"

## Follow-On Targets

If the narrow prototype demonstrates useful gains, the next targets are:

- keep registration scoped to the guest SWIOTLB bounce pool on x86
- replace benchmark-only auto-probe dependence with a cleaner guest-to-VMM
  metadata path for the SWIOTLB pool
- increase profitable fixed-buffer coverage inside the bounce pool:
  larger share of SWIOTLB-backed requests, better handling of bounce-pool
  request shapes, and less avoidable fallback inside that pool
- measure whether root-disk traffic, queue topology, or mixed benchmark order
  is diluting the visible gain on end-to-end fio
- only revisit broader control-plane or host-kernel changes if SWIOTLB-scoped
  fixed buffers still leave significant identifiable savings unrealized

## Host / Guest / crosvm Change Budget

### Guest kernel

Expected first-pass scope:

- medium
- export or define stable bounce-pool metadata
- avoid broad changes to the virtio data path in the first prototype

Revised next scope:

- medium
- formalize a stable x86 SWIOTLB metadata interface instead of relying only on
  benchmark-time probing
- keep the new same-boot runtime registration flow as the immediate bridge
  solution; only add a richer guest-to-VMM control plane if this lighter-weight
  path proves insufficient
- keep data-path changes narrowly focused on bounce-pool visibility and
  lifetime, not arbitrary guest-buffer registration

### Host kernel

Expected first-pass scope:

- minimal or zero if crosvm can infer enough from existing memory layout
- add control-plane changes only if clean userspace plumbing is impossible

Revised next scope:

- still minimal by default
- only add host-kernel support if userspace cannot obtain or validate the
  bounce-pool mapping cleanly enough for production use

### crosvm

Expected first-pass scope:

- largest portion of the work
- owns registration mechanics, fixed-buffer submission, and fallback handling

Revised next scope:

- still the largest portion of the work
- remove or de-emphasize the x86 whole-guest-memory registration path from the
  active optimization flow
- keep SWIOTLB-scoped registration, profitable fast-path selection, and
  measurement plumbing as the main implementation focus

## Development Rules

- use clean kernels for all optimization validation
- keep profiling kernels only for diagnosis and historical comparison
- do not commit `out/` artifacts
- keep fallback paths intact until fixed-buffer behavior is fully validated
