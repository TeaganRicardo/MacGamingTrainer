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
#include <sys/time.h>
#include <unistd.h>
#include "DaveRuntime.h"
#include "SupportedBuildIdentity.h"
#include "MailboxExports.h"

EXPORT void MGTDaveUpdate(void);

#if defined(__APPLE__) && !defined(MGT_MAILBOX_RUNTIME_TEST) && !defined(MGT_MAILBOX_PORTABLE_TEST)
typedef struct { uint32_t pid; uint64_t sec, usec; } DaveProducer;
typedef struct { dispatch_source_t read, exit; uint64_t epoch; } DaveLeaseEvents;
typedef struct { dispatch_source_t source; int fd; uint64_t epoch; } DaveReadEventCtx;
typedef struct { uint64_t epoch; } DaveExitEventCtx;

static DaveProducer dave_queued_producer;
static DaveProducer dave_live_producer;
static DaveLeaseEvents dave_lease_events;
static uint64_t dave_next_epoch;
static atomic_uint_fast64_t dave_active_epoch, dave_exited_epoch, dave_broken_epoch;
static atomic_bool dave_wake_queued;
static atomic_bool dave_unity_started;

static void dave_note_epoch(atomic_uint_fast64_t *value, uint64_t epoch) {
    uint64_t prior = atomic_load_explicit(value, memory_order_relaxed);
    while (prior < epoch && !atomic_compare_exchange_weak_explicit(
               value, &prior, epoch, memory_order_release, memory_order_relaxed)) {}
}

static DaveProducer dave_producer(uint32_t pid) {
    struct proc_bsdinfo info;
    if (!pid || proc_pidinfo((int)pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) != sizeof info ||
        info.pbi_pid != pid || !info.pbi_start_tvsec) return (DaveProducer){0};
    return (DaveProducer){pid, info.pbi_start_tvsec, info.pbi_start_tvusec};
}

static bool dave_producer_current(DaveProducer owner) {
    DaveProducer now = dave_producer(owner.pid);
    return owner.pid && owner.pid == now.pid && owner.sec == now.sec && owner.usec == now.usec;
}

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
    dave_queued_producer = dave_producer(peer_pid);
    // Only enqueue; never inline-drain the rendezvous work mutex.
    dave_request_update();
}

static void dave_read_event_handler(void *context) {
    DaveReadEventCtx *ctx = (DaveReadEventCtx *)context;
    bool wake = false;
    for (;;) {
        uint8_t byte = 0;
        ssize_t count = recv(ctx->fd, &byte, sizeof byte, MSG_DONTWAIT);
        if (count > 0) { if (byte == 1) wake = true; continue; }
        if (count < 0 && errno == EINTR) continue;
        if (count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) break;
        dave_note_epoch(&dave_broken_epoch, ctx->epoch);
        dispatch_source_cancel(ctx->source);
        wake = true;
        break;
    }
    if (wake && atomic_load_explicit(&dave_active_epoch, memory_order_acquire) == ctx->epoch)
        dave_request_update();
}

static void dave_read_cancel_handler(void *context) {
    DaveReadEventCtx *ctx = (DaveReadEventCtx *)context;
    close(ctx->fd);
    free(ctx);
}

static void dave_exit_event_handler(void *context) {
    DaveExitEventCtx *ctx = (DaveExitEventCtx *)context;
    dave_note_epoch(&dave_exited_epoch, ctx->epoch);
    if (atomic_load_explicit(&dave_active_epoch, memory_order_acquire) == ctx->epoch)
        dave_request_update();
}

static void dave_exit_cancel_handler(void *context) {
    free(context);
}

static void dave_discard_events(DaveLeaseEvents watch, bool suspended) {
    if (watch.read) {
        dispatch_source_cancel(watch.read);
        if (suspended) dispatch_resume(watch.read);
        dispatch_release(watch.read);
    }
    if (watch.exit) {
        dispatch_source_cancel(watch.exit);
        if (suspended) dispatch_resume(watch.exit);
        dispatch_release(watch.exit);
    }
}

