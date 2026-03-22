// SPDX-License-Identifier: GPL-2.0
#ifndef _PKVM_X86_DEBUGFS_H_
#define _PKVM_X86_DEBUGFS_H_

#include <linux/types.h>

bool pkvm_fast_mmio_notify_enabled(void);
bool pkvm_fast_mmio_notify_stats_enabled(void);
void pkvm_fast_mmio_notify_account_iowrite(bool fast_hit, bool userspace_exit);
void pkvm_fast_mmio_notify_account_ioread(void);
void pkvm_fast_mmio_notify_account_notify_hcall(bool fast_hit, bool userspace_exit);
void pkvm_init_debugfs(void);

#endif
