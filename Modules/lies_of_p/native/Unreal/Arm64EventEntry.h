#ifndef MGT_LOP_ARM64_EVENT_ENTRY_H
#define MGT_LOP_ARM64_EVENT_ENTRY_H

// Include only after the shared mailbox consumer. LoP uses the same signed
// static-trampoline and short explicit safe-point installation pattern as
// Hades II. There is no instruction relocator, executable allocator, frame
// hook or automatic patch retry. Callers must pin and verify each original
// 16-byte entry and hand-write that exact static trampoline.
#include "MailboxPinnedEntry.h"

#if defined(__arm64__) || defined(__aarch64__)
static inline int lop_install_pinned_entry(uintptr_t entry, const uint8_t original[16],
                                          uintptr_t wrapper, uintptr_t *resume, uint64_t deadline) {
    return mgtInstallPinnedArm64Entry(entry, original, wrapper, resume, deadline);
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
