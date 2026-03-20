# SPDX-License-Identifier: GPL-2.0-only

# CVM Fixed-Buffer Prototype Archive

日期：2026-03-20

## 1. 归档目的

当前 pKVM/CVM virtio I/O fixed-buffer 原型同时涉及三类内容：

- pKVM guest kernel / host kernel 源树内的正式代码与脚本改动
- 位于 `out/crosvm-src/` 下的 crosvm 原型代码改动
- 多轮 benchmark / profiling 结果

其中最特殊的是：

- `out/` 整体被项目 `.gitignore` 忽略
- 因此 `out/crosvm-src/` 下的代码虽然实际存在，并且已经被用于构建和测试
- 但它本身不会随着当前主仓库分支切换而被 git 正式保存

所以，单靠当前仓库新建一个分支，并不能保证 crosvm 原型实现本身可追溯。

本目录的作用就是：

- 把当前 fixed-buffer 原型的 crosvm 关键源码快照
- 关键结果表
- 以及后续恢复/迁移说明

一并归档到当前主仓库里，避免后续清理 `out/` 之后丢失原型实现细节。

## 2. 本次归档包含什么

### 2.1 crosvm 源码快照

已归档的 crosvm 关键文件位于：

- `crosvm-src/out/crosvm-src/cros_async/src/io_source.rs`
- `crosvm-src/out/crosvm-src/cros_async/src/sys/linux/uring_executor.rs`
- `crosvm-src/out/crosvm-src/devices/src/virtio/block/asynchronous.rs`
- `crosvm-src/out/crosvm-src/disk/src/disk.rs`
- `crosvm-src/out/crosvm-src/io_uring/src/bindings.rs`
- `crosvm-src/out/crosvm-src/io_uring/src/uring.rs`
- `crosvm-src/out/crosvm-src/src/crosvm/cmdline.rs`
- `crosvm-src/out/crosvm-src/src/main.rs`
- `crosvm-src/out/crosvm-src/vm_control/src/lib.rs`

这些文件并不意味着：

- crosvm 全仓库已经被纳入当前主仓库管理

它们的定位是：

- “当前 fixed-buffer 原型涉及的最关键源码快照”

也就是说，它们用于：

- 归档
- 对照
- 后续迁移到干净 crosvm 仓库时作为参考

而不是替代一个真正独立的 crosvm git 仓库。

### 2.2 benchmark 结果表

已归档的小结果文件位于：

- `results/strict-matrix-20260320.tsv`
- `results/strict-matrix-20260320-agg.tsv`

这两份文件是：

- 当前 `4 GiB / 4 vCPU / 60s / 10s / 5x` 严格矩阵的原始抽取表
- 以及聚合结果表

它们之所以适合放进主仓库，是因为：

- 体积小
- 结构化
- 足以支撑最终报告中的关键数字

而更大的原始产物仍然保留在 `out/results/` 下，不建议直接纳入 git。

## 3. 当前原型的正式结论状态

截至本归档时点：

- fixed-buffer 原型已经真实实现
- 真实链路中确实会命中 `READ_FIXED/WRITE_FIXED`
- `randread-4k` 上相对 `uring-only` 已观察到稳定但有限的正收益
- `read-128k` 上尚未证明存在稳定收益

同时也已经记录到两类重要实验结论：

1. 去掉 fixed-buffer 热路径中的锁与部分查找动作后，host backend 成本确实下降，但提升幅度有限。
2. 将 `<4K` 小碎片从 fixed-buffer 统计与查找中直接绕开后，`read-128k` 的统计命中率可到 `100%`，但端到端性能反而下降，说明 `128k` 问题并不只是“碎片 miss 过多”。

因此，当前原型的更准确定位是：

- 一个已实现、可运行、并在部分 workload 上观察到稳定增益的原型
- 但尚未证明具备普适的端到端收益

## 4. 为什么不能只靠当前主仓库分支保存 crosvm

原因非常直接：

