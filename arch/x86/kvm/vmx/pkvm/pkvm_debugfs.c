/*
 * SPDX-License-Identifier: GPL-2.0
 * Copyright (C) 2022 Intel Corporation
 */
#include <linux/debugfs.h>
#include <asm/vmx.h>
#include <asm/kvm_para.h>
#include <asm/div64.h>
#include <pkvm_trace.h>
#include <pkvm_debugfs.h>

static void set_vmexit_trace_func(void *data)
{
	u64 val;

	if (!data)
		return;

	val = *(u64 *)data;
	kvm_hypercall1(PKVM_HC_SET_VMEXIT_TRACE, val);
}

static int set_vmexit_trace(void *data, u64 val)
{
	int cpu;

	for_each_possible_cpu(cpu)
		smp_call_function_single(cpu, set_vmexit_trace_func, &val, true);

	return 0;
}
DEFINE_SIMPLE_ATTRIBUTE(set_vmexit_trace_fops, NULL, set_vmexit_trace, "%llu\n");

static struct trace_print_flags vmexit_reasons[] = { VMX_EXIT_REASONS, { -1, NULL }};

static const char *get_vmexit_reason(int index)
{
	struct trace_print_flags *p = vmexit_reasons;

	while (p->name) {
		if (p->mask == index)
			return p->name;
		p++;
	}

	return NULL;
}

static const char * const pkvm_host_hcall_names[PKVM_TRACE_HOST_HC_MAX] = {
	[PKVM_TRACE_HOST_HC_SET_VMEXIT_TRACE] = "PKVM_HC_SET_VMEXIT_TRACE",
	[PKVM_TRACE_HOST_HC_DUMP_VMEXIT_TRACE] = "PKVM_HC_DUMP_VMEXIT_TRACE",
	[PKVM_TRACE_HOST_HC_INIT_FINALISE] = "PKVM_HC_INIT_FINALISE",
	[PKVM_TRACE_HOST_HC_INIT_SHADOW_VM] = "PKVM_HC_INIT_SHADOW_VM",
	[PKVM_TRACE_HOST_HC_INIT_SHADOW_VCPU] = "PKVM_HC_INIT_SHADOW_VCPU",
	[PKVM_TRACE_HOST_HC_FINALIZE_SHADOW_VM] = "PKVM_HC_FINALIZE_SHADOW_VM",
	[PKVM_TRACE_HOST_HC_TEARDOWN_SHADOW_VM] = "PKVM_HC_TEARDOWN_SHADOW_VM",
	[PKVM_TRACE_HOST_HC_TEARDOWN_SHADOW_VCPU] = "PKVM_HC_TEARDOWN_SHADOW_VCPU",
	[PKVM_TRACE_HOST_HC_MMIO_ACCESS] = "PKVM_HC_MMIO_ACCESS",
	[PKVM_TRACE_HOST_HC_ACTIVATE_IOMMU] = "PKVM_HC_ACTIVATE_IOMMU",
	[PKVM_TRACE_HOST_HC_TLB_REMOTE_FLUSH_RANGE] = "PKVM_HC_TLB_REMOTE_FLUSH_RANGE",
	[PKVM_TRACE_HOST_HC_SET_MMIO_VE] = "PKVM_HC_SET_MMIO_VE",
	[PKVM_TRACE_HOST_HC_ADD_PTDEV] = "PKVM_HC_ADD_PTDEV",
	[PKVM_TRACE_HOST_HC_UNKNOWN] = "UNKNOWN",
};

static const char * const pkvm_guest_hcall_names[PKVM_TRACE_GHC_MAX] = {
	[PKVM_TRACE_GHC_SHARE_MEM] = "PKVM_GHC_SHARE_MEM",
	[PKVM_TRACE_GHC_UNSHARE_MEM] = "PKVM_GHC_UNSHARE_MEM",
	[PKVM_TRACE_GHC_IOREAD] = "PKVM_GHC_IOREAD",
	[PKVM_TRACE_GHC_IOWRITE] = "PKVM_GHC_IOWRITE",
	[PKVM_TRACE_GHC_GET_VE_INFO] = "PKVM_GHC_GET_VE_INFO",
	[PKVM_TRACE_GHC_UNKNOWN] = "UNKNOWN",
};

