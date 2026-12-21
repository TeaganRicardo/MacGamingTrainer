#ifndef MGT_OWNED_MAILBOX_H
#define MGT_OWNED_MAILBOX_H

#include "../MailboxProtocol.h"

/* Only for application-owned peers. The native owner and its receipt ring
 * outlive producer instances. Neither ring storage nor its request binding
 * belongs to the producer-writable slot. Keep the owner alive while in use. */
typedef struct MGTOwnedMailbox MGTOwnedMailbox;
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
    MGTMailboxOutcome outcome;
    int32_t status;
    const void *bytes;
    size_t length;
    int classified_refusal;
} MGTOwnedMailboxExecution;

/* The trusted native executor's output bytes must remain valid until dispatch
 * returns. It is called only after a winning native claim, outside the lock. */
typedef MGTOwnedMailboxExecution (*MGTOwnedMailboxExecutor)(MGTMailboxRequest request, void *context);

/* The application assigns a fresh generation for each owner in a lifetime.
 * Store the verified native consumer lifetime independently of the key. */
MGTOwnedMailbox *mgt_owned_mailbox_create(uint64_t hi, uint64_t lo, uint32_t producer,
                                          MGTOwnedMailboxLifetime lifetime);
void mgt_owned_mailbox_destroy(MGTOwnedMailbox *owner);
int mgt_owned_mailbox_submit(MGTOwnedMailbox *owner, MGTOwnedMailboxIdentity key, const void *bytes, size_t length);
int mgt_owned_mailbox_dispatch(MGTOwnedMailbox *owner, MGTOwnedMailboxExecutor execute, void *context);
int mgt_owned_mailbox_cancel(MGTOwnedMailbox *owner, MGTOwnedMailboxIdentity key);
int mgt_owned_mailbox_acknowledge(MGTOwnedMailbox *owner, MGTOwnedMailboxIdentity key);
void mgt_owned_mailbox_taint(MGTOwnedMailbox *owner);

/* Observation does not claim, cancel, acknowledge, clear a fence or replay.
 * On unknown/mismatch/insufficient space, bytes is untouched. */
MGTOwnedMailboxObservation mgt_owned_mailbox_query(MGTOwnedMailbox *owner, MGTOwnedMailboxLifetime lifetime,
                                                   MGTOwnedMailboxIdentity key, void *bytes, size_t capacity);

#endif
