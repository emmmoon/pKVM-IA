#!/usr/bin/env python3
import json
import re
from dataclasses import dataclass
from pathlib import Path

TSC_MHZ = 3187.2
NS_PER_CYCLE = 1000.0 / TSC_MHZ


@dataclass(frozen=True)
class WorkloadConfig:
    name: str
    fio_json: Path
    trace: Path
    host_wall_baseline: Path | None
    m2_m1_delta_clat_ns: float
    guest_profile_ns_per_io: float
    crosvm_delta_ns_per_req: float


WORKLOADS = [
    WorkloadConfig(
        name="randread-4k",
        fio_json=Path(
            "out/results/phase0/fullchain-m2-randread4k-pkvmprof-fix2-20260318/"
            "guest-results/fullchain-m2-randread4k-pkvmprof-fix2-20260318/randread-4k.json"
        ),
        trace=Path(
            "out/results/phase0/fullchain-m2-randread4k-pkvmprof-fix2-20260318/"
            "vmexit-trace.current.txt"
        ),
        host_wall_baseline=Path(
            "out/results/phase0/fullchain-m2-read128k-pkvmprof-fix2-20260318/"
            "vmexit-trace.current.txt"
        ),
        m2_m1_delta_clat_ns=20219.0,
        guest_profile_ns_per_io=247.0,
        crosvm_delta_ns_per_req=190.0,
    ),
    WorkloadConfig(
        name="read-128k",
        fio_json=Path(
            "out/results/phase0/fullchain-m2-read128k-pkvmprof-fix2-rerun-20260318/"
            "guest-results/fullchain-m2-read128k-pkvmprof-fix2-rerun-20260318/read-128k.json"
        ),
        trace=Path(
            "out/results/phase0/fullchain-m2-read128k-pkvmprof-fix2-rerun-20260318/"
            "vmexit-trace.current.txt"
        ),
        host_wall_baseline=Path(
            "out/results/phase0/fullchain-m2-randread4k-pkvmprof-fix2-20260318/"
            "vmexit-trace.current.txt"
        ),
        m2_m1_delta_clat_ns=856699.7,
        guest_profile_ns_per_io=1819.0,
        crosvm_delta_ns_per_req=13801.0,
    ),
]


PATTERNS = {
    "l1_total": re.compile(
        r"AllCPU: total_vmexit_from_l1 (?P<count>\d+) total_cycles (?P<cycles>\d+)"
    ),
    "l1_vmcall": re.compile(
        r"AllCPU: vmexit_from_l1 reason VMCALL (?P<count>\d+) cycles (?P<cycles>\d+)"
    ),
    "l2_total": re.compile(
        r"AllCPU: total_vmexit_from_l2 (?P<count>\d+) total_cycles (?P<cycles>\d+)"
    ),
    "l2_vmcall": re.compile(
        r"AllCPU: vmexit_from_l2 reason VMCALL (?P<count>\d+) cycles (?P<cycles>\d+)"
    ),
    "l2_ept_violation": re.compile(
        r"AllCPU: vmexit_from_l2 reason EPT_VIOLATION (?P<count>\d+) cycles (?P<cycles>\d+)"
    ),
    "host_mmio_access": re.compile(
        r"AllCPU host_hcall PKVM_HC_MMIO_ACCESS count (?P<count>\d+) cycles (?P<cycles>\d+)"
    ),
    "guest_iowrite": re.compile(
        r"AllCPU guest_hcall PKVM_GHC_IOWRITE total_count (?P<count>\d+) total_cycles (?P<cycles>\d+)"
    ),
    "guest_get_ve_info": re.compile(
        r"AllCPU guest_hcall PKVM_GHC_GET_VE_INFO total_count (?P<count>\d+) total_cycles (?P<cycles>\d+)"
    ),
    "l2_ept_stage_total": re.compile(
        r"AllCPU l2_ept_stage total count (?P<count>\d+) cycles (?P<cycles>\d+)"
    ),
    "allow_shadow_ept_mapping": re.compile(
        r"AllCPU l2_ept_stage allow_shadow_ept_mapping count (?P<count>\d+) cycles (?P<cycles>\d+)"
    ),
    "pgstate_map": re.compile(
        r"AllCPU l2_ept_stage pgstate_map count (?P<count>\d+) cycles (?P<cycles>\d+)"
    ),
    "shadow_ept_map": re.compile(
        r"AllCPU l2_ept_stage shadow_ept_map count (?P<count>\d+) cycles (?P<cycles>\d+)"
    ),
    "l2_ept_outcome_handled": re.compile(
        r"AllCPU l2_ept_outcome handled count (?P<count>\d+) cycles (?P<cycles>\d+)"
    ),
    "l2_ept_outcome_vept_miss": re.compile(
        r"AllCPU l2_ept_outcome vept_miss count (?P<count>\d+) cycles (?P<cycles>\d+)"
    ),
    "hostkvm_ioread": re.compile(
        r"HostKVM pkvm_ghc_ioread calls (?P<count>\d+) ns (?P<ns>\d+) avg_ns (?P<avg>\d+) errors (?P<errors>\d+)"
    ),
    "hostkvm_iowrite": re.compile(
        r"HostKVM pkvm_ghc_iowrite calls (?P<count>\d+) ns (?P<ns>\d+) avg_ns (?P<avg>\d+) errors (?P<errors>\d+)"
    ),
}


