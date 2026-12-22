#ifndef MGT_OWNED_RECEIPT_RING_H
#define MGT_OWNED_RECEIPT_RING_H

#include "../MailboxProtocol.h"
#include <pthread.h>

enum {
    MGT_OWNED_RECEIPT_COUNT = 8,
    MGT_OWNED_REQUEST_ID_CAPACITY = 512,
    MGT_OWNED_LIFETIME_CAPACITY = 512,
    MGT_OWNED_RESULT_CAPACITY = MGT_MAILBOX_RESULT_CAPACITY
};

typedef struct {
    uint64_t generation_hi;
    uint64_t generation_lo;
    uint64_t sequence;
    const void *request_id;
    size_t request_id_length;
} MGTOwnedMailboxIdentity;

typedef struct {
    uint32_t pid;
    const void *start_token;
    size_t start_token_length;
} MGTOwnedMailboxLifetime;

typedef enum {
    MGT_OWNED_IN_FLIGHT_OR_UNKNOWN = 0,
    MGT_OWNED_COMPLETED_OK = 1,
    MGT_OWNED_COMPLETED_ERROR = 2,
    MGT_OWNED_NOT_CLAIMED_PROVEN = 3
} MGTOwnedMailboxVerdict;

typedef struct {
    MGTOwnedMailboxVerdict verdict;
    int32_t status;
    size_t length;
} MGTOwnedMailboxObservation;

typedef struct {
    uint64_t generation_hi;
    uint64_t generation_lo;
    uint64_t sequence;
    size_t id_length;
    unsigned char id[MGT_OWNED_REQUEST_ID_CAPACITY];
    MGTOwnedMailboxObservation observation;
    unsigned char bytes[MGT_OWNED_RESULT_CAPACITY];
} MGTOwnedReceiptRingEntry;

/* Bounded, thread-safe native receipt ring shared by OwnedMailbox and all
 * game-side CommandMailbox consumers. Missing, evicted, mismatched or tainted
 * state always fails closed to MGT_OWNED_IN_FLIGHT_OR_UNKNOWN. */
typedef struct {
    pthread_mutex_t lock;
    int initialized;
    int tainted;
    size_t next;
    MGTOwnedReceiptRingEntry entries[MGT_OWNED_RECEIPT_COUNT];
} MGTOwnedReceiptRing;

#define MGT_OWNED_RECEIPT_RING_INITIALIZER { .lock = PTHREAD_MUTEX_INITIALIZER, .initialized = 1, .tainted = 0, .next = 0 }

static inline int mgt_owned_ring_init(MGTOwnedReceiptRing *ring) {
    if (ring == NULL) return -1;
    memset(ring, 0, sizeof(*ring));
    if (pthread_mutex_init(&ring->lock, NULL) != 0) return -1;
    ring->initialized = 1;
    return 0;
}

static inline void mgt_owned_ring_destroy(MGTOwnedReceiptRing *ring) {
    if (ring == NULL || !ring->initialized) return;
    pthread_mutex_destroy(&ring->lock);
    ring->initialized = 0;
}

static inline int mgt_owned_ring_matches_key(const MGTOwnedReceiptRingEntry *entry,
                                             uint64_t hi, uint64_t lo, uint64_t sequence,
                                             const void *request_id, size_t request_id_length) {
    if (entry->sequence == 0 || entry->generation_hi != hi || entry->generation_lo != lo
        || entry->sequence != sequence) return 0;
    if (entry->id_length == 0) return 1;
    return request_id != NULL && entry->id_length == request_id_length
        && memcmp(entry->id, request_id, entry->id_length) == 0;
}

static inline const MGTOwnedReceiptRingEntry *mgt_owned_ring_find_locked(
    const MGTOwnedReceiptRing *ring, uint64_t hi, uint64_t lo, uint64_t sequence,
    const void *request_id, size_t request_id_length) {
    for (size_t i = 0; i < MGT_OWNED_RECEIPT_COUNT; ++i) {
        if (mgt_owned_ring_matches_key(&ring->entries[i], hi, lo, sequence,
                                       request_id, request_id_length)) {
            return &ring->entries[i];
        }
    }
    return NULL;
}

static inline void mgt_owned_ring_taint_locked(MGTOwnedReceiptRing *ring) {
    ring->tainted = 1;
}

static inline void mgt_owned_ring_taint(MGTOwnedReceiptRing *ring) {
    if (ring == NULL || !ring->initialized) return;
    pthread_mutex_lock(&ring->lock);
    ring->tainted = 1;
    pthread_mutex_unlock(&ring->lock);
}

static inline int mgt_owned_ring_is_tainted(MGTOwnedReceiptRing *ring) {
    if (ring == NULL || !ring->initialized) return 1;
    pthread_mutex_lock(&ring->lock);
    int tainted = ring->tainted;
    pthread_mutex_unlock(&ring->lock);
    return tainted;
}

