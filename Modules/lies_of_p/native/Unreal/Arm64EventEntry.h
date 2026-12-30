#ifndef MGT_LOP_ARM64_EVENT_ENTRY_H
#define MGT_LOP_ARM64_EVENT_ENTRY_H

// Include only after the shared mailbox consumer. LoP uses the same signed
// static-trampoline and short explicit safe-point installation pattern as
// Hades II. There is no instruction relocator, executable allocator, frame
// hook or automatic patch retry. Callers must pin and verify each original
// 16-byte entry and hand-write that exact static trampoline.
#include "MailboxPatch.h"
#include <mach/arm/thread_status.h>

#if defined(__arm64__) || defined(__aarch64__)
static inline int lop_install_pinned_entry(uintptr_t entry, const uint8_t original[16],
                                          uintptr_t wrapper, uintptr_t *resume, uint64_t deadline) {
    MGTPatchPages pages;
    uint8_t observed[16], patch[16];
    if (!resume || !original || !wrapper || !entry || (entry & 3u) ||
        !readSelf(entry, observed, sizeof observed) ||
        !mgtPatchPages(entry, sizeof observed, &pages) ||
        pages.protection != (VM_PROT_READ | VM_PROT_EXECUTE)) return INSTALL_FAILURE;
    if (memcmp(observed, original, sizeof observed)) return INSTALL_RESTART_REQUIRED;
    mgtArm64AbsoluteJump(patch, wrapper);
    // Ready original continuation even if the patch is installed before
    // application-level effect admission. The wrapper defaults to pass-through.
    *resume = entry + sizeof observed;
    uint64_t now = mgt_mailbox_monotonic_ns();
    if (!now) return INSTALL_FAILURE;
    if (deadline > now + UINT64_C(3000000000)) deadline = now + UINT64_C(3000000000);
    while (mgt_mailbox_monotonic_ns() < deadline) {
        thread_act_t self = mach_thread_self();
        thread_act_t suspended[512];
        mach_msg_type_number_t count = 0;
        bool complete = false, overflow = false;
        // Re-enumerate until a whole pass consists only of the caller and
        // suspended peers. A newly observed/exiting peer must be resolved
        // before any target page permission is changed.
        for (unsigned pass = 0; pass < 8 && !complete && !overflow; ++pass) {
            thread_act_array_t list = NULL;
            mach_msg_type_number_t size = 0;
            if (task_threads(mach_task_self(), &list, &size) != KERN_SUCCESS) break;
            complete = true;
            for (mach_msg_type_number_t i = 0; i < size; ++i) {
                bool known = list[i] == self;
                for (mach_msg_type_number_t j = 0; !known && j < count; ++j) known = list[i] == suspended[j];
                if (!known) {
                    complete = false;
                    if (count == sizeof suspended / sizeof suspended[0]) overflow = true;
                    else if (thread_suspend(list[i]) == KERN_SUCCESS) {
                        suspended[count++] = list[i];
                        continue;
                    }
                }
                mach_port_deallocate(mach_task_self(), list[i]);
            }
            vm_deallocate(mach_task_self(), (vm_address_t)list, (vm_size_t)size * sizeof(thread_act_t));
        }
        bool safe = complete && !overflow;
        for (mach_msg_type_number_t i = 0; i < count && safe; ++i) {
            arm_thread_state64_t state;
            mach_msg_type_number_t n = ARM_THREAD_STATE64_COUNT;
            kern_return_t rc = thread_get_state(suspended[i], ARM_THREAD_STATE64, (thread_state_t)&state, &n);
            if (rc == KERN_TERMINATED || rc == MACH_SEND_INVALID_DEST) continue;
            if (rc != KERN_SUCCESS) { safe = false; break; }
            uintptr_t pc = (uintptr_t)arm_thread_state64_get_pc(state);
            safe = pc < pages.start || pc >= pages.start + pages.size;
        }
        int result = INSTALL_NOT_READY;
        if (safe) {
            // Reverify using the same already-resolved kernel read, within
            // the bounded actual suspended interval. Shared patch restores
            // original bytes on protection failure; no allocation/dyld/stdio
            // while paused (same prebound native path as Hades II).
            uint64_t at_commit = mgt_mailbox_monotonic_ns();
            if (!at_commit || at_commit >= deadline) result = INSTALL_NOT_READY;
            else if (!readSelf(entry, observed, sizeof observed) || memcmp(observed, original, sizeof observed))
                result = INSTALL_RESTART_REQUIRED;
            else if (mgt_mailbox_monotonic_ns() >= deadline) result = INSTALL_NOT_READY;
            else result = mgtPatchCode(entry, patch, original, sizeof patch);
        }
        bool resumed = true;
        for (mach_msg_type_number_t i = 0; i < count; ++i) {
            kern_return_t rc = thread_resume(suspended[i]);
            if (rc != KERN_SUCCESS && rc != KERN_TERMINATED && rc != MACH_SEND_INVALID_DEST) resumed = false;
            mach_port_deallocate(mach_task_self(), suspended[i]);
        }
        mach_port_deallocate(mach_task_self(), self);
        if (!resumed) { process_tainted = 1; return INSTALL_RESTART_REQUIRED; }
        if (overflow) return INSTALL_FAILURE;
        if (safe) return result;
        struct timespec pause = {0, 500000};
        nanosleep(&pause,NULL);
    }
    return INSTALL_NOT_READY;
}
// Resident ownership is verified from the actual jump, not the earlier install result.
static inline int lop_verify_installed_entry(uintptr_t entry, uintptr_t wrapper) {
    uint8_t expected[16], observed[16];
    mgtArm64AbsoluteJump(expected, wrapper);
    return readSelf(entry, observed, sizeof observed) && !memcmp(expected, observed, sizeof expected)
        ? 0 : INSTALL_RESTART_REQUIRED;
}

