#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <mach-o/dyld.h>
#include <math.h>
#include <stdatomic.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>
#include "DaveRuntime.h"
#include "SupportedBuildIdentity.h"
#include "MailboxExports.h"

EXPORT void MGTDaveUpdate(void);

#include "MailboxLeaseEvents.h"

static void dave_request_update(void);
static MGTLeaseWatch dave_watch = {.enqueue = dave_request_update};
static MGTLeaseProducer dave_queued_producer;
static atomic_bool dave_wake_queued, dave_unity_started;

static void dave_drain_async(void *context) {
    (void)context;
    atomic_store_explicit(&dave_wake_queued, false, memory_order_release);
    MGTDaveUpdate();
}

static void dave_request_update(void) {
    if (!atomic_load_explicit(&dave_unity_started, memory_order_acquire)) return;
    if (!atomic_exchange_explicit(&dave_wake_queued, true, memory_order_acq_rel))
        dispatch_async_f(dispatch_get_main_queue(), NULL, dave_drain_async);
}

static void dave_rendezvous_queued(uint32_t peer_pid) {
    dave_queued_producer = mgtLeaseProducer(peer_pid);
    // Only enqueue; never inline-drain the rendezvous work mutex.
    dave_request_update();
}

#define MGT_MAILBOX_RDV_WORK_QUEUED(peer_pid) dave_rendezvous_queued(peer_pid)

#define MGT_MAILBOX_IMAGE_NAME "DAVE THE DIVER"
#define MGT_MAILBOX_RENDEZVOUS_ENABLED 1
#define MGT_MAILBOX_HAS_CONTROL 1
#define MGT_MAILBOX_RETAINS_RECEIPT 1
#define MGT_MAILBOX_DISCARDS_OBSERVATIONS 1
typedef struct {
    MGTMailboxSlot *slot;
    uint64_t hi, lo;
} MailboxLease;
#include "MailboxConsumer.h"

#include "DaveControls.h"

static int mgtMailboxStatusProvesUnevaluated(int32_t status) { return status == INVALID_PACKET; }
static int mgtMailboxIsReady(void) { return runtime.read != NULL; }

static void mgtMailboxExecute(MailboxLease *lease, const MGTMailboxRequest *request, uint64_t started) {
    static char reply[DAVE_COUNTS_BYTES > DAVE_REPLY_BYTES ? DAVE_COUNTS_BYTES : DAVE_REPLY_BYTES];
    const uint8_t *packet = (const uint8_t *)request->source;
    size_t length = 0;
    bool observation = false;
    int result = daveExchange(packet, request->length, reply, &length, &observation);
    if (result) {
        const char *error = result == INVALID_PACKET ? "invalid" : "readback";
        finishRequest(lease, request, result == READBACK_FAILED ? MGT_MAILBOX_UNKNOWN : MGT_MAILBOX_ERROR,
                      result, error, strlen(error), started);
        return;
    }
    (observation ? finishObservation : finishRequest)(
        lease, request, MGT_MAILBOX_SUCCESS, 0, reply, length, started);
}

static int mgtMailboxRendezvousInstallSlot(int fd, int wake, uint64_t hi, uint64_t lo,
                                          uint32_t owner, char *output, size_t size) {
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
    MailboxLease candidate = {slot, hi, lo};
    MGTLeaseProducer owner_identity = dave_queued_producer;
    MGTLeaseEvents watch = {0};
    if (owner_identity.pid != owner || !mgtLeasePrepare(&dave_watch, wake, owner_identity, &watch))
        return mgtMailboxFinishRendezvousInstall(&candidate, wake,
            failure(output, size, INSTALL_FAILURE, "Cannot watch the authenticated mailbox producer lifetime"), owner);
    if (!resetForWorker(mgtMailboxRetirableObservation(&active_lease))) {
        process_tainted = 1;
        mgtLeaseRetire(&dave_watch);
        mgtLeaseDiscard(watch, true);
        return mgtMailboxFinishRendezvousInstall(&candidate, wake, INSTALL_RESTART_REQUIRED, owner);
    }
    int installed = mgtMailboxFinishRendezvousInstall(&candidate, wake, 0, owner);
    if (installed == 0) {
        if (!mgtLeaseActivate(&dave_watch, watch, owner_identity))
            (void)mgt_mailbox_close(slot, hi, lo);
    } else mgtLeaseDiscard(watch, true);
    return installed;
}

/* Dave has no controls. Only the control channel's peer check is needed, to
 * resolve a retained receipt. */