static void dave_retire_events(void) {
    atomic_store_explicit(&dave_active_epoch, 0, memory_order_release);
    dave_discard_events(dave_lease_events, false);
    dave_lease_events = (DaveLeaseEvents){0};
    dave_live_producer = (DaveProducer){0};
}

static bool dave_make_events(int fd, DaveProducer owner, DaveLeaseEvents *watch) {
    if (!dave_producer_current(owner) || dave_next_epoch == UINT64_MAX) return false;
    uint64_t epoch = ++dave_next_epoch;
    dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);

    dispatch_source_t read_src = NULL;
    if (fd >= 0) {
        int read_fd = dup(fd);
        if (read_fd < 0) return false;
        if (fcntl(read_fd, F_SETFD, FD_CLOEXEC) != 0) { close(read_fd); return false; }
        DaveReadEventCtx *rctx = malloc(sizeof(*rctx));
        if (!rctx) { close(read_fd); return false; }
        read_src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)read_fd, 0, queue);
        if (!read_src) { free(rctx); close(read_fd); return false; }
        *rctx = (DaveReadEventCtx){read_src, read_fd, epoch};
        dispatch_set_context(read_src, rctx);
        dispatch_source_set_cancel_handler_f(read_src, dave_read_cancel_handler);
        dispatch_source_set_event_handler_f(read_src, dave_read_event_handler);
    }

    DaveExitEventCtx *ectx = malloc(sizeof(*ectx));
    if (!ectx) {
        dave_discard_events((DaveLeaseEvents){read_src, NULL, epoch}, true);
        return false;
    }
    dispatch_source_t exit_src = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, owner.pid, DISPATCH_PROC_EXIT, queue);
    if (!exit_src) {
        free(ectx);
        dave_discard_events((DaveLeaseEvents){read_src, NULL, epoch}, true);
        return false;
    }
    *ectx = (DaveExitEventCtx){epoch};
    dispatch_set_context(exit_src, ectx);
    dispatch_source_set_cancel_handler_f(exit_src, dave_exit_cancel_handler);
    dispatch_source_set_event_handler_f(exit_src, dave_exit_event_handler);

    *watch = (DaveLeaseEvents){read_src, exit_src, epoch};
    if (!dave_producer_current(owner)) {
        dave_discard_events(*watch, true);
        *watch = (DaveLeaseEvents){0};
        return false;
    }
    return true;
}

static bool dave_activate_events(DaveLeaseEvents watch, DaveProducer owner) {
    dave_retire_events();
    dave_lease_events = watch;
    dave_live_producer = owner;
    atomic_store_explicit(&dave_active_epoch, watch.epoch, memory_order_release);
    if (watch.read) dispatch_resume(watch.read);
    if (watch.exit) dispatch_resume(watch.exit);
    // Process exit before the watch was armed is also a demand.
    bool current = dave_producer_current(owner);
    if (!current) dave_request_update();
    return current;
}
#define MGT_MAILBOX_RDV_WORK_QUEUED(peer_pid) dave_rendezvous_queued(peer_pid)
#endif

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
#if defined(__APPLE__) && !defined(MGT_MAILBOX_RUNTIME_TEST) && !defined(MGT_MAILBOX_PORTABLE_TEST)
    DaveProducer owner_identity = dave_queued_producer;
    DaveLeaseEvents watch = {0};
    if (owner_identity.pid != owner || !dave_make_events(wake, owner_identity, &watch))
        return mgtMailboxFinishRendezvousInstall(&candidate, wake,
            failure(output, size, INSTALL_FAILURE, "Cannot watch the authenticated mailbox producer lifetime"), owner);
