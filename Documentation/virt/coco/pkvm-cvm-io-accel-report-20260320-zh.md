# SPDX-License-Identifier: GPL-2.0-only

# pKVM CVM virtio I/O 加速方案阶段性汇报

日期：2026-03-20

## 1. 汇报目标

本文用于汇报当前 pKVM/CVM virtio-blk I/O 加速原型的实现状态、测试方法、
关键数据和阶段性结论。

当前评估的问题是：

- 在 pKVM/CVM 场景下，guest 的块 I/O 最终会经过 SWIOTLB
  bounce/shared buffer
- crosvm 后端已经使用 host `io_uring`
- 能否将 guest 侧实际使用到的 bounce buffer 注册为 host
  `io_uring` fixed buffer，从而进一步降低 host 后端 I/O 开销

本次汇报重点回答两个问题：

1. 方案是否已经真正实现
2. 当前是否已经能够可靠证明该方案带来端到端 I/O 加速

## 2. 方案概述

### 2.1 原始思路

核心思路可以概括为：

- guest 无法直接感知 host/VMM 正在使用 `io_uring`
- 因此 guest 本身无法直接利用 host `io_uring` 的 fixed-buffer 优化
- 需要把 guest 侧实际参与 I/O 的 buffer 注册信息传递给 host/VMM
- 再由 VMM 调用 `io_uring_register_buffers()` 完成注册

在 pKVM/CVM 场景下，当前实现已经明确表明：

- 注册对象不应该是任意 guest 私有内存
- 注册对象应该是 pKVM I/O 路径中实际使用的 SWIOTLB bounce/shared pool

因此，当前原型的实际方案是：

- 识别 guest SWIOTLB bounce/shared pool 的地址范围
- 由 crosvm 将该范围注册为 host `io_uring` fixed buffers
- 当 virtio-blk 请求完整落在已注册 bounce pool 内时，走
  `READ_FIXED/WRITE_FIXED`
- 否则回退到原有 `READV/WRITEV`

### 2.2 当前三条对比链路

本轮测试比较了三种方案。

#### 方案一：baseline

链路：

- guest `fio` 使用 guest 内的 `io_uring`
- guest kernel 正常处理 virtio-blk 请求
- crosvm 不启用 host `io_uring` block executor
- host 后端不做 fixed-buffer 注册

意义：

- 这是 pKVM guest 的基础对照组

#### 方案二：uring-only

链路：

- guest `fio` 仍然使用 guest 内的 `io_uring`
- guest kernel 和 SWIOTLB 路径保持不变
- crosvm 启用 `--async-executor uring`
- block 设备启用 `async-executor=uring`
- host 侧通过 `READV/WRITEV` 提交 I/O
- 不做 fixed-buffer 注册

意义：

- 只衡量“启用 host crosvm `io_uring`”本身带来的收益

#### 方案三：register

链路：

- 前半段与 `uring-only` 相同
- 在 fio 开始前，先探测 guest SWIOTLB pool
- crosvm 对该 SWIOTLB 范围调用 `io_uring_register_buffers()`
- 若 virtio-blk 请求完整落在已注册 bounce pool 内，则走
  `READ_FIXED/WRITE_FIXED`
- 否则回退到 `READV/WRITEV`

意义：

- 这是当前真正实现的“注册优化方案”

## 3. 当前已经完成的实现

### 3.1 guest kernel 侧

已完成：

- 增加 `/proc/pkvm_swiotlb_info`
- 可以从受保护 guest 中读取 SWIOTLB pool 的
  `start/end/bytes/slot_size/nslabs/...`

作用：

- 为 host/VMM 提供当前 guest bounce pool 的元数据

### 3.2 guest benchmark 侧

已完成：

- 支持在 guest 里输出
  `PKVM_SWIOTLB_REGION start=... bytes=...`
- 支持在 fio 开始前预创建读文件，避免读测试混入建文件写入开销

### 3.3 crosvm 侧

已完成：