RELATIONS = {
    "l1_total": "top-level hyp L1 vmexit handler time",
    "l1_vmcall": "subset of l1_total",
    "host_mmio_access": "subset of l1_vmcall",
    "l2_total": "top-level hyp L2 vmexit handler time",
    "l2_vmcall": "subset of l2_total",
    "guest_iowrite": "subset of l2_vmcall, forwarded to host KVM",
    "guest_get_ve_info": "subset of l2_vmcall, handled in hyp",
    "l2_ept_violation": "subset of l2_total",
    "l2_ept_stage_total": "subset of l2_ept_violation",
    "allow_shadow_ept_mapping": "subset of l2_ept_stage_total",
    "pgstate_map": "nested inside allow_shadow_ept_mapping",
    "shadow_ept_map": "subset of l2_ept_stage_total",
    "l2_ept_outcome_handled": "outcome view of l2_ept_stage_total, not additive",
    "l2_ept_outcome_vept_miss": "outcome view of l2_ept_stage_total, not additive",
    "hostkvm_iowrite_local": "host KVM wall-time slice, diffed from cumulative counters",
    "hostkvm_ioread_local": "host KVM wall-time slice, diffed from cumulative counters",
}


DISPLAY_ORDER = [
    "l1_total",
    "l1_vmcall",
    "host_mmio_access",
    "l2_total",
    "l2_vmcall",
    "guest_iowrite",
    "guest_get_ve_info",
    "l2_ept_violation",
    "l2_ept_stage_total",
    "allow_shadow_ept_mapping",
    "pgstate_map",
    "shadow_ept_map",
    "l2_ept_outcome_handled",
    "l2_ept_outcome_vept_miss",
    "hostkvm_iowrite_local",
]


def load_text(path: Path) -> str:
    return path.read_text()


def parse_counter(text: str, key: str) -> dict[str, int]:
    match = PATTERNS[key].search(text)
    if not match:
        raise RuntimeError(f"missing {key} in trace")
    return {name: int(value) for name, value in match.groupdict().items()}


def load_fio(path: Path) -> dict[str, float]:
    data = json.loads(path.read_text())
    read = data["jobs"][0]["read"]
    return {
        "total_ios": int(read["total_ios"]),
        "clat_ns_mean": float(read["clat_ns"]["mean"]),
        "bw_bytes": float(read["bw_bytes"]),
        "iops": float(read["iops"]),
    }


def format_float(value: float, digits: int = 1) -> str:
    return f"{value:.{digits}f}"


def format_ratio(value: float) -> str:
    return f"{value * 100:.1f}%"


def metric_row(name: str, count: int, total_ns: float, total_ios: int) -> dict[str, float | int | str]:
    return {
        "name": name,
        "count": count,
        "count_per_io": count / total_ios,
        "total_ns": total_ns,
        "ns_per_io": total_ns / total_ios,
        "relation": RELATIONS[name],
    }


