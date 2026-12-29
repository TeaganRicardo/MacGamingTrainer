#ifndef MGT_MAHJONG_DEFERRED_CLAIM_H
#define MGT_MAHJONG_DEFERRED_CLAIM_H
#include "MailboxProtocol.h"
#include <stdbool.h>
// Compare the active mapping before dereferencing a possibly retired mmap.
typedef struct {
    MGTMailboxSlot *slot;
    uint64_t hi,lo,sequence,started,epoch;
} MahjongDeferredClaim;
static bool deferredClaimMatches(const MahjongDeferredClaim *claim,
                                 MGTMailboxSlot *active,uint64_t hi,uint64_t lo,uint64_t epoch) {
    return claim->epoch&&claim->epoch==epoch&&claim->slot&&claim->slot==active&&
        claim->hi==hi&&claim->lo==lo&&claim->sequence&&
        mgt_mailbox_validate(active,hi,lo)==MGT_MAILBOX_OK&&
        mgt_mailbox_state(active)==MGT_MAILBOX_EXECUTING&&active->sequence==claim->sequence&&
        atomic_load_explicit(&active->highest_sequence,memory_order_acquire)==claim->sequence;
}
static bool deferredClaimMayContinue(const MahjongDeferredClaim *claim,
                                     MGTMailboxSlot *active,uint64_t hi,uint64_t lo,uint64_t epoch) {
    return deferredClaimMatches(claim,active,hi,lo,epoch)&&mgt_mailbox_flags(active)==0;
}
// Game-event admission: no effect can start after the authenticated lease
// closes or its owner watch is lost. The caller checks the current producer
// at the event boundary; this is never polled while idle.
static bool deferredEffectLeaseAllows(const MGTMailboxSlot *slot,bool tainted,uint64_t watchEpoch,bool watchLost) {
    return slot&&!tainted&&watchEpoch&&!watchLost&&mgt_mailbox_flags(slot)==0;
}
#endif