- fixed-buffer 注册接口
- `READ_FIXED/WRITE_FIXED` 提交路径
- 未命中时自动回退到 `READV/WRITEV`
- 按数据盘目标选择注册范围
- 统计 fixed-buffer `hits/misses`
- 细分 miss 原因：
  `segmented_misses`
  `guest_range_misses`
  `host_lookup_misses`

### 3.4 测试脚本侧

已完成：

- protected fio 自动化运行脚本
- 自动导出结果
- 自动汇总 `summary.tsv`
- 支持 `--block-profile`
- 支持 `--prepare-read-files`
- 支持 `--reset-stats-at-fio-start`
- 支持 `--data-block-direct`
- 支持 `--fixed-buffer-auto-probe`
- 支持 `--memlock`

### 3.5 主要修改代码位置

当前方案涉及的关键代码可以按三层理解。

guest kernel 侧：

- `arch/x86/coco/pkvm/pkvm.c`
  负责导出 `/proc/pkvm_swiotlb_info`

guest/host 测试脚本侧：

- `scripts/pkvm_phase0_run_fio.sh`
  负责 guest 内部 fio 执行、发出 `PKVM_FIO_READY`、以及导出
  `PKVM_SWIOTLB_REGION`
- `scripts/run_pkvm_phase0_fio.sh`
  负责 host 侧启动 crosvm、控制 fixed-buffer 注册、重置统计、导出结果

crosvm 侧：

- `out/crosvm-src/cros_async/src/io_source.rs`
  负责在 `UringSource` 和 `PollSource` 间切换统一接口
- `out/crosvm-src/cros_async/src/sys/linux/uring_source.rs`
  负责 host `io_uring` 路径的 `read_to_mem/write_from_mem`
- `out/crosvm-src/cros_async/src/sys/linux/poll_source.rs`
  负责非 uring 路径，本质上走 `preadv/readv/pwritev/writev`
- `out/crosvm-src/cros_async/src/sys/linux/uring_executor.rs`
  负责 fixed-buffer 注册、命中判断、`READ_FIXED/WRITE_FIXED`
  提交、以及 hit/miss 统计
- `out/crosvm-src/devices/src/virtio/descriptor_utils.rs`
  负责把 virtio 描述符转换成连续 guest 内存区间
- `out/crosvm-src/devices/src/virtio/block/asynchronous.rs`
  负责 virtio-blk worker 初始化、注册 fixed buffers、控制命令和 block
  profile

## 4. 代码级链路说明

### 4.1 baseline 到底做了什么

当前 baseline 并不是“guest 不用 io_uring”。

实际上：

- guest 内部 fio 仍然使用 `ioengine=io_uring`
- 不同的是 crosvm host backend 没有切到 uring executor

因此 baseline 更准确地说是：

- guest 侧有 io_uring
- host crosvm block backend 不使用 host `io_uring`

### 4.2 uring-only 到底做了什么

当前 `uring-only` 的关键变化是：

- crosvm 运行参数显式加入 `--async-executor uring`
- block 设备显式加入 `async-executor=uring`

这会使 crosvm block I/O 从默认的 `PollSource` 路径切换到
`UringSource` 路径。

两者的本质差别是：

- `PollSource`：
  最终调用 `preadv64/readv/pwritev/writev`
- `UringSource`：
  最终进入 host `io_uring` reactor，异步提交 I/O

因此，`uring-only` 带来的大幅收益，本质上是：

- host 侧 crosvm block backend 真的从传统 vectored syscall 路径
  切到了 host `io_uring`

这也是为什么它相对 baseline 会有一个非常明显的提升台阶。

### 4.3 register 到底在 uring-only 基础上额外做了什么

register 方案不是另一条完全不同的链路，而是在 `uring-only`
基础上多做了三件事：

1. 在 fio 开始前识别 guest SWIOTLB bounce/shared pool
2. 让 crosvm 调用 `io_uring_register_buffers()` 注册该范围
3. 对命中的请求，从 `READV/WRITEV` 进一步切到
   `READ_FIXED/WRITE_FIXED`

因此 register 相对于 `uring-only` 的增量非常窄：

- 它只改变了 host backend 提交 I/O 时的“提交方式”
- 并没有改变 guest 侧 fio
- 也没有改变 SWIOTLB bounce 本身
- 也没有改变 virtio 协议语义