static inline void mgt_owned_ring_record_locked(
    MGTOwnedReceiptRing *ring, uint64_t hi, uint64_t lo, uint64_t sequence,
    const void *request_id, size_t request_id_length,
    MGTOwnedMailboxObservation observed, const void *bytes) {
    MGTOwnedReceiptRingEntry *entry = &ring->entries[ring->next];
    ring->next = (ring->next + 1) % MGT_OWNED_RECEIPT_COUNT;
    entry->generation_hi = hi;
    entry->generation_lo = lo;
    entry->sequence = sequence;
    entry->id_length = request_id_length;
    if (request_id_length != 0) memcpy(entry->id, request_id, request_id_length);
    entry->observation = observed;
    if (observed.length != 0) memcpy(entry->bytes, bytes, observed.length);
}

/* Classify a native mailbox completion into the strict 4-state verdict and
 * record it if deterministic. Any unknown/malformed outcome permanently taints
 * the ring without recording a clearable receipt. */
static inline MGTOwnedMailboxVerdict mgt_owned_ring_record_outcome(
    MGTOwnedReceiptRing *ring, uint64_t hi, uint64_t lo, uint64_t sequence,
    const void *request_id, size_t request_id_length,
    uint32_t outcome, int32_t status, const void *bytes, size_t length,
    int classified_refusal) {
    static const char unknown_prefix[] = "MGT_OUTCOME_UNKNOWN:";
    if (ring == NULL || !ring->initialized || sequence == 0 || (hi == 0 && lo == 0)
        || request_id_length > MGT_OWNED_REQUEST_ID_CAPACITY
        || (request_id == NULL && request_id_length != 0)) {
        if (ring != NULL && ring->initialized) mgt_owned_ring_taint(ring);
        return MGT_OWNED_IN_FLIGHT_OR_UNKNOWN;
    }

    MGTOwnedMailboxObservation observed = {0};
    if (length <= MGT_OWNED_RESULT_CAPACITY && (bytes != NULL || length == 0)
        && (length < sizeof(unknown_prefix) - 1
            || memcmp(bytes, unknown_prefix, sizeof(unknown_prefix) - 1) != 0)) {
        if (outcome == MGT_MAILBOX_SUCCESS && status == 0 && !classified_refusal) {
            observed.verdict = MGT_OWNED_COMPLETED_OK;
            observed.status = 0;
            observed.length = length;
        } else if (outcome == MGT_MAILBOX_ERROR && status != 0 && classified_refusal) {
            observed.verdict = MGT_OWNED_COMPLETED_ERROR;
            observed.status = status;
            observed.length = length;
        } else if (outcome == MGT_MAILBOX_CANCELLED && status == 0 && length == 0) {
            observed.verdict = MGT_OWNED_NOT_CLAIMED_PROVEN;
            observed.status = 0;
            observed.length = 0;
        }
    }

    pthread_mutex_lock(&ring->lock);
    if (ring->tainted || observed.verdict == MGT_OWNED_IN_FLIGHT_OR_UNKNOWN) {
        ring->tainted = 1;
        observed.verdict = MGT_OWNED_IN_FLIGHT_OR_UNKNOWN;
    } else {
        mgt_owned_ring_record_locked(ring, hi, lo, sequence, request_id, request_id_length,
                                     observed, bytes);
    }
    pthread_mutex_unlock(&ring->lock);
    return observed.verdict;
}

/* Read-only lookup: never modifies ring state, lifts taint, or replays. */
static inline MGTOwnedMailboxObservation mgt_owned_ring_query(
    MGTOwnedReceiptRing *ring, uint64_t hi, uint64_t lo, uint64_t sequence,
    const void *request_id, size_t request_id_length,
    void *bytes, size_t capacity) {
    MGTOwnedMailboxObservation observed = {0};
    if (ring == NULL || !ring->initialized || sequence == 0 || (hi == 0 && lo == 0)
        || request_id_length > MGT_OWNED_REQUEST_ID_CAPACITY
        || (request_id == NULL && request_id_length != 0)) {
        return observed;
    }
    pthread_mutex_lock(&ring->lock);
    if (!ring->tainted) {
        const MGTOwnedReceiptRingEntry *entry = mgt_owned_ring_find_locked(
            ring, hi, lo, sequence, request_id, request_id_length);
        if (entry != NULL && capacity >= entry->observation.length
            && (bytes != NULL || entry->observation.length == 0)) {
            observed = entry->observation;
            if (observed.length != 0) memcpy(bytes, entry->bytes, observed.length);
        }
    }
    pthread_mutex_unlock(&ring->lock);
    return observed;
}

#endif
