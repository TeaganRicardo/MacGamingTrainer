#define _POSIX_C_SOURCE 200809L
#include "MailboxProtocol.h"
#include <assert.h>
#include <pthread.h>
#include <stdlib.h>

typedef struct {
    MGTMailboxSlot *slot;
    pthread_mutex_t lock;
    pthread_cond_t condition;
    int claimed, released;
} Gate;

static const uint64_t hi = UINT64_MAX, lo = 7;
static const char payload[] = {'a', 0, 'b'};

static void *claim(void *context) {
    Gate *gate = context;
    MGTMailboxRequest request;
    assert(mgt_mailbox_claim(gate->slot, hi, lo, &request) == MGT_MAILBOX_OK);
    assert(request.sequence == 1 && request.length == sizeof(payload));
    pthread_mutex_lock(&gate->lock);
    gate->claimed = 1;
    pthread_cond_signal(&gate->condition);
    while (!gate->released) pthread_cond_wait(&gate->condition, &gate->lock);
    pthread_mutex_unlock(&gate->lock);
    assert(mgt_mailbox_complete(gate->slot, hi, lo, request.sequence, MGT_MAILBOX_SUCCESS,
        0, request.source, request.length, 1) == MGT_MAILBOX_OK);
    return NULL;
}

/* Exercise the actual shared-memory claim, ACK and invalidation operations,
 * not a separate receipt-ring implementation. */
static void exerciseClaim(int poison) {
    Gate gate = {.slot = calloc(1, sizeof(MGTMailboxSlot)), .lock = PTHREAD_MUTEX_INITIALIZER,
                 .condition = PTHREAD_COND_INITIALIZER};
    MGTMailboxSlot *slot = gate.slot;
    assert(slot && mgt_mailbox_init(slot, hi, lo, 1, 2) == MGT_MAILBOX_OK);
    assert(mgt_mailbox_submit(slot, hi, lo, 1, payload, sizeof(payload)) == MGT_MAILBOX_OK);
    pthread_t thread;
    assert(pthread_create(&thread, NULL, claim, &gate) == 0);
    pthread_mutex_lock(&gate.lock);
    while (!gate.claimed) pthread_cond_wait(&gate.condition, &gate.lock);
    pthread_mutex_unlock(&gate.lock);

    MGTMailboxRequest request;
    MGTMailboxReceipt receipt;
    char copied[] = {'x', 'y', 'z'};
    assert(mgt_mailbox_claim(slot, hi, lo, &request) == MGT_MAILBOX_BUSY);
    assert(mgt_mailbox_cancel(slot, hi, lo, 1) == MGT_MAILBOX_BUSY);
    assert(mgt_mailbox_read(slot, hi, lo, 1, &receipt, copied, sizeof(copied)) == MGT_MAILBOX_BUSY);
    assert(mgt_mailbox_ack(slot, hi, lo, 1) == MGT_MAILBOX_BUSY);
    assert(mgt_mailbox_submit(slot, hi, lo, 2, payload, sizeof(payload)) == MGT_MAILBOX_BUSY);
    if (poison) assert(mgt_mailbox_poison(slot, hi, lo) == MGT_MAILBOX_OK);
    pthread_mutex_lock(&gate.lock);
    gate.released = 1;
    pthread_cond_signal(&gate.condition);
    pthread_mutex_unlock(&gate.lock);
    assert(pthread_join(thread, NULL) == 0);
    assert(atomic_load(&slot->claimed_count) == 1 && atomic_load(&slot->completed_count) == 1);
    if (poison) {
        assert(mgt_mailbox_submit(slot, hi, lo, 2, payload, sizeof(payload)) == MGT_MAILBOX_POISONED);
    } else {
        assert(mgt_mailbox_read(slot, hi, lo, 1, &receipt, copied, 1) == MGT_MAILBOX_CAPACITY);
        assert(memcmp(copied, "xyz", sizeof(copied)) == 0);
        assert(mgt_mailbox_ack(slot, hi, lo, 1) == MGT_MAILBOX_INVALID);
        assert(mgt_mailbox_read(slot, hi, lo, 2, &receipt, copied, sizeof(copied)) == MGT_MAILBOX_STALE);
        assert(mgt_mailbox_read(slot, hi, lo, 1, &receipt, copied, sizeof(copied)) == MGT_MAILBOX_OK);
        assert(receipt.outcome == MGT_MAILBOX_SUCCESS && receipt.status == 0 && receipt.length == sizeof(payload));
        assert(memcmp(copied, payload, sizeof(payload)) == 0);
        assert(mgt_mailbox_ack(slot, hi, lo, 1) == MGT_MAILBOX_OK);
        assert(mgt_mailbox_submit(slot, hi, lo, 1, payload, sizeof(payload)) == MGT_MAILBOX_STALE);
        assert(mgt_mailbox_submit(slot, hi, lo, 2, payload, sizeof(payload)) == MGT_MAILBOX_OK);
        assert(mgt_mailbox_cancel(slot, hi, lo, 2) == MGT_MAILBOX_OK);
        assert(mgt_mailbox_claim(slot, hi, lo, &request) == MGT_MAILBOX_EMPTY);
        assert(mgt_mailbox_read(slot, hi, lo, 2, &receipt, copied, sizeof(copied)) == MGT_MAILBOX_OK);
        assert(receipt.outcome == MGT_MAILBOX_CANCELLED && receipt.length == 0);
        assert(mgt_mailbox_ack(slot, hi, lo, 2) == MGT_MAILBOX_OK);
        assert(atomic_load(&slot->claimed_count) == 1);
    }
    pthread_cond_destroy(&gate.condition);
    pthread_mutex_destroy(&gate.lock);
    free(slot);
}