这也是为什么它的性能收益天然应该小于
`baseline -> uring-only` 这一级变化。

### 4.4 为什么说 uring-only 已经是真正走了 host io_uring

这里最容易混淆的一点是：

- `uring-only` 路径里，crosvm 最终仍然可能提交 `READV/WRITEV`
- 但这并不意味着它没有使用 host `io_uring`

真正的区别不在于“读写语义”是不是 vectored，而在于“请求是如何交给 host
kernel 的”。

`baseline` 路径中：

- crosvm 走 `PollSource`
- 最终直接调用 host syscall：
  `preadv64/readv/pwritev/writev`

`uring-only` 路径中：

- crosvm 走 `UringSource`
- 最终不是直接发同步 syscall
- 而是把请求作为 `io_uring` SQE 提交给 host `io_uring`
  reactor/executor

因此，`uring-only` 的本质是：

- “通过 host `io_uring` 提交 `READV/WRITEV` 类型的 I/O 请求”

而不是：

- “仍然完全走传统 syscall 路径”

这也是为什么它相对 baseline 会有一个很大的性能台阶：

- 变化点并不是 guest fio 是否用了 `io_uring`
- 而是 crosvm host backend 自身是否切到了 host `io_uring`

### 4.5 `READV/WRITEV` 和 `READ_FIXED/WRITE_FIXED` 的差别到底是什么

当前两条 host uring 路径可以这样理解。

`uring-only`：

- 请求通过 host `io_uring` 提交
- 但每次 I/O 仍然要带一份当前请求对应的 iovec/buffer 描述
- crosvm 在每次请求时调用的是 `add_readv()` / `add_writev()`

`register`：

- 在 fio 开始前，先对 SWIOTLB bounce/shared pool 执行一次
  `io_uring_register_buffers()`
- 之后命中的请求不再按“临时 iovec”描述 buffer
- 而是直接引用“已经注册过的 fixed buffer 编号 + 偏移”
- crosvm 在命中时调用的是 `add_read_fixed()` / `add_write_fixed()`

因此，固定注册 buffer 的价值不是：

- 改变了 virtio 协议
- 改变了 guest 的数据流向

而是：

- 把原本“每次 I/O 都要重新描述和处理用户 buffer”的一部分成本
  前移到“一次性注册”
- 命中时，后续提交更像是“引用已知 buffer”

这也是当前方案为什么是一个“窄优化”：

- `uring-only` 和 `register` 都已经在用 host `io_uring`
- register 只是把其中一部分请求从
  `io_uring + READV/WRITEV`
  进一步变成
  `io_uring + READ_FIXED/WRITE_FIXED`

### 4.6 为什么 `read-128k` 的 hit rate 会明显低于 `randread-4k`

这不是因为：

- `read-128k` 时注册没有生效
- 或者 register 发生得太晚

当前 register 发生在 fio 开始前，二者的注册时机是相同的。

差异主要来自统计口径和请求形态：

1. 当前 `hits/misses` 更接近 crosvm 内部 fixed-buffer 查找/提交尝试次数，
   而不是 fio 原始请求条数。
2. `128k` 请求比 `4k` 请求大得多，更容易在 virtio 描述符整理和连续区间切分后，
   变成多个子提交尝试。
3. 只要其中某个子区间落到已注册 SWIOTLB 范围外，就会记一次
   `guest_range_miss`。
4. 当前主结果里，`read-128k` 的 miss 绝大多数正是
   `guest_range_misses`，而不是 host lookup 失败。

所以目前看到的现象更准确地说是：

- `128k` workload 中，更多子提交没有完整落在已注册 bounce pool 内
- 因而 fixed-buffer 覆盖率明显低于 `4k` workload

## 5. 为什么可以确认优化已经在运行时生效

当前并不是“理论上实现了 fixed-buffer”，而是已经可以从代码和运行日志
两方面确认它在真实测试中生效。

### 5.1 代码层面的确认

在 crosvm virtio-blk worker 启动队列时，会执行一次 fixed-buffer 注册：

- `out/crosvm-src/devices/src/virtio/block/asynchronous.rs`

