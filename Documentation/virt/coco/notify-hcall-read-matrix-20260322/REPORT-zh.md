# pKVM virtio notify-hcall 读路径矩阵测试报告

## 1. 目的

本轮测试的目标是重新评估当前 `virtio-pci notify-hcall` 原型在读路径上的端到端收益，并把“链路是否真实生效”和“收益主要出现在哪类 workload”同时固定下来。

本轮测试是在当前 `dev-cvm-io-accel1` 工作树上进行，包含如下最新实现状态：

1. guest 侧 `virtio_pci_modern` 已经切到 pKVM 专用 notify 回调，避免每次 doorbell 都走一次 `pkvm_is_protected_guest()` 判定。
2. host 侧 `notify-hcall` 统计默认关闭，仅在验证 run 中显式打开，避免调试计数污染正式性能数据。
3. host 侧 `PKVM_GHC_VIRTIO_NOTIFY` 已经加入 per-vCPU cookie cache，复用 `kvm_io_bus_write_cookie()`，减少重复 bus 查找。

## 2. 当前三条测试链路

### 2.1 oldguest

使用旧 guest kernel [bzImage](/home/florence/Project/pKVM-IA/out/guest-pkvm/arch/x86/boot/bzImage)。

链路如下：

1. guest `virtio_pci_modern` 对 doorbell 做普通 MMIO `iowrite16/32`。
2. pKVM guest 触发 `#VE`，读取 VE 信息并走 `PKVM_GHC_IOWRITE`。
3. host KVM 复用 `kvm_sev_es_mmio_write()` / `KVM_MMIO_BUS` 路径分发到 ioeventfd。

这条链路不使用 `PKVM_GHC_VIRTIO_NOTIFY`。

### 2.2 notify-baseline

使用新 guest kernel [bzImage](/home/florence/Project/pKVM-IA/out/notify-build/arch/x86/boot/bzImage)，host 上 `set_fast_mmio_notify=0`。

链路如下：

1. guest `virtio_pci_modern` 直接发 `PKVM_GHC_VIRTIO_NOTIFY`。
2. host KVM 直接处理 `PKVM_GHC_VIRTIO_NOTIFY`。
3. host 不走 `KVM_FAST_MMIO_BUS`，但会走 `kvm_io_bus_write_cookie(..., KVM_MMIO_BUS, ...)`，即当前 baseline 已经包含 host 侧 MMIO bus cookie cache。
4. 若 doorbell 能在内核里命中 ioeventfd，则不再退回 userspace。

因此，本报告里的 `notify-baseline` 不是“只有 guest notify-hcall”，而是“guest notify-hcall + host MMIO bus cookie cache，fast bus 关闭”。

### 2.3 notify-fast

同样使用新 guest kernel，但 host 上 `set_fast_mmio_notify=1`。

链路如下：

1. guest 侧仍然发 `PKVM_GHC_VIRTIO_NOTIFY`。
2. host 先尝试 `kvm_io_bus_write_cookie(..., KVM_FAST_MMIO_BUS, ...)`。
3. 若 fast bus 未命中，再回退到 `kvm_io_bus_write_cookie(..., KVM_MMIO_BUS, ...)`。
4. 若都未命中，再退回 `kvm_sev_es_mmio_write()`。

因此，`notify-fast` 相对于 `notify-baseline` 的增量，主要是在 host 上把 notify 分发从 `KVM_MMIO_BUS` 切到 `KVM_FAST_MMIO_BUS`，并同样带 cookie cache。

## 3. 测试环境

### 3.1 host

1. host kernel: `6.12.0-notify-hcall-20260322`
2. host build string: `#13 SMP PREEMPT_DYNAMIC Sun Mar 22 19:43:19 CST 2026`
3. crosvm binary: [crosvm-fixedbuf-proto-min](/home/florence/Project/pKVM-IA/out/tools/crosvm-fixedbuf-proto-min)

### 3.2 guest

1. old guest: `6.12.0+ #6 SMP PREEMPT_DYNAMIC Wed Mar 18 22:37:26 CST 2026`
2. new guest: `6.12.0+ #1 SMP PREEMPT_DYNAMIC Sun Mar 22 17:17:58 CST 2026`

### 3.3 VM 与 fio 参数

正式矩阵的公共配置如下：

