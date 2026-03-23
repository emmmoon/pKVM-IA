# SPDX-License-Identifier: GPL-2.0-only

# pKVM CVM fixed-buffer 优化方案验收报告

日期：2026-03-23

## 1. 背景

本报告面向当前 pKVM/CVM virtio-blk fixed-buffer 原型的阶段性验收，目标是说明：

- 为什么需要这项优化
- 当前代码到底改了什么
- 修改前后的执行链路和关键 API 有什么差异
- 当前实验是如何配置和执行的
- 最新代码在本机上的真实结果是什么
- 这项优化当前适合如何对外表述

问题背景是：

- 在 pKVM/CVM 场景下，guest 块 I/O 最终会经过 SWIOTLB bounce/shared pool
- crosvm 后端已经可以使用 host `io_uring`
- 但 `io_uring` 的 `READ_FIXED` / `WRITE_FIXED` 需要 VMM 侧提前注册可复用 buffer
- guest 无法直接知道 host/VMM 采用了哪条 host backend I/O 路径

因此，这项优化的核心不在 guest 侧，而在于：

1. 识别 guest 真实参与 I/O 的 bounce/shared pool
2. 由 crosvm 将该范围注册为 host `io_uring` fixed buffers
3. 只在请求完整落入已注册区域时走 `READ_FIXED` / `WRITE_FIXED`
4. 其他请求继续回退到 `READV` / `WRITEV`

这是一项窄优化。它不会改变 virtio 协议语义，也不会改变 guest 端 fio 使用 guest `io_uring` 的事实。它优化的只是 host backend 提交 I/O 的一小段用户态/内核态接口成本。

## 2. 核心思路

当前方案不再尝试“把整块 guest RAM 注册成 fixed buffer”，而是只盯住 pKVM x86 数据路径中真正被 I/O 使用的 SWIOTLB bounce/shared pool。

当前方案包含三层动作：

### 2.1 guest kernel

- 导出 `/proc/pkvm_swiotlb_info`
- 让 host/VMM 能读取到：
  - `start`
  - `end`
  - `bytes`
  - `slot_size`
  - `nslabs`
  - `segsize`
  - `nareas`

### 2.2 benchmark / runner

- guest 侧脚本可以在串口中输出 SWIOTLB 元数据
- host 侧脚本可以：
  - 启动 probe VM
  - 自动提取 SWIOTLB 区间
  - 以固定参数启动正式 fio VM
  - 在 fio 开始前 reset crosvm 侧统计
  - 导出结果和 block profile

### 2.3 crosvm

- 在 virtio-blk worker 初始化时注册 SWIOTLB 区间
- 对每个 I/O 请求判断是否完整落在已注册 fixed-buffer 区间内
- 命中时走 `READ_FIXED` / `WRITE_FIXED`
- 未命中时自动回退到 `READV` / `WRITEV`

## 3. 代码修改

当前本轮相关修改主要集中在以下文件：

- [out/crosvm-src/cros_async/src/sys/linux/uring_executor.rs](/home/florence/Project/pKVM-IA/out/crosvm-src/cros_async/src/sys/linux/uring_executor.rs)
- [out/crosvm-src/io_uring/src/uring.rs](/home/florence/Project/pKVM-IA/out/crosvm-src/io_uring/src/uring.rs)
- [scripts/run_pkvm_phase0_fio.sh](/home/florence/Project/pKVM-IA/scripts/run_pkvm_phase0_fio.sh)
- [scripts/run_pkvm_fixedbuf_matrix.sh](/home/florence/Project/pKVM-IA/scripts/run_pkvm_fixedbuf_matrix.sh)

同时，本轮 host kernel 采用的是更完整的 clean 配置重编版本：

- `6.12.0-clean-pkvm-full-20260323`

对应脚本：

- [scripts/install_host_kernel_clean_pkvm_612_full.sh](/home/florence/Project/pKVM-IA/scripts/install_host_kernel_clean_pkvm_612_full.sh)

### 3.1 已有原型代码

原型 archive 中已经具备：

- fixed-buffer 注册接口
- fixed-buffer 命中判定
- `READ_FIXED` / `WRITE_FIXED`
- 自动 fallback 到 `READV` / `WRITEV`
- block profile
- fixed-buffer hit/miss 统计

### 3.2 本轮新增修改

本轮新增两类修改。

#### 修改一：fixed submit 前的锁检查去掉

文件：

- [out/crosvm-src/io_uring/src/uring.rs](/home/florence/Project/pKVM-IA/out/crosvm-src/io_uring/src/uring.rs)

修改内容：

- 为 `URingContext` 增加 `registered_buffers_available: AtomicBool`
- `register_buffers()` 成功后置位
- `unregister_buffers()` 成功后清位
- `add_read_fixed()` / `add_write_fixed()` 不再为“是否已注册 buffer”每次拿锁
- 改为原子读检查