在 host `io_uring` executor 中：

- 命中已注册 buffer 时，调用 `add_read_fixed()` / `add_write_fixed()`
- 未命中时，回退到 `add_readv()` / `add_writev()`

这意味着：

- 当前不是“开了某个环境变量，但实际上没走 fixed-buffer”
- 而是代码里确实有真实的分支切换

### 5.2 运行时统计层面的确认

当前测试结果中，register 方案会输出：

- `hits`
- `misses`
- `hit_rate_pct`
- `segmented_misses`
- `guest_range_misses`
- `host_lookup_misses`

例如本轮 `randread-4k` 主结果中：

- `hits=1146482`
- `misses=97452`
- `hit_rate_pct=92`

这说明：

- 并不是“注册后所有请求都走 fallback”
- 而是大量请求确实命中了 fixed-buffer 快路径

### 5.3 当前真正已经证明了什么

当前已经证明：

1. register 方案实现了真实的 host `io_uring` fixed-buffer 注册
2. 真实 virtio-blk 请求确实会命中该路径
3. 该路径不是假命中，也不是仅在初始化阶段触发

当前没有证明的是：

- 命中 fixed-buffer 就一定会带来稳定的端到端加速

## 6. 本轮测试配置

本轮正式对比测试使用统一配置：

- guest memory：`4 GiB`
- vCPU：`4`
- kernel 参数：`nokaslr`
- fio 运行时间：`15s`
- fio ramp time：`3s`
- 每次 VM 只跑一个 workload
- workload：
  `randread-4k`
  `read-128k`

统一测试选项：

- `--prepare-read-files`
- `--reset-stats-at-fio-start`
- `--block-profile`
- `--data-block-direct`

说明：

- `--prepare-read-files` 用于确保读测试阶段不混入建文件写入
- `--reset-stats-at-fio-start` 用于确保统计仅覆盖 fio 运行阶段
- `--data-block-direct` 用于尽量减少 host page cache 对结果的干扰

### 6.1 本轮新增发现

本轮 `4 GiB` guest 下，自动探测得到：

- 默认 SWIOTLB pool 已扩大为 `256 MiB`
- 范围为 `0xc0000000 - 0xd0000000`

这意味着：

- 若仍沿用旧的 `128 MiB memlock`
- 那么 register 方案实际上只能覆盖约一半 bounce pool

因此，本次主结论采用的是修正后的配置：

- `--memlock 268435456`

### 6.2 当前这组参数是否完全合理

结论需要分成两层。

如果目标是：

- 测 steady-state 的 guest 视角端到端 I/O 性能
- 单独评估 register 对 fio 主运行阶段的影响

那么当前这组参数总体是合理的，尤其以下几项应该保留：

- `--prepare-read-files`
  避免读测试混入建文件写入成本
- `--reset-stats-at-fio-start`
  让 fixed-buffer 统计只覆盖 fio 主阶段
- `--data-block-direct`
  尽量减少 host page cache 对数据盘路径的影响
- `4 GiB / 4 vCPU`
  相比之前的小配置更接近正式汇报使用场景

但如果目标是：

- 做一轮更严格、更适合对外汇报的性能测试

那么当前配置仍然有几处明确妥协：

1. `fio runtime=15s`、`ramp_time=3s` 偏短，更适合快速迭代，不是最稳妥的正式测量窗口。
2. 当前主结果本质上仍是单次结果，不足以描述方差。
3. 当前测的是“guest 文件 I/O 端到端路径”，不是“去掉文件系统后的纯 virtio-blk backend 微基准”。
4. `autoprobe` + `reset-stats-at-fio-start` 故意排除了探测/注册成本，因此它回答的是“注册完成后 fio 主阶段是否更快”，而不是“整次任务总耗时是否更快”。
5. 当前主结果没有把 `drop_caches` 作为每轮正式测试的固定步骤，因此 host 侧冷启动一致性还可以继续加强。
6. `nokaslr` 是为了可重复性保留的控制变量，它有利于复现，但不代表最贴近默认生产配置。

所以更准确的评价是：

