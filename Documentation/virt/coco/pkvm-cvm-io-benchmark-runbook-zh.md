# SPDX-License-Identifier: GPL-2.0-only

# pKVM CVM I/O Benchmark Runbook

日期：2026-03-20

## 1. 用途

本文记录当前 pKVM/CVM virtio I/O 原型复测时推荐使用的基准范式、
特权准备命令以及三组对比方案的运行方式，避免后续重复踩同样的环境问题。

## 2. 当前推荐的复测目标

优先回答两个问题：

1. `baseline`、`uring-only`、`register` 三组方案在统一配置下的
   steady-state guest 视角端到端 I/O 性能分别是多少。
2. `register` 方案是否在真实运行中持续命中
   `READ_FIXED/WRITE_FIXED`，以及命中率、miss 原因分别是什么。

## 3. 当前推荐的统一配置

- guest memory：`4 GiB`
- vCPU：`4`
- workload：
  `randread-4k`
  `read-128k`
- fio runtime：`60s`
- fio ramp time：`10s`
- 每个 workload / 每个方案重复 `2` 次
- guest kernel 参数：
  `nokaslr`

需要保留的控制项：

- `--prepare-read-files`
- `--reset-stats-at-fio-start`
- `--data-block-direct`
- `--block-profile`

## 4. 一次性特权准备

### 4.1 crosvm 固定 buffer 注册能力

如果希望后续由当前工作区直接运行 register 测试，推荐执行：

```bash
sudo setcap cap_ipc_lock=+ep /home/florence/Project/pKVM-IA/out/tools/crosvm-fixedbuf-proto-min
getcap /home/florence/Project/pKVM-IA/out/tools/crosvm-fixedbuf-proto-min
```

说明：

- 这样做的目的是让 crosvm 在固定 buffer 注册时具备足够的内存锁定能力
- 如果后续重新编译了 `out/tools/crosvm-fixedbuf-proto-min`，需要重新执行一次

### 4.2 CPU 频率控制

如果机器支持 cpufreq，推荐执行：

```bash
for f in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
  echo performance | sudo tee "$f" >/dev/null
done
```

说明：

- 目的不是改变结论，而是减少频率调节造成的波动

## 5. 每轮测试前的特权准备

推荐在每轮正式测试前执行一次：

```bash
sudo sh -c 'sync; echo 3 > /proc/sys/vm/drop_caches'
```

说明：

- 对数据盘主路径来说，`--data-block-direct` 已经能显著减弱 page cache 干扰
- 但在做正式汇报用复测时，仍建议补上这一项，进一步统一 host 侧状态

## 6. 三组方案运行范式

### 6.1 baseline

```bash
bash scripts/run_pkvm_phase0_fio.sh \
  --sudo auto \
  --crosvm out/tools/crosvm-fixedbuf-proto-min \
  --mem 4096 \
  --cpus 4 \
  --jobs randread-4k \
  --fio-runtime 60 \
  --fio-ramp-time 10 \
  --prepare-read-files \
  --reset-stats-at-fio-start \
  --data-block-direct \
  --block-profile \
  --param nokaslr
```

### 6.2 uring-only

```bash
bash scripts/run_pkvm_phase0_fio.sh \
  --sudo auto \
  --crosvm out/tools/crosvm-fixedbuf-proto-min \
  --mem 4096 \
  --cpus 4 \
  --jobs randread-4k \
  --fio-runtime 60 \
  --fio-ramp-time 10 \
  --async-executor uring \
  --block-async-executor uring \
  --prepare-read-files \
  --reset-stats-at-fio-start \
  --data-block-direct \
  --block-profile \
  --param nokaslr
```

### 6.3 register

```bash
bash scripts/run_pkvm_phase0_fio.sh \
  --sudo auto \
  --crosvm out/tools/crosvm-fixedbuf-proto-min \
  --mem 4096 \
  --cpus 4 \
  --jobs randread-4k \
  --fio-runtime 60 \
  --fio-ramp-time 10 \
  --async-executor uring \
  --block-async-executor uring \
  --fixed-buffer-auto-probe \
  --fixed-buffer-target data \
  --prepare-read-files \
  --reset-stats-at-fio-start \
  --data-block-direct \
  --block-profile \
  --uring-debug \
  --param nokaslr
```

说明：

- 下一轮推荐只注册 SWIOTLB bounce pool
- 不再回到“整块 guest RAM 注册”的方向
- 如果 `setcap cap_ipc_lock` 没有配置成功，则 register 方案仍可能需要额外的
  `memlock` 处理

## 7. 当前明确保留的妥协与不保留的妥协

应该保留：

- `--prepare-read-files`
- `--reset-stats-at-fio-start`
- `--data-block-direct`
- `nokaslr`

当前默认不应继续保留：

- `15s/3s` 的短时间窗口
- 仅单次结果、不做重复

当前推荐先使用 `2` 次重复完成日常复测；只有在准备正式汇报或需要更强统计置信度时，
再扩展到更多轮次。

## 8. 当前结果如何解读

对于 steady-state 套件：

- 关注 fio JSON 导出的带宽 / IOPS
- 对 register 方案额外关注：
  `hits`
  `misses`
  `hit_rate_pct`
  `segmented_misses`
  `guest_range_misses`
  `host_lookup_misses`

如果后续要回答“包含注册成本后是否仍值得”，则需要补一套：

- runtime-register 或 autoprobe 全成本测量
- 从 host 启动 crosvm 到 guest 关机结束的 wall-clock 统计
