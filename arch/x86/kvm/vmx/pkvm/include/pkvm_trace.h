/*
 * SPDX-License-Identifier: GPL-2.0
 * Copyright (C) 2022 Intel Corporation
 */
#ifndef _PKVM_TRACE_H_
#define _PKVM_TRACE_H_

#include <linux/types.h>

struct vmexit_data {
	u64 total_count;
	u64 total_cycles;
	u64 reasons[74];
	u64 cycles[74];
};

struct perf_data {
	struct vmexit_data data;
	unsigned long long tsc;
};

struct pkvm_trace_counter {
	u64 count;
	u64 cycles;
};

enum pkvm_trace_host_hcall_id {
	PKVM_TRACE_HOST_HC_SET_VMEXIT_TRACE = 0,
	PKVM_TRACE_HOST_HC_DUMP_VMEXIT_TRACE,
	PKVM_TRACE_HOST_HC_INIT_FINALISE,
	PKVM_TRACE_HOST_HC_INIT_SHADOW_VM,
	PKVM_TRACE_HOST_HC_INIT_SHADOW_VCPU,
	PKVM_TRACE_HOST_HC_FINALIZE_SHADOW_VM,
	PKVM_TRACE_HOST_HC_TEARDOWN_SHADOW_VM,
	PKVM_TRACE_HOST_HC_TEARDOWN_SHADOW_VCPU,
	PKVM_TRACE_HOST_HC_MMIO_ACCESS,
	PKVM_TRACE_HOST_HC_ACTIVATE_IOMMU,
	PKVM_TRACE_HOST_HC_TLB_REMOTE_FLUSH_RANGE,
	PKVM_TRACE_HOST_HC_SET_MMIO_VE,
	PKVM_TRACE_HOST_HC_ADD_PTDEV,
	PKVM_TRACE_HOST_HC_UNKNOWN,
	PKVM_TRACE_HOST_HC_MAX,
};

enum pkvm_trace_guest_hcall_id {
	PKVM_TRACE_GHC_SHARE_MEM = 0,
	PKVM_TRACE_GHC_UNSHARE_MEM,
	PKVM_TRACE_GHC_IOREAD,
	PKVM_TRACE_GHC_IOWRITE,
	PKVM_TRACE_GHC_GET_VE_INFO,
	PKVM_TRACE_GHC_UNKNOWN,
	PKVM_TRACE_GHC_MAX,
};

enum pkvm_trace_l2_ept_stage_id {
	PKVM_TRACE_L2_EPT_TOTAL = 0,
	PKVM_TRACE_L2_EPT_ALLOW_MAP,
	PKVM_TRACE_L2_EPT_POPULATE_PGSTATE,
	PKVM_TRACE_L2_EPT_PGSTATE_MAP,
	PKVM_TRACE_L2_EPT_SEPT_MAP,
	PKVM_TRACE_L2_EPT_MAX,
};

enum pkvm_trace_l2_ept_outcome_id {
	PKVM_TRACE_L2_EPT_OUTCOME_HANDLED = 0,
	PKVM_TRACE_L2_EPT_OUTCOME_VEPT_MISS,
	PKVM_TRACE_L2_EPT_OUTCOME_ACCESS_VIOLATION,
	PKVM_TRACE_L2_EPT_OUTCOME_RSVD_MISCONFIG,
	PKVM_TRACE_L2_EPT_OUTCOME_ALLOW_MAP_FAILED,
	PKVM_TRACE_L2_EPT_OUTCOME_SEPT_MAP_FAILED,
	PKVM_TRACE_L2_EPT_OUTCOME_INTERRUPT_PENDING,
	PKVM_TRACE_L2_EPT_OUTCOME_HOST_EPT_MMIO,
	PKVM_TRACE_L2_EPT_OUTCOME_HOST_EPT_RETRY,
	PKVM_TRACE_L2_EPT_OUTCOME_HOST_EPT_ERROR,
	PKVM_TRACE_L2_EPT_OUTCOME_MAX,
};

struct pkvm_detail_trace_data {
	struct pkvm_trace_counter host_hcalls[PKVM_TRACE_HOST_HC_MAX];
	struct pkvm_trace_counter guest_hcalls[PKVM_TRACE_GHC_MAX];
	struct pkvm_trace_counter guest_hcalls_hyp_handled[PKVM_TRACE_GHC_MAX];
	struct pkvm_trace_counter guest_hcalls_forwarded[PKVM_TRACE_GHC_MAX];
	struct pkvm_trace_counter l2_ept_stages[PKVM_TRACE_L2_EPT_MAX];
	struct pkvm_trace_counter l2_ept_outcomes[PKVM_TRACE_L2_EPT_OUTCOME_MAX];
};

struct vmexit_perf_dump {
	struct perf_data l1data;
	struct perf_data l2data;
	struct pkvm_detail_trace_data detail;
	int cpu;
};

struct pkvm_host_hcall_wall_profile_dump {
	u64 ioread_calls;
	u64 ioread_ns;
	u64 ioread_errors;
	u64 iowrite_calls;
	u64 iowrite_ns;
	u64 iowrite_errors;
};

void pkvm_host_hcall_wall_account(u64 nr, u64 delta_ns, int ret);
void pkvm_host_hcall_wall_snapshot(struct pkvm_host_hcall_wall_profile_dump *dump,
				     bool reset);

#define PKVM_HC_SET_VMEXIT_TRACE	0xabcd0001
#define PKVM_HC_DUMP_VMEXIT_TRACE	0xabcd0002

#endif
