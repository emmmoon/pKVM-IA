// SPDX-License-Identifier: GPL-2.0

#undef pr_fmt
#define pr_fmt(fmt)     "pkvm: " fmt

#include <linux/atomic.h>
#include <linux/cpufeature.h>
#include <linux/kvm_para.h>
#include <linux/proc_fs.h>
#include <linux/sched/clock.h>
#include <linux/seq_file.h>
#include <linux/string.h>
#include <linux/uaccess.h>

#include <asm/coco.h>
#include <asm/insn.h>
#include <asm/insn-eval.h>
#include <asm/pkvm.h>
#include <asm/pgtable.h>
#include <asm/virt_exception.h>
#include <asm/vmx.h>

static bool pkvm_guest_detected;

enum pkvm_guest_dma_dir_idx {
	PKVM_DMA_DIR_BIDIRECTIONAL = 0,
	PKVM_DMA_DIR_TO_DEVICE,
	PKVM_DMA_DIR_FROM_DEVICE,
	PKVM_DMA_DIR_NONE,
	PKVM_DMA_DIR_MAX,
};

static const char * const pkvm_dma_dir_names[PKVM_DMA_DIR_MAX] = {
	[PKVM_DMA_DIR_BIDIRECTIONAL] = "bidirectional",
	[PKVM_DMA_DIR_TO_DEVICE] = "to_device",
	[PKVM_DMA_DIR_FROM_DEVICE] = "from_device",
	[PKVM_DMA_DIR_NONE] = "none",
};

struct pkvm_guest_profile {
	atomic64_t share_calls;
	atomic64_t share_pages;
	atomic64_t share_ns;
	atomic64_t unshare_calls;
	atomic64_t unshare_pages;
	atomic64_t unshare_ns;
	atomic64_t swiotlb_map_calls[PKVM_DMA_DIR_MAX];
	atomic64_t swiotlb_map_bytes[PKVM_DMA_DIR_MAX];
	atomic64_t swiotlb_map_ns[PKVM_DMA_DIR_MAX];
	atomic64_t swiotlb_unmap_calls[PKVM_DMA_DIR_MAX];
	atomic64_t swiotlb_unmap_bytes[PKVM_DMA_DIR_MAX];
	atomic64_t swiotlb_unmap_ns[PKVM_DMA_DIR_MAX];
	atomic64_t swiotlb_bounce_calls[PKVM_DMA_DIR_MAX];
	atomic64_t swiotlb_bounce_bytes[PKVM_DMA_DIR_MAX];
	atomic64_t swiotlb_bounce_ns[PKVM_DMA_DIR_MAX];
};

static struct pkvm_guest_profile pkvm_guest_profile;

static int pkvm_dma_dir_index(enum dma_data_direction dir)
{
	switch (dir) {
	case DMA_BIDIRECTIONAL:
		return PKVM_DMA_DIR_BIDIRECTIONAL;
	case DMA_TO_DEVICE:
		return PKVM_DMA_DIR_TO_DEVICE;
	case DMA_FROM_DEVICE:
		return PKVM_DMA_DIR_FROM_DEVICE;
	default:
		return PKVM_DMA_DIR_NONE;
	}
}

static void pkvm_guest_profile_reset(void)
{
	int i;

	atomic64_set(&pkvm_guest_profile.share_calls, 0);
	atomic64_set(&pkvm_guest_profile.share_pages, 0);
	atomic64_set(&pkvm_guest_profile.share_ns, 0);
	atomic64_set(&pkvm_guest_profile.unshare_calls, 0);
	atomic64_set(&pkvm_guest_profile.unshare_pages, 0);
	atomic64_set(&pkvm_guest_profile.unshare_ns, 0);

	for (i = 0; i < PKVM_DMA_DIR_MAX; i++) {
		atomic64_set(&pkvm_guest_profile.swiotlb_map_calls[i], 0);
		atomic64_set(&pkvm_guest_profile.swiotlb_map_bytes[i], 0);
		atomic64_set(&pkvm_guest_profile.swiotlb_map_ns[i], 0);
		atomic64_set(&pkvm_guest_profile.swiotlb_unmap_calls[i], 0);
		atomic64_set(&pkvm_guest_profile.swiotlb_unmap_bytes[i], 0);
		atomic64_set(&pkvm_guest_profile.swiotlb_unmap_ns[i], 0);
		atomic64_set(&pkvm_guest_profile.swiotlb_bounce_calls[i], 0);
		atomic64_set(&pkvm_guest_profile.swiotlb_bounce_bytes[i], 0);
		atomic64_set(&pkvm_guest_profile.swiotlb_bounce_ns[i], 0);
	}
}

static void pkvm_guest_profile_record_host_visibility(int numpages, u64 delta_ns,
						      bool enc)
{
	if (!pkvm_is_protected_guest())
		return;

	if (enc) {
		atomic64_inc(&pkvm_guest_profile.unshare_calls);
		atomic64_add(numpages, &pkvm_guest_profile.unshare_pages);
		atomic64_add(delta_ns, &pkvm_guest_profile.unshare_ns);
	} else {
		atomic64_inc(&pkvm_guest_profile.share_calls);
		atomic64_add(numpages, &pkvm_guest_profile.share_pages);
		atomic64_add(delta_ns, &pkvm_guest_profile.share_ns);
	}
}