- 当前参数适合验证“方案是否生效、steady-state 是否可能有收益”
- 但还不算“最严格”的最终性能测量方案

### 6.3 建议的更严格复测方法

如果接下来再跑一轮更适合汇报的复测，我建议拆成两套结果。

第一套：steady-state 主结果

- 保留：
  `--prepare-read-files`
  `--reset-stats-at-fio-start`
  `--data-block-direct`
- 配置：
  `4 GiB / 4 vCPU`
  workload 为 `randread-4k` 和 `read-128k`
- 建议把 fio 时间改为：
  `runtime=60s`
  `ramp_time=10s`
- 每个 workload / 每个方案至少跑 `5` 次，汇总平均值和离散程度

第二套：整次作业总成本结果

- 对 register 方案额外测一组“包含 autoprobe/register 成本”的 wall-clock
- 不再只看 fio JSON
- 而是从 host 启动 crosvm 开始，到 guest 关机结束为止

这样两套结果回答的问题不同：

- steady-state：fixed-buffer 快路径本身值不值得
- end-to-end：把准备成本也算进去后，整次任务是否仍值得

### 6.4 为了做更严格复测，我需要的特权操作

如果希望我后续直接在当前工作区继续自动跑“更严格”的测试，最有价值的特权准备是下面几项。

一类是一次性准备：

```bash
# 1) 让 crosvm 二进制具备固定 buffer 注册所需的内存锁定能力。
# 如果后面重新编译了 crosvm，需要重新执行一次。
sudo setcap cap_ipc_lock=+ep /home/florence/Project/pKVM-IA/out/tools/crosvm-fixedbuf-proto-min
getcap /home/florence/Project/pKVM-IA/out/tools/crosvm-fixedbuf-proto-min

# 2) 可选，但推荐：把 CPU governor 固定到 performance，减少频率波动。
for f in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
  echo performance | sudo tee "$f" >/dev/null
done
```

另一类是每轮测试前执行一次：

```bash
sudo sh -c 'sync; echo 3 > /proc/sys/vm/drop_caches'
```

如果你愿意按这个方式准备环境，那么我后续会按下面的矩阵复测：

- 方案：
  baseline
  uring-only
  register
- workload：
  `randread-4k`
  `read-128k`
- 配置：
  `4 GiB`
  `4 vCPU`
  `runtime=60s`
  `ramp_time=10s`
- 每组重复：
  `5` 次

### 6.5 当前建议保留与取消的测试选项

下一轮严格复测中，我建议：

- 保留：
  `--prepare-read-files`
  `--reset-stats-at-fio-start`
  `--data-block-direct`
  `--block-profile`
- 继续保留 `nokaslr` 作为控制变量，先把方差问题压住
- 对 register 方案继续只注册 SWIOTLB bounce pool，不再走“整块 guest RAM 注册”方向
- 把 `fio-runtime` / `fio-ramp-time` 拉长，并补足重复次数

如果后面要单独回答“注册开销值不值得”，再额外补：

- runtime-register 模式
- wall-clock 总耗时

### 6.6 已完成的严格矩阵复测

在完成 `cap_ipc_lock` 准备、修正 crosvm 侧对 `RLIMIT_MEMLOCK` 的过度截断后，
已经实际执行了一轮更严格的 `5x` 重复矩阵。

统一配置为：

- guest memory：`4 GiB`
- vCPU：`4`
- workload：
  `randread-4k`
  `read-128k`
- fio runtime：`60s`
- fio ramp time：`10s`
- 每个 workload / 每个方案重复 `5` 次
- guest kernel 参数：
  `nokaslr`

统一保留的控制项：

- `--prepare-read-files`
- `--reset-stats-at-fio-start`
- `--data-block-direct`
- `--block-profile`

这轮严格矩阵的一个剩余限制是：

- 由于当前环境仍然没有免密 `sudo`，无法把
  `drop_caches`
  固化成“每轮自动执行”的步骤
- 但三种方案在这轮矩阵中使用的是同一套无 `drop_caches` 条件，因此横向比较仍然有效

本轮严格矩阵的原始抽取表和聚合表已保存为：

