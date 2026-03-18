/*
 * SPDX-License-Identifier: GPL-2.0
 * Copyright (C) 2022 Intel Corporation
 */
#include <linux/kvm_host.h>
#include <asm/pkvm_spinlock.h>
#include <pkvm.h>
#include "cpu.h"
#include "trace.h"

/*
 * memset/memcpy can be re-defined by include/linux/fortify-string.h, which
 * may introduce additional linux kernel symbols. Undefine them to force
 * use the implementation in pkvm/hyp/lib/
 * */
#undef memset
#undef memcpy

struct vmexit_perf {
	struct perf_data l1data;
	struct perf_data l2data;
	struct pkvm_detail_trace_data detail;
	struct perf_data *cur;
	bool on;
	bool start;
	int cpu;
	pkvm_spinlock_t lock;
};
static struct vmexit_perf hvcpu_perf[CONFIG_NR_CPUS];

static inline unsigned long long pkvm_rdtsc_ordered(void)
{
	DECLARE_ARGS(val, low, high);

	asm volatile("lfence;rdtsc" : EAX_EDX_RET(val, low, high));

	return EAX_EDX_VAL(val, low, high);
}

static inline struct vmexit_perf *trace_cur_perf(void)
{
	return &hvcpu_perf[get_pcpu_id()];
}

static inline void trace_counter_add(struct pkvm_trace_counter *counter, u64 cycles)
{
	counter->count++;
	counter->cycles += cycles;
}

static int host_hcall_slot(u64 nr)
{
	switch (nr) {
	case PKVM_HC_SET_VMEXIT_TRACE:
		return PKVM_TRACE_HOST_HC_SET_VMEXIT_TRACE;
	case PKVM_HC_DUMP_VMEXIT_TRACE:
		return PKVM_TRACE_HOST_HC_DUMP_VMEXIT_TRACE;
	case PKVM_HC_INIT_FINALISE:
		return PKVM_TRACE_HOST_HC_INIT_FINALISE;
	case PKVM_HC_INIT_SHADOW_VM:
		return PKVM_TRACE_HOST_HC_INIT_SHADOW_VM;
	case PKVM_HC_INIT_SHADOW_VCPU:
		return PKVM_TRACE_HOST_HC_INIT_SHADOW_VCPU;
	case PKVM_HC_FINALIZE_SHADOW_VM:
		return PKVM_TRACE_HOST_HC_FINALIZE_SHADOW_VM;
	case PKVM_HC_TEARDOWN_SHADOW_VM:
		return PKVM_TRACE_HOST_HC_TEARDOWN_SHADOW_VM;
	case PKVM_HC_TEARDOWN_SHADOW_VCPU:
		return PKVM_TRACE_HOST_HC_TEARDOWN_SHADOW_VCPU;
	case PKVM_HC_MMIO_ACCESS:
		return PKVM_TRACE_HOST_HC_MMIO_ACCESS;
	case PKVM_HC_ACTIVATE_IOMMU:
		return PKVM_TRACE_HOST_HC_ACTIVATE_IOMMU;
	case PKVM_HC_TLB_REMOTE_FLUSH_RANGE:
		return PKVM_TRACE_HOST_HC_TLB_REMOTE_FLUSH_RANGE;
	case PKVM_HC_SET_MMIO_VE:
		return PKVM_TRACE_HOST_HC_SET_MMIO_VE;
	case PKVM_HC_ADD_PTDEV:
		return PKVM_TRACE_HOST_HC_ADD_PTDEV;
	default:
		return PKVM_TRACE_HOST_HC_UNKNOWN;
	}
}

static int guest_hcall_slot(u64 nr)
{
	switch (nr) {
	case PKVM_GHC_SHARE_MEM:
		return PKVM_TRACE_GHC_SHARE_MEM;
	case PKVM_GHC_UNSHARE_MEM:
		return PKVM_TRACE_GHC_UNSHARE_MEM;
	case PKVM_GHC_IOREAD:
		return PKVM_TRACE_GHC_IOREAD;
	case PKVM_GHC_IOWRITE:
		return PKVM_TRACE_GHC_IOWRITE;
	case PKVM_GHC_GET_VE_INFO:
		return PKVM_TRACE_GHC_GET_VE_INFO;
	default:
		return PKVM_TRACE_GHC_UNKNOWN;
	}
}

bool trace_vmexit_enabled(void)
{
	return trace_cur_perf()->on;
}

u64 trace_read_cycles(void)
{
	return pkvm_rdtsc_ordered();
}

void trace_vmexit_start(struct kvm_vcpu *vcpu, bool nested_vmexit)
{
	int cpu = vcpu->cpu;
	struct vmexit_perf *perf = &hvcpu_perf[cpu];

	if (!perf->on)
		return;

	perf->start = true;
	perf->cpu = cpu;
	if (nested_vmexit)
		perf->cur = &perf->l2data;
	else
		perf->cur = &perf->l1data;

	pkvm_spin_lock(&perf->lock);
	perf->cur->tsc = pkvm_rdtsc_ordered();
	pkvm_spin_unlock(&perf->lock);
}