#endif
    if (!reset()) {
        process_tainted = 1;
#if defined(__APPLE__) && !defined(MGT_MAILBOX_RUNTIME_TEST) && !defined(MGT_MAILBOX_PORTABLE_TEST)
        dave_retire_events();
        dave_discard_events(watch, true);
#endif
        return mgtMailboxFinishRendezvousInstall(&candidate, wake, INSTALL_RESTART_REQUIRED, owner);
    }
    int installed = mgtMailboxFinishRendezvousInstall(&candidate, wake, 0, owner);
#if defined(__APPLE__) && !defined(MGT_MAILBOX_RUNTIME_TEST) && !defined(MGT_MAILBOX_PORTABLE_TEST)
    if (installed == 0) {
        if (!dave_activate_events(watch, owner_identity))
            (void)mgt_mailbox_close(slot, hi, lo);
    } else dave_discard_events(watch, true);
#endif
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
    if (verifyGame(diagnostic, size)) return INSTALL_FAILURE;
    runtime = api;
#if defined(__APPLE__) && !defined(MGT_MAILBOX_RUNTIME_TEST) && !defined(MGT_MAILBOX_PORTABLE_TEST)
    // Arm the main-queue demand before the rendezvous listener can publish work.
    atomic_store_explicit(&dave_unity_started, true, memory_order_release);
#endif
    int rc = mgtRdvStart(path, diagnostic, size);
    if (rc) {
        runtime = (DaveRuntime){0};
#if defined(__APPLE__) && !defined(MGT_MAILBOX_RUNTIME_TEST) && !defined(MGT_MAILBOX_PORTABLE_TEST)
        atomic_store_explicit(&dave_unity_started, false, memory_order_release);
#endif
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
#if defined(__APPLE__) && !defined(MGT_MAILBOX_RUNTIME_TEST) && !defined(MGT_MAILBOX_PORTABLE_TEST)
    uint64_t epoch = atomic_load_explicit(&dave_active_epoch, memory_order_acquire);
    if (epoch && (atomic_load_explicit(&dave_exited_epoch, memory_order_acquire) >= epoch ||
                  atomic_load_explicit(&dave_broken_epoch, memory_order_acquire) >= epoch ||
                  !dave_producer_current(dave_live_producer)))
        lost = true;
#endif
    // Close cancels a still-POSTED packet, and preserves a completed receipt.
    // Detecting a dead/reused producer must remove claim authority before Pump.
    if (slot && lost) {
        (void)mgt_mailbox_close(slot, active_lease.hi, active_lease.lo);
#if defined(__APPLE__) && !defined(MGT_MAILBOX_RUNTIME_TEST) && !defined(MGT_MAILBOX_PORTABLE_TEST)
        if (epoch) dave_retire_events();
#endif
    }
    if (hasSettings() && lost)
        { if (!reset()) process_tainted = 1; }
    if (!maintain()) process_tainted = 1;
    mgtCommandMailboxPump();
#if defined(__APPLE__) && !defined(MGT_MAILBOX_RUNTIME_TEST) && !defined(MGT_MAILBOX_PORTABLE_TEST)
    if (!active_lease.slot && atomic_load_explicit(&dave_active_epoch, memory_order_acquire))
        dave_retire_events();
#endif
    daveSyncMaintenanceTimer();
}

#include "DaveUnity.h"

// The Unity player owns the main queue. Never attach a second thread to
// IL2CPP, change the game loop, or retain a player across frames.
EXPORT int MGTDaveUnityStart(const char *path, char *diagnostic, size_t size) {
    if (!pthread_main_np() || runtime.read)
        return failure(diagnostic, size, INSTALL_FAILURE, "Invalid or duplicate Unity startup");
    if (verifyGame(diagnostic, size)) return INSTALL_FAILURE;
    DaveRuntime api;
    if (!MGTDaveUnityRuntime(&api, diagnostic, size)) return -4;
    return MGTDaveStart(path, api, diagnostic, size);
}

#if defined(__APPLE__) && defined(__aarch64__) && !defined(MGT_MAILBOX_RUNTIME_TEST) && !defined(MGT_MAILBOX_PORTABLE_TEST)
#include "Arm64BootstrapArgs.h"

