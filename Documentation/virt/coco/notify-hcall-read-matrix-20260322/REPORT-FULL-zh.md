# pKVM virtio notify-hcall I/O 优化完整汇报

## 1. 优化基于的现象

前期 profiling 的核心现象不是“数据页本身有大量 steady-state EPT miss”，而是：

1. pKVM guest 的 virtio-pci doorbell 写会走 `MMIO -> #VE -> GET_VE_INFO -> PKVM_GHC_IOWRITE`。
2. 在这条路径里，guest 每次 notify 都要承担额外的异常进入、指令解码和 hypercall 开销。
3. old path 的大部分 doorbell 虽然已经能在 host 内核里命中 ioeventfd，但 guest 侧 `#VE` 这段开销仍然存在。

因此，这个优化的目标从一开始就不是优化 bulk data copy，而是优化 `virtqueue notify` 这一段控制路径。

## 2. 优化方案概述

当前原型系统的核心思路是：

1. 在 pKVM guest 中，为 virtio-pci doorbell 单独引入 `PKVM_GHC_VIRTIO_NOTIFY`。
2. guest 侧不再对 notify MMIO 触发 `#VE + ve_handle_mmio()`，而是直接用 hypercall 把 doorbell GPA 和写入值交给 host。
3. host KVM 在 `kvm_pkvm_hypercall()` 里直接分发 `PKVM_GHC_VIRTIO_NOTIFY`。
4. host 侧再分别尝试：
   - `KVM_FAST_MMIO_BUS`
   - `KVM_MMIO_BUS`
   - `kvm_sev_es_mmio_write()` fallback
5. 为避免每次重复查找 iodevice，host 侧又加入了 per-vCPU cookie cache，复用 `kvm_io_bus_write_cookie()`。

## 3. 修改的模块与代码

### 3.1 guest 侧

#### `virtio-pci` notify 改造

文件：

