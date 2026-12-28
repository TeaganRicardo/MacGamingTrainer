#ifndef MGT_MAILBOX_LEASE_EVENTS_H
#define MGT_MAILBOX_LEASE_EVENTS_H

#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <stdbool.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <unistd.h>

// Keep this state alive until all dispatch handlers have drained (resident
// consumers use static storage). Only the owning serial thread may prepare,
// activate or retire. A handler can publish a loss witness and enqueue work,
// never claim a command, mutate an engine object or dereference the slot.
typedef struct { uint32_t pid; uint64_t sec, usec; } MGTLeaseProducer;
typedef struct { dispatch_source_t read, exit; uint64_t epoch; } MGTLeaseEvents;
typedef struct {
    void (*enqueue)(void);
    MGTLeaseProducer producer;
    MGTLeaseEvents events;
    uint64_t nextEpoch;
    atomic_uint_fast64_t activeEpoch, exitedEpoch, brokenEpoch;
} MGTLeaseWatch;

typedef struct { MGTLeaseWatch *state; dispatch_source_t source; int fd; uint64_t epoch; } MGTLeaseReadCtx;
typedef struct { MGTLeaseWatch *state; uint64_t epoch; } MGTLeaseExitCtx;

static void mgtLeaseNoteEpoch(atomic_uint_fast64_t *value, uint64_t epoch) {
    uint64_t prior = atomic_load_explicit(value, memory_order_relaxed);
    while (prior < epoch && !atomic_compare_exchange_weak_explicit(
               value, &prior, epoch, memory_order_release, memory_order_relaxed)) {}
}

static MGTLeaseProducer mgtLeaseProducer(uint32_t pid) {
    struct proc_bsdinfo info;
    if (!pid || proc_pidinfo((int)pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) != sizeof info ||
        info.pbi_pid != pid || !info.pbi_start_tvsec) return (MGTLeaseProducer){0};
    return (MGTLeaseProducer){pid, info.pbi_start_tvsec, info.pbi_start_tvusec};
}

static inline bool mgtLeaseProducerCurrent(MGTLeaseProducer owner) {
    MGTLeaseProducer now = mgtLeaseProducer(owner.pid);
    return owner.pid && owner.pid == now.pid && owner.sec == now.sec && owner.usec == now.usec;
}

static void mgtLeaseReadEvent(void *context) {
    MGTLeaseReadCtx *ctx = (MGTLeaseReadCtx *)context;
    MGTLeaseWatch *state = ctx->state;
    bool wake = false;
    for (;;) {
        uint8_t byte = 0;
        ssize_t count = recv(ctx->fd, &byte, sizeof byte, MSG_DONTWAIT);
        if (count > 0) { if (byte == 1) wake = true; continue; }
        if (count < 0 && errno == EINTR) continue;
        if (count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) break;
        mgtLeaseNoteEpoch(&state->brokenEpoch, ctx->epoch);
        dispatch_source_cancel(ctx->source);
        wake = true;
        break;
    }
    if (wake && atomic_load_explicit(&state->activeEpoch, memory_order_acquire) == ctx->epoch)
        state->enqueue();
}

static void mgtLeaseReadCancel(void *context) {
    MGTLeaseReadCtx *ctx = (MGTLeaseReadCtx *)context;
    close(ctx->fd);
    free(ctx);
}

static void mgtLeaseExitEvent(void *context) {
    MGTLeaseExitCtx *ctx = (MGTLeaseExitCtx *)context;
    MGTLeaseWatch *state = ctx->state;
    mgtLeaseNoteEpoch(&state->exitedEpoch, ctx->epoch);
    if (atomic_load_explicit(&state->activeEpoch, memory_order_acquire) == ctx->epoch)
        state->enqueue();
}

static void mgtLeaseExitCancel(void *context) {
    free(context);
}

static void mgtLeaseDiscard(MGTLeaseEvents watch, bool suspended) {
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

static void mgtLeaseRetire(MGTLeaseWatch *state) {
    atomic_store_explicit(&state->activeEpoch, 0, memory_order_release);
    mgtLeaseDiscard(state->events, false);
    state->events = (MGTLeaseEvents){0};
    state->producer = (MGTLeaseProducer){0};
}

static bool mgtLeasePrepare(MGTLeaseWatch *state, int fd, MGTLeaseProducer owner, MGTLeaseEvents *watch) {
    if (!mgtLeaseProducerCurrent(owner) || state->nextEpoch == UINT64_MAX) return false;
    uint64_t epoch = ++state->nextEpoch;
    dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);

    dispatch_source_t read_src = NULL;
    if (fd >= 0) {
        int read_fd = dup(fd);
        if (read_fd < 0) return false;
        if (fcntl(read_fd, F_SETFD, FD_CLOEXEC) != 0) { close(read_fd); return false; }
        MGTLeaseReadCtx *rctx = malloc(sizeof(*rctx));
        if (!rctx) { close(read_fd); return false; }
        read_src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)read_fd, 0, queue);
        if (!read_src) { free(rctx); close(read_fd); return false; }
        *rctx = (MGTLeaseReadCtx){state, read_src, read_fd, epoch};
        dispatch_set_context(read_src, rctx);
        dispatch_source_set_cancel_handler_f(read_src, mgtLeaseReadCancel);
        dispatch_source_set_event_handler_f(read_src, mgtLeaseReadEvent);
    }

    MGTLeaseExitCtx *ectx = malloc(sizeof(*ectx));
    if (!ectx) {
        mgtLeaseDiscard((MGTLeaseEvents){read_src, NULL, epoch}, true);
        return false;
    }
    dispatch_source_t exit_src = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, owner.pid, DISPATCH_PROC_EXIT, queue);
    if (!exit_src) {
        free(ectx);
        mgtLeaseDiscard((MGTLeaseEvents){read_src, NULL, epoch}, true);
        return false;
    }
    *ectx = (MGTLeaseExitCtx){state, epoch};
    dispatch_set_context(exit_src, ectx);
    dispatch_source_set_cancel_handler_f(exit_src, mgtLeaseExitCancel);
    dispatch_source_set_event_handler_f(exit_src, mgtLeaseExitEvent);

    *watch = (MGTLeaseEvents){read_src, exit_src, epoch};
    if (!mgtLeaseProducerCurrent(owner)) {
        mgtLeaseDiscard(*watch, true);
        *watch = (MGTLeaseEvents){0};
        return false;
    }
    return true;
}

static bool mgtLeaseActivate(MGTLeaseWatch *state, MGTLeaseEvents watch, MGTLeaseProducer owner) {
    mgtLeaseRetire(state);
    state->events = watch;
    state->producer = owner;
    atomic_store_explicit(&state->activeEpoch, watch.epoch, memory_order_release);
    if (watch.read) dispatch_resume(watch.read);
    if (watch.exit) dispatch_resume(watch.exit);
    // Process exit before the watch was armed is also a demand.
    bool current = mgtLeaseProducerCurrent(owner);
    if (!current) state->enqueue();
    return current;
}
// Run on the owner thread before claiming any pending command.
static inline bool mgtLeaseLost(const MGTLeaseWatch *state) {
    uint64_t epoch = atomic_load_explicit(&state->activeEpoch, memory_order_acquire);
    return epoch && (atomic_load_explicit(&state->exitedEpoch, memory_order_acquire) >= epoch ||
                     atomic_load_explicit(&state->brokenEpoch, memory_order_acquire) >= epoch ||
                     !mgtLeaseProducerCurrent(state->producer));
}
#endif