static const char * const pkvm_l2_ept_stage_names[PKVM_TRACE_L2_EPT_MAX] = {
	[PKVM_TRACE_L2_EPT_TOTAL] = "total",
	[PKVM_TRACE_L2_EPT_ALLOW_MAP] = "allow_shadow_ept_mapping",
	[PKVM_TRACE_L2_EPT_POPULATE_PGSTATE] = "populate_pgstate",
	[PKVM_TRACE_L2_EPT_PGSTATE_MAP] = "pgstate_map",
	[PKVM_TRACE_L2_EPT_SEPT_MAP] = "shadow_ept_map",
};

static const char * const pkvm_l2_ept_outcome_names[PKVM_TRACE_L2_EPT_OUTCOME_MAX] = {
	[PKVM_TRACE_L2_EPT_OUTCOME_HANDLED] = "handled",
	[PKVM_TRACE_L2_EPT_OUTCOME_VEPT_MISS] = "vept_miss",
	[PKVM_TRACE_L2_EPT_OUTCOME_ACCESS_VIOLATION] = "guest_ept_access_violation",
	[PKVM_TRACE_L2_EPT_OUTCOME_RSVD_MISCONFIG] = "rsvd_or_misconfig",
	[PKVM_TRACE_L2_EPT_OUTCOME_ALLOW_MAP_FAILED] = "allow_map_failed",
	[PKVM_TRACE_L2_EPT_OUTCOME_SEPT_MAP_FAILED] = "shadow_ept_map_failed",
	[PKVM_TRACE_L2_EPT_OUTCOME_INTERRUPT_PENDING] = "interrupt_pending_fallback",
	[PKVM_TRACE_L2_EPT_OUTCOME_HOST_EPT_MMIO] = "host_ept_mmio_or_map",
	[PKVM_TRACE_L2_EPT_OUTCOME_HOST_EPT_RETRY] = "host_ept_retry",
	[PKVM_TRACE_L2_EPT_OUTCOME_HOST_EPT_ERROR] = "host_ept_error",
};

static void pkvm_dump_detail_summary(struct pkvm_detail_trace_data *detail)
{
	int i;

	for (i = 0; i < PKVM_TRACE_HOST_HC_MAX; i++) {
		struct pkvm_trace_counter *counter = &detail->host_hcalls[i];

		if (!counter->count)
			continue;

		pr_info("AllCPU host_hcall %s count %llu cycles %llu avg_cycles %llu\n",
			pkvm_host_hcall_names[i], counter->count,
			counter->cycles, div64_u64(counter->cycles, counter->count));
	}

	for (i = 0; i < PKVM_TRACE_GHC_MAX; i++) {
		struct pkvm_trace_counter *total = &detail->guest_hcalls[i];
		struct pkvm_trace_counter *handled = &detail->guest_hcalls_hyp_handled[i];
		struct pkvm_trace_counter *forwarded = &detail->guest_hcalls_forwarded[i];

		if (!total->count)
			continue;

		pr_info("AllCPU guest_hcall %s total_count %llu total_cycles %llu hyp_handled_count %llu hyp_handled_cycles %llu forwarded_count %llu forwarded_cycles %llu\n",
			pkvm_guest_hcall_names[i], total->count,
			total->cycles, handled->count, handled->cycles,
			forwarded->count, forwarded->cycles);
	}

	for (i = 0; i < PKVM_TRACE_L2_EPT_MAX; i++) {
		struct pkvm_trace_counter *counter = &detail->l2_ept_stages[i];

		if (!counter->count)
			continue;

		pr_info("AllCPU l2_ept_stage %s count %llu cycles %llu avg_cycles %llu\n",
			pkvm_l2_ept_stage_names[i], counter->count,
			counter->cycles, div64_u64(counter->cycles, counter->count));
	}

	for (i = 0; i < PKVM_TRACE_L2_EPT_OUTCOME_MAX; i++) {
		struct pkvm_trace_counter *counter = &detail->l2_ept_outcomes[i];

		if (!counter->count)
			continue;

		pr_info("AllCPU l2_ept_outcome %s count %llu cycles %llu avg_cycles %llu\n",
			pkvm_l2_ept_outcome_names[i], counter->count,
			counter->cycles, div64_u64(counter->cycles, counter->count));
	}
}