- `out/results/phase0-fio/strict-matrix-20260320.tsv`
- `out/results/phase0-fio/strict-matrix-20260320-agg.tsv`

## 7. 关键测试结果

### 7.1 主结果目录

- baseline `randread-4k`：
  `out/results/phase0-fio/phase0-fio-20260319T163529Z-rpt20260320-baseline-randread4k`
- baseline `read-128k`：
  `out/results/phase0-fio/phase0-fio-20260319T163710Z-rpt20260320-baseline-read128k-rerun`
- uring-only `randread-4k`：
  `out/results/phase0-fio/phase0-fio-20260319T163807Z-rpt20260320-uring-only-randread4k`
- uring-only `read-128k`：
  `out/results/phase0-fio/phase0-fio-20260319T163848Z-rpt20260320-uring-only-read128k`
- register `randread-4k`：
  `out/results/phase0-fio/phase0-fio-20260319T164233Z-rpt20260320-register256m-autoprobe-randread4k`
- register `read-128k`：
  `out/results/phase0-fio/phase0-fio-20260319T164413Z-rpt20260320-register256m-autoprobe-read128k`

### 7.2 吞吐对比

| workload | baseline KiB/s | uring-only KiB/s | register KiB/s | register 相对 uring-only |
| --- | ---: | ---: | ---: | ---: |
| `randread-4k` | 43465 | 270132 | 248847 | -7.88% |
| `read-128k` | 559712 | 1750373 | 1790660 | +2.30% |

### 7.3 详细运行数据

| workload | 方案 | read_iops | backend_read_avg_ns | execute_avg_ns | chain_avg_ns | hits | misses | hit_rate_pct | guest_range_misses |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `randread-4k` | baseline | 10862.19 | 89273 | 89423 | 92079 | - | - | - | - |
| `randread-4k` | uring-only | 67528.96 | 608440 | 608623 | 610221 | - | - | - | - |
| `randread-4k` | register | 62207.85 | 665616 | 665839 | 667837 | 1146482 | 97452 | 92 | 97452 |
| `read-128k` | baseline | 4368.62 | 248948 | 249256 | 253402 | - | - | - | - |
| `read-128k` | uring-only | 13670.66 | 1001330 | 1001781 | 1006785 | - | - | - | - |
| `read-128k` | register | 13985.40 | 980143 | 980593 | 985776 | 183785 | 363328 | 33 | 363328 |

### 7.4 配置敏感性补充

在修正为 `256 MiB memlock` 之前，还跑过一次 `128 MiB memlock`：

- `randread-4k`：
  `256349 KiB/s`
  `hit_rate_pct=48`
- `read-128k`：
  `1817625 KiB/s`
  `hit_rate_pct=19`

说明：

- register 方案对 `memlock` 和 SWIOTLB pool 大小的匹配非常敏感
- 如果配置不匹配，命中率会显著下降

### 7.5 更严格的 5 次重复矩阵结果

相比上面的单次主结果，当前更应该优先参考这轮 `5x` 聚合结果。

#### 7.5.1 聚合均值与离散度

| workload | 方案 | n | 平均带宽 KiB/s | 带宽标准差 | 平均 IOPS | IOPS 标准差 |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| `randread-4k` | baseline | 5 | 58599.40 | 1438.32 | 14648.92 | 359.54 |
| `randread-4k` | uring-only | 5 | 359578.60 | 10312.08 | 89893.73 | 2578.08 |
| `randread-4k` | register | 5 | 375956.20 | 8772.69 | 93988.14 | 2193.24 |
| `read-128k` | baseline | 5 | 838858.20 | 12022.27 | 6552.55 | 93.92 |
| `read-128k` | uring-only | 5 | 1932940.00 | 61635.60 | 15100.06 | 481.53 |
| `read-128k` | register | 5 | 1921367.00 | 13711.21 | 15009.64 | 107.12 |

#### 7.5.2 register 组的 fixed-buffer 覆盖情况

| workload | 平均 hits | 平均 misses | 平均 hit_rate_pct | 平均 guest_range_misses |
| --- | ---: | ---: | ---: | ---: |
| `randread-4k` | 6662251.00 | 625286.60 | 91.00 | 625286.60 |
| `read-128k` | 751608.60 | 2171957.40 | 25.20 | 2171957.40 |

