/* Changes a mailbox library makes to its own game's memory: one pointer in
 * data, or a few instructions in arm64 code. Include after MailboxConsumer.h.
 *
 * Both patches return 0 once the change is in place and the pages have their
 * protection back. A page that cannot be protected again first gets the game's
 * own value back:
 *   - INSTALL_FAILURE: the game's own value is in place, protected as before.
 *   - INSTALL_RESTART_REQUIRED: something else owns the slot, or the game's
 *     memory could not be put back. Only the second taints the process.
 * Neither calls an allocator, dyld or stdio, so the caller may have suspended
 * every other thread. */
#ifndef MGT_MAILBOX_PATCH_H
#define MGT_MAILBOX_PATCH_H
#if defined(__APPLE__)
#include <libkern/OSCacheControl.h>
#endif

/* The whole pages around some bytes, which one region must cover. */
typedef struct {
    mach_vm_address_t start;
    mach_vm_size_t size;
    vm_prot_t protection;
} MGTPatchPages;

__attribute__((unused)) static int mgtPatchPages(uintptr_t address, size_t size, MGTPatchPages *pages) {
    const mach_vm_address_t mask = (mach_vm_address_t)vm_page_size - 1;
    if (address == 0 || size == 0 || address > UINTPTR_MAX - size - mask) return 0;
    pages->start = address & ~mask;
    pages->size = ((address + size + mask) & ~mask) - pages->start;
    mach_vm_address_t region = pages->start;
    mach_vm_size_t region_size = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object = MACH_PORT_NULL;
    kern_return_t result = mach_vm_region(mach_task_self(), &region, &region_size,
        VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &count, &object);
    if (object != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), object);
    if (result != KERN_SUCCESS || region > pages->start
        || region_size < pages->size || pages->start - region > region_size - pages->size) return 0;
    pages->protection = info.protection;
    return 1;
}

__attribute__((unused)) static int mgtProtectPages(const MGTPatchPages *pages, vm_prot_t protection) {
    return mach_vm_protect(mach_task_self(), pages->start, pages->size, FALSE, protection) == KERN_SUCCESS;
}

/* Replace the game's pointer `expected` in non-executable data with `value`.
 * Only the calling thread may call through the slot meanwhile. */
__attribute__((unused)) static int mgtPatchDataSlot(uintptr_t slot, uintptr_t expected, uintptr_t value) {
    MGTPatchPages pages;
    if ((slot % sizeof(uintptr_t)) != 0 || !mgtPatchPages(slot, sizeof(uintptr_t), &pages)
        || (pages.protection & VM_PROT_EXECUTE)) return INSTALL_FAILURE;
    const int guarded = !(pages.protection & VM_PROT_WRITE);
    if (guarded && !mgtProtectPages(&pages, pages.protection | VM_PROT_WRITE)) return INSTALL_FAILURE;
    _Atomic uintptr_t *pointer = (_Atomic uintptr_t *)slot;
    uintptr_t current = expected;
    const int swapped = atomic_compare_exchange_strong_explicit(pointer, &current, value,
                                                                memory_order_acq_rel, memory_order_acquire);
    if (!guarded || mgtProtectPages(&pages, pages.protection)) return swapped ? 0 : INSTALL_RESTART_REQUIRED;
    int restored = 1;
    if (swapped) {
        current = value;
        restored = atomic_compare_exchange_strong_explicit(pointer, &current, expected,
                                                           memory_order_acq_rel, memory_order_acquire);
    }
    if (!mgtProtectPages(&pages, pages.protection)) restored = 0;
    if (!restored) process_tainted = 1;
    return swapped && restored ? INSTALL_FAILURE : INSTALL_RESTART_REQUIRED;
}

/* Write `code` over the instructions at `address`. `original` is the game's
 * own code there, kept if the pages cannot be made executable again, whichever
 * of the two was being written. The code must be exactly readable and
 * executable: other protection means that something else is changing it. The
 * pages are never writable and executable at once, so another thread that runs
 * code in them meanwhile faults. */
__attribute__((unused)) static int mgtPatchCode(uintptr_t address, const void *code, const void *original,
                                                size_t size) {
    MGTPatchPages pages;
    if (!mgtPatchPages(address, size, &pages) || pages.protection != (VM_PROT_READ | VM_PROT_EXECUTE)
        || !mgtProtectPages(&pages, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY)) return INSTALL_FAILURE;
    volatile uint8_t *target = (volatile uint8_t *)address;
    for (size_t index = 0; index < size; ++index) target[index] = ((const uint8_t *)code)[index];
    sys_icache_invalidate((void *)address, size);
    if (mgtProtectPages(&pages, pages.protection)) return 0;
    for (size_t index = 0; index < size; ++index) target[index] = ((const uint8_t *)original)[index];
    sys_icache_invalidate((void *)address, size);
    if (mgtProtectPages(&pages, pages.protection)) return INSTALL_FAILURE;
    process_tainted = 1;
    return INSTALL_RESTART_REQUIRED;
}

/* An arm64 jump to any address: ldr x16, #8; br x16; then the address. */
__attribute__((unused)) static void mgtArm64AbsoluteJump(uint8_t code[16], uintptr_t target) {
    const uint32_t instructions[2] = { UINT32_C(0x58000050), UINT32_C(0xd61f0200) };
    const uint64_t address = target;
    memcpy(code, instructions, sizeof(instructions));
    memcpy(code + sizeof(instructions), &address, sizeof(address));
}

#endif
