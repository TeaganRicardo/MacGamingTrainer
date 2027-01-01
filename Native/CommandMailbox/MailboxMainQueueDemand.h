#ifndef MGT_MAILBOX_MAIN_QUEUE_DEMAND_H
#define MGT_MAILBOX_MAIN_QUEUE_DEMAND_H
#include <dispatch/dispatch.h>
#include <stdatomic.h>
#include <stdbool.h>

// One scheduled main-queue turn per pending demand. Clear queued before
// calling the pump so work arriving during that turn can schedule another.
// The rendezvous callback may hold its work mutex; never drain it inline.
typedef struct {
    atomic_bool started, queued;
    void (*update)(void);
} MGTMainQueueDemand;

static void mgtMainQueueDemandRun(void *context) {
    MGTMainQueueDemand *state = context;
    atomic_store_explicit(&state->queued, false, memory_order_release);
    state->update();
}

static void mgtMainQueueDemandRequest(MGTMainQueueDemand *state) {
    if (!atomic_load_explicit(&state->started, memory_order_acquire)) return;
    if (!atomic_exchange_explicit(&state->queued, true, memory_order_acq_rel))
        dispatch_async_f(dispatch_get_main_queue(), state, mgtMainQueueDemandRun);
}
#endif