void trace_vmexit_end(struct kvm_vcpu *vcpu, u32 index)
{
	int cpu = vcpu->cpu;
	struct vmexit_perf *perf = &hvcpu_perf[cpu];
	struct perf_data *perf_data = perf->cur;
	unsigned long long cycles;

	if (!perf->on || !perf->start || !perf_data)
		return;

	pkvm_spin_lock(&perf->lock);
	cycles = pkvm_rdtsc_ordered() - perf_data->tsc;
	perf_data->data.cycles[index] += cycles;
	perf_data->data.total_cycles += cycles;
	perf_data->data.total_count++;
	perf_data->data.reasons[index]++;
	pkvm_spin_unlock(&perf->lock);
}

void trace_host_hcall(u64 nr, u64 cycles)
{
	struct vmexit_perf *perf;
	int slot;

	if (!trace_vmexit_enabled())
		return;

	perf = trace_cur_perf();
	slot = host_hcall_slot(nr);
	pkvm_spin_lock(&perf->lock);
	trace_counter_add(&perf->detail.host_hcalls[slot], cycles);
	pkvm_spin_unlock(&perf->lock);
}

void trace_guest_hcall(u64 nr, bool handled_in_hyp, u64 cycles)
{
	struct vmexit_perf *perf;
	int slot;

	if (!trace_vmexit_enabled())
		return;

	perf = trace_cur_perf();
	slot = guest_hcall_slot(nr);
	pkvm_spin_lock(&perf->lock);
	trace_counter_add(&perf->detail.guest_hcalls[slot], cycles);
	if (handled_in_hyp)
		trace_counter_add(&perf->detail.guest_hcalls_hyp_handled[slot], cycles);
	else
		trace_counter_add(&perf->detail.guest_hcalls_forwarded[slot], cycles);
	pkvm_spin_unlock(&perf->lock);
}

void trace_l2_ept_stage(enum pkvm_trace_l2_ept_stage_id id, u64 cycles)
{
	struct vmexit_perf *perf;

	if (!trace_vmexit_enabled() || id >= PKVM_TRACE_L2_EPT_MAX)
		return;

	perf = trace_cur_perf();
	pkvm_spin_lock(&perf->lock);
	trace_counter_add(&perf->detail.l2_ept_stages[id], cycles);
	pkvm_spin_unlock(&perf->lock);
}

void trace_l2_ept_outcome(enum pkvm_trace_l2_ept_outcome_id id, u64 cycles)
{
	struct vmexit_perf *perf;

	if (!trace_vmexit_enabled() || id >= PKVM_TRACE_L2_EPT_OUTCOME_MAX)
		return;

	perf = trace_cur_perf();
	pkvm_spin_lock(&perf->lock);
	trace_counter_add(&perf->detail.l2_ept_outcomes[id], cycles);
	pkvm_spin_unlock(&perf->lock);
}

void pkvm_handle_set_vmexit_trace(struct kvm_vcpu *vcpu, bool en)
{
	int cpu = vcpu->cpu;
	struct vmexit_perf *perf = &hvcpu_perf[cpu];

	if (en && !perf->on) {
		perf->on = true;
		pkvm_dbg("%s: CPU%d enable vmexit_trace\n", __func__, cpu);
		memset(&perf->l1data, 0, sizeof(struct perf_data));
		memset(&perf->l2data, 0, sizeof(struct perf_data));
		memset(&perf->detail, 0, sizeof(struct pkvm_detail_trace_data));
		return;
	}

	if (!en && perf->on) {
		perf->on = false;
		perf->start = false;
		pkvm_dbg("%s: CPU%d disable vmexit_trace\n", __func__, cpu);
		return;
	}
}

void pkvm_handle_dump_vmexit_trace(unsigned long pa, unsigned long size)
{
	void *out = pkvm_phys_to_virt(pa);
	struct pkvm_host_vcpu *p;
	struct vmexit_perf *perf;
	int cpu, index;

	for (index = 0; index < CONFIG_NR_CPUS; index++) {
		p = pkvm_hyp->host_vm.host_vcpus[index];
		if (!p)
			continue;

		cpu = p->vmx.vcpu.cpu;
		perf = &hvcpu_perf[cpu];

		pkvm_spin_lock(&perf->lock);
		if (size >= sizeof(struct vmexit_perf_dump)) {
			struct vmexit_perf_dump *dump = out;

			memcpy(&dump->l1data, &perf->l1data, sizeof(struct perf_data));
			memcpy(&dump->l2data, &perf->l2data, sizeof(struct perf_data));
			memcpy(&dump->detail, &perf->detail,
			       sizeof(struct pkvm_detail_trace_data));
			dump->cpu = perf->cpu;
			out += sizeof(struct vmexit_perf_dump);
			size -= sizeof(struct vmexit_perf_dump);
		}
		pkvm_spin_unlock(&perf->lock);
	}
}
