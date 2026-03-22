# notify-hcall 公平 qd1 + host O_DIRECT 复测补充

## 1. 复测目的

上一轮 `notify-hcall` 读矩阵中，`read-4k/read-16k/read-32k` 使用的是 `numjobs=1, iodepth=1`，但 `read-128k` 仍沿用了旧配置 `numjobs=2, iodepth=32`。因此，`32k` 看起来收益最高，不足以直接说明真正的块大小 sweet spot。

这次补测的目标是：

1. 把 `64k/128k` 也切到与 `4k/8k/16k/32k` 一样的 `qd1` 形态。
2. 不再只依赖 `drop_caches`，而是同时打开 host O_DIRECT，减少 host page cache 干扰。

## 2. 复测配置

结果目录：

1. [phase1-notify-mmio-qd1-matrix-20260322b](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-qd1-matrix-20260322b)

公共配置：

1. guest memory: `4096 MiB`
2. vCPU: `4`
3. fio: `io_uring + direct=1`
4. host block backend: `--data-block-direct`
5. host cache reset: `--drop-host-caches`
6. 正式 run: `runtime=30s`, `ramp_time=5s`
7. 全部 workload 均为单队列低深度：`numjobs=1, iodepth=1`

新增 workload：

1. [read-8k-qd1.fio](/home/florence/Project/pKVM-IA/scripts/pkvm-phase0/fio/read-8k-qd1.fio)
2. [read-64k-qd1.fio](/home/florence/Project/pKVM-IA/scripts/pkvm-phase0/fio/read-64k-qd1.fio)
3. [read-128k-qd1.fio](/home/florence/Project/pKVM-IA/scripts/pkvm-phase0/fio/read-128k-qd1.fio)

## 3. 结果

两轮中位数如下，单位为 `KiB/s`：

| Workload | oldguest median | notify-baseline median | notify-fast median | baseline vs old | fast vs old | fast vs baseline |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| read-4k | 84568.0 | 86164.5 | 84306.5 | 1.89% | -0.31% | -2.16% |
| read-8k-qd1 | 146432.5 | 150879.5 | 157064.0 | 3.04% | 7.26% | 4.10% |
| read-16k | 253266.0 | 263237.0 | 261216.0 | 3.94% | 3.14% | -0.77% |
| read-32k | 394845.0 | 406380.5 | 393925.0 | 2.92% | -0.23% | -3.06% |
| read-64k-qd1 | 567860.0 | 604167.0 | 579122.5 | 6.39% | 1.98% | -4.15% |
| read-128k-qd1 | 552728.0 | 605088.5 | 583756.0 | 9.47% | 5.61% | -3.53% |

原始结果文件：

1. [oldguest-r1](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-qd1-matrix-20260322b/oldguest-r1/summary.tsv)
2. [oldguest-r2](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-qd1-matrix-20260322b/oldguest-r2/summary.tsv)
3. [notify-baseline-r1](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-qd1-matrix-20260322b/notify-baseline-r1/summary.tsv)
4. [notify-baseline-r2](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-qd1-matrix-20260322b/notify-baseline-r2/summary.tsv)
5. [notify-fast-r1](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-qd1-matrix-20260322b/notify-fast-r1/summary.tsv)
6. [notify-fast-r2](/home/florence/Project/pKVM-IA/out/results/phase1-notify-mmio-qd1-matrix-20260322b/notify-fast-r2/summary.tsv)

## 4. 结论

### 4.1 32k 并不是真正的 sweet spot

公平复测之后，`notify-baseline` 的最大收益出现在：

1. `read-128k-qd1`: `+9.47%`
2. `read-64k-qd1`: `+6.39%`
3. `read-16k`: `+3.94%`
4. `read-8k-qd1`: `+3.04%`
5. `read-32k`: `+2.92%`
6. `read-4k`: `+1.89%`

因此，上一轮 `32k` 最高，主要不是因为它天然就是最优块大小，而是因为上一轮 `128k` 没有和其它块大小使用同一组 `qd1` 配置。

### 4.2 host O_DIRECT 会改变结论

这次把 host 端也改成 O_DIRECT 之后，整体读带宽明显下降，说明：

1. 之前仅靠 `drop_caches` 的测试，仍然可能残留 host page cache 的影响。
2. `drop_caches` 适合“把每轮起跑线尽量拉齐”，但它不是 host O_DIRECT 的替代品。
3. 如果要描述“优化在哪个场景最有效”，更应该使用这次 `qd1 + host O_DIRECT` 的矩阵。

### 4.3 当前最合理的描述方式

当前更稳妥的说法是：

1. 该优化最适合“单队列、低并发、顺序读”的场景。
2. 在块大小位于 `64k~128k` 的顺序读上，端到端收益最明显。
3. 对极小块 `4k`，虽然 doorbell 密度最高，但其他固定开销也被同时放大，因此收益并不会单调最大。

### 4.4 notify-fast 仍然不是主结论

即使在更公平的 `qd1 + host O_DIRECT` 复测里，`notify-fast` 相对 `notify-baseline` 仍然不稳定：

1. `read-8k-qd1` 为 `+4.10%`
2. 但 `read-4k/read-16k/read-32k/read-64k/read-128k` 分别为 `-2.16%/-0.77%/-3.06%/-4.15%/-3.53%`

因此，当前主结论仍应落在 `notify-baseline`：

1. 真实稳定的收益来自 `guest notify-hcall + host MMIO bus cookie cache`
2. `FAST_MMIO_BUS` 作为进一步增量优化，目前没有稳定证明能扩大端到端收益
