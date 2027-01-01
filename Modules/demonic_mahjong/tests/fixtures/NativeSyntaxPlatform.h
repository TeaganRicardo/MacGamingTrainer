#ifndef MGT_MAHJONG_NATIVE_SYNTAX_PLATFORM_H
#define MGT_MAHJONG_NATIVE_SYNTAX_PLATFORM_H
// Syntax-only translation of the real central includes/dispatch. Substitute
// Darwin platform declarations only; never execute these stubs or infer that
// hooks, Mach APIs, or a retail game have been tested.
#ifndef _GNU_SOURCE
#define _GNU_SOURCE 1
#endif
#ifndef _DARWIN_C_SOURCE
#define _DARWIN_C_SOURCE 1
#endif
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <dlfcn.h>
#include <pthread.h>
#include <inttypes.h>
#include "MailboxProtocol.h"
#define MGT_MAILBOX_PINNED_ENTRY_H
#define MGT_MAILBOX_PATCH_H
typedef struct { MGTMailboxSlot *slot; uint64_t hi,lo; } MailboxLease;
static MailboxLease active_lease;
static _Atomic int process_tainted;
static int in_pump;
static struct { atomic_uint_fast64_t activeEpoch; } mahjong_watch;
static struct { atomic_bool started; } mahjong_demand;
extern void mahjong_request_update(void);
extern int pthread_main_np(void);
extern bool mgtLeaseLost(void*);
extern int producerAlive(uint32_t);
extern int readSelf(uintptr_t,void*,size_t);
extern int prefixMatches(uintptr_t,const char*);
extern void mgtArm64AbsoluteJump(uint8_t*,uintptr_t);
extern int mgtInstallPinnedArm64Entry(uintptr_t,const uint8_t*,uintptr_t,uintptr_t*,uint64_t);
typedef struct {int protection;} MGTPatchPages;
enum { VM_PROT_READ=1,VM_PROT_WRITE=2 };
extern int mgtPatchPages(uintptr_t,size_t,MGTPatchPages*);
extern int mgtPatchDataSlot(uintptr_t,uintptr_t,uintptr_t);
typedef void *dispatch_queue_t;
typedef uint64_t dispatch_time_t;
#define DISPATCH_TIME_NOW 0ULL
#define NSEC_PER_SEC 1000000000ULL
extern dispatch_queue_t dispatch_get_main_queue(void);
extern dispatch_time_t dispatch_time(dispatch_time_t,int64_t);
extern void dispatch_async_f(dispatch_queue_t,void*,void(*)(void*));
extern void dispatch_after_f(dispatch_time_t,dispatch_queue_t,void*,void(*)(void*));
extern void finishRequest(MailboxLease*,const MGTMailboxRequest*,uint32_t,int,const char*,size_t,uint64_t);
extern void finishObservation(MailboxLease*,const MGTMailboxRequest*,uint32_t,int,const char*,size_t,uint64_t);
static int mgtRdvReadImageUuid(uintptr_t base,uint8_t uuid[16]){(void)base;(void)uuid;return 0;}
#endif