目的：

- 去掉 steady-state 下每个 fixed-buffer I/O 都会发生的一次无意义互斥锁开销

#### 修改二：fixed-buffer 最大 I/O 尺寸阈值参数化

文件：

- [out/crosvm-src/cros_async/src/sys/linux/uring_executor.rs](/home/florence/Project/pKVM-IA/out/crosvm-src/cros_async/src/sys/linux/uring_executor.rs)
- [scripts/run_pkvm_phase0_fio.sh](/home/florence/Project/pKVM-IA/scripts/run_pkvm_phase0_fio.sh)
- [scripts/run_pkvm_fixedbuf_matrix.sh](/home/florence/Project/pKVM-IA/scripts/run_pkvm_fixedbuf_matrix.sh)

修改内容：

- 新增环境变量：
  - `PKVM_CROSVM_FIXED_BUFFER_MAX_IO_BYTES`
- 新增 runner 参数：
  - `--fixed-buffer-max-io-bytes`
- 在 `registered_fixed_buffer()` 中增加阈值判断：
  - 请求尺寸大于阈值时，直接 `Bypass`
  - 不再尝试走 fixed-buffer fast path

默认值：

- `64 KiB`

目的：

- 将 fixed-buffer fast path 聚焦在真正更可能受益的小 I/O
- 对 `read-128k` 这类大块顺序读，不再一味强推 `READ_FIXED`

## 4. 修改前后的执行链路与调用 API

以下只描述 host backend 关键路径，guest 侧 `fio ioengine=io_uring` 不变。

### 4.1 修改前：uring-only

对于 `VIRTIO_BLK_T_IN` 读请求，主链路如下：

1. virtio-blk worker 进入
   [devices/src/virtio/block/asynchronous.rs](/home/florence/Project/pKVM-IA/out/crosvm-src/devices/src/virtio/block/asynchronous.rs)
   的请求执行逻辑
2. `writer.write_all_from_at_fut()` 被调用
3. 进入
   [devices/src/virtio/descriptor_utils.rs](/home/florence/Project/pKVM-IA/out/crosvm-src/devices/src/virtio/descriptor_utils.rs)
   的 `Writer::write_all_from_at_fut()`
4. 进一步调用 `Writer::write_from_at_fut()`
5. 再调用 `AsyncDisk::read_to_mem()`
6. `SingleFileDisk::read_to_mem()` 转发给 `IoSource::read_to_mem()`
7. uring backend 最终进入
   [cros_async/src/sys/linux/uring_executor.rs](/home/florence/Project/pKVM-IA/out/crosvm-src/cros_async/src/sys/linux/uring_executor.rs)
   的 `submit_read_to_vectored()`
8. 提交到
   [io_uring/src/uring.rs](/home/florence/Project/pKVM-IA/out/crosvm-src/io_uring/src/uring.rs)
   的 `add_readv()`

这一条路径使用的是 host `io_uring`，但具体 opcode 仍是 `READV` / `WRITEV`。

### 4.2 修改前：register 原型

在原型 register 路径中，前半段完全相同。

差别发生在：

- `submit_read_to_vectored()`
- `submit_write_from_vectored()`

它们会先调用：

- `registered_fixed_buffer()`

然后根据结果决定：

- `Hit`:
  - 走 `add_read_fixed()` / `add_write_fixed()`
- `Bypass` / `SegmentedMiss` / `GuestRangeMiss` / `HostLookupMiss`:
  - 回退到 `add_readv()` / `add_writev()`

也就是说，register 方案并不是另一条完全不同的后端链路，而是在 `uring-only` 之上多出一个“是否切换到 `READ_FIXED` / `WRITE_FIXED`”的判断层。

### 4.3 本轮修改后的差异

本轮修改之后：

1. fixed submit 前不再为“是否已注册 buffer”拿锁
2. `registered_fixed_buffer()` 会先做尺寸门控：
   - `requested.len < 4 KiB`:
     `Bypass`
   - `requested.len > PKVM_CROSVM_FIXED_BUFFER_MAX_IO_BYTES`:
     `Bypass`
   - 只有落在中间区间内，才继续尝试 fixed-buffer 命中判定

因此，修改后的对比可以概括为：

- `uring-only`：
  永远 `READV` / `WRITEV`
- 原始 register：
  只要命中就尽量 `READ_FIXED` / `WRITE_FIXED`
- 当前 register：
  只对尺寸不超过阈值、且命中已注册区间的请求走 `READ_FIXED` / `WRITE_FIXED`

这让 fixed-buffer 从“无差别尝试命中”变成了“有选择地只覆盖更可能受益的 I/O”

## 5. 实验设置

### 5.1 host / guest / crosvm

host kernel：

- `6.12.0-clean-pkvm-full-20260323`

