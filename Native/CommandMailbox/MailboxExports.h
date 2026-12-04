/* Exported command-mailbox protocol entry points. A module's mailbox library
 * includes this once. The App loads the same library for the producer side, so
 * every shared-memory transition uses one C11 ABI in both processes. */
#ifndef MGT_MAILBOX_EXPORTS_H
#define MGT_MAILBOX_EXPORTS_H
#include "MailboxProtocol.h"

#define EXPORT __attribute__((visibility("default")))

EXPORT uint32_t MGTMailboxABI(void) { return MGT_MAILBOX_ABI; }
EXPORT size_t MGTMailboxSize(void) { return sizeof(MGTMailboxSlot); }
EXPORT int MGTMailboxInit(void *memory, size_t size, uint64_t hi, uint64_t lo,
                          uint32_t producer, uint32_t target) {
    if (size != sizeof(MGTMailboxSlot)) return MGT_MAILBOX_INVALID;
    return mgt_mailbox_init(memory, hi, lo, producer, target);
}
EXPORT int MGTMailboxSubmit(void *memory, uint64_t hi, uint64_t lo, uint64_t sequence,
                            const void *source, size_t length) {
    return mgt_mailbox_submit(memory, hi, lo, sequence, source, length);
}
EXPORT int MGTMailboxRead(void *memory, uint64_t hi, uint64_t lo, uint64_t sequence,
                          MGTMailboxReceipt *receipt, void *output, size_t capacity) {
    return mgt_mailbox_read(memory, hi, lo, sequence, receipt, output, capacity);
}
EXPORT int MGTMailboxAck(void *memory, uint64_t hi, uint64_t lo, uint64_t sequence) {
    return mgt_mailbox_ack(memory, hi, lo, sequence);
}
EXPORT int MGTMailboxCancel(void *memory, uint64_t hi, uint64_t lo, uint64_t sequence) {
    return mgt_mailbox_cancel(memory, hi, lo, sequence);
}
EXPORT int MGTMailboxClose(void *memory, uint64_t hi, uint64_t lo) {
    return mgt_mailbox_close(memory, hi, lo);
}
EXPORT int MGTMailboxPoison(void *memory, uint64_t hi, uint64_t lo) {
    return mgt_mailbox_poison(memory, hi, lo);
}
EXPORT uint32_t MGTMailboxGetState(void *memory) {
    return memory == NULL ? UINT32_MAX : mgt_mailbox_state(memory);
}

/* Diagnostic snapshots never claim or acknowledge a request. Counters can
 * advance independently while sampled; receipt identity remains authoritative. */
EXPORT int MGTMailboxDiagnostics(void *memory, uint64_t hi, uint64_t lo,
                                 uint64_t *output, size_t count) {
    MGTMailboxSlot *slot = memory;
    int result = mgt_mailbox_validate(slot, hi, lo);
    if (result != MGT_MAILBOX_OK) return result;
    if (output == NULL || count < 6) return MGT_MAILBOX_CAPACITY;
    uint32_t control = atomic_load_explicit(&slot->control, memory_order_acquire);
    output[0] = control & MGT_MAILBOX_STATE_MASK;
    output[1] = control & MGT_MAILBOX_LEASE_FLAGS;
    output[2] = atomic_load_explicit(&slot->heartbeat_count, memory_order_acquire);
    output[3] = atomic_load_explicit(&slot->heartbeat_ns, memory_order_relaxed);
    output[4] = atomic_load_explicit(&slot->claimed_count, memory_order_relaxed);
    output[5] = atomic_load_explicit(&slot->completed_count, memory_order_relaxed);
    return MGT_MAILBOX_OK;
}

#endif
