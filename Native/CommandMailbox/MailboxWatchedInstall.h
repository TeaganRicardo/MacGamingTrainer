#ifndef MGT_MAILBOX_WATCHED_INSTALL_H
#define MGT_MAILBOX_WATCHED_INSTALL_H
#include "MailboxLeaseEvents.h"

// A watched install has reached the same authenticated, mapped candidate
// boundary in every Unity Pack. The game still owns retiring its effects,
// committing the lease and activating the new watcher, in its own order.
static int mgtMailboxPrepareWatchedInstall(int fd, int wake, uint64_t hi, uint64_t lo,
        uint32_t owner, char *output, size_t size, MGTLeaseWatch *state,
        MGTLeaseProducer ownerIdentity, MailboxLease *candidate, MGTLeaseEvents *watch,
        const char *watchError) {
    int rc = mgtMailboxBeginInstall(output, size);
    if (rc) {
        close(fd);
        if (wake >= 0) close(wake);
        return rc;
    }
    MGTMailboxSlot *slot = NULL;
    rc = mgtMailboxMapSlotFd(fd, hi, lo, owner, &slot, output, size);
    if (rc) {
        if (wake >= 0) close(wake);
        return rc;
    }
    installing = 1;
    *candidate = (MailboxLease){slot, hi, lo};
    if (ownerIdentity.pid != owner || !mgtLeasePrepare(state, wake, ownerIdentity, watch))
        return mgtMailboxFinishRendezvousInstall(candidate, wake,
            failure(output, size, INSTALL_FAILURE, watchError), owner);
    return 0;
}
#endif