static inline int lop_install_or_verify_entry(uintptr_t entry, const uint32_t words[4], uintptr_t wrapper,
                                              uintptr_t *resume, bool installed, uint64_t deadline) {
    if (installed) return lop_verify_installed_entry(entry, wrapper);
    uint8_t original[16];
    memcpy(original, words, sizeof original);
    return lop_install_pinned_entry(entry, original, wrapper, resume, deadline);
}

// A small set of exact native virtual slots is committed under one finite
// safe interval. Other threads may neither load nor call through the slots
// during protection changes. No code page or arbitrary per-object vtable
// is created. If any commit fails, restore only pointers already owned.
typedef struct { uintptr_t slot, original, wrapper; } LOPPinnedSlot;
static inline int lop_install_pinned_slots(const LOPPinnedSlot *slots,size_t count,uint64_t deadline) {
    if(!slots || !count || count>8) return INSTALL_FAILURE;
    for(size_t i=0;i<count;++i) {
        uintptr_t observed;
        MGTPatchPages pages;
        if(!slots[i].slot || slots[i].slot%sizeof(uintptr_t) || !slots[i].original || !slots[i].wrapper ||
            !mgtPatchPages(slots[i].slot,sizeof(uintptr_t),&pages) || (pages.protection&VM_PROT_EXECUTE) ||
            !readSelf(slots[i].slot,&observed,sizeof observed)) return INSTALL_FAILURE;
        if(observed!=slots[i].original) return INSTALL_RESTART_REQUIRED;
        for(size_t j=0;j<i;++j) if(slots[j].slot==slots[i].slot) return INSTALL_FAILURE;
    }
    uint64_t now=mgt_mailbox_monotonic_ns();
    if(!now || now>=deadline) return INSTALL_NOT_READY;
    if(deadline>now+UINT64_C(3000000000)) deadline=now+UINT64_C(3000000000);
    thread_act_t self=mach_thread_self(), suspended[512];
    mach_msg_type_number_t used=0;
    bool complete=false,overflow=false;
    for(unsigned pass=0;pass<8 && !complete && !overflow && mgt_mailbox_monotonic_ns()<deadline;++pass) {
        thread_act_array_t list=NULL;
        mach_msg_type_number_t size=0;
        if(task_threads(mach_task_self(),&list,&size)!=KERN_SUCCESS) break;
        complete=true;
        for(mach_msg_type_number_t i=0;i<size;++i) {
            bool known=list[i]==self;
            for(mach_msg_type_number_t j=0;!known && j<used;++j) known=list[i]==suspended[j];
            if(!known) {
                complete=false;
                if(used==sizeof suspended/sizeof suspended[0]) overflow=true;
                else if(thread_suspend(list[i])==KERN_SUCCESS) { suspended[used++]=list[i]; continue; }
            }
            mach_port_deallocate(mach_task_self(),list[i]);
        }
        vm_deallocate(mach_task_self(),(vm_address_t)list,(vm_size_t)size*sizeof(thread_act_t));
    }
    int result=INSTALL_NOT_READY;
    if(complete && !overflow && mgt_mailbox_monotonic_ns()<deadline) {
        result=0;
        for(size_t i=0;i<count && !result;++i) {
            uintptr_t observed;
            if(!readSelf(slots[i].slot,&observed,sizeof observed) || observed!=slots[i].original)
                result=INSTALL_RESTART_REQUIRED;
        }
        size_t committed=0;
        while(!result && committed<count) {
            if(mgt_mailbox_monotonic_ns()>=deadline) { result=INSTALL_NOT_READY; break; }
            const LOPPinnedSlot *slot=&slots[committed];
            result=mgtPatchDataSlot(slot->slot,slot->original,slot->wrapper);
            if(!result) ++committed;
        }
        if(result) while(committed) {
            const LOPPinnedSlot *slot=&slots[--committed];
            if(mgtPatchDataSlot(slot->slot,slot->wrapper,slot->original)!=0) {
                process_tainted=1;
                result=INSTALL_RESTART_REQUIRED;
            }
        }
    }
    bool resumed=true;
    for(mach_msg_type_number_t i=0;i<used;++i) {
        kern_return_t rc=thread_resume(suspended[i]);
        if(rc!=KERN_SUCCESS && rc!=KERN_TERMINATED && rc!=MACH_SEND_INVALID_DEST) resumed=false;
        mach_port_deallocate(mach_task_self(),suspended[i]);
    }
    mach_port_deallocate(mach_task_self(),self);
    if(!resumed) { process_tainted=1; return INSTALL_RESTART_REQUIRED; }
    return overflow?INSTALL_FAILURE:result;
}

#endif
#endif
