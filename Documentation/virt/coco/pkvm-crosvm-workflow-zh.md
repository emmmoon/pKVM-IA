# SPDX-License-Identifier: GPL-2.0-only

# pKVM crosvm 仓库工作流说明

日期：2026-03-20

## 1. 目标

本文说明当前 `~/Project/crosvm` 仓库应如何管理：

- 如何查看并切回已归档的 fixed-buffer 原型
- 如何保证后续每次开发都从干净分支开始
- 如何把新的 crosvm 修改重新同步回 pKVM 主仓库的 build/test 流程

## 2. 当前仓库状态

当前 crosvm 独立仓库位置：

- `/home/florence/Project/crosvm`

当前归档分支：

- `archive-pkvm-fixedbuf-proto-20260320`

当前归档提交：

- `0d54b5a13`

当前正常开发基线：

- `main`

## 3. 当前建议的分支职责

### 3.1 `main`

只用于：

- 保持与 `origin/main` 同步
- 作为每次新开发分支的干净起点

不要在 `main` 上直接做实验修改。

### 3.2 `archive-pkvm-fixedbuf-proto-20260320`

只用于：

- 保存 2026-03-20 时点的 fixed-buffer 原型实现
- 后续回看、对照、恢复

不要在这个归档分支上继续做新开发。

### 3.3 新开发分支

以后每次新的 crosvm 实验都应该：

- 从 `main` 新建一个新的 topic branch

推荐命名方式：

- `dev/pkvm-io-<topic>-YYYYMMDD`

例如：

- `dev/pkvm-io-hotspot-20260320`
- `dev/pkvm-io-bounce-alloc-20260320`

## 4. 查看或切回归档版 crosvm 原型

### 4.1 查看归档分支

```bash
git -C /home/florence/Project/crosvm branch --list
git -C /home/florence/Project/crosvm log --oneline -n 5 archive-pkvm-fixedbuf-proto-20260320
```

### 4.2 临时切到归档分支查看代码

```bash
git -C /home/florence/Project/crosvm checkout archive-pkvm-fixedbuf-proto-20260320
```

查看完成后切回：

```bash
git -C /home/florence/Project/crosvm checkout main
```

## 5. 从干净基线开始新的 crosvm 开发

标准流程：

```bash
git -C /home/florence/Project/crosvm checkout main
git -C /home/florence/Project/crosvm pull --ff-only origin main
git -C /home/florence/Project/crosvm checkout -b dev/pkvm-io-<topic>-$(date +%Y%m%d)
```

示例：

```bash
git -C /home/florence/Project/crosvm checkout main
git -C /home/florence/Project/crosvm pull --ff-only origin main
git -C /home/florence/Project/crosvm checkout -b dev/pkvm-io-hotspot-20260320
```

## 6. 如果想把归档原型重新恢复到 crosvm 独立仓库

当前 pKVM 主仓库里已经有恢复脚本：

- `/home/florence/Project/pKVM-IA/scripts/restore_cvm_fixedbuf_archive.sh`

恢复到独立 crosvm 仓库的命令是：

```bash
bash /home/florence/Project/pKVM-IA/scripts/restore_cvm_fixedbuf_archive.sh \
  --crosvm-root /home/florence/Project/crosvm
```

说明：

- 这一步会把归档版关键源码快照覆盖到 `~/Project/crosvm`
- 之后应新建分支再提交，不要直接在 `main` 上提交

## 7. 恢复后如何重新构建 crosvm

```bash
cd /home/florence/Project/crosvm
./tools/dev_container --no-interactive cargo build --release --no-default-features
```

然后复制二进制回 pKVM 工程：

```bash
podman ps --format '{{.ID}} {{.Names}}'
podman cp <container-id>:/scratch/cargo_target/release/crosvm /home/florence/Project/pKVM-IA/out/tools/crosvm-fixedbuf-proto-min
sudo setcap cap_ipc_lock=+ep /home/florence/Project/pKVM-IA/out/tools/crosvm-fixedbuf-proto-min
getcap /home/florence/Project/pKVM-IA/out/tools/crosvm-fixedbuf-proto-min
```

## 8. 当前推荐的实际使用方式

后续建议始终按下面的节奏：

1. `~/Project/crosvm` 里保持 `main` 干净。
2. 如果需要回看旧原型，看 `archive-pkvm-fixedbuf-proto-20260320`。
3. 如果要继续做新实验，从 `main` 新建新的 topic branch。
4. 实验成熟后，再决定：
   是继续保留为实验分支，还是整理为新的归档点。

## 9. 最短操作路径

### 看旧原型

```bash
git -C /home/florence/Project/crosvm checkout archive-pkvm-fixedbuf-proto-20260320
```

### 回到干净基线

```bash
git -C /home/florence/Project/crosvm checkout main
git -C /home/florence/Project/crosvm pull --ff-only origin main
```

### 开始新实验

```bash
git -C /home/florence/Project/crosvm checkout -b dev/pkvm-io-<topic>-$(date +%Y%m%d)
```

