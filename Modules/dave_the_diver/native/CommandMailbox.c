#include <mach-o/dyld.h>
#include <math.h>
#include <string.h>
#include "DaveRuntime.h"
#include "SupportedBuildIdentity.h"
#include "MailboxExports.h"

#define MGT_MAILBOX_IMAGE_NAME "DAVE THE DIVER"
#define MGT_MAILBOX_RENDEZVOUS_ENABLED 1
typedef struct {
    MGTMailboxSlot *slot;
    uint64_t hi, lo;
} MailboxLease;
#include "MailboxConsumer.h"

#include "DaveControls.h"

static int mgtMailboxStatusProvesUnevaluated(int32_t status) { return status == INVALID_PACKET; }
static int mgtMailboxIsReady(void) { return runtime.read != NULL; }

static void mgtMailboxExecute(MailboxLease *lease, const MGTMailboxRequest *request, uint64_t started) {
    char reply[DAVE_REPLY_BYTES];
    size_t length = 0;
    int result = daveCommand((const uint8_t *)request->source, request->length, reply, &length);
    if (result) {
        const char *error = result == INVALID_PACKET ? "invalid" : "readback";
        finishRequest(lease, request, MGT_MAILBOX_ERROR, result, error, strlen(error), started);
        return;
    }
    finishRequest(lease, request, MGT_MAILBOX_SUCCESS, 0, reply, length, started);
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
    if (!reset()) {
        process_tainted = 1;
        return mgtMailboxFinishInstallWithWake(&candidate, wake, INSTALL_RESTART_REQUIRED);
    }
    return mgtMailboxFinishInstallWithWake(&candidate, wake, 0);
}

#include "MailboxRendezvous.h"

// Early Unity plugins can precede the executable in dyld's image list.
static int verifyGame(char *diagnostic, size_t size) {
    uint32_t count = _dyld_image_count();
    for (uint32_t index = 0; index < count; ++index) {
        const struct mach_header *header = _dyld_get_image_header(index);
        if (header && header->filetype == MH_EXECUTE)
            return mgtMailboxVerifyImage((uintptr_t)header, CPU_TYPE_ARM64, 0, mgt_rdv_game_uuid,
                                         MGT_SUPPORTED_GAME_DESCRIPTION, diagnostic, size);
    }
    return failure(diagnostic, size, INSTALL_FAILURE, "Cannot identify the Dave executable");
}

EXPORT int MGTDaveStart(const char *path, DaveRuntime api, char *diagnostic, size_t size) {
    if (!pthread_main_np() || runtime.read || !api.read || !api.protect || !api.edit)
        return failure(diagnostic, size, INSTALL_FAILURE, "Invalid or duplicate Dave runtime");
    if (verifyGame(diagnostic, size)) return INSTALL_FAILURE;
    runtime = api;
    int rc = mgtRdvStart(path, diagnostic, size);
    if (rc) runtime = (DaveRuntime){0};
    return rc;
}

EXPORT void MGTDaveUpdate(void) {
    if (!pthread_main_np() || !runtime.read || in_pump || installing) return;
    MGTMailboxSlot *slot = active_lease.slot;
    if (hasSettings() && (!slot || mgt_mailbox_flags(slot) || process_tainted || !producerAlive(slot->producer_pid)))
        { if (!reset()) process_tainted = 1; }
    if (!maintain()) process_tainted = 1;
    mgtCommandMailboxPump();
}

#include <dispatch/dispatch.h>
#include "DaveUnity.h"

static dispatch_source_t playerTimer;

static void tickUnity(void *context) {
    (void)context;
    MGTDaveUpdate();
}

// The Unity player owns the main queue. Never attach a second thread to
// IL2CPP, change the game loop, or retain a player across frames.
EXPORT int MGTDaveUnityStart(const char *path, char *diagnostic, size_t size) {
    if (!pthread_main_np() || runtime.read)
        return failure(diagnostic, size, INSTALL_FAILURE, "Invalid or duplicate Unity startup");
    if (verifyGame(diagnostic, size)) return INSTALL_FAILURE;
    DaveRuntime api;
    if (!MGTDaveUnityRuntime(&api, diagnostic, size)) return INSTALL_FAILURE;
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    if (!timer) return failure(diagnostic, size, INSTALL_FAILURE, "Cannot create Unity timer");
    int result = MGTDaveStart(path, api, diagnostic, size);
    if (result) {
        dispatch_source_cancel(timer);
        dispatch_resume(timer);
        dispatch_release(timer);
        return result;
    }
    playerTimer = timer;
    dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC, 5 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler_f(timer, tickUnity);
    dispatch_resume(timer);
    return 0;
}

// Unity loads this plug-in through its normal startup callback. No
// worker or game launcher is needed in the launching process.
static bool playerLoaded;
static void startPlayer(void *unused) {
    (void)unused;
    if (!playerLoaded) return;
    static unsigned attempts;
    char path[PATH_MAX], directory[PATH_MAX], detail[256] = {0};
    size_t count = confstr(_CS_DARWIN_USER_TEMP_DIR, directory, sizeof(directory));
    if (!count || count > sizeof(directory) || verifyGame(detail, sizeof(detail))) return;
    int length = snprintf(path, sizeof(path), "%smgt-r-dave-%d.sock", directory, getpid());
    if (length < 1 || (size_t)length >= sizeof(path)) return;
    if (!MGTDaveUnityStart(path, detail, sizeof(detail))) return;
    if (++attempts < 60 && !runtime.read)
        dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), NULL, startPlayer);
    else fprintf(stderr, "MGT Dave Unity startup failed: %s\n", detail);
}

EXPORT void UnityPluginLoad(void *interfaces) {
    if (!interfaces || playerLoaded || strcmp(getprogname(), MGT_MAILBOX_IMAGE_NAME)) return;
    playerLoaded = true;
    dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), NULL, startPlayer);
}

EXPORT void UnityPluginUnload(void) {
    playerLoaded = false;
    if (playerTimer) {
        dispatch_source_cancel(playerTimer);
        dispatch_release(playerTimer);
        playerTimer = NULL;
    }
}