void pkvm_guest_profile_record_swiotlb_map(size_t size,
					   enum dma_data_direction dir,
					   u64 delta_ns)
{
	int idx;

	if (!pkvm_is_protected_guest())
		return;

	idx = pkvm_dma_dir_index(dir);
	atomic64_inc(&pkvm_guest_profile.swiotlb_map_calls[idx]);
	atomic64_add(size, &pkvm_guest_profile.swiotlb_map_bytes[idx]);
	atomic64_add(delta_ns, &pkvm_guest_profile.swiotlb_map_ns[idx]);
}

void pkvm_guest_profile_record_swiotlb_unmap(size_t size,
					     enum dma_data_direction dir,
					     u64 delta_ns)
{
	int idx;

	if (!pkvm_is_protected_guest())
		return;

	idx = pkvm_dma_dir_index(dir);
	atomic64_inc(&pkvm_guest_profile.swiotlb_unmap_calls[idx]);
	atomic64_add(size, &pkvm_guest_profile.swiotlb_unmap_bytes[idx]);
	atomic64_add(delta_ns, &pkvm_guest_profile.swiotlb_unmap_ns[idx]);
}

void pkvm_guest_profile_record_swiotlb_bounce(size_t size,
					      enum dma_data_direction dir,
					      u64 delta_ns)
{
	int idx;

	if (!pkvm_is_protected_guest())
		return;

	idx = pkvm_dma_dir_index(dir);
	atomic64_inc(&pkvm_guest_profile.swiotlb_bounce_calls[idx]);
	atomic64_add(size, &pkvm_guest_profile.swiotlb_bounce_bytes[idx]);
	atomic64_add(delta_ns, &pkvm_guest_profile.swiotlb_bounce_ns[idx]);
}

static void pkvm_guest_profile_show_host_visibility(struct seq_file *m,
						    const char *prefix,
						    atomic64_t *calls,
						    atomic64_t *pages,
						    atomic64_t *ns)
{
	u64 call_count = atomic64_read(calls);
	u64 page_count = atomic64_read(pages);
	u64 total_ns = atomic64_read(ns);

	seq_printf(m, "%s_calls %llu\n", prefix, call_count);
	seq_printf(m, "%s_pages %llu\n", prefix, page_count);
	seq_printf(m, "%s_bytes %llu\n", prefix, page_count << PAGE_SHIFT);
	seq_printf(m, "%s_ns %llu\n", prefix, total_ns);
	seq_printf(m, "%s_avg_ns %llu\n", prefix,
		   call_count ? div64_u64(total_ns, call_count) : 0);
}

static void pkvm_guest_profile_show_dma_counters(struct seq_file *m,
						 const char *prefix,
						 atomic64_t calls[],
						 atomic64_t bytes[],
						 atomic64_t ns[])
{
	int i;

	for (i = 0; i < PKVM_DMA_DIR_MAX; i++) {
		u64 call_count = atomic64_read(&calls[i]);
		u64 byte_count = atomic64_read(&bytes[i]);
		u64 total_ns = ns ? atomic64_read(&ns[i]) : 0;

		seq_printf(m, "%s_%s_calls %llu\n", prefix,
			   pkvm_dma_dir_names[i], call_count);
		seq_printf(m, "%s_%s_bytes %llu\n", prefix,
			   pkvm_dma_dir_names[i], byte_count);
		if (ns) {
			seq_printf(m, "%s_%s_ns %llu\n", prefix,
				   pkvm_dma_dir_names[i], total_ns);
			seq_printf(m, "%s_%s_avg_ns %llu\n", prefix,
				   pkvm_dma_dir_names[i],
				   call_count ? div64_u64(total_ns, call_count) : 0);
		}
	}
}

static int pkvm_guest_profile_show(struct seq_file *m, void *v)
{
	seq_printf(m, "protected_guest %u\n", pkvm_is_protected_guest());

	pkvm_guest_profile_show_host_visibility(m, "share",
						&pkvm_guest_profile.share_calls,
						&pkvm_guest_profile.share_pages,
						&pkvm_guest_profile.share_ns);
	pkvm_guest_profile_show_host_visibility(m, "unshare",
						&pkvm_guest_profile.unshare_calls,
						&pkvm_guest_profile.unshare_pages,
						&pkvm_guest_profile.unshare_ns);
	pkvm_guest_profile_show_dma_counters(m, "swiotlb_map",
					     pkvm_guest_profile.swiotlb_map_calls,
					     pkvm_guest_profile.swiotlb_map_bytes,
					     pkvm_guest_profile.swiotlb_map_ns);
	pkvm_guest_profile_show_dma_counters(m, "swiotlb_unmap",
					     pkvm_guest_profile.swiotlb_unmap_calls,
					     pkvm_guest_profile.swiotlb_unmap_bytes,
					     pkvm_guest_profile.swiotlb_unmap_ns);
	pkvm_guest_profile_show_dma_counters(m, "swiotlb_bounce",
					     pkvm_guest_profile.swiotlb_bounce_calls,
					     pkvm_guest_profile.swiotlb_bounce_bytes,
					     pkvm_guest_profile.swiotlb_bounce_ns);

	return 0;
}