def analyze_workload(cfg: WorkloadConfig) -> dict[str, object]:
    fio = load_fio(cfg.fio_json)
    text = load_text(cfg.trace)

    counters = {
        key: parse_counter(text, key)
        for key in PATTERNS
        if key not in {"hostkvm_ioread", "hostkvm_iowrite"}
    }
    hostkvm_ioread = parse_counter(text, "hostkvm_ioread")
    hostkvm_iowrite = parse_counter(text, "hostkvm_iowrite")

    baseline_ioread = {"count": 0, "ns": 0}
    baseline_iowrite = {"count": 0, "ns": 0}
    if cfg.host_wall_baseline is not None:
        baseline_text = load_text(cfg.host_wall_baseline)
        baseline_ioread = parse_counter(baseline_text, "hostkvm_ioread")
        baseline_iowrite = parse_counter(baseline_text, "hostkvm_iowrite")

    hostkvm_ioread_local = {
        "count": hostkvm_ioread["count"] - baseline_ioread["count"],
        "ns": hostkvm_ioread["ns"] - baseline_ioread["ns"],
    }
    hostkvm_iowrite_local = {
        "count": hostkvm_iowrite["count"] - baseline_iowrite["count"],
        "ns": hostkvm_iowrite["ns"] - baseline_iowrite["ns"],
    }

    rows = {}
    for key, counter in counters.items():
        rows[key] = metric_row(
            key,
            counter["count"],
            counter["cycles"] * NS_PER_CYCLE,
            fio["total_ios"],
        )
    rows["hostkvm_iowrite_local"] = metric_row(
        "hostkvm_iowrite_local",
        hostkvm_iowrite_local["count"],
        float(hostkvm_iowrite_local["ns"]),
        fio["total_ios"],
    )
    rows["hostkvm_ioread_local"] = metric_row(
        "hostkvm_ioread_local",
        hostkvm_ioread_local["count"],
        float(hostkvm_ioread_local["ns"]),
        fio["total_ios"],
    )

    residual_ns = (
        cfg.m2_m1_delta_clat_ns - cfg.guest_profile_ns_per_io - cfg.crosvm_delta_ns_per_req
    )
    combined_hyp_ns_per_io = rows["l1_total"]["ns_per_io"] + rows["l2_total"]["ns_per_io"]
    observed_host_active_ns_per_io = combined_hyp_ns_per_io + rows["hostkvm_iowrite_local"]["ns_per_io"]

    return {
        "config": cfg,
        "fio": fio,
        "rows": rows,
        "residual_ns": residual_ns,
        "combined_hyp_ns_per_io": combined_hyp_ns_per_io,
        "observed_host_active_ns_per_io": observed_host_active_ns_per_io,
        "observed_vs_residual": observed_host_active_ns_per_io / residual_ns if residual_ns else 0.0,
    }