#### 7.5.3 严格矩阵中的相对收益

以聚合均值计算：

- `randread-4k`：
  `uring-only` 相对 `baseline` 为 `+513.62%`
  `register` 相对 `uring-only` 为 `+4.55%`
- `read-128k`：
  `uring-only` 相对 `baseline` 为 `+130.43%`
  `register` 相对 `uring-only` 为 `-0.60%`

#### 7.5.4 这轮严格矩阵真正说明了什么

这轮 `5x` 结果比之前的单次结果更强地支持以下判断：

1. `uring-only` 的提升是稳定的，而且远大于 register 这一层窄优化。
2. `randread-4k` 上，register 相对 `uring-only` 已经出现稳定的小幅正收益，而不再是单次偶然。
3. `read-128k` 上，register 没有表现出稳定优势，当前与 `uring-only` 基本持平，甚至略低。
4. `randread-4k` 和 `read-128k` 的区别不仅体现在吞吐上，也体现在 fixed-buffer 覆盖率上：
   前者稳定在约 `91%`，后者稳定在约 `25%`。

## 8. fio 测量边界说明

### 8.1 当前 fio 测到的是什么

当前 `summary.tsv` 中的 fio 结果，测量的是：

- guest 内 fio workload 的主运行阶段
- 即 guest 视角的端到端 I/O 性能

它覆盖的是：

- guest fio 发起 I/O
- guest kernel
- virtio-blk
- pKVM/SWIOTLB bounce 路径
- crosvm backend
- host data image

因此，就 fio 本身而言，当前结果可以视为：

- “guest 视角的端到端 I/O 性能”

### 8.2 当前 fio 没有计入哪些成本

当前 `autoprobe` 模式下，不计入 fio 主结果的成本包括：

1. 自动探测 SWIOTLB 的那一次额外 probe VM 启动成本
2. register 发生在 fio 开始前的准备成本
3. guest 启动成本
4. rootfs 制作和导出结果的 host 侧成本

原因是：

- fio 结果来自 guest 内 fio 的 JSON 输出
- `--reset-stats-at-fio-start` 还会在 fio 开始前重置 crosvm 统计

所以当前 register 结果回答的问题是：

- “在注册已经完成之后，fio 主阶段是否更快”

而不是：

- “把探测、注册、启动等全部成本都加总后，整次任务是否更快”

如果后续要汇报“整次作业总耗时收益”，需要补充：

- 从 host 启动命令开始到 guest 关机结束的 wall-clock 测量

## 9. 数据解读

### 9.1 可以明确确认的事实

当前已经可以确认：

1. 该注册优化方案已经真正实现
2. crosvm 确实对 SWIOTLB bounce/shared pool 做了
   `io_uring_register_buffers()`
3. virtio-blk 请求在运行时确实会命中 `READ_FIXED/WRITE_FIXED`
4. fallback 路径仍然存在，正确性没有破坏
5. 当前 register 方案优化的对象就是 bounce pool，而不是任意 guest 私有内存

也就是说：

- 当前已经不是“方案构想”
- 而是“已经具备运行和评估条件的工作原型”

### 9.2 当前不能直接得出的结论

当前还不能直接对外宣称：

- “register 方案已经对所有 workload 都稳定实现端到端 I/O 加速”

原因是：

- `randread-4k` 上，register 已经出现稳定但幅度有限的优势
- `read-128k` 上，register 没有稳定优于 `uring-only`
- 因此该方案目前仍然表现为“强 workload 相关”，而不是“普适稳定增益”

### 9.3 当前最合理的解释

现有数据最支持以下判断：

1. `uring-only` 本身已经带来了很大的收益
2. 这个大收益主要来自 crosvm host backend 真正切换到了 host
   `io_uring` 路径，而不是仅仅因为 guest fio 使用了 `io_uring`