static int pkvm_guest_profile_open(struct inode *inode, struct file *file)
{
	return single_open(file, pkvm_guest_profile_show, NULL);
}

static ssize_t pkvm_guest_profile_write(struct file *file,
					const char __user *buffer,
					size_t count, loff_t *ppos)
{
	char cmd[16];
	size_t len = min(count, sizeof(cmd) - 1);

	if (!len)
		return -EINVAL;

	if (copy_from_user(cmd, buffer, len))
		return -EFAULT;

	cmd[len] = '\0';
	strim(cmd);

	if (!strcmp(cmd, "reset")) {
		pkvm_guest_profile_reset();
		return count;
	}

	return -EINVAL;
}

static const struct proc_ops pkvm_guest_profile_proc_ops = {
	.proc_open	= pkvm_guest_profile_open,
	.proc_read	= seq_read,
	.proc_write	= pkvm_guest_profile_write,
	.proc_lseek	= seq_lseek,
	.proc_release	= single_release,
};

static int __init pkvm_guest_profile_procfs_init(void)
{
	if (!proc_create("pkvm_guest_profile", 0644, NULL,
			 &pkvm_guest_profile_proc_ops))
		pr_warn("failed to create /proc/pkvm_guest_profile\n");

	return 0;
}
late_initcall(pkvm_guest_profile_procfs_init);

bool pkvm_is_protected_guest(void)
{
	return pkvm_guest_detected;
}

int pkvm_set_mem_host_visibility(unsigned long addr, int numpages, bool enc)
{
	unsigned long size = numpages * PAGE_SIZE;
	u64 start;

	if (!enc) {
		/*
		 * When pkvm guest want to share a range of memory, these pages
		 * may have not been setup in the guest ept pagetables. So when
		 * the pkvm do the __pkvm_guest_share_host() thing, if no page
		 * found in guest ept, this function will failed, thus the share
		 * page function will failed.
		 * So before share these pages to host, first touch them, so
		 * they will have entry in the guest ept, to make sure the
		 * sharing will success.
		 *
		 * TODO: Another good way to mitigate this touch is to fake ept
		 * violation when the sharing function find that there is no
		 * page in the guest ept.
		 */
		memset((void *)addr, 0, size);
		start = local_clock();
		kvm_hypercall2(PKVM_GHC_SHARE_MEM, __pa(addr), size);
		pkvm_guest_profile_record_host_visibility(numpages,
							 local_clock() - start,
							 false);
	} else {
		start = local_clock();
		kvm_hypercall2(PKVM_GHC_UNSHARE_MEM, __pa(addr), size);
		pkvm_guest_profile_record_host_visibility(numpages,
							 local_clock() - start,
							 true);
	}

	return 0;
}

static void pkvm_get_ve_info(struct ve_info *ve)
{
	/* Reuse the tdx output for pkvm. */
	struct tdx_module_args out;

	__pkvm_module_call(PKVM_GHC_GET_VE_INFO, &out);

	/* Transfer the output parameters */
	ve->exit_reason = out.rcx;
	ve->exit_qual   = out.rdx;
	ve->gla         = out.r8;
	ve->gpa         = out.r9;
}

static bool mmio_write(int size, unsigned long addr, unsigned long val)
{
	kvm_hypercall3(PKVM_GHC_IOWRITE, addr, size, val);

	return true;
}

static bool mmio_read(int size, unsigned long addr, unsigned long *val)
{
	*val = kvm_hypercall2(PKVM_GHC_IOREAD, addr, size);

	return true;
}

static int virt_exception_kernel(struct pt_regs *regs, struct ve_info *ve)
{
	switch (ve->exit_reason) {
	case EXIT_REASON_EPT_VIOLATION:
		return ve_handle_mmio(regs, ve);
	default:
		pr_warn("Unexpected #VE: %lld\n", ve->exit_reason);
		return -EIO;
	}
}

static bool pkvm_handle_virt_exception(struct pt_regs *regs, struct ve_info *ve)
{
	int insn_len;

	insn_len = virt_exception_kernel(regs, ve);
	if (insn_len < 0)
		return false;

	/* After successful #VE handling, move the IP */
	regs->ip += insn_len;

	return true;
}

__init void pkvm_guest_init_coco(void)
{
	cc_vendor = CC_VENDOR_PKVM;

	pkvm_guest_detected = true;

	ve_x86_ops.mmio_read = mmio_read;
	ve_x86_ops.mmio_write = mmio_write;
	ve_x86_ops.handle_virt_exception = pkvm_handle_virt_exception;
	ve_x86_ops.get_ve_info = pkvm_get_ve_info;
}
