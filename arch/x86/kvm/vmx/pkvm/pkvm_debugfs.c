/*
 * SPDX-License-Identifier: GPL-2.0
 * Copyright (C) 2022 Intel Corporation
 */
#include <linux/debugfs.h>
#include <linux/atomic.h>
#include <asm/vmx.h>
#include <asm/kvm_para.h>
#include <pkvm_trace.h>
#include <pkvm_debugfs.h>

static atomic64_t pkvm_fast_mmio_iowrite_total = ATOMIC64_INIT(0);
static atomic64_t pkvm_fast_mmio_iowrite_fast = ATOMIC64_INIT(0);
static atomic64_t pkvm_fast_mmio_iowrite_fallback = ATOMIC64_INIT(0);
static atomic64_t pkvm_fast_mmio_iowrite_kernel = ATOMIC64_INIT(0);
static atomic64_t pkvm_fast_mmio_iowrite_userspace = ATOMIC64_INIT(0);
static atomic64_t pkvm_fast_mmio_notify_hcall_total = ATOMIC64_INIT(0);
static atomic64_t pkvm_fast_mmio_notify_hcall_fast = ATOMIC64_INIT(0);
static atomic64_t pkvm_fast_mmio_notify_hcall_fallback = ATOMIC64_INIT(0);
static atomic64_t pkvm_fast_mmio_notify_hcall_kernel = ATOMIC64_INIT(0);
static atomic64_t pkvm_fast_mmio_notify_hcall_userspace = ATOMIC64_INIT(0);
static atomic64_t pkvm_fast_mmio_ioread_total = ATOMIC64_INIT(0);
static bool pkvm_fast_mmio_notify_enable;
static bool pkvm_fast_mmio_notify_stats_enable;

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

	memset(&pkvm_perf.l1data, 0, sizeof(struct perf_data));
	memset(&pkvm_perf.l2data, 0, sizeof(struct perf_data));

	for (cpu = 0; cpu < num_possible_cpus(); cpu++) {
		perf = &hvcpu_perf[cpu];

		__pkvm_vmexit_perf_dump_percpu(perf, &pkvm_perf, false);
		__pkvm_vmexit_perf_dump_percpu(perf, &pkvm_perf, true);
	}

	__pkvm_vmexit_perf_dump_summary(&pkvm_perf, false);
	__pkvm_vmexit_perf_dump_summary(&pkvm_perf, true);
}

static int dump_vmexit_trace(void *data, u64 *val)
{
	struct vmexit_perf_dump *hvcpu_perf;
	unsigned long size = sizeof(struct vmexit_perf_dump) * num_possible_cpus();

	hvcpu_perf = alloc_pages_exact(size, GFP_KERNEL_ACCOUNT);

	kvm_hypercall2(PKVM_HC_DUMP_VMEXIT_TRACE, __pa(hvcpu_perf), size);
	barrier();

	pkvm_dump_vmexit_trace(hvcpu_perf);

	free_pages_exact(hvcpu_perf, size);

	*val = 0;
	return 0;
}
DEFINE_SIMPLE_ATTRIBUTE(dump_vmexit_trace_fops, dump_vmexit_trace, NULL, "%llu\n");

bool pkvm_fast_mmio_notify_enabled(void)
{
	return READ_ONCE(pkvm_fast_mmio_notify_enable);
}

bool pkvm_fast_mmio_notify_stats_enabled(void)
{
	return READ_ONCE(pkvm_fast_mmio_notify_stats_enable);
}

void pkvm_fast_mmio_notify_account_iowrite(bool fast_hit, bool userspace_exit)
{
	if (!pkvm_fast_mmio_notify_stats_enabled())
		return;

	atomic64_inc(&pkvm_fast_mmio_iowrite_total);
	if (fast_hit)
		atomic64_inc(&pkvm_fast_mmio_iowrite_fast);
	else
		atomic64_inc(&pkvm_fast_mmio_iowrite_fallback);

	if (userspace_exit)
		atomic64_inc(&pkvm_fast_mmio_iowrite_userspace);
	else
		atomic64_inc(&pkvm_fast_mmio_iowrite_kernel);
}

void pkvm_fast_mmio_notify_account_ioread(void)
{
	if (!pkvm_fast_mmio_notify_stats_enabled())
		return;

	atomic64_inc(&pkvm_fast_mmio_ioread_total);
}

void pkvm_fast_mmio_notify_account_notify_hcall(bool fast_hit, bool userspace_exit)
{
	if (!pkvm_fast_mmio_notify_stats_enabled())
		return;

	atomic64_inc(&pkvm_fast_mmio_notify_hcall_total);
	if (fast_hit)
		atomic64_inc(&pkvm_fast_mmio_notify_hcall_fast);
	else
		atomic64_inc(&pkvm_fast_mmio_notify_hcall_fallback);

	if (userspace_exit)
		atomic64_inc(&pkvm_fast_mmio_notify_hcall_userspace);
	else
		atomic64_inc(&pkvm_fast_mmio_notify_hcall_kernel);
}

