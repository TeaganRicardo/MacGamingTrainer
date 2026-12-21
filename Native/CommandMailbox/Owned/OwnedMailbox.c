#define _POSIX_C_SOURCE 200809L
#include "OwnedMailbox.h"
#include <pthread.h>
#include <stdlib.h>

typedef struct {
    uint64_t sequence;
    size_t id_length;
    unsigned char id[MGT_OWNED_REQUEST_ID_CAPACITY];
} RequestKey;

typedef struct {
    RequestKey key;
    MGTOwnedMailboxObservation observation;
    unsigned char bytes[MGT_MAILBOX_RESULT_CAPACITY];
} Entry;

struct MGTOwnedMailbox {
    pthread_mutex_t lock;
    uint64_t hi, lo;
    size_t start_token_length;
    unsigned char start_token[MGT_OWNED_LIFETIME_CAPACITY];
    int tainted;
    size_t next;
    RequestKey active;
    Entry entries[MGT_OWNED_RECEIPT_COUNT];
    unsigned char ack_buffer[MGT_MAILBOX_RESULT_CAPACITY];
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

static Entry *find(MGTOwnedMailbox *owner, MGTOwnedMailboxIdentity key) {
    for (size_t i = 0; i < MGT_OWNED_RECEIPT_COUNT; ++i)
        if (matches(&owner->entries[i].key, key)) return &owner->entries[i];
    return NULL;
}

static void record(MGTOwnedMailbox *owner, MGTOwnedMailboxObservation observed, const void *bytes) {
    Entry *entry = &owner->entries[owner->next];
    owner->next = (owner->next + 1) % MGT_OWNED_RECEIPT_COUNT;
    entry->key = owner->active;
    entry->observation = observed;
    if (observed.length != 0) memcpy(entry->bytes, bytes, observed.length);
}

static void taint(MGTOwnedMailbox *owner) {
    owner->tainted = 1;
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
        pthread_mutex_init(&owner->lock, NULL) != 0) {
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
    MGTOwnedMailboxObservation observed = {0};
    static const char unknown[] = "MGT_OUTCOME_UNKNOWN:";
    if (!owner->tainted && native.length <= MGT_MAILBOX_RESULT_CAPACITY &&
        (native.bytes != NULL || native.length == 0) &&
        (native.length < sizeof(unknown) - 1 || memcmp(native.bytes, unknown, sizeof(unknown) - 1) != 0)) {
        if (native.outcome == MGT_MAILBOX_SUCCESS && native.status == 0 && !native.classified_refusal)
            observed.verdict = MGT_OWNED_COMPLETED_OK;
        else if (native.outcome == MGT_MAILBOX_ERROR && native.status != 0 && native.classified_refusal)
            observed.verdict = MGT_OWNED_COMPLETED_ERROR;
    }
    if (observed.verdict == MGT_OWNED_IN_FLIGHT_OR_UNKNOWN) {
        taint(owner);
        (void)mgt_mailbox_complete(&owner->slot, owner->hi, owner->lo, request.sequence,
                                  MGT_MAILBOX_UNKNOWN, native.status, NULL, 0, elapsed);
        result = MGT_MAILBOX_POISONED;
    } else {
        result = mgt_mailbox_complete(&owner->slot, owner->hi, owner->lo, request.sequence,
                                      native.outcome, native.status, native.bytes, native.length, elapsed);
        if (result != MGT_MAILBOX_OK) taint(owner);
        else {
            observed.status = native.status;
            observed.length = native.length;
            record(owner, observed, native.bytes);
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
        if (result == MGT_MAILBOX_OK)
            record(owner, (MGTOwnedMailboxObservation){.verdict = MGT_OWNED_NOT_CLAIMED_PROVEN}, NULL);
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
        Entry *entry = find(owner, key);
        result = MGT_MAILBOX_BUSY;
        if (entry != NULL) {
            MGTMailboxReceipt receipt;
            result = mgt_mailbox_read(&owner->slot, owner->hi, owner->lo, key.sequence,
                                      &receipt, owner->ack_buffer, sizeof(owner->ack_buffer));
            if (result == MGT_MAILBOX_OK) {
                uint32_t expected = entry->observation.verdict == MGT_OWNED_COMPLETED_OK ? MGT_MAILBOX_SUCCESS :
                    entry->observation.verdict == MGT_OWNED_COMPLETED_ERROR ? MGT_MAILBOX_ERROR : MGT_MAILBOX_CANCELLED;
                if (receipt.outcome != expected || receipt.length != entry->observation.length ||
                    receipt.status != entry->observation.status ||
                    memcmp(owner->ack_buffer, entry->bytes, receipt.length) != 0)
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
        const Entry *entry = find(owner, key);
        if (entry != NULL && capacity >= entry->observation.length &&
            (bytes != NULL || entry->observation.length == 0)) {
            observed = entry->observation;
            if (observed.length != 0) memcpy(bytes, entry->bytes, observed.length);
        }
    }
    pthread_mutex_unlock(&owner->lock);
    return observed;
}