- 当前 crosvm 开发位置在 `out/crosvm-src/`
- 而 `.gitignore` 中有 `/out/`
- 因此这些改动不会随当前主仓库正常 commit 被记录

所以如果只做：

- `git checkout -b some-branch`
- 然后提交 kernel/scripts/docs

结果会是：

- pKVM guest/kernel/scripts/docs 能保存
- crosvm 原型代码本身仍然不会被 git 正式记录

这就是为什么需要本归档目录。

## 5. 后续推荐的仓库管理方式

后续不要再把 crosvm 作为“长期开发代码”留在 `out/` 下。

推荐拆成两层：

### 5.1 当前主仓库

当前主仓库继续负责：

- pKVM kernel / guest 相关代码
- benchmark / probe 脚本
- 报告与计划文档
- crosvm 原型快照归档

推荐保留一个归档分支，例如：

- `archive/cvm-fixedbuf-proto-20260320`

该分支用于保存：

- 当前 guest/kernel/scripts/docs 的正式状态
- 本目录下的 crosvm 快照
- 当前报告文档与结果表

### 5.2 独立的 crosvm 工作仓库

后续真正继续做 crosvm 开发时，推荐新建一个独立仓库，例如：

- `~/Project/crosvm-pkvm-io`

这个仓库应该：

- 来自干净的 upstream crosvm
- 具有它自己的 remote
- 在用户自己的 GitHub 仓库中管理

后续 crosvm 的正式开发、分支、提交、rebase，都应该在那个独立仓库里完成。

## 6. 推荐的恢复与迁移流程

### 6.1 保存当前主线原型

先在当前主仓库中创建并保存一个归档分支：

```bash
git checkout -b archive/cvm-fixedbuf-proto-20260320
git add Documentation/virt/coco
git add arch/x86/coco/pkvm/pkvm.c
git add scripts
git commit -m "archive: save cvm fixed-buffer prototype state"
```

说明：

- 这一步会保存主仓库内可追踪的内容
- crosvm 本体不在 git 中，但本归档目录中的快照会一起被保存

### 6.2 切回干净的 pKVM kernel 开发基线

之后在当前主仓库里，新建一个新的干净开发分支，例如：

```bash
git checkout dev-cvm-io-accel
git checkout -b dev-cvm-io-next
```

如果需要进一步拉回更干净状态，则应以：

- `upstream/main`
- 或者项目约定的 clean kernel 基线

重新创建分支，而不是在当前实验痕迹上继续累计。

### 6.3 创建干净的 crosvm 独立仓库

推荐单独创建一个 crosvm 工作目录：

```bash
cd ~/Project
git clone <your-crosvm-fork-or-upstream> crosvm-pkvm-io
cd crosvm-pkvm-io
git checkout -b dev/pkvm-fixedbuf
```

然后参考本归档目录里的源码快照，把当前原型相关改动逐步迁移进去。

注意：

- 不建议再长期直接修改 `out/crosvm-src/`
- `out/` 以后应只作为：
  build tree
  artifact staging
  benchmark result staging

## 7. 如何保证后续结果也能归档

建议以后每一轮关键实验都按两层保存：

第一层：大产物仍放 `out/results/`

- serial log
- rootfs image
- guest 导出结果
- 原始 benchmark 目录

第二层：把小而关键的摘要文件复制到可追踪目录

例如：

- `summary.tsv`
- 聚合结果表
- 关键 block profile 提取结果
- 最终中文报告中的核心表格

也就是说：

- 不把大产物进 git
- 但把“足以复现结论的小结果表和说明文档”进 git

这能同时满足：

- 仓库可管理
- 结论可追溯
- 不污染仓库体积

## 8. 当前建议

当前最稳妥的操作顺序是：

1. 先把当前主仓库内容保存到一个新的归档分支。
2. 保留本目录作为 crosvm 原型快照。
3. 后续重新以干净 kernel 分支继续 pKVM 侧开发。
4. 同时把 crosvm 后续开发迁移到独立 git 仓库，不再长期依赖 `out/crosvm-src/`。

