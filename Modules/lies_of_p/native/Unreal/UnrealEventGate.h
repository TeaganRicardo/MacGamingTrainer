#ifndef MGT_UNREAL_EVENT_GATE_H
#define MGT_UNREAL_EVENT_GATE_H

#include "UnrealRuntime.h"
#include <stdatomic.h>

// A demand is an explicit rendezvous, a command/lease notification or a
// one-time readiness probe. No timer or idle callback drives this gate.
// The serial counter distinguishes arrivals during a failed enqueue from
// the demand which already failed; no same-demand retry is implicit.
typedef struct {
    const MGTUnrealAPI *api;          // fixed before publishing the listener
    void (*service)(void);          // UE game thread only
    atomic_uint_fast64_t requested;
    atomic_uint_fast64_t consumed;
    atomic_bool queued;
    atomic_bool ready;
} MGTUnrealEventGate;

static inline bool mgt_unreal_event_schedule(MGTUnrealEventGate *gate);

static inline void mgt_unreal_event_deliver(MGTUnrealEventGate *gate) {
    // Claim the latest demand at the callback boundary. Arrivals after
    // this snapshot schedule another callback, including while releasing
    // the queue ownership below. The slot/rendezvous still owns execution.
    uint64_t demand = atomic_load(&gate->requested);
    if (mgt_unreal_is_game_thread(gate->api) && mgt_unreal_running(gate->api)) {
        atomic_store(&gate->ready, true);
        gate->service();
    }
    atomic_store(&gate->consumed, demand);
    atomic_store(&gate->queued, false);
    if (atomic_load(&gate->requested) != atomic_load(&gate->consumed))
        (void)mgt_unreal_event_schedule(gate);
}

static inline bool mgt_unreal_event_schedule(MGTUnrealEventGate *gate) {
    for (;;) {
        if (atomic_load(&gate->requested) == atomic_load(&gate->consumed)) return true;
        bool expected = false;
        if (!atomic_compare_exchange_strong(&gate->queued, &expected, true)) return true;
        uint64_t demand = atomic_load(&gate->requested);
        // Another callback can complete between the initial comparison
        // and queue acquisition. Do not enqueue an already consumed turn.
        if (demand == atomic_load(&gate->consumed)) {
            atomic_store(&gate->queued, false);
            if (atomic_load(&gate->requested) == demand) return true;
            continue;
        }
        if (mgt_unreal_enqueue(gate->api, ^{ mgt_unreal_event_deliver(gate); })) return true;
        // A failed submission consumes no native work. A genuinely new
        // notification gets a chance to schedule; otherwise the caller's
        // existing bounded cancellation/unknown protocol decides outcome.
        atomic_store(&gate->queued, false);
        if (atomic_load(&gate->requested) == demand) return false;
    }
}

static inline bool mgt_unreal_event_request(MGTUnrealEventGate *gate) {
    atomic_fetch_add(&gate->requested, 1);
    return mgt_unreal_event_schedule(gate);
}

#endif
