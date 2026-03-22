// SPDX-License-Identifier: GPL-2.0

#undef pr_fmt
#define pr_fmt(fmt)     "pkvm: " fmt

#include <linux/cpufeature.h>
#include <linux/kvm_para.h>
#include <linux/proc_fs.h>
#include <linux/seq_file.h>
#include <linux/swiotlb.h>
#include <asm/coco.h>
#include <asm/vmx.h>
#include <asm/pkvm.h>
#include <asm/insn.h>
#include <asm/insn-eval.h>
#include <asm/pgtable.h>
#include <asm/virt_exception.h>

#ifdef CONFIG_PKVM_GUEST

static bool pkvm_guest_detected;

static int pkvm_swiotlb_info_show(struct seq_file *m, void *v)
{
	struct swiotlb_default_mem_info info;

	seq_printf(m, "protected_guest %u\n", pkvm_is_protected_guest());

	if (!pkvm_is_protected_guest() || !swiotlb_get_default_mem_info(&info)) {
		seq_puts(m, "available 0\n");
		return 0;
	}

	seq_puts(m, "available 1\n");
	seq_printf(m, "start 0x%pa\n", &info.start);
	seq_printf(m, "end 0x%pa\n", &info.end);
	seq_printf(m, "bytes %zu\n", info.bytes);
	seq_printf(m, "slot_size %zu\n", info.slot_size);
	seq_printf(m, "nslabs %lu\n", info.nslabs);
	seq_printf(m, "segsize %u\n", info.segsize);
	seq_printf(m, "nareas %u\n", info.nareas);
	seq_printf(m, "area_nslabs %u\n", info.area_nslabs);
	seq_printf(m, "late_alloc %u\n", info.late_alloc ? 1 : 0);

	return 0;
}

bool pkvm_is_protected_guest(void)
{
	return pkvm_guest_detected;
}

int pkvm_set_mem_host_visibility(unsigned long addr, int numpages, bool enc)
{
	unsigned long size = numpages * PAGE_SIZE;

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
		kvm_hypercall2(PKVM_GHC_SHARE_MEM, __pa(addr), size);
	} else
		kvm_hypercall2(PKVM_GHC_UNSHARE_MEM, __pa(addr), size);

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

bool pkvm_guest_virtio_notify(unsigned long addr, int size, unsigned long val)
{
	if (!pkvm_is_protected_guest())
		return false;

	switch (size) {
	case 2:
	case 4:
		break;
	default:
		return false;
	}

	kvm_hypercall3(PKVM_GHC_VIRTIO_NOTIFY, addr, size, val);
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

static int __init pkvm_guest_init_procfs(void)
{
	if (!pkvm_is_protected_guest())
		return 0;

	if (!proc_create_single("pkvm_swiotlb_info", 0444, NULL,
				pkvm_swiotlb_info_show))
		pr_warn("failed to create /proc/pkvm_swiotlb_info\n");

	return 0;
}
device_initcall(pkvm_guest_init_procfs);

#endif /* CONFIG_PKVM_GUEST */