def build_report(results: list[dict[str, object]]) -> str:
    lines: list[str] = []
    lines.append("# Host 热点 `ns/io` 量化拆解（2026-03-18）")
    lines.append("")
    lines.append("## 1. 方法")
    lines.append("")
    lines.append("- `cycles -> ns` 使用 host 启动日志里的 `tsc: Detected 3187.200 MHz TSC`，即 `1 cycle = 0.313755 ns`。")
    lines.append("- `vmexit_from_l1/l2`、`host_hcall`、`guest_hcall`、`l2_ept_stage/outcome` 都来自 pKVM hyp 里的 trace 计数，属于 handler active time。")
    lines.append("- `HostKVM pkvm_ghc_ioread/iowrite` 来自 [`arch/x86/kvm/x86.c`](/home/florence/Project/pKVM-IA/arch/x86/kvm/x86.c#L10031)，源码里通过 `pkvm_host_hcall_wall_snapshot(..., false)` 输出累计值，不会自动清零。")
    lines.append("- 因此本文对 `HostKVM` wall-time 采用“相邻 snapshot 差分”得到单次 run 本地值：")
    lines.append("  - `randread-4k` = `fullchain-m2-randread4k-pkvmprof-fix2-20260318` 减去更早的 `fullchain-m2-read128k-pkvmprof-fix2-20260318`。")
    lines.append("  - `read-128k` rerun = `fullchain-m2-read128k-pkvmprof-fix2-rerun-20260318` 减去前一轮 `fullchain-m2-randread4k-pkvmprof-fix2-20260318`。")
    lines.append("- `M2-M1 delta clat`、guest 侧 `ns/io`、crosvm delta 仍沿用 2026-03-17 的同批次对照数据，用作参考分母。")
    lines.append("")
    lines.append("## 2. 总览")
    lines.append("")
    lines.append("| workload | fix2 M2 clat (ns) | same-batch M2-M1 delta clat (ns) | delta 扣除 guest+crosvm 后剩余 (ns/io) | hyp L1+L2 active (ns/io) | HostKVM iowrite wall local (ns/io) | 当前可直接量到的 host active slice (ns/io) | 占参考 residual 比例 |")
    lines.append("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
    for result in results:
        fio = result["fio"]
        cfg = result["config"]
        rows = result["rows"]
        lines.append(
            "| {name} | {clat} | {delta} | {residual} | {hyp} | {hostkvm} | {observed} | {ratio} |".format(
                name=cfg.name,
                clat=format_float(fio["clat_ns_mean"], 1),
                delta=format_float(cfg.m2_m1_delta_clat_ns, 1),
                residual=format_float(result["residual_ns"], 1),
                hyp=format_float(result["combined_hyp_ns_per_io"], 1),
                hostkvm=format_float(rows["hostkvm_iowrite_local"]["ns_per_io"], 1),
                observed=format_float(result["observed_host_active_ns_per_io"], 1),
                ratio=format_ratio(result["observed_vs_residual"]),
            )
        )
    lines.append("")
    lines.append("这个总览的含义是：")
    lines.append("")
    lines.append("- 现在已经能把 host 侧热点归一化到具体的 `ns/io`。")
    lines.append("- 但当前 trace 量到的主要是 host active handler time，而不是 host 全链路 wall-time。")
    lines.append("- 因此这些热点已经足以说明“热点在哪”，但还不足以单独吃掉端到端 residual。")
    lines.append("")
    lines.append("## 3. 逐 workload 细表")
    lines.append("")
    for idx, result in enumerate(results, start=1):
        cfg = result["config"]
        fio = result["fio"]
        rows = result["rows"]
        lines.append(f"### 3.{idx} {cfg.name}")
        lines.append("")
        lines.append(
            "- fio: `IO={}` `IOPS={}` `clat={}`".format(
                fio["total_ios"],
                format_float(fio["iops"], 1),
                format_float(fio["clat_ns_mean"], 1),
            )
        )
        lines.append(
            "- 参考 residual: `{} ns/io` = `delta clat {}` - `guest {}` - `crosvm {}`".format(
                format_float(result["residual_ns"], 1),
                format_float(cfg.m2_m1_delta_clat_ns, 1),
                format_float(cfg.guest_profile_ns_per_io, 1),
                format_float(cfg.crosvm_delta_ns_per_req, 1),
            )
        )
        lines.append("")
        lines.append("| item | count | count/io | ns/io | relation |")
        lines.append("| --- | ---: | ---: | ---: | --- |")
        for key in DISPLAY_ORDER:
            row = rows[key]
            lines.append(
                "| {item} | {count} | {count_per_io} | {ns_per_io} | {relation} |".format(
                    item=key,
                    count=row["count"],
                    count_per_io=format_float(row["count_per_io"], 3),
                    ns_per_io=format_float(row["ns_per_io"], 1),
                    relation=row["relation"],
                )
            )
        lines.append("")
        lines.append("补充观察：")
        lines.append("")
        lines.append(
            "- `host_mmio_access / l1_vmcall` = `{}`。".format(
                format_ratio(
                    rows["host_mmio_access"]["ns_per_io"] / rows["l1_vmcall"]["ns_per_io"]
                    if rows["l1_vmcall"]["ns_per_io"]
                    else 0.0
                )
            )
        )
        lines.append(
            "- `l2_ept_stage_total / l2_ept_violation` = `{}`。".format(
                format_ratio(
                    rows["l2_ept_stage_total"]["ns_per_io"] / rows["l2_ept_violation"]["ns_per_io"]
                    if rows["l2_ept_violation"]["ns_per_io"]
                    else 0.0
                )
            )
        )
        lines.append(
            "- `allow_shadow_ept_mapping / l2_ept_stage_total` = `{}`，`pgstate_map / l2_ept_stage_total` = `{}`。注意两者是嵌套关系，不可相加。".format(
                format_ratio(
                    rows["allow_shadow_ept_mapping"]["ns_per_io"] / rows["l2_ept_stage_total"]["ns_per_io"]
                    if rows["l2_ept_stage_total"]["ns_per_io"]
                    else 0.0
                ),
                format_ratio(
                    rows["pgstate_map"]["ns_per_io"] / rows["l2_ept_stage_total"]["ns_per_io"]
                    if rows["l2_ept_stage_total"]["ns_per_io"]
                    else 0.0
                ),
            )
        )
        lines.append(
            "- `handled` 与 `vept_miss` 是 `l2_ept_stage_total` 的 outcome 视图，不是 additive。它们的 `count/io` 分别是 `{}` 和 `{}`。".format(
                format_float(rows["l2_ept_outcome_handled"]["count_per_io"], 3),
                format_float(rows["l2_ept_outcome_vept_miss"]["count_per_io"], 3),
            )
        )
        lines.append("")
    lines.append("## 4. 直接能读出的结论")
    lines.append("")
    lines.append("- `read-128k` 的 `l1_total`、`l2_total`、`l2_ept_violation`、`host_mmio_access` 的 `count/io` 都显著高于 `randread-4k`。")
    lines.append("- 最明显的是 `l2_ept_violation count/io`：")
    lines.append("  - `randread-4k`: `0.116/io`")
    lines.append("  - `read-128k`: `1.004/io`")
    lines.append("- 这说明大块读在当前 pKVM 路径上，确实更频繁地触发 shadow EPT 相关处理。")
    lines.append("- `l2_ept_stage_total` 在两个 workload 中都主要落在 `allow_shadow_ept_mapping`，而 `pgstate_map` 又吃掉了其中的大部分时间，说明热点核心在“页状态检查/补图 + shadow EPT 懒建图”这一段。")
    lines.append("- `guest_hcall PKVM_GHC_IOWRITE/GET_VE_INFO` 本身在 hyp 内部都很轻；`l2 VMCALL` 的 hyp active 部分不是主耗时。")
    lines.append("- 对 `HostKVM pkvm_ghc_iowrite` 做差分后，本地 wall-time 只有：")
    lines.append("  - `randread-4k`: `174.7 ns/io`")
    lines.append("  - `read-128k`: `201.6 ns/io`")
    lines.append("- 这进一步说明：当前真正缺失的量，不是某一个已经打到的局部 handler，而是 host 侧尚未被这组 trace 覆盖的 wall-time，例如调度等待、kick/唤醒、IRQ 传播、用户态/内核态之间的排队。")
    lines.append("")
    lines.append("## 5. 与源码的对应关系")
    lines.append("")
    lines.append("- `l1_total` / `l2_total` 来自 [`trace_vmexit_start()`](/home/florence/Project/pKVM-IA/arch/x86/kvm/vmx/pkvm/hyp/trace.c#L113) 和 [`trace_vmexit_end()`](/home/florence/Project/pKVM-IA/arch/x86/kvm/vmx/pkvm/hyp/trace.c#L133)，覆盖整个 hyp vmexit handler。")
    lines.append("- `host_mmio_access` 来自 [`handle_vmcall()`](/home/florence/Project/pKVM-IA/arch/x86/kvm/vmx/pkvm/hyp/vmexit.c#L74) 内对 `PKVM_HC_MMIO_ACCESS` 的 `trace_host_hcall()`，因此它是 `L1 VMCALL` 的子集。")
    lines.append("- `guest_iowrite` / `guest_get_ve_info` 来自 [`nested_handle_vmcall()`](/home/florence/Project/pKVM-IA/arch/x86/kvm/vmx/pkvm/hyp/nested.c#L1328)，因此它们是 `L2 VMCALL` 的子集。")
    lines.append("- `l2_ept_stage_total`、`allow_shadow_ept_mapping`、`pgstate_map`、`shadow_ept_map` 来自 [`pkvm_handle_shadow_ept_violation()`](/home/florence/Project/pKVM-IA/arch/x86/kvm/vmx/pkvm/hyp/ept.c#L1014) 与 [`allow_shadow_ept_mapping()`](/home/florence/Project/pKVM-IA/arch/x86/kvm/vmx/pkvm/hyp/ept.c#L895)。")
    lines.append("- `HostKVM pkvm_ghc_iowrite` 来自 [`kvm_pkvm_hypercall()`](/home/florence/Project/pKVM-IA/arch/x86/kvm/x86.c#L10083) 的 wall-time 统计，不在 hyp `vmexit cycles` 里。")
    lines.append("")
    return "\n".join(lines)


def main() -> None:
    results = [analyze_workload(cfg) for cfg in WORKLOADS]
    report = build_report(results)
    out = Path("out/results/phase0/host-hotspot-nsio-breakdown-20260318.md")
    out.write_text(report + "\n")
    print(out)


if __name__ == "__main__":
    main()