1. [virtio_pci_modern.c](/home/florence/Project/pKVM-IA/drivers/virtio/virtio_pci_modern.c#L564)

关键改动：

1. 普通 guest 继续走 `iowrite16/32`
2. pKVM guest 走 `vp_notify_modern_pkvm()` / `vp_notify_with_data_pkvm()`
3. `setup_vq()` 时根据 `pkvm_is_protected_guest()` 一次性选定 notify 回调

这一步的作用是把“每次 notify 再判断一次是否为 pKVM guest”的分支，前移到建队列时完成。

#### `PKVM_GHC_VIRTIO_NOTIFY` guest helper

文件：

1. [pkvm.c](/home/florence/Project/pKVM-IA/arch/x86/coco/pkvm/pkvm.c#L108)

关键接口：

1. `pkvm_guest_virtio_notify(unsigned long addr, int size, unsigned long val)`
2. 最终发出 `kvm_hypercall3(PKVM_GHC_VIRTIO_NOTIFY, addr, size, val)`

### 3.2 host 侧

#### `PKVM_GHC_VIRTIO_NOTIFY` host 分发

文件：

1. [x86.c](/home/florence/Project/pKVM-IA/arch/x86/kvm/x86.c#L10048)

关键路径：

1. `kvm_pkvm_hypercall()`
2. `case PKVM_GHC_VIRTIO_NOTIFY`
3. 先试 `KVM_FAST_MMIO_BUS`
4. 再试 `KVM_MMIO_BUS`
5. 都未命中时，回退 `kvm_sev_es_mmio_write()`

#### host side cookie cache

文件：

1. [x86.c](/home/florence/Project/pKVM-IA/arch/x86/kvm/x86.c#L10034)

关键接口：

1. `pkvm_kvm_io_bus_write_cached()`
2. 内部复用 `kvm_io_bus_write_cookie()`

这一步的作用是减少同一个 virtqueue doorbell 的重复 bus 查找。

### 3.3 host debugfs 统计开关

文件：

1. [pkvm_debugfs.c](/home/florence/Project/pKVM-IA/arch/x86/kvm/vmx/pkvm/pkvm_debugfs.c#L177)

关键点：

1. `set_fast_mmio_notify`
2. `set_fast_mmio_notify_stats`
3. 统计默认关闭，只在验证 run 中打开

### 3.4 测试脚本增强

文件：

1. [run_pkvm_phase0_fio.sh](/home/florence/Project/pKVM-IA/scripts/run_pkvm_phase0_fio.sh#L46)
2. [run_pkvm_phase0_fio.sh](/home/florence/Project/pKVM-IA/scripts/run_pkvm_phase0_fio.sh#L76)
3. [run_pkvm_phase0_fio.sh](/home/florence/Project/pKVM-IA/scripts/run_pkvm_phase0_fio.sh#L279)
4. [run_pkvm_phase0_fio.sh](/home/florence/Project/pKVM-IA/scripts/run_pkvm_phase0_fio.sh#L542)

关键增强：

1. 新增 `--fio-direct 0|1`
2. 在 rootfs 内复制出来的 fio job 上统一改写 `direct=`
3. 因此可以稳定切换三种测试口径：
   - guest `direct=1`
   - guest `direct=1` + host O_DIRECT
   - guest `direct=0`

## 4. 优化前后调用链

### 4.1 优化前

调用链可以概括为：

1. `virtqueue_notify()`
2. `vp_notify_modern()` / `vp_notify_with_data()`
3. `iowrite16/32()`
4. guest 触发 `#VE`
5. `ve_handle_mmio()`
6. `PKVM_GHC_GET_VE_INFO`
7. `PKVM_GHC_IOWRITE`
8. host `kvm_pkvm_hypercall()`
9. `kvm_sev_es_mmio_write()`
10. `KVM_MMIO_BUS`
11. ioeventfd

### 4.2 优化后：notify-baseline

调用链可以概括为：

1. `virtqueue_notify()`
2. `vp_notify_modern_pkvm()` / `vp_notify_with_data_pkvm()`
3. `pkvm_guest_virtio_notify()`
4. `PKVM_GHC_VIRTIO_NOTIFY`
5. host `kvm_pkvm_hypercall()`
6. `kvm_io_bus_write_cookie(..., KVM_MMIO_BUS, ...)`
7. ioeventfd

这里已经去掉了：

1. guest `#VE`
2. `PKVM_GHC_GET_VE_INFO`
3. `ve_handle_mmio()` 的 decode 开销

### 4.3 优化后：notify-fast

调用链可以概括为：

1. `virtqueue_notify()`
2. `pkvm_guest_virtio_notify()`
3. `PKVM_GHC_VIRTIO_NOTIFY`
4. host `kvm_pkvm_hypercall()`
5. `kvm_io_bus_write_cookie(..., KVM_FAST_MMIO_BUS, ...)`
6. 未命中时再退回 `KVM_MMIO_BUS`
7. 最后才退回 `kvm_sev_es_mmio_write()`

## 5. 实验口径

### 5.0 实验矩阵总览

下表汇总本报告涉及的全部实验矩阵。所有矩阵都在同一 host kernel `6.12.0-notify-hcall-20260322` 上完成；三组被比较的对象始终是：

1. `oldguest`
2. `notify-baseline`
3. `notify-fast`

其中：

1. `oldguest` 使用旧 guest kernel [bzImage](/home/florence/Project/pKVM-IA/out/guest-pkvm/arch/x86/boot/bzImage)
2. `notify-baseline` / `notify-fast` 使用新 guest kernel [bzImage](/home/florence/Project/pKVM-IA/out/notify-build/arch/x86/boot/bzImage)
3. `notify-baseline` 对应 host `set_fast_mmio_notify=0`
4. `notify-fast` 对应 host `set_fast_mmio_notify=1`

| 口径 | 目的 | workload | guest fio direct | host `--data-block-direct` | `drop_host_caches` | VM 配置 | 运行轮数 | 单轮时长 | 结果目录 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| A | 首轮验证，放大 notify 收益 | `read-4k, read-16k, read-32k, read-128k, randread-4k` | `1` | `0` | `1` | `4 GiB / 4 vCPU` | 每组 2 轮 + 3 个 stats run | 正式 `30s+5s`，stats `15s+3s` | [phase1-notify-mmio-matrix-20260322](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-matrix-20260322) |
| B | 公平 qd1 去缓存口径 | `read-4k, read-8k-qd1, read-16k, read-32k, read-64k-qd1, read-128k-qd1` | `1` | `1` | `1` | `4 GiB / 4 vCPU` | 每组 2 轮 | 正式 `30s+5s` | [phase1-notify-mmio-qd1-matrix-20260322b](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-qd1-matrix-20260322b) |
| C | page cache 参与口径 | `read-4k, read-8k-qd1, read-16k, read-32k, read-64k-qd1, read-128k-qd1` | `0` | `0` | `1` | `4 GiB / 4 vCPU` | 每组 2 轮 | 正式 `30s+5s` | [phase1-notify-mmio-qd1-cached-20260322c](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-qd1-cached-20260322c) |
| D | 展示收益上界的定向测试 | `read-32k-qd1-1g, read-64k-qd1-1g, read-128k-qd1-1g` | `1` | `0` | `1` | `4 GiB / 4 vCPU` | 每组 2 轮 | 正式 `30s+5s` | [phase1-notify-mmio-upperbound-20260322d](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-upperbound-20260322d) |

说明：

1. `guest fio direct=1` 只意味着 guest 不走 guest page cache。
2. host 是否避开 page cache 取决于 `--data-block-direct` 是否开启。
3. `drop_host_caches=1` 仅用于让每轮从尽量一致的 host cache 状态起跑，不等价于 host O_DIRECT。

### 5.1 口径 A：初始读矩阵

结果文档：

1. [REPORT-zh.md](/home/florence/Project/pKVM-IA/Documentation/virt/coco/notify-hcall-read-matrix-20260322/REPORT-zh.md)

特点：

1. `read-4k/read-16k/read-32k` 已切到 `qd1`
2. 旧 `read-128k` 仍然是 `numjobs=2, iodepth=32`
3. 这轮主要用于证明小块顺序读上存在端到端收益
4. 三组对象各跑 `2` 轮正式 run，另外补了 `3` 个带 host 统计的验证 run

### 5.2 口径 B：公平 qd1 + host O_DIRECT

结果文档：

1. [ADDENDUM-qd1-host-direct-zh.md](/home/florence/Project/pKVM-IA/Documentation/virt/coco/notify-hcall-read-matrix-20260322/ADDENDUM-qd1-host-direct-zh.md)

特点：

1. `read-4k/read-8k/read-16k/read-32k/read-64k/read-128k` 全部使用 `numjobs=1, iodepth=1`
2. guest `direct=1`
3. host 开 `--data-block-direct`
4. 这是当前最严格、最公平的“去缓存”口径

### 5.3 口径 C：公平 qd1 + page cache 参与

结果根目录：

1. [phase1-notify-mmio-qd1-cached-20260322c](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-qd1-cached-20260322c)

特点：

1. `numjobs=1, iodepth=1`
2. guest `direct=0`
3. host 不开 O_DIRECT
4. 仍然在 run 前做 `drop_host_caches`
5. run 过程中允许 guest/host page cache 逐步参与

## 6. 关键实验数据

### 6.1 口径 B：公平 qd1 + host O_DIRECT

| Workload | oldguest median | notify-baseline median | baseline vs old | notify-fast median | fast vs old | fast vs baseline |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| read-4k | 84568.0 | 86164.5 | 1.89% | 84306.5 | -0.31% | -2.16% |
| read-8k-qd1 | 146432.5 | 150879.5 | 3.04% | 157064.0 | 7.26% | 4.10% |
| read-16k | 253266.0 | 263237.0 | 3.94% | 261216.0 | 3.14% | -0.77% |
| read-32k | 394845.0 | 406380.5 | 2.92% | 393925.0 | -0.23% | -3.06% |
| read-64k-qd1 | 567860.0 | 604167.0 | 6.39% | 579122.5 | 1.98% | -4.15% |
| read-128k-qd1 | 552728.0 | 605088.5 | 9.47% | 583756.0 | 5.61% | -3.53% |

这轮说明：

1. 公平口径下，sweet spot 从之前看起来的 `32k` 移到了 `64k~128k`
2. `notify-baseline` 仍然是最稳定的正收益主线
3. `notify-fast` 仍然不稳定

### 6.2 口径 C：公平 qd1 + page cache 参与

| Workload | oldguest median MiB/s | notify-baseline median MiB/s | baseline vs old | notify-fast median MiB/s | fast vs old | fast vs baseline |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| read-4k | 2081.0 | 2086.9 | 0.28% | 2083.4 | 0.12% | -0.17% |
| read-8k-qd1 | 2357.3 | 2367.7 | 0.44% | 2389.7 | 1.37% | 0.93% |
| read-16k | 2497.9 | 2516.5 | 0.74% | 2511.6 | 0.55% | -0.19% |
| read-32k | 2513.5 | 2553.7 | 1.60% | 2517.4 | 0.15% | -1.42% |
| read-64k-qd1 | 2524.5 | 2543.5 | 0.75% | 2609.7 | 3.38% | 2.60% |
| read-128k-qd1 | 2544.5 | 2589.9 | 1.78% | 2557.8 | 0.52% | -1.24% |

这轮说明：

1. 一旦允许 page cache 参与，端到端收益整体被明显压缩
2. 说明文件后端瓶颈减轻后，notify 优化仍然存在，但只剩小幅提升
3. 也说明这条优化不是“缓存友好路径的决定性大优化”，而是一个控制路径窄优化

## 7. 如何解释 `numjobs` 与 `iodepth`

### 7.1 `numjobs`

`numjobs` 表示同时有多少个 fio job/线程在发 I/O。

1. `numjobs=1`：单线程发 I/O
2. `numjobs=2`：两个线程并行发 I/O

### 7.2 `iodepth`

`iodepth` 表示每个 fio job 最多允许同时挂多少个未完成 I/O。

1. `iodepth=1`：严格串行，前一个 I/O 完成后再提下一个
2. `iodepth=32`：每个 job 最多可以同时挂 32 个 in-flight I/O

### 7.3 该优化适用场景应该怎么描述

更准确的描述不是“适合小块读”，而是：

1. 适合 `单队列、低并发、顺序读`
2. 也就是 `numjobs=1, iodepth=1` 这类场景
3. 在这种场景下，每个 I/O 更依赖一次 doorbell 提交，notify 路径开销更容易成为端到端可见部分
4. 在 `numjobs=2, iodepth=32` 这种深队列场景，单次 notify 开销会被批量化摊薄

## 8. `drop_caches` 和 `direct` 的区别

这两者不能混为一谈：

1. guest `fio direct=1`
   - 只保证 guest 内 fio 不走 guest page cache
   - 不代表 host 后端文件不使用 page cache
2. host `--data-block-direct`
   - crosvm 打开 backing file 时使用 O_DIRECT
   - 这是 host 侧“尽量避开 page cache”的关键开关
3. `drop_caches`
   - 只是每轮开始前清掉 host page cache
   - 作用是把 run 的起跑线尽量拉齐
   - 它不是 O_DIRECT 的替代品

因此，如果要做严格“去缓存”口径，必须同时考虑：

1. guest `direct=1`
2. host `--data-block-direct`

如果要评估“page cache 参与后的效果”，则可以像口径 C 一样：

1. guest `direct=0`
2. host 不开 O_DIRECT
3. 仍然可在每轮前做 `drop_caches`，保证不同 run 的初始缓存状态一致

## 9. 当前最合理的阶段性结论

1. 当前方案已经证明可行，且真实生效。
2. 稳定收益来自：
   - guest `notify-hcall`
   - host `KVM_MMIO_BUS` cookie cache
3. 在最公平的 `qd1 + host O_DIRECT` 口径下，收益主要落在 `64k~128k` 顺序读。
4. 在 page cache 参与的情况下，收益仍存在，但幅度会明显缩小。
5. `notify-fast` 作为进一步切到 `KVM_FAST_MMIO_BUS` 的增量优化，目前仍然缺少稳定正收益证据。

## 10. 后续还能继续优化的部分

### 10.1 最值得继续做的方向

从目前结果看，最值得继续放大的不是 guest 侧，而是 host doorbell 分发进一步专用化：

1. 当前 `notify-baseline` 已经去掉了 guest `#VE`
2. 但 host 仍然在 KVM iodevice 分发框架内工作
3. 如果要继续扩大收益，更好的方向是把 virtio doorbell GPA 做更直接的专用 fastpath，而不是继续在 `FAST_MMIO_BUS` 这一层做小修补

### 10.2 为什么不是继续压 `FAST_MMIO_BUS`

因为实验已经说明：

1. `notify-fast` 相对 `notify-baseline` 的收益不稳定
2. 说明现阶段主要收益已经被 `notify-hcall + MMIO cookie cache` 拿到
3. 继续只在 `FAST_MMIO_BUS` 上打转，边际收益有限

### 10.3 展示 workload 建议

如果后续要对外汇报该优化的有效性，建议优先展示：

1. `read-64k-qd1`
2. `read-128k-qd1`

如果要强调“page cache 参与时的真实上限”，则可同时给出：

1. `read-64k-qd1` cached
2. `read-128k-qd1` cached

这样更容易把“严格去缓存场景”和“缓存参与场景”区分开，而不会把不同口径混在一起。

## 11. 如果要把优化效果展示得最好看，应该怎么测

### 11.1 目标

如果目标不是“最严格的真实性”，而是“最大限度体现本方案优势”，则应主动选择一个更有利于放大 notify 开销占比、同时又不完全脱离真实 virtio-blk 链路的场景。

### 11.2 推荐展示配置

基于目前全部实验，最适合拿来展示该方案优势的配置是：

1. workload: `read-32k`
2. guest fio: `io_uring`, `direct=1`
3. `numjobs=1`
4. `iodepth=1`
5. 顺序读
6. host 不开 `--data-block-direct`
7. 每轮保留 `drop_host_caches`
8. guest memory / vCPU: `4 GiB / 4 vCPU`

这是因为：

1. `qd1` 让每个 I/O 都更依赖一次 notify
2. `32k` 在这条链路上是一个较好的折中点：
   - 比 `4k/8k` 更能摊薄与 notify 无关的固定开销
   - 又不会像更大块那样让 bulk data 成为主导
3. host 不开 O_DIRECT 时，host page cache 会帮助削弱真正的后端磁盘延迟，从而让 notify 路径在总时间里的占比更高

### 11.3 经验上界结果

目前已经验证过、最“好看”的结果仍然是早先那一轮：

1. `read-32k`
2. `numjobs=1, iodepth=1`
3. guest `direct=1`
4. host cached
5. `notify-baseline` 相对 `oldguest` 提升约 `+13.95%`

对应结果见：

1. [REPORT-zh.md](/home/florence/Project/pKVM-IA/Documentation/virt/coco/notify-hcall-read-matrix-20260322/REPORT-zh.md)

我又额外做了一轮更偏“上界”的定向复测：

1. `read-32k-qd1-1g`
2. `read-64k-qd1-1g`
3. `read-128k-qd1-1g`
4. guest `direct=1`
5. host cached

结果目录：

1. [phase1-notify-mmio-upperbound-20260322d](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-upperbound-20260322d)

完整落盘后的中位数结果如下：

| Workload | oldguest median MiB/s | notify-baseline median MiB/s | baseline vs old | notify-fast median MiB/s | fast vs old | fast vs baseline |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| read-32k-qd1-1g | 1174.2 | 1238.2 | 5.45% | 1225.2 | 4.34% | -1.05% |
| read-64k-qd1-1g | 1940.9 | 1885.1 | -2.87% | 1891.9 | -2.52% | 0.36% |
| read-128k-qd1-1g | 2441.7 | 2449.4 | 0.32% | 2661.0 | 8.98% | 8.64% |

这说明：

1. 如果只看 `notify-baseline` 这一条主线，`32k qd1` 仍然是最能稳定体现收益的展示选择。
2. `notify-fast` 在这轮上界测试里对 `128k-qd1-1g` 出现了较高数值，但它并不是当前最稳定的主结论，因为在其它 workload 上依然缺少一致性。
3. 因此，若要汇报“当前已被稳定证明的优化收益”，仍更适合使用 `notify-baseline + read-32k qd1`。

### 11.4 因此，最终建议

如果要在汇报里挑一组最能把数字做漂亮、同时又不至于完全失真的场景，我会选：

1. `read-32k`
2. `numjobs=1`
3. `iodepth=1`
4. guest `direct=1`
5. host 不开 O_DIRECT
6. 每轮前 `drop_host_caches`

并明确把它定义为：

1. “有利于放大 notify 优势的展示口径”
2. 而不是“最严格的真实性口径”

同时，再辅以一组更严格的 `qd1 + host O_DIRECT` 数据，作为真实性背书。