1. guest memory: `4096 MiB`
2. vCPU: `4`
3. 模式: `--protected-vm-without-firmware`
4. workload 文件: `read-4k,read-16k,read-32k,read-128k,randread-4k`
5. fio: `io_uring + direct=1 + time_based=1`
6. 正式 run: `runtime=30s`，`ramp_time=5s`
7. 统计验证 run: `runtime=15s`，`ramp_time=3s`
8. `pkvm_fio_prepare_read_files=1`
9. `drop_host_caches=1`
10. 正式 run 中显式关闭 host 统计；统计验证 run 中才打开 `set_fast_mmio_notify_stats`

代表性命令文件：

1. oldguest: [command.txt](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-matrix-20260322/oldguest-r1/command.txt)
2. notify-baseline: [command.txt](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-matrix-20260322/notify-baseline-r1/command.txt)
3. notify-fast: [command.txt](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-matrix-20260322/notify-fast-r1/command.txt)

## 4. 正式矩阵结果

正式矩阵每组跑两轮。下表为五个 workload 的两轮原始值和中位数，单位为 `MiB/s`。

| Workload | oldguest r1/r2 (MiB/s) | oldguest median | notify-baseline r1/r2 (MiB/s) | baseline median | baseline vs old | notify-fast r1/r2 (MiB/s) | fast median | fast vs old | fast vs baseline |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| read-4k | 231.1 / 230.2 | 230.6 | 242.6 / 247.4 | 245.0 | 6.23% | 243.4 / 242.4 | 242.9 | 5.32% | -0.85% |
| read-16k | 740.4 / 777.7 | 759.1 | 796.1 / 813.7 | 804.9 | 6.04% | 768.0 / 779.3 | 773.7 | 1.92% | -3.88% |
| read-32k | 1199.3 / 1181.9 | 1190.6 | 1361.0 / 1352.2 | 1356.6 | 13.95% | 1234.1 / 1311.6 | 1272.8 | 6.91% | -6.17% |
| read-128k | 4566.3 / 4607.4 | 4586.9 | 4320.3 / 4404.8 | 4362.6 | -4.89% | 4290.3 / 4753.0 | 4521.6 | -1.42% | 3.65% |
| randread-4k | 1511.1 / 1522.4 | 1516.8 | 1337.1 / 1626.9 | 1482.0 | -2.29% | 1608.5 / 1583.5 | 1596.0 | 5.23% | 7.70% |

对应的中位数 IOPS 如下：

| Workload | oldguest median IOPS | notify-baseline median IOPS | notify-fast median IOPS |
| --- | ---: | ---: | ---: |
| read-4k | 59042.0 | 62719.2 | 62184.0 |
| read-16k | 48579.7 | 51512.7 | 49513.7 |
| read-32k | 38098.4 | 43411.8 | 40731.1 |
| read-128k | 36692.8 | 34898.5 | 36170.9 |
| randread-4k | 388287.6 | 379377.4 | 408581.9 |

正式结果文件：

1. oldguest-r1: [summary.tsv](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-matrix-20260322/oldguest-r1/summary.tsv)
2. oldguest-r2: [summary.tsv](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-matrix-20260322/oldguest-r2/summary.tsv)
3. notify-baseline-r1: [summary.tsv](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-matrix-20260322/notify-baseline-r1/summary.tsv)
4. notify-baseline-r2: [summary.tsv](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-matrix-20260322/notify-baseline-r2/summary.tsv)
5. notify-fast-r1: [summary.tsv](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-matrix-20260322/notify-fast-r1/summary.tsv)
6. notify-fast-r2: [summary.tsv](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-matrix-20260322/notify-fast-r2/summary.tsv)

## 5. 路径生效验证

为避免正式 run 被统计开销污染，host 统计只在单独的验证 run 中开启。验证结果如下。

### 5.1 oldguest-stats

文件： [host-fast-mmio-notify.txt](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-matrix-20260322/oldguest-stats/host-fast-mmio-notify.txt)

关键结果：

1. `notify_hcall_total = 0`
2. `iowrite_total = 3353225`
3. `iowrite_kernel = 3352939`
4. `iowrite_userspace = 286`

说明 old guest 的 doorbell 仍然主要经由旧 `IOWRITE` 路径，几乎全部在内核态完成，仅极少量 userspace exit。

### 5.2 notify-baseline-stats

