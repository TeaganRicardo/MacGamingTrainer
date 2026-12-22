#define _POSIX_C_SOURCE 200809L
#include "OwnedMailbox.h"
#include <stdlib.h>

typedef struct {
    uint64_t sequence;
    size_t id_length;
    unsigned char id[MGT_OWNED_REQUEST_ID_CAPACITY];
} RequestKey;

struct MGTOwnedMailbox {
    pthread_mutex_t lock;
    uint64_t hi, lo;
    size_t start_token_length;
    unsigned char start_token[MGT_OWNED_LIFETIME_CAPACITY];
    int tainted;
    RequestKey active;
    MGTOwnedReceiptRing ring;
    unsigned char ack_buffer[MGT_MAILBOX_RESULT_CAPACITY];
    unsigned char read_buffer[MGT_MAILBOX_RESULT_CAPACITY];
    MGTMailboxSlot slot;
};

static int valid_key(const MGTOwnedMailbox *owner, MGTOwnedMailboxIdentity key) {
    return key.generation_hi == owner->hi && key.generation_lo == owner->lo &&
        key.sequence != 0 && key.request_id != NULL && key.request_id_length > 0 &&
        key.request_id_length <= MGT_OWNED_REQUEST_ID_CAPACITY;
}

static int matches(const RequestKey *key, MGTOwnedMailboxIdentity supplied) {
    return key->sequence == supplied.sequence && key->id_length == supplied.request_id_length &&
        memcmp(key->id, supplied.request_id, key->id_length) == 0;
}

static void taint(MGTOwnedMailbox *owner) {
    owner->tainted = 1;
    mgt_owned_ring_taint(&owner->ring);
    (void)mgt_mailbox_poison(&owner->slot, owner->hi, owner->lo);
}

static int valid_lifetime(MGTOwnedMailboxLifetime lifetime) {
    return lifetime.pid > 0 && lifetime.pid <= INT32_MAX && lifetime.start_token != NULL &&
        lifetime.start_token_length > 0 && lifetime.start_token_length <= MGT_OWNED_LIFETIME_CAPACITY;
}

MGTOwnedMailbox *mgt_owned_mailbox_create(uint64_t hi, uint64_t lo, uint32_t producer,
                                          MGTOwnedMailboxLifetime lifetime) {
    if (!valid_lifetime(lifetime)) return NULL;
    MGTOwnedMailbox *owner = calloc(1, sizeof(*owner));
    if (owner == NULL) return NULL;
    if (mgt_mailbox_init(&owner->slot, hi, lo, producer, lifetime.pid) != MGT_MAILBOX_OK ||
        mgt_owned_ring_init(&owner->ring) != 0 ||
        pthread_mutex_init(&owner->lock, NULL) != 0) {
        mgt_owned_ring_destroy(&owner->ring);
        free(owner);
        return NULL;
    }
    owner->hi = hi;
    owner->lo = lo;
    owner->start_token_length = lifetime.start_token_length;
    memcpy(owner->start_token, lifetime.start_token, lifetime.start_token_length);
    return owner;
}

void mgt_owned_mailbox_destroy(MGTOwnedMailbox *owner) {
    if (owner == NULL) return;
    pthread_mutex_destroy(&owner->lock);
    mgt_owned_ring_destroy(&owner->ring);
    free(owner);
}

int mgt_owned_mailbox_submit(MGTOwnedMailbox *owner, MGTOwnedMailboxIdentity key, const void *bytes, size_t length) {
    if (owner == NULL || !valid_key(owner, key)) return MGT_MAILBOX_INVALID;
    pthread_mutex_lock(&owner->lock);
    int result = MGT_MAILBOX_BUSY;
    if (owner->tainted) result = MGT_MAILBOX_POISONED;
    else if (owner->active.sequence == 0) {
        result = mgt_mailbox_submit(&owner->slot, owner->hi, owner->lo, key.sequence, bytes, length);
        if (result == MGT_MAILBOX_OK) {
            owner->active.sequence = key.sequence;
            owner->active.id_length = key.request_id_length;
            memcpy(owner->active.id, key.request_id, key.request_id_length);
        }
    }
    pthread_mutex_unlock(&owner->lock);
    return result;
}

int mgt_owned_mailbox_dispatch(MGTOwnedMailbox *owner, MGTOwnedMailboxExecutor execute, void *context) {
    if (owner == NULL || execute == NULL) return MGT_MAILBOX_INVALID;
    MGTMailboxRequest request;
    pthread_mutex_lock(&owner->lock);
    int result = owner->tainted ? MGT_MAILBOX_POISONED :
        mgt_mailbox_claim(&owner->slot, owner->hi, owner->lo, &request);
    if (result == MGT_MAILBOX_INVALID || result == MGT_MAILBOX_STALE ||
        (result == MGT_MAILBOX_OK && request.sequence != owner->active.sequence)) {
        taint(owner);
        result = MGT_MAILBOX_POISONED;
    }
    pthread_mutex_unlock(&owner->lock);
    if (result != MGT_MAILBOX_OK) return result;

    uint64_t started = mgt_mailbox_monotonic_ns();
    MGTOwnedMailboxExecution native = execute(request, context);
    uint64_t ended = mgt_mailbox_monotonic_ns();
    uint64_t elapsed = started != 0 && ended >= started ? ended - started : 0;
    pthread_mutex_lock(&owner->lock);
    static const char unknown[] = "MGT_OUTCOME_UNKNOWN:";
    int deterministic = !owner->tainted && native.length <= MGT_MAILBOX_RESULT_CAPACITY &&
        (native.bytes != NULL || native.length == 0) &&
        (native.length < sizeof(unknown) - 1 || memcmp(native.bytes, unknown, sizeof(unknown) - 1) != 0) &&
        ((native.outcome == MGT_MAILBOX_SUCCESS && native.status == 0 && !native.classified_refusal) ||
         (native.outcome == MGT_MAILBOX_ERROR && native.status != 0 && native.classified_refusal));
    if (!deterministic) {
        taint(owner);
        (void)mgt_mailbox_complete(&owner->slot, owner->hi, owner->lo, request.sequence,
                                  MGT_MAILBOX_UNKNOWN, native.status, NULL, 0, elapsed);
        result = MGT_MAILBOX_POISONED;
    } else {
        result = mgt_mailbox_complete(&owner->slot, owner->hi, owner->lo, request.sequence,
                                      native.outcome, native.status, native.bytes, native.length, elapsed);
        if (result != MGT_MAILBOX_OK) {
            taint(owner);
        } else {
            MGTOwnedMailboxVerdict verdict = mgt_owned_ring_record_outcome(
                &owner->ring, owner->hi, owner->lo, owner->active.sequence,
                owner->active.id, owner->active.id_length,
                native.outcome, native.status, native.bytes, native.length, native.classified_refusal);
            if (verdict == MGT_OWNED_IN_FLIGHT_OR_UNKNOWN) taint(owner);
        }
    }
    pthread_mutex_unlock(&owner->lock);
    return result;
}

