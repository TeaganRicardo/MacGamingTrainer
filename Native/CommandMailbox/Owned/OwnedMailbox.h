#ifndef MGT_OWNED_MAILBOX_H
#define MGT_OWNED_MAILBOX_H

#include "OwnedReceiptRing.h"

/* Only for application-owned peers. The native owner and its receipt ring
 * outlive producer instances. Neither ring storage nor its request binding
 * belongs to the producer-writable slot. Keep the owner alive while in use. */
typedef struct MGTOwnedMailbox MGTOwnedMailbox;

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