#ifdef MGT_DAVE_DIRECT_FIXTURE
extern int fixtureDirectStart(const char *path, char *diagnostic, size_t size);
#endif

typedef struct {
    MGTArm64BootstrapHeader header;
    char socket_path[MGT_ARM64_BOOTSTRAP_SOCKET_CAPACITY];
    char output[MGT_ARM64_BOOTSTRAP_OUTPUT_CAPACITY];
} MGTDirectBootstrapArgs;

/* DaveDirectBootstrap.swift writes this layout for Core's Arm64MachBootstrap. */
_Static_assert(offsetof(MGTDirectBootstrapArgs, socket_path) == 48, "socket_path offset mismatch");
_Static_assert(offsetof(MGTDirectBootstrapArgs, output) == 304, "output offset mismatch");
_Static_assert(sizeof(MGTDirectBootstrapArgs) == 4400, "MGTDirectBootstrapArgs size mismatch");

typedef struct {
    pthread_mutex_t lock;
    pthread_cond_t cond;
    int state; /* 0 = pending, 1 = running, 2 = done, 3 = cancelled */
    bool abandoned;
    int status;
    char socket_path[MGT_ARM64_BOOTSTRAP_SOCKET_CAPACITY];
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
    if (args->socket_path[0] != '/' || memchr(args->socket_path, 0, sizeof(args->socket_path)) == NULL)
        return failure(output, capacity, INSTALL_FAILURE, "Direct bootstrap arguments are invalid");
    if (!mgtRdvEnsureUuids()
        || memcmp(mgt_rdv_self_uuid, args->header.expected_mailbox_uuid, sizeof(mgt_rdv_self_uuid)) != 0)
        return failure(output, capacity, INSTALL_FAILURE, "Loaded mailbox library UUID does not match the package");
    int verified = mgtMailboxVerifyImage((uintptr_t)args->header.image_base, CPU_TYPE_ARM64, 0, mgt_rdv_game_uuid,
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
        if (now >= args->header.deadline_ns) break;
        uint64_t wait_ns = args->header.deadline_ns - now;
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
    args->header.status = args->header.version == MGT_ARM64_BOOTSTRAP_VERSION
        ? directBootstrap(args, args->output, sizeof(args->output)) : INSTALL_FAILURE;
    atomic_store_explicit(&args->header.done, 1u, memory_order_release);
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
    char path[PATH_MAX], directory[PATH_MAX], name[64], detail[256] = {0};
    size_t count = confstr(_CS_DARWIN_USER_TEMP_DIR, directory, sizeof(directory));
    if (!count || count > sizeof(directory) || verifyGame(detail, sizeof(detail))) return;
    // Tagged as DaveDirect.swift tags its endpoint.
    mgtRdvSocketName(name, sizeof(name), "dave", getpid());
    int length = snprintf(path, sizeof(path), "%s%s", directory, name);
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
        released &= setRule(DAVE_MENU, false);
        released &= setRule(DAVE_WEIGHT, false);
        released &= setRule(DAVE_TOOLS, false);
        released &= setRule(DAVE_AMMO, false);
        released &= setRule(DAVE_DRONES, false);
        released &= setRule(DAVE_TRAPS, false);
        released &= setRule(DAVE_STAMINA, false);
        released &= setPerfectService(false);
        shareRules(0, 1, 1);
        if (!released) process_tainted = 1;
    }
    unityStarted = false;
#if defined(__APPLE__) && !defined(MGT_MAILBOX_RUNTIME_TEST) && !defined(MGT_MAILBOX_PORTABLE_TEST)
    atomic_store_explicit(&dave_unity_started, false, memory_order_release);
#endif
    daveStopMaintenanceTimer();
#if defined(__APPLE__) && !defined(MGT_MAILBOX_RUNTIME_TEST) && !defined(MGT_MAILBOX_PORTABLE_TEST)
    dave_retire_events();
#endif
}
