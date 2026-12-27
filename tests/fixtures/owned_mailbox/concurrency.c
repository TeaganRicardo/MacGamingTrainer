#define _POSIX_C_SOURCE 200809L
#include "OwnedMailbox.h"
#include <assert.h>
#include <pthread.h>

typedef struct {
    MGTOwnedMailbox *owner;
    pthread_mutex_t lock;
    pthread_cond_t condition;
    int executed, released;
    int native_result;
} Gate;

static MGTOwnedMailboxIdentity key(uint64_t sequence, const char *id) {
    return (MGTOwnedMailboxIdentity){UINT64_MAX, 7, sequence, id, strlen(id)};
}

static MGTOwnedMailboxExecution hold(MGTMailboxRequest request, void *context) {
    Gate *gate = context;
    pthread_mutex_lock(&gate->lock);
    ++gate->executed;
    pthread_cond_signal(&gate->condition);
    while (!gate->released) pthread_cond_wait(&gate->condition, &gate->lock);
    pthread_mutex_unlock(&gate->lock);
    return (MGTOwnedMailboxExecution){MGT_MAILBOX_SUCCESS, 0, request.source, request.length, 0};
}

static void *run(void *context) {
    Gate *gate = context;
    gate->native_result = mgt_owned_mailbox_dispatch(gate->owner, hold, gate);
    return NULL;
}

static MGTOwnedMailboxExecution async_uncertain(MGTMailboxRequest request, void *context) {
    (void)context;
    return (MGTOwnedMailboxExecution){MGT_MAILBOX_ERROR, -1000, request.source, request.length, 1};
}

static const MGTOwnedMailboxLifetime lifetime = {2, "native-start", 12};

static void looker(MGTOwnedMailbox *owner, MGTOwnedMailboxIdentity id, MGTOwnedMailboxVerdict verdict) {
    char bytes[128] = {0};
    assert(mgt_owned_mailbox_query(owner, lifetime, id, bytes, sizeof(bytes)).verdict == verdict);
}