static void pkvm_trace_counter_sum(struct pkvm_trace_counter *dst,
				   const struct pkvm_trace_counter *src)
{
	dst->count += src->count;
	dst->cycles += src->cycles;
}

static void pkvm_detail_trace_sum(struct pkvm_detail_trace_data *dst,
				  const struct pkvm_detail_trace_data *src)
{
	int i;

	for (i = 0; i < PKVM_TRACE_HOST_HC_MAX; i++)
		pkvm_trace_counter_sum(&dst->host_hcalls[i], &src->host_hcalls[i]);

	for (i = 0; i < PKVM_TRACE_GHC_MAX; i++) {
		pkvm_trace_counter_sum(&dst->guest_hcalls[i], &src->guest_hcalls[i]);
		pkvm_trace_counter_sum(&dst->guest_hcalls_hyp_handled[i],
				       &src->guest_hcalls_hyp_handled[i]);
		pkvm_trace_counter_sum(&dst->guest_hcalls_forwarded[i],
				       &src->guest_hcalls_forwarded[i]);
	}

	for (i = 0; i < PKVM_TRACE_L2_EPT_MAX; i++)
		pkvm_trace_counter_sum(&dst->l2_ept_stages[i], &src->l2_ept_stages[i]);

	for (i = 0; i < PKVM_TRACE_L2_EPT_OUTCOME_MAX; i++)
		pkvm_trace_counter_sum(&dst->l2_ept_outcomes[i],
				       &src->l2_ept_outcomes[i]);
}

static void __pkvm_vmexit_perf_dump_percpu(struct vmexit_perf_dump *perf,
					   struct vmexit_perf_dump *count,
					   bool dump_l2)
{
	struct perf_data *perf_data, *count_perf_data;
	int cpu = perf->cpu;
	int i;

	if (dump_l2) {
		perf_data = &perf->l2data;
		count_perf_data = count ? &count->l2data : NULL;
	} else {
		perf_data = &perf->l1data;
		count_perf_data = count ? &count->l1data : NULL;
	}

	for (i = 0 ; i < 74; i++) {
		if (!perf_data->data.reasons[i])
			continue;

		pr_info("CPU%d vmexit_from_%s reason %s %lld cycles %lld each-handler-cycle %lld\n",
			  cpu, dump_l2 ? "l2" : "l1", get_vmexit_reason(i),
			  perf_data->data.reasons[i], perf_data->data.cycles[i],
			  perf_data->data.cycles[i] / perf_data->data.reasons[i]);

		if (count_perf_data) {
			count_perf_data->data.reasons[i] += perf_data->data.reasons[i];
			count_perf_data->data.cycles[i] += perf_data->data.cycles[i];
		}

		if (need_resched())
			cond_resched();
	}

	if (perf_data->data.total_count) {
		pr_info("CPU%d total_vmexit_from_%s %lld total_cycles %lld\n",
			  cpu, dump_l2 ? "l2" : "l1",
			  perf_data->data.total_count,
			  perf_data->data.total_cycles);
		memset(perf_data, 0, sizeof(struct perf_data));
	}
}

static void __pkvm_vmexit_perf_dump_summary(struct vmexit_perf_dump *perf, bool dump_l2)
{
	struct perf_data *perf_data;
	int i;

	if (dump_l2)
		perf_data = &perf->l2data;
	else
		perf_data = &perf->l1data;

	for (i = 0 ; i < 74; i++) {
		if (!perf_data->data.reasons[i])
			continue;

		pr_info("AllCPU: vmexit_from_%s reason %s %lld cycles %lld each-handler-cycle %lld\n",
			  dump_l2 ? "l2" : "l1", get_vmexit_reason(i),
			  perf_data->data.reasons[i], perf_data->data.cycles[i],
			  perf_data->data.cycles[i] / perf_data->data.reasons[i]);

		perf_data->data.total_count += perf_data->data.reasons[i];
		perf_data->data.total_cycles += perf_data->data.cycles[i];

		if (need_resched())
			cond_resched();
	}

	pr_info("AllCPU: total_vmexit_from_%s %lld total_cycles %lld\n",
		  dump_l2 ? "l2" : "l1",
		  perf_data->data.total_count,
		  perf_data->data.total_cycles);
}

