/* First connection to a running arm64 game whose engine drives the main
 * dispatch queue, as Unity does. The entry checks this library and the game,
 * then starts the mailbox once from that queue. Include it after
 * MailboxRendezvous.h and define mgtMainQueueStart.
 *
 * A start that has not begun by the deadline is cancelled, so nothing changed.
 * One that has begun can still open its socket later: its outcome is unknown,
 * and the game must restart before anything connects again. */
#ifndef MGT_MAILBOX_MAIN_QUEUE_START_H
#define MGT_MAILBOX_MAIN_QUEUE_START_H
#include "Arm64BootstrapArgs.h"
#include <dispatch/dispatch.h>
#include <mach-o/dyld.h>
#include <stdbool.h>

/* Bind the engine and open the rendezvous. Runs on the main thread. */
static int mgtMainQueueStart(const char *socket_path, char *diagnostic, size_t size);

/* An early engine plugin can precede the executable in dyld's image list. */
static int mgtVerifyMainExecutable(char *diagnostic, size_t size) {
    uint32_t count = _dyld_image_count();
    for (uint32_t index = 0; index < count; ++index) {
        const struct mach_header *header = _dyld_get_image_header(index);
        if (header && header->filetype == MH_EXECUTE)
            return mgtMailboxVerifyImage((uintptr_t)header, CPU_TYPE_ARM64, 0, mgt_rdv_game_uuid,
                                         MGT_SUPPORTED_GAME_DESCRIPTION, diagnostic, size);
    }
    return failure(diagnostic, size, INSTALL_FAILURE, "Cannot identify the " MGT_MAILBOX_IMAGE_NAME " executable");
}

typedef struct {
    pthread_mutex_t lock;
    pthread_cond_t cond;
    enum { MGT_START_PENDING, MGT_START_RUNNING, MGT_START_DONE, MGT_START_CANCELLED } state;
    bool abandoned;
    int status;
    char socket_path[MGT_ARM64_BOOTSTRAP_SOCKET_CAPACITY];
    char diag[512];
} MGTMainQueueStart;

static void mgtMainQueueStartFree(MGTMainQueueStart *req) {
    pthread_cond_destroy(&req->cond);
    pthread_mutex_destroy(&req->lock);
    free(req);
}

static void mgtMainQueueStartRun(void *context) {
    MGTMainQueueStart *req = context;
    pthread_mutex_lock(&req->lock);
    if (req->state == MGT_START_CANCELLED) {
        pthread_mutex_unlock(&req->lock);
        mgtMainQueueStartFree(req);
        return;
    }
    req->state = MGT_START_RUNNING;
    pthread_mutex_unlock(&req->lock);

    int status;
    if (!mgtMailboxIsReady())
        status = mgtMainQueueStart(req->socket_path, req->diag, sizeof(req->diag));
    else if (mgt_rdv_socket_path[0] != 0 && strcmp(mgt_rdv_socket_path, req->socket_path) == 0)
        status = 0;
    else
        status = failure(req->diag, sizeof(req->diag), INSTALL_FAILURE,
                         MGT_MAILBOX_IMAGE_NAME " runtime is already active on another socket");

    pthread_mutex_lock(&req->lock);
    req->status = status;
    req->state = MGT_START_DONE;
    bool abandoned = req->abandoned;
    pthread_cond_signal(&req->cond);
    pthread_mutex_unlock(&req->lock);
    if (abandoned) mgtMainQueueStartFree(req);
}

static pthread_mutex_t mgt_main_queue_start_lock = PTHREAD_MUTEX_INITIALIZER;
static void mgtMainQueueStartUnlock(int *locked) {
    if (*locked) pthread_mutex_unlock(&mgt_main_queue_start_lock);
}

static int mgtMainQueueBootstrap(MGTSocketBootstrapArgs *args, char *output, size_t capacity) {
    int locked __attribute__((cleanup(mgtMainQueueStartUnlock))) =
        pthread_mutex_trylock(&mgt_main_queue_start_lock) == 0;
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

    MGTMainQueueStart *req = calloc(1, sizeof(*req));
    if (!req) return failure(output, capacity, INSTALL_FAILURE, "Out of memory starting the mailbox");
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

    dispatch_async_f(dispatch_get_main_queue(), req, mgtMainQueueStartRun);

    pthread_mutex_lock(&req->lock);
    while (req->state != MGT_START_DONE) {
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
    if (req->state == MGT_START_DONE) {
        int status = req->status;
        if (status != 0 && req->diag[0] != 0) failure(output, capacity, status, req->diag);
        pthread_mutex_unlock(&req->lock);
        mgtMainQueueStartFree(req);
        return status;
    }
    if (req->state == MGT_START_PENDING) {
        req->state = MGT_START_CANCELLED;
        pthread_mutex_unlock(&req->lock);
        return failure(output, capacity, INSTALL_NOT_READY, "Timed out waiting for the game's main queue");
    }
    /* The start is running and can still publish a listener, so refuse warm and
     * cold retries before giving it ownership of req. */
    atomic_store_explicit(&process_tainted, 1, memory_order_release);
    req->abandoned = true;
    pthread_mutex_unlock(&req->lock);
    return failure(output, capacity, INSTALL_RESTART_REQUIRED,
                   "Timed out while initializing the " MGT_MAILBOX_IMAGE_NAME " runtime");
}

EXPORT void *MGTCommandMailboxDirectEntry(void *raw_arg) {
    MGTSocketBootstrapArgs *args = raw_arg;
    (void)pthread_detach(pthread_self());
    if (args == NULL) return NULL;
    args->header.status = args->header.version == MGT_ARM64_BOOTSTRAP_VERSION
        ? mgtMainQueueBootstrap(args, args->output, sizeof(args->output)) : INSTALL_FAILURE;
    atomic_store_explicit(&args->header.done, 1u, memory_order_release);
    return NULL;
}

#endif
