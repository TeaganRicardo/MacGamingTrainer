#define _POSIX_C_SOURCE 200809L
#include <assert.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#define MGT_MAILBOX_RUNTIME_TEST 1
#define MGT_MAILBOX_DISCARDS_OBSERVATIONS 1
#define MGT_MAILBOX_RETAINS_RECEIPT 1
#define MGT_MAILBOX_RETAINS_REFUSALS 1
#define MGT_MAILBOX_ON_GAME_THREAD() 1
#define MGT_MAILBOX_IMAGE_NAME "Mahjong refusal fixture"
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
    memset(&observation_receipt,0,sizeof(observation_receipt));
    memset(&retained_receipt,0,sizeof(retained_receipt));memset(&completed_receipt,0,sizeof(completed_receipt));
}
static void run(int32_t status,bool poisonDuring,bool observation) {
    fresh();selected=status;poisonBeforeCompletion=poisonDuring;readOnly=observation;
    assert(mgt_mailbox_submit(active_lease.slot,active_lease.hi,active_lease.lo,1,"operation",9)==MGT_MAILBOX_OK);
    mgtCommandMailboxPump();assert(mgt_mailbox_state(active_lease.slot)==MGT_MAILBOX_COMPLETE);
}
int main(void) {
    run(MUTATION_REFUSED,false,false);
    assert(mgt_mailbox_close(active_lease.slot,active_lease.hi,active_lease.lo)==MGT_MAILBOX_OK);
    assert(canRetireLease(NULL,0)==0&&!process_tainted&&receipt_pending);
    assert(retained_receipt.status==MUTATION_REFUSED&&retained_receipt.sequence==1);
    run(INVALID_PACKET,true,false);
    assert(!process_tainted);
    mgtCommandMailboxPump();assert(!process_tainted);
    assert(canRetireLease(NULL,0)==0&&receipt_pending&&retained_receipt.status==INVALID_PACKET);
    run(OBSERVATION_FAILED,true,true);
    assert(canRetireLease(NULL,0)==0&&!receipt_pending&&!process_tainted);
    run(MUTATION_UNCONFIRMED,true,false);
    assert(canRetireLease(NULL,0)==INSTALL_RESTART_REQUIRED&&process_tainted);
    run(0,true,false);
    assert(canRetireLease(NULL,0)==INSTALL_RESTART_REQUIRED&&process_tainted);
    run(MUTATION_REFUSED,false,false);
    assert(mgt_mailbox_poison(active_lease.slot,active_lease.hi,active_lease.lo)==MGT_MAILBOX_OK);
    active_lease.slot->sequence=2; // producer-controlled identity cannot forge the game's exact witness
    assert(canRetireLease(NULL,0)==INSTALL_RESTART_REQUIRED&&process_tainted);
    free(active_lease.slot);puts("demonic_mahjong_retained_refusal_ok");
}
