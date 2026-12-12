// Only the supervisor-owned heartbeat links this resident consumer. The two
// words below exercise real receipts without a game runtime or evaluator.
#include "MailboxExports.h"
#define MGT_MAILBOX_IMAGE_NAME "OwnedHeartbeat"
#define MGT_MAILBOX_RENDEZVOUS_ENABLED 1
#ifdef MGT_OWNED_SPEED
#include <dlfcn.h>
#include <mach-o/dyld.h>
#define MGT_MAILBOX_HAS_CONTROL 1
#define MGT_MAILBOX_CONTROL_ON_LISTENER 1
static uintptr_t image_base;
static unsigned lease_number;
#endif

typedef struct {
    MGTMailboxSlot *slot;
    uint64_t hi, lo;
} MailboxLease;
#include "MailboxConsumer.h"

static int mgtMailboxIsReady(void) { return 1; }
static int mgtMailboxStatusProvesUnevaluated(int32_t status) { return status == -1000; }

static int mgtMailboxRendezvousInstallSlot(int slot_fd, int wake_fd, uint64_t hi, uint64_t lo,
                                          uint32_t pid, char *output, size_t size) {
#ifdef MGT_OWNED_SPEED
    int locked __attribute__((cleanup(mgtMailboxUnlockControl))) = 0;
    int rc = mgtMailboxBeginInstallWithControlGuard(&locked, output, size);
#else
    int rc = mgtMailboxBeginInstall(output, size);
#endif
    MGTMailboxSlot *slot = NULL;
    if (rc) close(slot_fd);
    else rc = mgtMailboxMapSlotFd(slot_fd, hi, lo, pid, &slot, output, size);
    if (rc) {
        close(wake_fd);
        return rc;
    }
    MailboxLease candidate = { slot, hi, lo };
    installing = 1;
#ifdef MGT_OWNED_SPEED
    rc = mgtMailboxFinishRendezvousInstall(&candidate, wake_fd, 0, pid);
    if (rc == 0) ++lease_number;
    return rc;
#else
    return mgtMailboxFinishInstallWithWake(&candidate, wake_fd, 0);
#endif
}

#ifdef MGT_OWNED_SPEED
#define mgtMailboxRendezvousControl ownedControl
#include "TimeWarpControl.h"
#undef mgtMailboxRendezvousControl

// Let the actual receiver finish first. Only the response is distorted.
static int mgtMailboxRendezvousControl(uint32_t operation, uint32_t flags, const uint8_t *payload,
                                       uint32_t length, uint32_t *value, double *speed,
                                       char *output, size_t capacity) {
    int status = ownedControl(operation, flags, payload, length, value, speed, output, capacity);
    FILE *trace = fopen("controls", "a");
    if (!trace || fprintf(trace, "%u %u %d %g %u %u\n", operation, length, status, *speed,
                          mgt_rdv_control_owner_pid, lease_number) < 0 || fclose(trace)) abort();
    if (operation == MGT_H2_TW_SET_SPEED && status == 0) {
        if (!access("wrong-readback", F_OK)) *speed = 0.25;
        if (!access("late-reply", F_OK)) sleep(4);
    }
    return status;
}
#endif

#include "MailboxRendezvous.h"

static void mgtMailboxExecute(MailboxLease *lease, const MGTMailboxRequest *req, uint64_t started) {
    static unsigned count = 0;
    if (req->length == 8 && !memcmp(req->source, "mutation", 8)) ++count;
    else if (req->length != 5 || memcmp(req->source, "count", 5)) {
        finishRequest(lease, req, MGT_MAILBOX_ERROR, -1000, "unsupported", 11, started);
        return;
    }
    FILE *trace = fopen("executed", "a");
    if (!trace || fprintf(trace, "%.*s:%u\n", (int)req->length, (const char *)req->source, count) < 0 ||
        fclose(trace)) abort();
    char value[16];
    int length = snprintf(value, sizeof(value), "%u", count);
    finishRequest(lease, req, MGT_MAILBOX_SUCCESS, 0, value, length, started);
}

EXPORT int ownedStart(void) {
#ifdef MGT_OWNED_SPEED
    image_base = (uintptr_t)_dyld_get_image_header(0);
#endif
    char path[PATH_MAX], directory[PATH_MAX], error[512] = {0};
    if (!getcwd(directory, sizeof(directory))) return 1;
    snprintf(path, sizeof(path), "%s/mgt-r-test-%d.sock", directory, getpid());
    int status = mgtRdvStart(path, error, sizeof(error));
    if (status) fprintf(stderr, "%s\n", error);
    return status;
}

EXPORT void ownedPump(void) { mgtCommandMailboxPump(); }