static int set_fast_mmio_notify(void *data, u64 val)
{
	WRITE_ONCE(pkvm_fast_mmio_notify_enable, !!val);
	atomic64_set(&pkvm_fast_mmio_iowrite_total, 0);
	atomic64_set(&pkvm_fast_mmio_iowrite_fast, 0);
	atomic64_set(&pkvm_fast_mmio_iowrite_fallback, 0);
	atomic64_set(&pkvm_fast_mmio_iowrite_kernel, 0);
	atomic64_set(&pkvm_fast_mmio_iowrite_userspace, 0);
	atomic64_set(&pkvm_fast_mmio_notify_hcall_total, 0);
	atomic64_set(&pkvm_fast_mmio_notify_hcall_fast, 0);
	atomic64_set(&pkvm_fast_mmio_notify_hcall_fallback, 0);
	atomic64_set(&pkvm_fast_mmio_notify_hcall_kernel, 0);
	atomic64_set(&pkvm_fast_mmio_notify_hcall_userspace, 0);
	atomic64_set(&pkvm_fast_mmio_ioread_total, 0);
	return 0;
}
DEFINE_SIMPLE_ATTRIBUTE(set_fast_mmio_notify_fops, NULL, set_fast_mmio_notify, "%llu\n");

static int set_fast_mmio_notify_stats(void *data, u64 val)
{
	WRITE_ONCE(pkvm_fast_mmio_notify_stats_enable, !!val);
	atomic64_set(&pkvm_fast_mmio_iowrite_total, 0);
	atomic64_set(&pkvm_fast_mmio_iowrite_fast, 0);
	atomic64_set(&pkvm_fast_mmio_iowrite_fallback, 0);
	atomic64_set(&pkvm_fast_mmio_iowrite_kernel, 0);
	atomic64_set(&pkvm_fast_mmio_iowrite_userspace, 0);
	atomic64_set(&pkvm_fast_mmio_notify_hcall_total, 0);
	atomic64_set(&pkvm_fast_mmio_notify_hcall_fast, 0);
	atomic64_set(&pkvm_fast_mmio_notify_hcall_fallback, 0);
	atomic64_set(&pkvm_fast_mmio_notify_hcall_kernel, 0);
	atomic64_set(&pkvm_fast_mmio_notify_hcall_userspace, 0);
	atomic64_set(&pkvm_fast_mmio_ioread_total, 0);
	return 0;
}
DEFINE_SIMPLE_ATTRIBUTE(set_fast_mmio_notify_stats_fops, NULL,
			set_fast_mmio_notify_stats, "%llu\n");

static ssize_t dump_fast_mmio_notify_read(struct file *file, char __user *user_buf,
					  size_t count, loff_t *ppos)
{
	char buf[256];
	int len;
	u64 total = atomic64_read(&pkvm_fast_mmio_iowrite_total);
	u64 fast = atomic64_read(&pkvm_fast_mmio_iowrite_fast);
	u64 fallback = atomic64_read(&pkvm_fast_mmio_iowrite_fallback);
	u64 kernel = atomic64_read(&pkvm_fast_mmio_iowrite_kernel);
	u64 userspace = atomic64_read(&pkvm_fast_mmio_iowrite_userspace);
	u64 notify_total = atomic64_read(&pkvm_fast_mmio_notify_hcall_total);
	u64 notify_fast = atomic64_read(&pkvm_fast_mmio_notify_hcall_fast);
	u64 notify_fallback = atomic64_read(&pkvm_fast_mmio_notify_hcall_fallback);
	u64 notify_kernel = atomic64_read(&pkvm_fast_mmio_notify_hcall_kernel);
	u64 notify_userspace = atomic64_read(&pkvm_fast_mmio_notify_hcall_userspace);
	u64 ioread = atomic64_read(&pkvm_fast_mmio_ioread_total);

	len = scnprintf(buf, sizeof(buf),
			"enabled %u\n"
			"iowrite_total %llu\n"
			"iowrite_fast %llu\n"
			"iowrite_fallback %llu\n"
			"iowrite_kernel %llu\n"
			"iowrite_userspace %llu\n"
			"notify_hcall_total %llu\n"
			"notify_hcall_fast %llu\n"
			"notify_hcall_fallback %llu\n"
			"notify_hcall_kernel %llu\n"
			"notify_hcall_userspace %llu\n"
			"ioread_total %llu\n",
			pkvm_fast_mmio_notify_enabled() ? 1 : 0,
			total, fast, fallback, kernel, userspace,
			notify_total, notify_fast, notify_fallback,
			notify_kernel, notify_userspace, ioread);

	return simple_read_from_buffer(user_buf, count, ppos, buf, len);
}

static const struct file_operations dump_fast_mmio_notify_fops = {
		.owner = THIS_MODULE,
		.read = dump_fast_mmio_notify_read,
		.llseek = default_llseek,
	};

struct debugfs_item {
	const char *name;
	umode_t mode;
	const  struct file_operations *fops;
	struct dentry *dentry;
};

struct debugfs_item debugfs_files[] = {
	{ "set_vmexit_trace", 0222, &set_vmexit_trace_fops},
	{ "dump_vmexit_trace", 0444, &dump_vmexit_trace_fops},
	{ "set_fast_mmio_notify", 0222, &set_fast_mmio_notify_fops},
	{ "set_fast_mmio_notify_stats", 0222, &set_fast_mmio_notify_stats_fops},
	{ "dump_fast_mmio_notify", 0444, &dump_fast_mmio_notify_fops},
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