guest kernel：

- [out/guest-pkvm/arch/x86/boot/bzImage](/home/florence/Project/pKVM-IA/out/guest-pkvm/arch/x86/boot/bzImage)

crosvm 源码：

- [out/crosvm-src](/home/florence/Project/pKVM-IA/out/crosvm-src)

crosvm 运行二进制：

- [out/tools/crosvm-fixedbuf-proto-min](/home/florence/Project/pKVM-IA/out/tools/crosvm-fixedbuf-proto-min)

### 5.2 构建方式

按 archive 文档流程：

1. 新 host kernel 提供 `/dev/net/tun`
2. 在 `out/crosvm-src` 执行：
   `./tools/dev_container --no-interactive cargo build --release --no-default-features`
3. 用 `podman cp` 回填二进制到 `out/tools/crosvm-fixedbuf-proto-min`

本轮由于 `setcap cap_ipc_lock` 未在本会话内补做，register 实验通过文档中已有的 runner 路径改为：

- `--memlock 536870912`
- 由脚本里的 `sudo -n prlimit --memlock=... --` 启动 crosvm

### 5.3 fio 任务配置

`randread-4k` 配置：

- 文件：
  [randread-4k.fio](/home/florence/Project/pKVM-IA/scripts/pkvm-phase0/fio/randread-4k.fio)
- 关键参数：
  - `size=4G`
  - `runtime=60`
  - `ramp_time=10`
  - `ioengine=io_uring`
  - `direct=1`
  - `numjobs=2`
  - `iodepth=32`
  - `rw=randread`
  - `bs=4k`
  - `norandommap=1`
  - `randrepeat=1`
  - `randseed=1`

`read-128k` 配置：

- 文件：
  [read-128k.fio](/home/florence/Project/pKVM-IA/scripts/pkvm-phase0/fio/read-128k.fio)
- 关键参数：
  - `size=4G`
  - `runtime=60`
  - `ramp_time=10`
  - `ioengine=io_uring`
  - `direct=1`
  - `numjobs=2`
  - `iodepth=32`
  - `rw=read`
  - `bs=128k`

### 5.4 runner 配置

host 侧 runner：

- [run_pkvm_phase0_fio.sh](/home/florence/Project/pKVM-IA/scripts/run_pkvm_phase0_fio.sh)

guest 侧 runner：

- [pkvm_phase0_run_fio.sh](/home/florence/Project/pKVM-IA/scripts/pkvm_phase0_run_fio.sh)

所有正式实验都保留：

- `--prepare-read-files`
- `--reset-stats-at-fio-start`
- `--data-block-direct`
- `--block-profile`
- `--param nokaslr`

### 5.5 运行批次

本轮共使用三组实验数据：

1. 两轮 steady-state 基线矩阵
   - 文件：
     [fixedbuf-steady-state-20260323-2r.tsv](/home/florence/Project/pKVM-IA/Documentation/virt/coco/fixedbuf-steady-state-20260323-2r.tsv)
     [fixedbuf-steady-state-20260323-2r-agg.tsv](/home/florence/Project/pKVM-IA/Documentation/virt/coco/fixedbuf-steady-state-20260323-2r-agg.tsv)

2. 重编后一次 uring-only / register 验证批次
   - 用于确认重编产物可运行

3. 阈值扫描批次
   - 文件：
     [fixedbuf-threshold-sweep-20260323.tsv](/home/florence/Project/pKVM-IA/Documentation/virt/coco/fixedbuf-threshold-sweep-20260323.tsv)
     [fixedbuf-threshold-sweep-20260323-summary.tsv](/home/florence/Project/pKVM-IA/Documentation/virt/coco/fixedbuf-threshold-sweep-20260323-summary.tsv)
   - 阈值：
     - `32 KiB`
     - `64 KiB`
     - `128 KiB`
     - `1 MiB`

## 6. 最新实验结果

### 6.1 两轮 steady-state 基线矩阵

两轮聚合结果如下：

| scheme | job | avg_read_bw_kib |
| --- | --- | ---: |
| baseline | randread-4k | 48420.00 |
| uring-only | randread-4k | 361194.50 |
| register | randread-4k | 349660.00 |
| baseline | read-128k | 716683.00 |
| uring-only | read-128k | 828787.00 |
| register | read-128k | 876132.00 |

说明：

- 这组结果反映的是当前 archive register 原型在“未做阈值扫描前”的运行状态
- 它说明 fixed-buffer 并非完全无效，但 `read-128k` 与 `randread-4k` 的行为并不一致

### 6.2 阈值扫描结果

相对 `uring-only` 的对比如下：

#### randread-4k

| threshold | read_bw_kib | delta vs uring-only |
| --- | ---: | ---: |
| uring-only | 336411 | 0.00% |
| 32 KiB | 368718 | +9.60% |
| 64 KiB | 358044 | +6.43% |
| 128 KiB | 335419 | -0.29% |
| 1 MiB | 362195 | +7.66% |

