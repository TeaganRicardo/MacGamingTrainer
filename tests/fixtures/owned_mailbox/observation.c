#define _POSIX_C_SOURCE 200809L
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

#define MGT_MAILBOX_RUNTIME_TEST 1
#define MGT_MAILBOX_DISCARDS_OBSERVATIONS 1
#define MGT_MAILBOX_ON_GAME_THREAD() 1
#define MGT_MAILBOX_IMAGE_NAME "observation fixture"
#include "MailboxExports.h"
typedef struct { MGTMailboxSlot *slot; uint64_t hi, lo; } MailboxLease;
#include "MailboxConsumer.h"
#include "producer_exit.h"

static unsigned mutations;
static uint64_t generation;
static int mgtMailboxStatusProvesUnevaluated(int32_t status) { return status == -1; }
static void mgtMailboxExecute(MailboxLease *lease, const MGTMailboxRequest *request, uint64_t started) {
    const char read[] = "status", timeout[] = "timeout";
    if (request->length == sizeof(read)-1 && !memcmp(request->source, read, request->length)) {
        finishObservation(lease, request, MGT_MAILBOX_SUCCESS, 0, "{}", 2, started);
    } else if (request->length == sizeof(timeout)-1 && !memcmp(request->source, timeout, request->length)) {
        // A real Worker timeout can poison the lease after this claim but
        // before the game publishes its terminal read receipt.
        assert(mgt_mailbox_poison(lease->slot, lease->hi, lease->lo) == MGT_MAILBOX_OK);
        finishObservation(lease, request, MGT_MAILBOX_SUCCESS, 0, "{}", 2, started);
    } else if (request->length == 7 && !memcmp(request->source, "unknown", 7)) {
        ++mutations;
        finishRequest(lease, request, MGT_MAILBOX_UNKNOWN, -7, "unknown", 7, started);
    } else if (request->length == 4 && !memcmp(request->source, "race", 4)) {
        ++lease->slot->target_pid;
        finishObservation(lease, request, MGT_MAILBOX_SUCCESS, 0, "{}", 2, started);
    } else {
        ++mutations;
        finishRequest(lease, request, MGT_MAILBOX_SUCCESS, 0, "{}", 2, started);
    }
}
static void replaceSlot(void) {
    free(active_lease.slot);
    active_lease.slot = calloc(1, sizeof(MGTMailboxSlot));
    assert(active_lease.slot);
    active_lease.hi = 9;
    active_lease.lo = ++generation;
    // Same-process producer for the fixture; explicit close simulates release.
    assert(mgt_mailbox_init(active_lease.slot, active_lease.hi, active_lease.lo,
                            getpid(), getpid()) == MGT_MAILBOX_OK);
}
static void fresh(void) {
    memset(&completed_receipt, 0, sizeof(completed_receipt));
    process_tainted = 0;
#if defined(MGT_MAILBOX_RETAINS_RECEIPT)
    receipt_pending = 0;
    memset(&retained_receipt, 0, sizeof(retained_receipt));
#endif
    replaceSlot();
}
static void submit(const char *command, uint64_t sequence) {
    assert(mgt_mailbox_submit(active_lease.slot, active_lease.hi, active_lease.lo,
                              sequence, command, strlen(command)) == MGT_MAILBOX_OK);
}
static void complete(const char *command, uint64_t sequence) {
    submit(command, sequence);
    mgtCommandMailboxPump();
    assert(mgt_mailbox_state(active_lease.slot) == MGT_MAILBOX_COMPLETE);
}
static void closeLease(void) {
    assert(mgt_mailbox_close(active_lease.slot, active_lease.hi, active_lease.lo) == MGT_MAILBOX_OK);
}
static void poisonLease(void) {
    assert(mgt_mailbox_poison(active_lease.slot, active_lease.hi, active_lease.lo) == MGT_MAILBOX_OK);
}
static void ack(uint64_t sequence) {
    MGTMailboxReceipt receipt;
    char text[16];
    assert(mgt_mailbox_read(active_lease.slot, active_lease.hi, active_lease.lo,
                            sequence, &receipt, text, sizeof(text)) == MGT_MAILBOX_OK);
    assert(mgt_mailbox_ack(active_lease.slot, active_lease.hi, active_lease.lo, sequence) == MGT_MAILBOX_OK);
}
static void retirable(void) {
    assert(canRetireLease(NULL, 0) == 0 && !process_tainted);
#if defined(MGT_MAILBOX_RETAINS_RECEIPT)
    assert(!receipt_pending); // pure reads must not create mutation recovery records
#endif
}
static void restartRequired(void) {
    assert(canRetireLease(NULL, 0) == INSTALL_RESTART_REQUIRED && process_tainted);
}
int main(void) {
    fresh();
    complete("status", 1);
    assert(canRetireLease(NULL, 0) == INSTALL_FAILURE && !process_tainted); // competing live lease
    closeLease();
    retirable(); // missing ACK after terminal pure observation
    // Match production's replacement lease: preserve the resident's globals,
    // including the prior witness, without making a fresh mock process.
    replaceSlot();
    complete("status", 1);
    ack(1);
    assert(!process_tainted);

    fresh();
    complete("status", 1);
    poisonLease(); // Worker ACK failure or unacknowledged close
    mgtCommandMailboxPump();
    retirable();

    fresh();
    submit("status", 1);
    completeBeforeProducerExit();
    retirable(); // real producer lifetime ends without even closing the lease

    fresh();
    complete("timeout", 1); // Worker lost while claimed; terminal result then arrives
    assert(!process_tainted);
    mgtCommandMailboxPump();
    retirable();

    fresh();
    complete("status", 1);
    ack(1);
    complete("edit", 2);
    assert(mutations == 1);
    closeLease();
#if defined(MGT_MAILBOX_RETAINS_RECEIPT)
    // With retention enabled a real terminal mutation
    // remains evidence and blocks its replacement lease until exact recovery.
    assert(canRetireLease(NULL, 0) == 0 && !process_tainted && receipt_pending);
    assert(retained_receipt.sequence == 2 && retained_receipt.outcome == MGT_MAILBOX_SUCCESS);
    MGTMailboxRdvRetainedKey key = {active_lease.hi, active_lease.lo, 2};
    replaceSlot();
    submit("status", 1);
    mgtCommandMailboxPump();
    assert(mgt_mailbox_state(active_lease.slot) == MGT_MAILBOX_POSTED);
    assert(mgtMailboxResolveRetained(getpid(), active_lease.hi, active_lease.lo,
           MGT_RDV_RETAINED_ACCEPT, &key, -1, NULL, NULL, 0) == 0 && !receipt_pending);
    mgtCommandMailboxPump();
    ack(1);
#else
    restartRequired(); // a previous observation never excuses a later mutation
#endif

    fresh();
    complete("status", 1);
    ack(1);
    complete("edit", 2);
    poisonLease();
    restartRequired();

    fresh();
    complete("status", 1);
    ack(1);
    complete("edit", 2);
    active_lease.slot->sequence = 1;
    atomic_store_explicit(&active_lease.slot->highest_sequence, 1, memory_order_release);
    closeLease();
    restartRequired(); // producer cannot reuse the old discarded-observation key

    fresh();
    submit("status", 1);
    MGTMailboxRequest request;
    assert(mgt_mailbox_claim(active_lease.slot, active_lease.hi, active_lease.lo, &request) == MGT_MAILBOX_OK);
    poisonLease();
    restartRequired(); // not a proven terminal command

    fresh();
    complete("status", 1);
    closeLease();
    active_lease.slot->sequence = 2;
    restartRequired(); // producer-controlled sequence is not the recorded key

    fresh();
    complete("status", 1);
    closeLease();
    active_lease.slot->generation_lo++;
    restartRequired(); // corrupt lease identity is not forgiven

    fresh();
    complete("status", 1);
    closeLease();
    atomic_store_explicit(&active_lease.slot->highest_sequence, 2, memory_order_release);
    restartRequired();

    fresh();
    complete("status", 1);
    active_lease.slot->target_pid++;
    poisonLease();
    restartRequired();

    fresh();
    complete("status", 1);
    ack(1);
    submit("edit", 2);
    mgtCommandMailboxPump();
    assert(mutations > 1);
    poisonLease();
    mgtCommandMailboxPump();
    assert(process_tainted);
    restartRequired();

    fresh();
    complete("status", 1);
    ack(1);
    complete("unknown", 2);
    restartRequired(); // actual unknown execution, even after a safe observation

    fresh();
    complete("status", 1);
    closeLease();
    ++active_lease.slot->producer_pid;
    restartRequired();

    fresh();
    complete("race", 1);
    restartRequired(); // identity changed between the claim and completion

    fresh();
    complete("status", 1);
    ack(1);
    submit("edit", 2);
    closeLease();
    retirable(); // a later never-claimed cancellation remains safe

    fresh();
    complete("edit", 1);
    closeLease();
    active_lease.slot->outcome = MGT_MAILBOX_ERROR;
    active_lease.slot->status = -1; // a producer cannot turn an edit into a refusal
#if defined(MGT_MAILBOX_RETAINS_RECEIPT)
    assert(canRetireLease(NULL, 0) == 0 && receipt_pending && retained_receipt.outcome == MGT_MAILBOX_SUCCESS);
#else
    restartRequired();
#endif

    free(active_lease.slot);
    puts("mailbox_observation_ok");
    return 0;
}
