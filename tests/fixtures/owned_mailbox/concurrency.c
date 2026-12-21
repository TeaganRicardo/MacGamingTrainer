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

int main(void) {
    exercise(0);
    exercise(1);
    return 0;
}