/* Run the shipping consumer header without Mach APIs or a game process.
 * The synthetic payload runtime is on this main thread; claim, completion,
 * exact-key retention, release and poison are production code. */
#define MGT_MAILBOX_RUNTIME_TEST 1
#define MGT_MAILBOX_RETAINS_RECEIPT 1
typedef struct {
    MGTMailboxSlot *slot;
    uint64_t hi, lo;
} MailboxLease;
#define MGT_MAILBOX_ON_GAME_THREAD() 1
#include "MailboxConsumer.h"

static unsigned nativeExecutions;
static uint32_t nativeOutcome;
static int nativeStatus;
static int mgtMailboxStatusProvesUnevaluated(int32_t status) { return status == -1000; }

static void mgtMailboxExecute(MailboxLease *lease, const MGTMailboxRequest *request, uint64_t started) {
    ++nativeExecutions;
    finishRequest(lease, request, nativeOutcome, nativeStatus, "unproved", 8, started);
}

static MGTMailboxSlot *nativeLease(uint64_t hi, uint64_t lo) {
    MGTMailboxSlot *slot = calloc(1, sizeof(*slot));
    assert(slot);
    assert(mgt_mailbox_init(slot, hi, lo, (uint32_t)getpid(), 1) == MGT_MAILBOX_OK);
    active_lease = (MailboxLease){slot, hi, lo};
    return slot;
}

static void resetNativeFixture(void) {
    active_lease = (MailboxLease){0};
    process_tainted = 0;
    receipt_pending = 0;
    memset(&retained_receipt, 0, sizeof(retained_receipt));
    memset(&completed_receipt, 0, sizeof(completed_receipt));
    nativeExecutions = 0;
}