文件： [host-fast-mmio-notify.txt](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-matrix-20260322/notify-baseline-stats/host-fast-mmio-notify.txt)

关键结果：

1. `enabled = 0`
2. `notify_hcall_total = 3467409`
3. `notify_hcall_fast = 0`
4. `notify_hcall_fallback = 3467409`
5. `notify_hcall_kernel = 3467409`
6. `notify_hcall_userspace = 0`

说明新 guest 的 notify 路径确实已经全部切到 `PKVM_GHC_VIRTIO_NOTIFY`，并且在 fast bus 关闭时仍然完全停留在内核态，没有退回 userspace。

### 5.3 notify-fast-stats

文件： [host-fast-mmio-notify.txt](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-matrix-20260322/notify-fast-stats/host-fast-mmio-notify.txt)

关键结果：

1. `enabled = 1`
2. `notify_hcall_total = 3754094`
3. `notify_hcall_fast = 3754094`
4. `notify_hcall_fallback = 0`
5. `notify_hcall_kernel = 3754094`
6. `notify_hcall_userspace = 0`

说明在 `set_fast_mmio_notify=1` 时，本轮验证 run 中 `notify-hcall` 已经 100% 命中 `KVM_FAST_MMIO_BUS`，且全部在内核态完成。

## 6. 结果解读

### 6.1 当前最可靠的收益点

从正式矩阵看，当前最稳定的收益出现在“小块顺序读”而不是“大块顺序读”：

1. `read-4k`: `notify-baseline` 相对 `oldguest` 提升 `6.23%`
2. `read-16k`: `notify-baseline` 相对 `oldguest` 提升 `6.04%`
3. `read-32k`: `notify-baseline` 相对 `oldguest` 提升 `13.95%`

这与当前方案的性质一致：优化的是 notify/control path，而不是数据搬运本身。块越小，每字节摊到的 notify 成本越高，收益越容易放大出来。

### 6.2 当前 `notify-fast` 的增量收益并不稳定

本轮 `notify-fast` 相对 `notify-baseline` 的结果是混合的：

1. `read-128k` 有 `+3.65%`
2. `randread-4k` 有 `+7.70%`
3. 但 `read-4k` 为 `-0.85%`
4. `read-16k` 为 `-3.88%`
5. `read-32k` 为 `-6.17%`

这说明在当前实现下，`guest notify-hcall + host MMIO bus cookie cache` 已经拿到了主要收益；继续把 host 分发切到 `KVM_FAST_MMIO_BUS` 后，额外收益不稳定，至少本轮矩阵没有证明它能稳定压过 `notify-baseline`。

### 6.3 本轮测试能够确认什么

本轮数据能够确认以下几点：

1. `PKVM_GHC_VIRTIO_NOTIFY` 链路在运行时确实生效。
2. 新链路的 notify 不再退回 userspace，是真正的内核内完成。
3. `notify-fast` 也确实真实命中了 `KVM_FAST_MMIO_BUS`，不是“开关打开但没走到”。
4. 当前原型的端到端收益主要体现在 `read-4k/read-16k/read-32k` 这类小块顺序读。
5. 对 `read-128k`，当前方案的收益不稳定甚至可能为负，说明此时后端数据路径/调度开销已经开始盖过 notify 开销。

## 7. 当前结论

阶段性结论如下：

1. 当前 `virtio notify-hcall` 方案是可工作的，且已经实现了真实的内核内 notify 加速链路。
2. 本轮矩阵已经证明，该方案对“小块顺序读”存在稳定的端到端收益。
3. 目前最稳妥的主结论应该落在 `notify-baseline`，即：
   当前版本的真实有效收益来自 `guest notify-hcall + host MMIO bus cookie cache`。
4. `notify-fast` 作为进一步把 host 分发切到 `KVM_FAST_MMIO_BUS` 的增量优化，本轮没有得到稳定正收益证据，暂时不宜把它单独作为主结论。

## 8. 结果索引

本轮全部结果根目录：

1. [phase1-notify-mmio-matrix-20260322](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-matrix-20260322)

统计验证结果：

1. [oldguest-stats](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-matrix-20260322/oldguest-stats)
2. [notify-baseline-stats](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-matrix-20260322/notify-baseline-stats)
3. [notify-fast-stats](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-matrix-20260322/notify-fast-stats)