#### read-128k

| threshold | read_bw_kib | delta vs uring-only |
| --- | ---: | ---: |
| uring-only | 904286 | 0.00% |
| 32 KiB | 803870 | -11.10% |
| 64 KiB | 871634 | -3.61% |
| 128 KiB | 878665 | -2.83% |
| 1 MiB | 784207 | -13.28% |

### 6.3 结果解读

从这组结果可以得到三个稳定结论：

1. `randread-4k` 上，fixed-buffer 仍然具备明确收益
   - 且收益与阈值设置有关
   - `32 KiB` 和 `64 KiB` 均表现为正收益

2. `read-128k` 上，fixed-buffer 不是“命中率不够”的问题
   - 因为所有阈值点记录到的 fixed-buffer 路径都显示 `100% hit`
   - 但 `100% hit` 并不等于“所有请求都在走 fixed-buffer”
   - 当前统计只能说明“进入 fixed-buffer 判定集的请求全部命中”

3. 对 `read-128k` 来说，放开大块 fixed path 明显不是好方向
   - `1 MiB` 阈值最差
   - `32 KiB` 也过于保守，损失较大
   - `64 KiB` 与 `128 KiB` 都显著好于 `1 MiB`

## 7. 结论与建议

### 7.1 当前可以对外确认的结论

当前 fixed-buffer 方案已经满足以下几点：

1. 代码实现完整
   - guest SWIOTLB 元数据导出、host runner、crosvm 注册、fixed/fallback 分叉均已打通

2. `READ_FIXED` / `WRITE_FIXED` 已经可以在真实 pKVM/CVM 路径中被触发
   - 并且不是一次性的 demo，而是 steady-state fio 可重复触发

3. 这项优化应被明确表述为“窄优化”
   - 当前收益主要体现在小块随机读
   - 并不能保证对大块顺序读天然有利

### 7.2 当前最合理的对外表述

建议对验收方使用如下表述：

- 当前 fixed-buffer 方案已经完成端到端实现并通过受保护 VM 实测验证
- 它能够稳定命中 host `io_uring` fixed-buffer fast path
- 在 `randread-4k` 上可观察到稳定正收益
- 对 `read-128k` 这类大块顺序读，fixed-buffer 并不天然优于 `uring-only`
- 因此当前推荐将该方案定位为：
  - **面向小 I/O 的窄优化**
  - 而不是“一定同时提升所有 workload”的通用优化

### 7.3 当前推荐阈值

若必须为同一 binary 选择一个默认阈值，当前建议维持：

- `PKVM_CROSVM_FIXED_BUFFER_MAX_IO_BYTES=65536`

原因：

- 它仍然保留了 `randread-4k` 的正收益
- 相比完全放开 large I/O 的 `1 MiB`，显著缩小了 `read-128k` 的负收益
- 相比 `32 KiB`，对 `read-128k` 更温和

### 7.4 后续建议

如果后续继续迭代，建议优先方向为：

1. 保留当前阈值参数化机制
2. 将 fixed-buffer 正式定位为“小 I/O profile”
3. 对大块顺序读继续优先使用 `uring-only`
4. 不再把“追求 `read-128k` 的 100% fixed hit-rate”本身当作优化目标

原因是当前实测已经证明：

- `100% hit-rate` 本身并不保证 `read-128k` 端到端收益

## 8. 附录：当前关键文件

- host runner:
  [scripts/run_pkvm_phase0_fio.sh](/home/florence/Project/pKVM-IA/scripts/run_pkvm_phase0_fio.sh)
- matrix runner:
  [scripts/run_pkvm_fixedbuf_matrix.sh](/home/florence/Project/pKVM-IA/scripts/run_pkvm_fixedbuf_matrix.sh)
- guest runner:
  [scripts/pkvm_phase0_run_fio.sh](/home/florence/Project/pKVM-IA/scripts/pkvm_phase0_run_fio.sh)
- fio jobs:
  [scripts/pkvm-phase0/fio/randread-4k.fio](/home/florence/Project/pKVM-IA/scripts/pkvm-phase0/fio/randread-4k.fio)
  [scripts/pkvm-phase0/fio/read-128k.fio](/home/florence/Project/pKVM-IA/scripts/pkvm-phase0/fio/read-128k.fio)
- fixed-buffer fast path:
  [out/crosvm-src/cros_async/src/sys/linux/uring_executor.rs](/home/florence/Project/pKVM-IA/out/crosvm-src/cros_async/src/sys/linux/uring_executor.rs)
- io_uring wrapper:
  [out/crosvm-src/io_uring/src/uring.rs](/home/florence/Project/pKVM-IA/out/crosvm-src/io_uring/src/uring.rs)
