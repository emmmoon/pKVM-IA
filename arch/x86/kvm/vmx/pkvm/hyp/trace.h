/*
 * SPDX-License-Identifier: GPL-2.0
 * Copyright (C) 2022 Intel Corporation
 */
#ifndef _HYP_TRACE_H_
#define _HYP_TRACE_H_

#include <pkvm_trace.h>

void trace_vmexit_start(struct kvm_vcpu *vcpu, bool nested_vmexit);
void trace_vmexit_end(struct kvm_vcpu *vcpu, u32 index);
bool trace_vmexit_enabled(void);
u64 trace_read_cycles(void);
void trace_host_hcall(u64 nr, u64 cycles);
void trace_guest_hcall(u64 nr, bool handled_in_hyp, u64 cycles);
void trace_l2_ept_stage(enum pkvm_trace_l2_ept_stage_id id, u64 cycles);
void trace_l2_ept_outcome(enum pkvm_trace_l2_ept_outcome_id id, u64 cycles);
void pkvm_handle_set_vmexit_trace(struct kvm_vcpu *vcpu, bool en);
void pkvm_handle_dump_vmexit_trace(unsigned long pa, unsigned long size);

#endif
