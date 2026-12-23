#include <mach-o/dyld.h>
#include <math.h>
#include <string.h>
#include "DaveRuntime.h"
#include "SupportedBuildIdentity.h"
#include "MailboxExports.h"

#define MGT_MAILBOX_IMAGE_NAME "DAVE THE DIVER"
#define MGT_MAILBOX_RENDEZVOUS_ENABLED 1
#define MGT_MAILBOX_HAS_CONTROL 1
#define MGT_MAILBOX_RETAINS_RECEIPT 1
typedef struct {
    MGTMailboxSlot *slot;
    uint64_t hi, lo;
} MailboxLease;
#include "MailboxConsumer.h"

#include "DaveControls.h"

static int mgtMailboxStatusProvesUnevaluated(int32_t status) { return status == INVALID_PACKET; }
static int mgtMailboxIsReady(void) { return runtime.read != NULL; }

/* Only a clean, nonempty JSON uint32 array receipt is definite for reconnect proof. */
static int mgtMailboxReceiptIsDefinite(uint32_t outcome, int32_t status,
                                       const unsigned char *result, size_t length) {
    if (outcome != MGT_MAILBOX_SUCCESS || status != 0 || result == NULL || length < 3
        || result[0] != '[' || result[length - 1] != ']') return 0;
    int has_digit = 0;
    for (size_t index = 1; index + 1 < length; ++index) {
        unsigned char byte = result[index];
        if (byte >= '0' && byte <= '9') { has_digit = 1; continue; }
        if (byte != ',' && byte != ' ') return 0;
    }
    return has_digit;
}