static void exercise(int external_taint) {
    Gate gate = {.owner = mgt_owned_mailbox_create(UINT64_MAX, 7, 1, lifetime),
                 .lock = PTHREAD_MUTEX_INITIALIZER, .condition = PTHREAD_COND_INITIALIZER};
    assert(gate.owner != NULL);
    const char source[] = {'a', 0, 'b'};
    MGTOwnedMailboxIdentity first = key(1, "request");
    assert(mgt_owned_mailbox_submit(gate.owner, first, source, sizeof(source)) == MGT_MAILBOX_OK);
    looker(gate.owner, first, MGT_OWNED_IN_FLIGHT_OR_UNKNOWN);
    pthread_t thread;
    assert(pthread_create(&thread, NULL, run, &gate) == 0);
    pthread_mutex_lock(&gate.lock);
    while (!gate.executed) pthread_cond_wait(&gate.condition, &gate.lock);
    pthread_mutex_unlock(&gate.lock);
    for (int i = 0; i < 100; ++i) looker(gate.owner, first, MGT_OWNED_IN_FLIGHT_OR_UNKNOWN);
    assert(mgt_owned_mailbox_cancel(gate.owner, first) == MGT_MAILBOX_BUSY);
    assert(mgt_owned_mailbox_acknowledge(gate.owner, first) == MGT_MAILBOX_BUSY);
    assert(mgt_owned_mailbox_dispatch(gate.owner, hold, &gate) == MGT_MAILBOX_BUSY);
    if (external_taint) mgt_owned_mailbox_taint(gate.owner);
    pthread_mutex_lock(&gate.lock);
    gate.released = 1;
    pthread_cond_signal(&gate.condition);
    pthread_mutex_unlock(&gate.lock);
    assert(pthread_join(thread, NULL) == 0);
    assert(gate.executed == 1);
    if (external_taint) {
        assert(gate.native_result == MGT_MAILBOX_POISONED);
        looker(gate.owner, first, MGT_OWNED_IN_FLIGHT_OR_UNKNOWN);
        assert(mgt_owned_mailbox_submit(gate.owner, key(2, "next"), source, sizeof(source)) == MGT_MAILBOX_POISONED);
    } else {
        assert(gate.native_result == MGT_MAILBOX_OK);
        char copied[] = {'x', 'y', 'z'};
        MGTOwnedMailboxObservation short_read = mgt_owned_mailbox_query(gate.owner, lifetime, first, copied, 1);
        assert(short_read.verdict == MGT_OWNED_IN_FLIGHT_OR_UNKNOWN && short_read.length == 0);
        assert(memcmp(copied, "xyz", sizeof(copied)) == 0);
        MGTOwnedMailboxObservation read = mgt_owned_mailbox_query(gate.owner, lifetime, first, copied, sizeof(copied));
        assert(read.verdict == MGT_OWNED_COMPLETED_OK && read.status == 0 && read.length == sizeof(source));
        assert(memcmp(copied, source, sizeof(source)) == 0);
        looker(gate.owner, key(1, "not request"), MGT_OWNED_IN_FLIGHT_OR_UNKNOWN);
        MGTOwnedMailboxIdentity wrong = first;
        wrong.generation_hi = 42;
        looker(gate.owner, wrong, MGT_OWNED_IN_FLIGHT_OR_UNKNOWN);
        assert(mgt_owned_mailbox_submit(gate.owner, key(2, "next"), source, sizeof(source)) == MGT_MAILBOX_BUSY);
        assert(mgt_owned_mailbox_acknowledge(gate.owner, first) == MGT_MAILBOX_OK);
        looker(gate.owner, first, MGT_OWNED_COMPLETED_OK);
        for (uint64_t i = 2; i <= MGT_OWNED_RECEIPT_COUNT + 1; ++i) {
            MGTOwnedMailboxIdentity other = key(i, "cancel");
            assert(mgt_owned_mailbox_submit(gate.owner, other, source, sizeof(source)) == MGT_MAILBOX_OK);
            assert(mgt_owned_mailbox_cancel(gate.owner, other) == MGT_MAILBOX_OK);
            looker(gate.owner, other, MGT_OWNED_NOT_CLAIMED_PROVEN);
            assert(mgt_owned_mailbox_acknowledge(gate.owner, other) == MGT_MAILBOX_OK);
        }
        looker(gate.owner, first, MGT_OWNED_IN_FLIGHT_OR_UNKNOWN);
        looker(gate.owner, key(80, "future"), MGT_OWNED_IN_FLIGHT_OR_UNKNOWN);
        assert(mgt_owned_mailbox_submit(gate.owner, first, source, sizeof(source)) == MGT_MAILBOX_STALE);

        const char corrupt[] = "MGT_OUTCOME_UNKNOWN: synthetic internal corruption";
        MGTOwnedMailboxIdentity bad = key(MGT_OWNED_RECEIPT_COUNT + 2, "internal");
        assert(mgt_owned_mailbox_submit(gate.owner, bad, corrupt, sizeof(corrupt) - 1) == MGT_MAILBOX_OK);
        assert(mgt_owned_mailbox_dispatch(gate.owner, async_uncertain, NULL) == MGT_MAILBOX_POISONED);
        looker(gate.owner, bad, MGT_OWNED_IN_FLIGHT_OR_UNKNOWN);
        looker(gate.owner, key(2, "cancel"), MGT_OWNED_IN_FLIGHT_OR_UNKNOWN);
    }
    pthread_cond_destroy(&gate.condition);
    pthread_mutex_destroy(&gate.lock);
    mgt_owned_mailbox_destroy(gate.owner);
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
#if !defined(__APPLE__)
static int pthread_main_np(void) { return 1; }
#else
extern int pthread_main_np(void);
#endif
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
    exercise(0);
    exercise(1);
    exerciseRetainedTerminal();
    return 0;
}