static struct vmexit_perf_dump pkvm_perf;
static void pkvm_dump_vmexit_trace(struct vmexit_perf_dump *hvcpu_perf)
{
	struct vmexit_perf_dump *perf;
	int cpu;

	memset(&pkvm_perf, 0, sizeof(pkvm_perf));

	for (cpu = 0; cpu < num_possible_cpus(); cpu++) {
		perf = &hvcpu_perf[cpu];

		__pkvm_vmexit_perf_dump_percpu(perf, &pkvm_perf, false);
		__pkvm_vmexit_perf_dump_percpu(perf, &pkvm_perf, true);
		pkvm_detail_trace_sum(&pkvm_perf.detail, &perf->detail);
	}

	__pkvm_vmexit_perf_dump_summary(&pkvm_perf, false);
	__pkvm_vmexit_perf_dump_summary(&pkvm_perf, true);
	pkvm_dump_detail_summary(&pkvm_perf.detail);
}

static int dump_vmexit_trace(void *data, u64 *val)
{
	struct vmexit_perf_dump *hvcpu_perf;
	struct pkvm_host_hcall_wall_profile_dump host_wall = {};
	unsigned long size = sizeof(struct vmexit_perf_dump) * num_possible_cpus();

	hvcpu_perf = alloc_pages_exact(size, GFP_KERNEL_ACCOUNT);

	kvm_hypercall2(PKVM_HC_DUMP_VMEXIT_TRACE, __pa(hvcpu_perf), size);
	barrier();

	pkvm_dump_vmexit_trace(hvcpu_perf);
	pkvm_host_hcall_wall_snapshot(&host_wall, false);
	pr_info("HostKVM pkvm_ghc_ioread calls %llu ns %llu avg_ns %llu errors %llu\n",
		host_wall.ioread_calls, host_wall.ioread_ns,
		host_wall.ioread_calls ? div64_u64(host_wall.ioread_ns, host_wall.ioread_calls) : 0,
		host_wall.ioread_errors);
	pr_info("HostKVM pkvm_ghc_iowrite calls %llu ns %llu avg_ns %llu errors %llu\n",
		host_wall.iowrite_calls, host_wall.iowrite_ns,
		host_wall.iowrite_calls ? div64_u64(host_wall.iowrite_ns, host_wall.iowrite_calls) : 0,
		host_wall.iowrite_errors);

	free_pages_exact(hvcpu_perf, size);

	*val = 0;
	return 0;
}
DEFINE_SIMPLE_ATTRIBUTE(dump_vmexit_trace_fops, dump_vmexit_trace, NULL, "%llu\n");

struct debugfs_item {
	const char *name;
	umode_t mode;
	const  struct file_operations *fops;
	struct dentry *dentry;
};

struct debugfs_item debugfs_files[] = {
	{ "set_vmexit_trace", 0222, &set_vmexit_trace_fops},
	{ "dump_vmexit_trace", 0444, &dump_vmexit_trace_fops},
	{ NULL }
};

static struct dentry *debugfs_dir;

void pkvm_init_debugfs(void)
{
	struct debugfs_item *p;

	debugfs_dir = debugfs_create_dir("pkvm", NULL);
	if (IS_ERR_OR_NULL(debugfs_dir)) {
		pr_err("MCP_TEST: Can't create debugfs root entry\n");
		goto failed_dir;
	}

	for (p = debugfs_files; p->name; ++p) {
		p->dentry = debugfs_create_file(p->name, p->mode,
						debugfs_dir,
						NULL, p->fops);
		if (IS_ERR_OR_NULL(p->dentry))
			goto out_dir;
	}

	return;

out_dir:
	for (p = debugfs_files; p->dentry; ++p) {
		debugfs_remove(p->dentry);
		p->dentry = NULL;
	}
	debugfs_remove(debugfs_dir);
failed_dir:
	debugfs_dir = NULL;
}
