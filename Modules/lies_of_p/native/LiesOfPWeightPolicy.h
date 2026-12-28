#ifndef MGT_LOP_WEIGHT_POLICY_H
#define MGT_LOP_WEIGHT_POLICY_H

#include <math.h>
#include <stdint.h>
#include "LiesOfPOwnerFence.h"

// Pure selection policy, deliberately unregistered. The native ordinary
// gameplay update is distinct from stat previews and hypothetical queries.
// An alleged callsite alone does not prove ordinary player state.
typedef enum {
    LOP_WEIGHT_UNVERIFIED,
    LOP_WEIGHT_PREVIEW,
    LOP_WEIGHT_ORDINARY_GAMEPLAY
} LOPWeightAdmission;

typedef struct {
    void *player, *equipment;
    // Must capture game thread, lease, generation and current weak
    // world/pawn/save/stat list/equipment ownership, not bare pointers.
    LOPOwnerFence current;
} LOPWeightOwner;

typedef struct {
    void *player, *equipment;
    const void *family;
    const void *actual_row, *neutral_row;
    float mass;
    int32_t effective_limit;
    // Positive evidence from the CURRENT native family and ordinary
    // context, excluding special/equipment-derived proportional states.
    // "neutral" means proven no-penalty row in that same family, not the
    // first row, guessed threshold, default object or a persistent pointer.
    bool ordinary, neutral_verified;
} LOPWeightSnapshot;

typedef struct {
    // Read-only evidence of actual effective mass/limit and current native
    // selection, with independently verified neutral row. No state updates,
    // no default/fallback (zero alone is not proof), no guessed table layout.
    bool (*snapshot)(void *, LOPWeightSnapshot *);
} LOPWeightPolicyAPI;

static inline bool lop_weight_owner_current(LOPWeightOwner owner) {
    return owner.player && owner.equipment && owner.current.current &&
        lop_owner_current(owner.current);
}

static inline bool lop_weight_snapshot(const LOPWeightPolicyAPI *api, LOPWeightOwner owner,
                                       float ratio, const void *actual, LOPWeightSnapshot *sample) {
    if (!api || !api->snapshot || !actual || !isfinite(ratio) || ratio < 0 ||
        !sample || !lop_weight_owner_current(owner)) return false;
    *sample = (LOPWeightSnapshot){0};
    if (!api->snapshot(owner.player, sample) || !lop_weight_owner_current(owner) ||
        sample->player != owner.player || sample->equipment != owner.equipment ||
        !sample->family || sample->actual_row != actual || !sample->neutral_row ||
        !sample->ordinary || !sample->neutral_verified || sample->effective_limit <= 0 ||
        !isfinite(sample->mass) || sample->mass < 0) return false;
    // The stock ordinary ratio is single-precision mass / effective limit.
    // A zero fallback due to unready/missing subsystem is rejected above.
    return sample->mass / (float)sample->effective_limit == ratio;
}

// Consume a row already returned by the native selection for actual ratio.
// Disabled/unknown always returns this fresh row, never an old baseline.
// A changed family, loadout, owner, or state during the decision refuses
// substitution without retry. Neither row selection nor this pure policy
// establishes real movement or abnormal-state application/restoration.
static inline const void *lop_weight_select_row(const LOPWeightPolicyAPI *api,
                                                LOPWeightOwner owner, LOPWeightAdmission admission,
                                                void *actor, float actual_ratio,
                                                const void *actual_row, bool enabled) {
    if (!enabled || admission != LOP_WEIGHT_ORDINARY_GAMEPLAY ||
        !actor || actor != owner.player) return actual_row;
    LOPWeightSnapshot first, final;
    if (!lop_weight_snapshot(api, owner, actual_ratio, actual_row, &first) ||
        !lop_weight_snapshot(api, owner, actual_ratio, actual_row, &final) ||
        first.family != final.family || first.actual_row != final.actual_row ||
        first.neutral_row != final.neutral_row || first.mass != final.mass ||
        first.effective_limit != final.effective_limit || !lop_weight_owner_current(owner))
        return actual_row;
    return final.neutral_row;
}

#endif
