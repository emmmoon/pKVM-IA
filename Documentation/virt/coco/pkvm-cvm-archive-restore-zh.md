# SPDX-License-Identifier: GPL-2.0-only

# 归档原型恢复说明

日期：2026-03-20

## 1. 目的

本文用于说明：

- 如何切回已经归档的 CVM fixed-buffer 原型状态
- 如何恢复归档版 crosvm 原型源码
- 如何恢复主仓库内的 guest/scripts/docs 状态
- 如何在恢复之后重新构建出可运行的 crosvm 二进制

这份说明的目标是：

- 即使后续对话上下文缺失
- 也能够仅靠本文完成恢复操作

## 2. 已知归档分支

当前已经保存的归档分支是：

- `archive-cvm-fixedbuf-proto-20260320`

当前归档提交是：

- `261787c1c4ff`

这个归档分支中包含两类内容：

1. 主仓库中本来就可追踪的文件
2. 额外归档进去的 crosvm 原型源码快照

## 3. 为什么需要单独的恢复说明

原因是：

- 当前 crosvm 开发代码实际位于 `out/crosvm-src/`
- 而 `out/` 被 `.gitignore` 忽略

因此：

- 单纯 `git checkout archive-cvm-fixedbuf-proto-20260320`
  只能恢复主仓库可追踪的文件
- 不能自动把 `out/crosvm-src/` 中当时的原型代码重新变回归档状态

这也是为什么要额外提供恢复脚本。

## 4. 恢复方式概览

恢复分两层。

### 4.1 只恢复 crosvm 原型源码

适用于：

- 当前只想切回归档版 crosvm 修改
- 不想覆盖当前主仓库里的 guest/scripts/docs

命令：

```bash
bash scripts/restore_cvm_fixedbuf_archive.sh
```

默认行为：

- 从 `archive-cvm-fixedbuf-proto-20260320`
  中取出归档的 crosvm 快照
- 恢复到：
  `out/crosvm-src/`

### 4.2 同时恢复主仓库内的 guest/scripts/docs

适用于：

- 想把主仓库内的 pKVM guest/scripts/docs 也一起切回归档状态

命令：

```bash
bash scripts/restore_cvm_fixedbuf_archive.sh --restore-main-tree
```

## 5. 推荐的标准恢复流程

### 步骤 1：确认归档分支存在

```bash
git branch --list archive-cvm-fixedbuf-proto-20260320
```

### 步骤 2：如有需要，先切到正常开发分支

例如：

```bash
git checkout dev-cvm-io-accel
```

说明：

- 恢复脚本不要求你当前必须在归档分支上
- 它会直接从归档分支读取文件内容

### 步骤 3：恢复归档版 crosvm 原型源码

```bash
bash scripts/restore_cvm_fixedbuf_archive.sh
```

这一步会把归档中的以下关键文件覆盖回：

- `out/crosvm-src/cros_async/src/io_source.rs`
- `out/crosvm-src/cros_async/src/sys/linux/uring_executor.rs`
- `out/crosvm-src/devices/src/virtio/block/asynchronous.rs`
- `out/crosvm-src/disk/src/disk.rs`
- `out/crosvm-src/io_uring/src/bindings.rs`
- `out/crosvm-src/io_uring/src/uring.rs`
- `out/crosvm-src/src/crosvm/cmdline.rs`
- `out/crosvm-src/src/main.rs`
- `out/crosvm-src/vm_control/src/lib.rs`

### 步骤 4：如果还需要恢复主仓库内的 tracked 状态

```bash
bash scripts/restore_cvm_fixedbuf_archive.sh --restore-main-tree
```

这一步会恢复：

- `arch/x86/coco/pkvm/pkvm.c`
- `scripts/`
- `Documentation/virt/coco/` 下当前原型相关文档

### 步骤 5：重新构建 crosvm

恢复源码之后，必须重新构建。

```bash
cd out/crosvm-src
./tools/dev_container --no-interactive cargo build --release --no-default-features
```

### 步骤 6：把新构建的二进制复制回 out/tools

先查容器：

```bash
podman ps --format '{{.ID}} {{.Names}}'
```

然后复制：

```bash
podman cp <container-id>:/scratch/cargo_target/release/crosvm /home/florence/Project/pKVM-IA/out/tools/crosvm-fixedbuf-proto-min
```

### 步骤 7：恢复 `cap_ipc_lock`

```bash
sudo setcap cap_ipc_lock=+ep /home/florence/Project/pKVM-IA/out/tools/crosvm-fixedbuf-proto-min
getcap /home/florence/Project/pKVM-IA/out/tools/crosvm-fixedbuf-proto-min
```

说明：

- 每次覆盖 `out/tools/crosvm-fixedbuf-proto-min`
  后，都需要重新执行这一步

## 6. 恢复到独立干净 crosvm 仓库

更推荐的方式不是长期继续使用 `out/crosvm-src/`。

推荐做法：

1. 新建一个独立 crosvm 仓库，例如：

```bash
cd ~/Project
git clone <your-clean-crosvm-fork> crosvm-pkvm-io
```

2. 将归档版快照恢复到该独立仓库：

```bash
bash /home/florence/Project/pKVM-IA/scripts/restore_cvm_fixedbuf_archive.sh \
  --crosvm-root ~/Project/crosvm-pkvm-io
```

3. 在独立仓库中继续正式开发

这样做的优点是：

- crosvm 以后有独立 git 历史
- 不再依赖 `out/` 这个被忽略目录保存源码

## 7. 导出归档结果表

如果你还需要把当时的小结果表重新导出到本地：

```bash
bash scripts/restore_cvm_fixedbuf_archive.sh --export-results
```

默认会导出到：

- `out/results/archive-cvm-fixedbuf-proto-20260320/`

导出的文件包括：

- `strict-matrix-20260320.tsv`
- `strict-matrix-20260320-agg.tsv`

## 8. 脚本支持的关键参数

```bash
bash scripts/restore_cvm_fixedbuf_archive.sh --help
```

常用参数：

- `--ref REF`
  指定归档 ref，默认是 `archive-cvm-fixedbuf-proto-20260320`
- `--crosvm-root PATH`
  指定 crosvm 恢复目标目录
- `--restore-main-tree`
  同时恢复主仓库内 tracked 文件
- `--export-results`
  导出归档结果表
- `--print-only`
  只打印将执行的动作，不实际修改文件

## 9. 最短操作路径

如果以后你只是想“切回之前归档的 crosvm 修改”，最短路径就是：

```bash
git checkout dev-cvm-io-accel
bash scripts/restore_cvm_fixedbuf_archive.sh
cd out/crosvm-src
./tools/dev_container --no-interactive cargo build --release --no-default-features
podman ps --format '{{.ID}} {{.Names}}'
podman cp <container-id>:/scratch/cargo_target/release/crosvm /home/florence/Project/pKVM-IA/out/tools/crosvm-fixedbuf-proto-min
sudo setcap cap_ipc_lock=+ep /home/florence/Project/pKVM-IA/out/tools/crosvm-fixedbuf-proto-min
getcap /home/florence/Project/pKVM-IA/out/tools/crosvm-fixedbuf-proto-min
```

## 10. 当前建议

当前已经完成的最佳实践是：

- 原型状态保存在 `archive-cvm-fixedbuf-proto-20260320`
- 当前开发继续留在 `dev-cvm-io-accel`
- 以后如果要回看或恢复原型，不直接依赖上下文记忆，而是按本文和恢复脚本执行

