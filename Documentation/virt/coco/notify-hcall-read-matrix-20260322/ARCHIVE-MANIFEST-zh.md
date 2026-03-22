# notify-hcall 原型归档清单

## 1. 代码归档

建议归档分支名：

1. `archive-notify-hcall-read-20260322`

归档内容：

1. guest `virtio-pci notify-hcall` 原型代码
2. host `PKVM_GHC_VIRTIO_NOTIFY` 分发与 cookie cache
3. host debugfs notify 统计开关
4. phase0 fio 脚本与新增 fio workload
5. 本目录下的全部中文文档

## 2. 数据归档

本地精简结果归档目录：

1. [archive-notify-hcall-read-matrix-20260322](/home/florence/Project/pKVM-IA/out/results/archive-notify-hcall-read-matrix-20260322)

其中按实验口径分别归档：

1. [phase1-notify-mmio-matrix-20260322](/home/florence/Project/pKVM-IA/out/results/archive-notify-hcall-read-matrix-20260322/phase1-notify-mmio-matrix-20260322)
2. [phase1-notify-mmio-qd1-matrix-20260322b](/home/florence/Project/pKVM-IA/out/results/archive-notify-hcall-read-matrix-20260322/phase1-notify-mmio-qd1-matrix-20260322b)
3. [phase1-notify-mmio-qd1-cached-20260322c](/home/florence/Project/pKVM-IA/out/results/archive-notify-hcall-read-matrix-20260322/phase1-notify-mmio-qd1-cached-20260322c)
4. [phase1-notify-mmio-upperbound-20260322d](/home/florence/Project/pKVM-IA/out/results/archive-notify-hcall-read-matrix-20260322/phase1-notify-mmio-upperbound-20260322d)

每个结果子目录仅保留：

1. `summary.tsv`
2. `command.txt`
3. `serial.log`
4. `host-fast-mmio-notify.txt`（若该轮存在）

## 3. 文档归档

主报告：

1. [REPORT-FULL-zh.md](/home/florence/Project/pKVM-IA/Documentation/virt/coco/notify-hcall-read-matrix-20260322/REPORT-FULL-zh.md)

辅助文档：

1. [REPORT-zh.md](/home/florence/Project/pKVM-IA/Documentation/virt/coco/notify-hcall-read-matrix-20260322/REPORT-zh.md)
2. [ADDENDUM-qd1-host-direct-zh.md](/home/florence/Project/pKVM-IA/Documentation/virt/coco/notify-hcall-read-matrix-20260322/ADDENDUM-qd1-host-direct-zh.md)

## 4. 说明

1. `REPORT-FULL-zh.md` 应作为最终汇报主文档。
2. `REPORT-zh.md` 与 `ADDENDUM-qd1-host-direct-zh.md` 保留为实验过程补充材料。
3. 本地 `out/results/archive-*` 只做数据归档，不建议纳入 git。