static int mgtMailboxRendezvousControl(uint32_t subop, uint32_t flags, const uint8_t *payload,
                                       uint32_t payload_len, uint32_t *u32_out, double *f64_out,
                                       char *output, size_t capacity) {
    (void)subop; (void)flags; (void)payload; (void)payload_len; (void)u32_out; (void)f64_out;
    return failure(output, capacity, MGT_RDV_UNSUPPORTED, "Unsupported Dave control sub-operation");
}

#include "MailboxRendezvous.h"
#include "MailboxMainQueueStart.h"

static dispatch_source_t playerTimer;
static bool unityStarted;

static void tickUnity(void *context) {
    (void)context;
    MGTDaveUpdate();
}

static void daveStopMaintenanceTimer(void) {
    if (playerTimer) {
        dispatch_source_cancel(playerTimer);
        dispatch_release(playerTimer);
        playerTimer = NULL;
    }
}

static void daveSyncMaintenanceTimer(void) {
    if (!unityStarted) return;
    bool need = hasSettings() || lockRestoreAuthorized;
    if (need && !playerTimer) {
        dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        if (!timer) return;
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC),
                                  100 * NSEC_PER_MSEC, 5 * NSEC_PER_MSEC);
        dispatch_source_set_event_handler_f(timer, tickUnity);
        playerTimer = timer;
        dispatch_resume(timer);
    } else if (!need && playerTimer) {
        daveStopMaintenanceTimer();
    }
}

EXPORT int MGTDaveStart(const char *path, DaveRuntime api, char *diagnostic, size_t size) {
    if (!pthread_main_np() || runtime.read || !api.read || !api.readSave || !api.protect || !api.edit)
        return failure(diagnostic, size, INSTALL_FAILURE, "Invalid or duplicate Dave runtime");
    if (mgtVerifyMainExecutable(diagnostic, size)) return INSTALL_FAILURE;
    runtime = api;
    // Arm the main-queue demand before the rendezvous listener can publish work.
    atomic_store_explicit(&dave_unity_started, true, memory_order_release);
    int rc = mgtRdvStart(path, diagnostic, size);
    if (rc) {
        runtime = (DaveRuntime){0};
        atomic_store_explicit(&dave_unity_started, false, memory_order_release);
    } else {
        unityStarted = true;
        daveSyncMaintenanceTimer();
    }
    return rc;
}

EXPORT void MGTDaveUpdate(void) {
    if (!pthread_main_np() || !runtime.read || in_pump || installing) return;
    MGTMailboxSlot *slot = active_lease.slot;
    bool lost = !slot || mgt_mailbox_flags(slot) || process_tainted || !producerAlive(slot->producer_pid);
    uint64_t epoch = atomic_load_explicit(&dave_watch.activeEpoch, memory_order_acquire);
    if (mgtLeaseLost(&dave_watch)) lost = true;
    // Close cancels a still-POSTED packet, and preserves a completed receipt.
    // Detecting a dead/reused producer must remove claim authority before Pump.
    if (slot && lost) {
        (void)mgt_mailbox_close(slot, active_lease.hi, active_lease.lo);
        if (epoch) mgtLeaseRetire(&dave_watch);
    }
    if (hasSettings() && lost && !resetForWorker(mgtMailboxRetirableObservation(&active_lease)))
        process_tainted = 1;
    if (!maintain()) process_tainted = 1;
    mgtCommandMailboxPump();
    if (!active_lease.slot && atomic_load_explicit(&dave_watch.activeEpoch, memory_order_acquire))
        mgtLeaseRetire(&dave_watch);
    daveSyncMaintenanceTimer();
}

#include "DaveUnity.h"

// The Unity player owns the main queue. Never attach a second thread to
// IL2CPP, change the game loop, or retain a player across frames.
EXPORT int MGTDaveUnityStart(const char *path, char *diagnostic, size_t size) {
    if (!pthread_main_np() || runtime.read)
        return failure(diagnostic, size, INSTALL_FAILURE, "Invalid or duplicate Unity startup");
    if (mgtVerifyMainExecutable(diagnostic, size)) return INSTALL_FAILURE;
    DaveRuntime api;
    if (!MGTDaveUnityRuntime(&api, diagnostic, size)) return -4;
    return MGTDaveStart(path, api, diagnostic, size);
}

#ifdef MGT_DAVE_DIRECT_FIXTURE
extern int fixtureDirectStart(const char *path, char *diagnostic, size_t size);
#endif

static int mgtMainQueueStart(const char *socket_path, char *diagnostic, size_t size) {
#ifdef MGT_DAVE_DIRECT_FIXTURE
    return fixtureDirectStart(socket_path, diagnostic, size);
#else
    return MGTDaveUnityStart(socket_path, diagnostic, size);
#endif
}