3. register 方案是在 `uring-only` 之上进一步优化 host backend 的一个窄优化
4. 这个窄优化确实生效了，而且在 `randread-4k` 上已经能转化成稳定的小幅收益
5. 但在 `read-128k` 上，当前覆盖率只有约 `25%`，不足以把端到端性能稳定推到 `uring-only` 之上
6. 因此“高命中率”与“端到端更快”之间不是自动等价关系，收益仍然取决于 workload 形态和覆盖率
7. 当前剩余瓶颈很可能并不完全在 fixed-buffer 这一小段路径上

## 10. 关于 multiple-workers 的判断

用户提出的一个合理问题是：

- 当前看不到明显 fixed-buffer 收益，是否是因为还需要配合
  `multiple-workers` 等其他配置

当前判断是：

- 有可能值得测试
- 但它不是目前 register 收益不明显的首要解释

原因是：

1. `multiple-workers` 改变的是 virtio-blk worker 线程/队列并发方式
2. 它不会改变 register 方案的核心机制，即：
   SWIOTLB 范围注册 + `READ_FIXED/WRITE_FIXED` 命中提交
3. 因此它更像是“队列并发/调度优化”
4. 而当前 register 的问题首先表现为：
   即使在高 hit-rate 下，端到端收益仍不稳定

也就是说：

- 如果当前瓶颈主要是单 worker、单队列并发不足
  那么 `multiple-workers` 可能会提升所有方案
- 但它不一定会专门放大 register 相对 `uring-only` 的增益

因此，`multiple-workers` 可以作为后续实验项，但不应替代当前主结论。

## 11. 当前阶段结论

### 11.1 方案可行性结论

从实现可行性的角度：

- 该方案是可行的
- 已经在当前 pKVM/CVM 环境中打通
- 可以正确运行
- 可以统计命中率和 miss 原因

### 11.2 性能收益结论

从性能收益的角度：

- 当前已经可以更具体地给出 workload 相关结论

更准确的表达应为：

- 该方案已经实现
- 该方案已经证明可以命中 fixed-buffer 路径
- 该方案已经证明可以改变 host backend 的提交方式
- 在当前 `4 GiB / 4 vCPU`、`60s/10s`、`5x` 重复矩阵下：
  `randread-4k` 相对 `uring-only` 有约 `4.55%` 的稳定小幅收益
- 但在 `read-128k` 上，register 相对 `uring-only` 没有稳定收益，当前聚合结果为 `-0.60%`

### 11.3 当前建议的对外表述

建议汇报时使用以下表述：

1. 当前原型已经完成了基于 SWIOTLB bounce pool 的 fixed-buffer 注册与提交流程。
2. 原型已经能够在 pKVM/CVM 真实链路中稳定命中 `READ_FIXED/WRITE_FIXED`。
3. 在更严格的 `5x` 复测中，`randread-4k` 已观察到相对 `uring-only` 的稳定小幅收益。
4. 但在 `read-128k` 上，当前原型尚未表现出稳定收益。
5. 因此现阶段更适合将其描述为：
   “一个已实现、可运行，并在部分 workload 上观察到稳定增益、但尚未证明具备普适端到端收益的 I/O 加速原型”。

## 12. 后续工作建议

如果后续继续推进，建议重点关注：

1. 进一步分析为什么 `randread-4k` 目前只有小幅收益，而 `read-128k` 尚未转化为稳定收益
2. 区分 host backend 成本与整条 I/O 链路其他成本
3. 继续关注 `guest_range_misses`，因为当前 miss 主要集中在这一类
4. 固化 `4 GiB guest -> 256 MiB SWIOTLB -> 256 MiB memlock` 这一类配置映射
5. 可单独尝试 `multiple-workers` / 多队列配置，评估其对三种方案是否有一致收益
6. 继续使用清洗后的 benchmark 范式，避免 host cache 和 fio 准备阶段污染结论

## 13. 最终摘要

一句话总结：

当前 pKVM/CVM virtio I/O register 优化方案已经实现并能在真实链路中命中；
截至本轮 `4 GiB / 4 vCPU`、`60s/10s`、`5x` 复测，
它在 `randread-4k` 上相对 `uring-only` 已表现出稳定小幅收益，
但在 `read-128k` 上仍未证明存在稳定端到端优势。