int mgt_owned_mailbox_cancel(MGTOwnedMailbox *owner, MGTOwnedMailboxIdentity key) {
    if (owner == NULL || !valid_key(owner, key)) return MGT_MAILBOX_INVALID;
    pthread_mutex_lock(&owner->lock);
    int result = MGT_MAILBOX_STALE;
    if (owner->tainted) result = MGT_MAILBOX_POISONED;
    else if (matches(&owner->active, key)) {
        result = mgt_mailbox_cancel(&owner->slot, owner->hi, owner->lo, key.sequence);
        if (result == MGT_MAILBOX_OK) {
            (void)mgt_owned_ring_record_outcome(
                &owner->ring, owner->hi, owner->lo, owner->active.sequence,
                owner->active.id, owner->active.id_length,
                MGT_MAILBOX_CANCELLED, 0, NULL, 0, 0);
        }
    }
    pthread_mutex_unlock(&owner->lock);
    return result;
}

int mgt_owned_mailbox_acknowledge(MGTOwnedMailbox *owner, MGTOwnedMailboxIdentity key) {
    if (owner == NULL || !valid_key(owner, key)) return MGT_MAILBOX_INVALID;
    pthread_mutex_lock(&owner->lock);
    int result = MGT_MAILBOX_STALE;
    if (owner->tainted) result = MGT_MAILBOX_POISONED;
    else if (matches(&owner->active, key)) {
        MGTOwnedMailboxObservation observed = mgt_owned_ring_query(
            &owner->ring, owner->hi, owner->lo, key.sequence,
            key.request_id, key.request_id_length, owner->ack_buffer, sizeof(owner->ack_buffer));
        result = MGT_MAILBOX_BUSY;
        if (observed.verdict != MGT_OWNED_IN_FLIGHT_OR_UNKNOWN) {
            MGTMailboxReceipt receipt;
            result = mgt_mailbox_read(&owner->slot, owner->hi, owner->lo, key.sequence,
                                      &receipt, owner->read_buffer, sizeof(owner->read_buffer));
            if (result == MGT_MAILBOX_OK) {
                uint32_t expected = observed.verdict == MGT_OWNED_COMPLETED_OK ? MGT_MAILBOX_SUCCESS :
                    observed.verdict == MGT_OWNED_COMPLETED_ERROR ? MGT_MAILBOX_ERROR : MGT_MAILBOX_CANCELLED;
                if (receipt.outcome != expected || receipt.length != observed.length ||
                    receipt.status != observed.status ||
                    (receipt.length != 0 && memcmp(owner->read_buffer, owner->ack_buffer, receipt.length) != 0))
                    result = MGT_MAILBOX_INVALID;
            }
            if (result == MGT_MAILBOX_OK)
                result = mgt_mailbox_ack(&owner->slot, owner->hi, owner->lo, key.sequence);
            if (result == MGT_MAILBOX_OK) owner->active = (RequestKey){0};
            else taint(owner);
        }
    }
    pthread_mutex_unlock(&owner->lock);
    return result;
}

void mgt_owned_mailbox_taint(MGTOwnedMailbox *owner) {
    if (owner == NULL) return;
    pthread_mutex_lock(&owner->lock);
    taint(owner);
    pthread_mutex_unlock(&owner->lock);
}

MGTOwnedMailboxObservation mgt_owned_mailbox_query(MGTOwnedMailbox *owner, MGTOwnedMailboxLifetime lifetime,
                                                   MGTOwnedMailboxIdentity key, void *bytes, size_t capacity) {
    MGTOwnedMailboxObservation observed = {0};
    if (owner == NULL || !valid_key(owner, key) || !valid_lifetime(lifetime) ||
        lifetime.pid != owner->slot.target_pid || lifetime.start_token_length != owner->start_token_length ||
        memcmp(lifetime.start_token, owner->start_token, lifetime.start_token_length) != 0) return observed;
    pthread_mutex_lock(&owner->lock);
    if (!owner->tainted) {
        observed = mgt_owned_ring_query(&owner->ring, owner->hi, owner->lo, key.sequence,
                                        key.request_id, key.request_id_length, bytes, capacity);
    }
    pthread_mutex_unlock(&owner->lock);
    return observed;
}