static void exerciseRetainedTerminal(void) {
    char diagnostic[256] = {0};
    const char command[] = "write";
    resetNativeFixture();

    // A canonical producer cancellation never reached the game.
    MGTMailboxSlot *cancelled = nativeLease(4, 5);
    assert(mgt_mailbox_submit(cancelled, 4, 5, 1, command, sizeof(command)) == MGT_MAILBOX_OK);
    assert(mgt_mailbox_cancel(cancelled, 4, 5, 1) == MGT_MAILBOX_OK);
    assert(mgt_mailbox_close(cancelled, 4, 5) == MGT_MAILBOX_OK);
    assert(canRetireLease(diagnostic, sizeof(diagnostic)) == 0);
    assert(!receipt_pending && !process_tainted && nativeExecutions == 0);
    free(cancelled);

    // A coherent terminal error does not establish the business side effect.
    // A producer-writable contradictory CANCELLED header must not erase the
    // game's actual completed operation or turn it into a never-started one.
    MGTMailboxSlot *first = nativeLease(6, 7);
    nativeOutcome = MGT_MAILBOX_ERROR;
    nativeStatus = 42;
    assert(mgt_mailbox_submit(first, 6, 7, 1, command, sizeof(command)) == MGT_MAILBOX_OK);
    mgtCommandMailboxPump();
    assert(nativeExecutions == 1 && !process_tainted);
    assert(mgt_mailbox_close(first, 6, 7) == MGT_MAILBOX_OK);
    first->outcome = MGT_MAILBOX_CANCELLED;
    first->status = 0;
    first->result_length = 0;
    first->execution_ns = 0;
    first->queue_ns = 0;
    assert(canRetireLease(diagnostic, sizeof(diagnostic)) == 0);
    assert(receipt_pending && !process_tainted);
    assert(retained_receipt.generation_hi == 6 && retained_receipt.generation_lo == 7
           && retained_receipt.sequence == 1 && retained_receipt.outcome == MGT_MAILBOX_ERROR
           && retained_receipt.status == 42 && retained_receipt.length == 8
           && memcmp(retained_receipt.bytes, "unproved", 8) == 0);

    MGTMailboxSlot *next = nativeLease(8, 9);
    free(first);
    assert(mgt_mailbox_submit(next, 8, 9, 1, command, sizeof(command)) == MGT_MAILBOX_OK);
    mgtCommandMailboxPump();
    assert(nativeExecutions == 1 && mgt_mailbox_state(next) == MGT_MAILBOX_POSTED);
    MGTMailboxRdvRetainedKey wrong = {.generation_hi = 6, .generation_lo = 7, .sequence = 2};
    assert(mgtMailboxResolveRetained((uint32_t)getpid(), 8, 9, MGT_RDV_RETAINED_ACCEPT,
        &wrong, -1, NULL, diagnostic, sizeof(diagnostic)) == MGT_RDV_MISMATCH);
    assert(receipt_pending && nativeExecutions == 1);
    MGTMailboxRdvRetainedKey exact = {.generation_hi = 6, .generation_lo = 7, .sequence = 1};
    assert(mgtMailboxResolveRetained((uint32_t)getpid(), 8, 9, MGT_RDV_RETAINED_ACCEPT,
        &exact, -1, NULL, diagnostic, sizeof(diagnostic)) == 0);
    assert(!receipt_pending && !process_tainted);
    nativeOutcome = MGT_MAILBOX_SUCCESS;
    nativeStatus = 0;
    mgtCommandMailboxPump();
    assert(nativeExecutions == 2 && mgt_mailbox_state(next) == MGT_MAILBOX_COMPLETE);
    free(next);

    resetNativeFixture();
    // Truly unsafe transport is not a terminal business mismatch.
    MGTMailboxSlot *poisoned = nativeLease(10, 11);
    assert(mgt_mailbox_submit(poisoned, 10, 11, 1, command, sizeof(command)) == MGT_MAILBOX_OK);
    nativeOutcome = MGT_MAILBOX_UNKNOWN;
    nativeStatus = 0;
    mgtCommandMailboxPump();
    assert(process_tainted && !receipt_pending);
    assert(canRetireLease(diagnostic, sizeof(diagnostic)) == MGT_MAILBOX_INSTALL_RESTART_REQUIRED);
    free(poisoned);
    resetNativeFixture();
    assert(mgtMailboxReceiptIsTerminal(MGT_MAILBOX_ERROR, 42, (const unsigned char *)"unproved", 8));
    assert(!mgtMailboxReceiptIsTerminal(MGT_MAILBOX_SUCCESS, 42, (const unsigned char *)"unproved", 8));
    assert(!mgtMailboxReceiptIsTerminal(MGT_MAILBOX_ERROR, 0, (const unsigned char *)"unproved", 8));
    assert(!mgtMailboxReceiptIsTerminal(MGT_MAILBOX_UNKNOWN, 42, (const unsigned char *)"unproved", 8));
    assert(!mgtMailboxReceiptIsTerminal(MGT_MAILBOX_SUCCESS, 0, (const unsigned char *)"\xff", 1));
}

int main(void) {
    exerciseClaim(0);
    exerciseClaim(1);
    exerciseRetainedTerminal();
    return 0;
}