static void mgtMailboxExecute(MailboxLease *lease, const MGTMailboxRequest *request, uint64_t started) {
    static char reply[DAVE_COUNTS_BYTES > DAVE_REPLY_BYTES ? DAVE_COUNTS_BYTES : DAVE_REPLY_BYTES];
    const uint8_t *packet = (const uint8_t *)request->source;
    size_t length = 0;
    int result = isCountsRequest(packet, request->length) ? daveCounts(packet, request->length, reply, &length)
                                                          : daveCommand(packet, request->length, reply, &length);
    if (result) {
        const char *error = result == INVALID_PACKET ? "invalid" : "readback";
        finishRequest(lease, request, result == READBACK_FAILED ? MGT_MAILBOX_UNKNOWN : MGT_MAILBOX_ERROR,
                      result, error, strlen(error), started);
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
    if (!atomic_load_explicit(&receipt_pending, memory_order_acquire) && !reset()) {
        process_tainted = 1;
        return mgtMailboxFinishRendezvousInstall(&candidate, wake, INSTALL_RESTART_REQUIRED, owner);
    }
    return mgtMailboxFinishRendezvousInstall(&candidate, wake, 0, owner);
}

static int mgtMailboxRendezvousControl(uint32_t subop, uint32_t flags, const uint8_t *payload,
                                       uint32_t payload_len, uint32_t *u32_out, double *f64_out,
                                       char *output, size_t capacity) {
    (void)subop;
    (void)flags;
    (void)payload;
    (void)payload_len;
    if (u32_out != NULL) *u32_out = 0;
    if (f64_out != NULL) *f64_out = 0.0;
    return failure(output, capacity, MGT_RDV_UNSUPPORTED, "Unsupported Dave control sub-operation");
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
    if (hasSettings() && !atomic_load_explicit(&receipt_pending, memory_order_acquire)
        && (!slot || mgt_mailbox_flags(slot) || process_tainted || !producerAlive(slot->producer_pid)))
        { if (!reset()) process_tainted = 1; }
    if (!maintain()) process_tainted = 1;
    mgtCommandMailboxPump();
}

#include <dispatch/dispatch.h>
#include <stddef.h>
#include <stdlib.h>
#include <sys/time.h>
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
    if (!MGTDaveUnityRuntime(&api, diagnostic, size)) return -4;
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

#if defined(__APPLE__) && defined(__aarch64__) && !defined(MGT_MAILBOX_RUNTIME_TEST) && !defined(MGT_MAILBOX_PORTABLE_TEST)
enum { INSTALL_NOT_READY = -4 };

#ifdef MGT_DAVE_DIRECT_FIXTURE
extern int fixtureDirectStart(const char *path, char *diagnostic, size_t size);
#endif

typedef struct {
    uint32_t version;
    _Atomic uint32_t done;
    int32_t status;
    uint32_t reserved;
    uint64_t image_base;
    uint64_t deadline_ns;
    uint8_t expected_mailbox_uuid[16];
    char socket_path[256];
    char output[4096];
} MGTDirectBootstrapArgs;

_Static_assert(offsetof(MGTDirectBootstrapArgs, done) == 4, "done offset mismatch");
_Static_assert(offsetof(MGTDirectBootstrapArgs, status) == 8, "status offset mismatch");
_Static_assert(offsetof(MGTDirectBootstrapArgs, image_base) == 16, "image_base offset mismatch");
_Static_assert(offsetof(MGTDirectBootstrapArgs, deadline_ns) == 24, "deadline_ns offset mismatch");
_Static_assert(offsetof(MGTDirectBootstrapArgs, expected_mailbox_uuid) == 32, "mailbox uuid offset mismatch");
_Static_assert(offsetof(MGTDirectBootstrapArgs, socket_path) == 48, "socket_path offset mismatch");
_Static_assert(offsetof(MGTDirectBootstrapArgs, output) == 304, "output offset mismatch");
_Static_assert(sizeof(MGTDirectBootstrapArgs) == 4400, "MGTDirectBootstrapArgs size mismatch");

typedef struct {
    pthread_mutex_t lock;
    pthread_cond_t cond;
    int state; /* 0 = pending, 1 = running, 2 = done, 3 = cancelled */
    bool abandoned;
    int status;
    char socket_path[256];
    char diag[512];
} DaveDirectStartRequest;

static void destroyDirectStart(DaveDirectStartRequest *req) {
    pthread_cond_destroy(&req->cond);
    pthread_mutex_destroy(&req->lock);
    free(req);
}

static void runDirectStart(void *context) {
    DaveDirectStartRequest *req = (DaveDirectStartRequest *)context;
    pthread_mutex_lock(&req->lock);
    if (req->state == 3) {
        pthread_mutex_unlock(&req->lock);
        destroyDirectStart(req);
        return;
    }
    req->state = 1;
    pthread_mutex_unlock(&req->lock);

    int status;
    if (runtime.read != NULL) {
        if (mgt_rdv_socket_path[0] != 0 && strcmp(mgt_rdv_socket_path, req->socket_path) == 0) {
            status = 0;
        } else {
            status = failure(req->diag, sizeof(req->diag), INSTALL_FAILURE,
                             "Dave runtime is already active on another socket");
        }
    } else {
#ifdef MGT_DAVE_DIRECT_FIXTURE
        status = fixtureDirectStart(req->socket_path, req->diag, sizeof(req->diag));
#else
        status = MGTDaveUnityStart(req->socket_path, req->diag, sizeof(req->diag));
#endif
    }

    pthread_mutex_lock(&req->lock);
    req->status = status;
    req->state = 2;
    bool free_here = req->abandoned;
    pthread_cond_signal(&req->cond);
    pthread_mutex_unlock(&req->lock);
    if (free_here) destroyDirectStart(req);
}

static pthread_mutex_t dave_bootstrap_lock = PTHREAD_MUTEX_INITIALIZER;
static void unlockDaveBootstrap(int *locked) {
    if (*locked) pthread_mutex_unlock(&dave_bootstrap_lock);
}

static int directBootstrap(MGTDirectBootstrapArgs *args, char *output, size_t capacity) {
    int locked __attribute__((cleanup(unlockDaveBootstrap))) =
        pthread_mutex_trylock(&dave_bootstrap_lock) == 0;
    if (!locked) return failure(output, capacity, INSTALL_NOT_READY, "Another mailbox operation is running");
    if (atomic_load_explicit(&process_tainted, memory_order_acquire))
        return failure(output, capacity, INSTALL_RESTART_REQUIRED, "The game's previous command outcome is unknown");
    int refused = mgtMailboxRefuseUnresolvableInstall(output, capacity);
    if (refused != 0) return refused;
    if (args->socket_path[0] != '/' || memchr(args->socket_path, 0, sizeof(args->socket_path)) == NULL)
        return failure(output, capacity, INSTALL_FAILURE, "Direct bootstrap arguments are invalid");
    if (!mgtRdvEnsureUuids()
        || memcmp(mgt_rdv_self_uuid, args->expected_mailbox_uuid, sizeof(mgt_rdv_self_uuid)) != 0)
        return failure(output, capacity, INSTALL_FAILURE, "Loaded mailbox library UUID does not match the package");
    int verified = mgtMailboxVerifyImage((uintptr_t)args->image_base, CPU_TYPE_ARM64, 0, mgt_rdv_game_uuid,
                                         MGT_SUPPORTED_GAME_DESCRIPTION, output, capacity);
    if (verified != 0) return verified;

    DaveDirectStartRequest *req = calloc(1, sizeof(*req));
    if (!req) return failure(output, capacity, INSTALL_FAILURE, "Out of memory starting Dave runtime");
    if (pthread_mutex_init(&req->lock, NULL) != 0) {
        free(req);
        return failure(output, capacity, INSTALL_FAILURE, "Cannot initialize direct start mutex");
    }
    if (pthread_cond_init(&req->cond, NULL) != 0) {
        pthread_mutex_destroy(&req->lock);
        free(req);
        return failure(output, capacity, INSTALL_FAILURE, "Cannot initialize direct start condition");
    }
    memcpy(req->socket_path, args->socket_path, sizeof(req->socket_path));
    req->status = INSTALL_NOT_READY;

    dispatch_async_f(dispatch_get_main_queue(), req, runDirectStart);

    pthread_mutex_lock(&req->lock);
    while (req->state != 2) {
        uint64_t now = mgt_mailbox_monotonic_ns();
        if (now >= args->deadline_ns) break;
        uint64_t wait_ns = args->deadline_ns - now;
        if (wait_ns > 25000000ULL) wait_ns = 25000000ULL;
        struct timeval tv;
        gettimeofday(&tv, NULL);
        struct timespec ts;
        uint64_t nsec = (uint64_t)tv.tv_usec * 1000ULL + wait_ns;
        ts.tv_sec = tv.tv_sec + (time_t)(nsec / 1000000000ULL);
        ts.tv_nsec = (long)(nsec % 1000000000ULL);
        (void)pthread_cond_timedwait(&req->cond, &req->lock, &ts);
    }
    if (req->state == 2) {
        int status = req->status;
        if (status != 0 && req->diag[0] != 0) failure(output, capacity, status, req->diag);
        pthread_mutex_unlock(&req->lock);
        destroyDirectStart(req);
        return status;
    }
    if (req->state == 0) {
        req->state = 3;
        pthread_mutex_unlock(&req->lock);
        return failure(output, capacity, INSTALL_NOT_READY, "Timed out waiting for Unity main queue");
    }
    req->abandoned = true;
    pthread_mutex_unlock(&req->lock);
    return failure(output, capacity, INSTALL_FAILURE, "Timed out while initializing Dave Unity runtime");
}

EXPORT void *MGTCommandMailboxDirectEntry(void *raw_arg) {
    MGTDirectBootstrapArgs *args = (MGTDirectBootstrapArgs *)raw_arg;
    (void)pthread_detach(pthread_self());
    if (args == NULL) return NULL;
    args->status = args->version == 1u
        ? directBootstrap(args, args->output, sizeof(args->output)) : INSTALL_FAILURE;
    atomic_store_explicit(&args->done, 1u, memory_order_release);
    return NULL;
}
#endif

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
    if (pthread_main_np() && runtime.read) {
        bool released = setRule(DAVE_CATCH, false);
        released &= setRule(DAVE_WASABI, false);
        released &= setPerfectService(false);
        shareRules(0, 1, 1);
        if (!released) process_tainted = 1;
    }
    if (playerTimer) {
        dispatch_source_cancel(playerTimer);
        dispatch_release(playerTimer);
        playerTimer = NULL;
    }
}
