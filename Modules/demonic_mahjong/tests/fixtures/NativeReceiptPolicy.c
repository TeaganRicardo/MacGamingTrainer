#define _POSIX_C_SOURCE 200809L
#include <assert.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#define MGT_MAILBOX_RUNTIME_TEST 1
#define MGT_MAILBOX_DISCARDS_OBSERVATIONS 1
#define MGT_MAILBOX_RETAINS_RECEIPT 1
#define MGT_MAILBOX_ON_GAME_THREAD() 1
#define MGT_MAILBOX_IMAGE_NAME "Mahjong receipt fixture"
#include "MailboxExports.h"
typedef struct {MGTMailboxSlot *slot;uint64_t hi,lo;} MailboxLease;
#include "MailboxConsumer.h"
#include "MahjongMailboxPolicy.h"
static int32_t selected;
static bool poisonBeforeCompletion,readOnly;
static void mgtMailboxExecute(MailboxLease *lease,const MGTMailboxRequest *request,uint64_t started) {
    if(poisonBeforeCompletion)assert(mgt_mailbox_poison(lease->slot,lease->hi,lease->lo)==MGT_MAILBOX_OK);
    if(readOnly)finishObservation(lease,request,MGT_MAILBOX_ERROR,OBSERVATION_FAILED,"read",4,started);
    else finishRequest(lease,request,selected?MGT_MAILBOX_ERROR:MGT_MAILBOX_SUCCESS,selected,"result",6,started);
}
static void fresh(void) {
    static uint64_t generation;
    free(active_lease.slot);active_lease.slot=calloc(1,sizeof(MGTMailboxSlot));assert(active_lease.slot);
    active_lease.hi=3;active_lease.lo=++generation;
    assert(mgt_mailbox_init(active_lease.slot,active_lease.hi,active_lease.lo,getpid(),getpid())==MGT_MAILBOX_OK);
    process_tainted=0;receipt_pending=0;
    memset(&retained_receipt,0,sizeof(retained_receipt));memset(&completed_receipt,0,sizeof(completed_receipt));
}
static void run(int32_t status,bool poisonDuring,bool observation) {
    fresh();selected=status;poisonBeforeCompletion=poisonDuring;readOnly=observation;
    assert(mgt_mailbox_submit(active_lease.slot,active_lease.hi,active_lease.lo,1,"operation",9)==MGT_MAILBOX_OK);
    mgtCommandMailboxPump();assert(mgt_mailbox_state(active_lease.slot)==MGT_MAILBOX_COMPLETE);
}
int main(void) {
    // Unevaluated refusals close cleanly without tainting or stalling the route.
    run(MUTATION_REFUSED,false,false);
    assert(mgt_mailbox_close(active_lease.slot,active_lease.hi,active_lease.lo)==MGT_MAILBOX_OK);
    assert(canRetireLease(NULL,0)==0&&!process_tainted&&!receipt_pending);

    run(INVALID_PACKET,false,false);
    assert(mgt_mailbox_close(active_lease.slot,active_lease.hi,active_lease.lo)==MGT_MAILBOX_OK);
    assert(canRetireLease(NULL,0)==0&&!process_tainted&&!receipt_pending);

    // Pure observations retire cleanly even if the producer poisoned the slot.
    run(OBSERVATION_FAILED,true,true);
    assert(!process_tainted);
    mgtCommandMailboxPump();assert(!process_tainted);
    assert(canRetireLease(NULL,0)==0&&!receipt_pending&&!process_tainted);

    // Completed mutation receipts (success or unconfirmed) are retained for recovery.
    run(0,false,false);
    assert(mgt_mailbox_close(active_lease.slot,active_lease.hi,active_lease.lo)==MGT_MAILBOX_OK);
    assert(canRetireLease(NULL,0)==0&&!process_tainted&&receipt_pending);
    assert(retained_receipt.outcome==MGT_MAILBOX_SUCCESS&&retained_receipt.status==0&&retained_receipt.sequence==1);

    run(MUTATION_UNCONFIRMED,false,false);
    assert(mgt_mailbox_close(active_lease.slot,active_lease.hi,active_lease.lo)==MGT_MAILBOX_OK);
    assert(canRetireLease(NULL,0)==0&&!process_tainted&&receipt_pending);
    assert(retained_receipt.outcome==MGT_MAILBOX_ERROR&&retained_receipt.status==MUTATION_UNCONFIRMED&&retained_receipt.sequence==1);

    // Poisoned mutation receipts cannot bypass process tainting.
    run(MUTATION_UNCONFIRMED,true,false);
    assert(canRetireLease(NULL,0)==INSTALL_RESTART_REQUIRED&&process_tainted);
    run(0,true,false);
    assert(canRetireLease(NULL,0)==INSTALL_RESTART_REQUIRED&&process_tainted);

    // Producer-controlled sequence tampering cannot forge the game's witness.
    run(MUTATION_REFUSED,false,false);
    assert(mgt_mailbox_close(active_lease.slot,active_lease.hi,active_lease.lo)==MGT_MAILBOX_OK);
    active_lease.slot->sequence=2;
    assert(canRetireLease(NULL,0)==INSTALL_RESTART_REQUIRED&&process_tainted);

    free(active_lease.slot);puts("demonic_mahjong_retained_receipt_policy_ok");
}
