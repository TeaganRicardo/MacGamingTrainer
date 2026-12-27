#ifndef MGT_LOP_MOVEMENT_POLICY_H
#define MGT_LOP_MOVEMENT_POLICY_H

#include <float.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include "LiesOfPOwnerFence.h"
#include "LiesOfPPercent.h"

// A caller must build this witness on the UE game thread from the current
// world, local living player, save, and the specific owned movement component
// (or action manager). The fence also admits the current live mailbox lease.
// This pure policy neither retains UObject pointers nor observes a timer.
typedef struct {
    const void *player;
    const void *object;
    LOPOwnerFence current;
} LOPMovementPolicyOwner;

static inline bool lop_movement_policy_owner(LOPMovementPolicyOwner owner,
                                               const void *actor, const void *object) {
    return owner.current.current && owner.player && owner.object &&
        actor == owner.player && object == owner.object && lop_owner_current(owner.current);
}

// Conservative isolated policy qualification bounds, not a shipped control
// range. The actual movement effect is additionally clamped to the game's
// separately observed sprint or walk/run min and max.
static inline bool lop_movement_policy_factor(double factor) {
    return isfinite(factor) && factor >= 0.25 && factor <= 3.0;
}

typedef enum {
    LOP_MOVEMENT_UNVERIFIED,
    LOP_MOVEMENT_WALK_RUN, // verified ApplyCustomSpeedLimit local branch, ELSecondStat 65
    LOP_MOVEMENT_SPRINT    // verified ApplyCustomSpeedLimit local branch, ELSecondStat 74
} LOPMovementAdmission;

// This is only for the effective native stat read within the matching local
// movement calculation. It must never change the weapon/action ratio (87),
// character motion ratio (99), animation contexts or global world time.
// Preserve the game's scripted speed override and original disabled reading.
// Native ratio units: 1000 = 1.0. Clamp the original first, then scale; the
// original caller retains its own min/max clamp and other legit modifiers.
static inline int32_t lop_movement_ratio(LOPMovementPolicyOwner owner,
                                        const void *actor, const void *component,
                                        LOPMovementAdmission event, uint8_t stat,
                                        bool scripted_override, int32_t native_raw,
                                        int32_t native_min, int32_t native_max,
                                        double factor) {
    if (scripted_override || factor == 1.0 || !lop_movement_policy_factor(factor) ||
        !((event == LOP_MOVEMENT_WALK_RUN && stat == 65) ||
          (event == LOP_MOVEMENT_SPRINT && stat == 74)) ||
        native_raw <= 0 || native_min <= 0 || native_max < native_min ||
        !lop_movement_policy_owner(owner, actor, component)) return native_raw;
    int32_t baseline = native_raw < native_min ? native_min :
                       native_raw > native_max ? native_max : native_raw;
    int64_t percent = lop_factor_percent(factor);
    if (!percent) return native_raw;
    int64_t scaled = (baseline * percent + 50) / 100;
    int32_t result = scaled <= native_min ? native_min :
                     scaled >= native_max ? native_max : (int32_t)scaled;
    return lop_movement_policy_owner(owner, actor, component) ? result : native_raw;
}

typedef enum {
    LOP_GUARD_UNVERIFIED,
    LOP_GUARD_NEW_PERFECT_WINDOW,
    LOP_GUARD_EXISTING_WINDOW,
    LOP_GUARD_ORDINARY
} LOPGuardAdmission;

// Admission must be proven at the specific ProcessCommand -> native timed
// state path; its state key must be the verified perfect-guard FName. The
// singleton duration getter alone is not an owner or admission witness.
// This adjusts only the new native duration argument. It does not synthesize
// a guard event, bypass native eligibility, change an existing state, or
// preserve a disabled effect by re-creating old timed states.
static inline float lop_perfect_guard_duration(LOPMovementPolicyOwner owner,
                                              const void *actor, const void *manager,
                                              LOPGuardAdmission event, uint64_t state_key,
                                              uint64_t perfect_guard_key, float native_duration,
                                              double factor) {
    if (event != LOP_GUARD_NEW_PERFECT_WINDOW || !perfect_guard_key ||
        state_key != perfect_guard_key || factor == 1.0 || !lop_movement_policy_factor(factor) ||
        !isfinite(native_duration) || native_duration <= 0 ||
        !lop_movement_policy_owner(owner, actor, manager)) return native_duration;
    double scaled = (double)native_duration * factor;
    if (!isfinite(scaled) || scaled > FLT_MAX) return native_duration;
    float result = (float)scaled;
    return result > 0 && lop_movement_policy_owner(owner, actor, manager) ? result : native_duration;
}

#endif
