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
    } else {
        ++mutations;
        finishRequest(lease, request, MGT_MAILBOX_SUCCESS, 0, "{}", 2, started);
    }
}
static void fresh(void) {
    free(active_lease.slot);
    memset(&observation_receipt, 0, sizeof(observation_receipt));
    process_tainted = 0;
    active_lease.slot = calloc(1, sizeof(MGTMailboxSlot));
    assert(active_lease.slot);
    active_lease.hi = 9;
    active_lease.lo = ++generation;
    // Same-process producer for the fixture; explicit close simulates release.
    assert(mgt_mailbox_init(active_lease.slot, active_lease.hi, active_lease.lo,
                            getpid(), getpid()) == MGT_MAILBOX_OK);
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

    fresh();
    complete("status", 1);
    poisonLease(); // Worker ACK failure or unacknowledged close
    mgtCommandMailboxPump();
    retirable();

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
    restartRequired(); // a previous observation never excuses a later mutation

    fresh();
    complete("status", 1);
    ack(1);
    complete("edit", 2);
    poisonLease();
    restartRequired();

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

    free(active_lease.slot);
    puts("mailbox_observation_ok");
    return 0;
}
