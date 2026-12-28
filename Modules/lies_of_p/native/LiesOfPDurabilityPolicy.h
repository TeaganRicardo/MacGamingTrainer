#ifndef MGT_LOP_DURABILITY_POLICY_H
#define MGT_LOP_DURABILITY_POLICY_H

#include <stdint.h>
#include "LiesOfPOwnerFence.h"

// The origin must be classified by the pinned native caller. In particular,
// execConsumeSharpness's common Blueprint return address alone does not
// distinguish BP_HitProcComponent's attacker/victim calls from other graphs.
typedef enum {
    LOP_DURABILITY_UNVERIFIED,
    LOP_DURABILITY_PROJECTILE,
    LOP_DURABILITY_MELEE_ATTACKER,
    LOP_DURABILITY_MELEE_VICTIM,
    LOP_DURABILITY_ABNORMAL
} LOPDurabilityAdmission;

typedef struct {
    void *player;
    void *weapon;
    void *item;
    // Mandatory game-thread/lease, weak world/pawn/save and current
    // equipment/weapon/item identities. No stale cached owner is sufficient.
    LOPOwnerFence current;
} LOPDurabilityOwner;

typedef struct {
    void *(*selected_weapon)(void *);
    void *(*weapon_item)(void *);
    void *(*weapon_owner)(void *);
    // Read the pinned item's current sharpness from the exact verified item.
    // False means unavailable, not zero (broken).
    bool (*read_point)(void *, int32_t *);
} LOPDurabilityPolicyAPI;

static inline bool lop_durability_owner_current(LOPDurabilityOwner owner) {
    return owner.player && owner.weapon && owner.item && owner.current.current &&
        lop_owner_current(owner.current);
}

static inline bool lop_durability_binding_current(const LOPDurabilityPolicyAPI *api,
                                                   LOPDurabilityOwner owner, void *item) {
    if (!api || !api->selected_weapon || !api->weapon_item || !api->weapon_owner ||
        !api->read_point || !item || item != owner.item ||
        !lop_durability_owner_current(owner)) return false;
    if (api->selected_weapon(owner.player) != owner.weapon ||
        !lop_durability_owner_current(owner)) return false;
    if (api->weapon_owner(owner.weapon) != owner.player ||
        !lop_durability_owner_current(owner)) return false;
    return api->weapon_item(owner.weapon) == item &&
        lop_durability_owner_current(owner);
}

static inline bool lop_durability_can_preserve(const LOPDurabilityPolicyAPI *api,
                                               LOPDurabilityOwner owner, void *item) {
    if (!lop_durability_binding_current(api, owner, item)) return false;
    int32_t point = 0;
    // A zero/negative or unreadable point has no positive durability to
    // preserve. The normal native path can already break at zero; never
    // synthesize repair, reset a break flag, or report invented success.
    // Reconfirm the actual current selected binding after that observation,
    // even when all formerly captured weak objects remain alive.
    return api->read_point(item, &point) && point > 0 &&
        lop_durability_binding_current(api, owner, item);
}

static inline int32_t lop_durability_normal_cost(const LOPDurabilityPolicyAPI *api,
                                                  bool enabled, LOPDurabilityOwner owner,
                                                  LOPDurabilityAdmission admission,
                                                  void *item, int32_t cost,
                                                  bool *consumed, void *weapon) {
    if (!enabled || cost <= 0 || !consumed) return cost;
    // The actual cooked attacker graph passes its weapon actor. The
    // verified victim and native projectile paths pass NoObject/nil.
    switch (admission) {
        case LOP_DURABILITY_MELEE_ATTACKER:
            if (!weapon || weapon != owner.weapon) return cost;
            break;
        case LOP_DURABILITY_MELEE_VICTIM:
        case LOP_DURABILITY_PROJECTILE:
            if (weapon) return cost;
            break;
        default:
            return cost;
    }
    return lop_durability_can_preserve(api, owner, item) ? 0 : cost;
}

static inline int32_t lop_durability_abnormal_cost(const LOPDurabilityPolicyAPI *api,
                                                    bool enabled, LOPDurabilityOwner owner,
                                                    LOPDurabilityAdmission admission,
                                                    void *item, int32_t cost) {
    if (!enabled || cost <= 0 || admission != LOP_DURABILITY_ABNORMAL) return cost;
    return lop_durability_can_preserve(api, owner, item) ? 0 : cost;
}

// Native signatures: void ConsumeSharpness(int,bool,bool&,ALWeapon*) and
// void ConsumeSharpnessByAbnormal(int). Invoke the original exactly once,
// preserving its CanBreakWeapon, bool& output and ALWeapon* argument. Only
// the admitted positive subtraction becomes zero. The game retains its
// own status/notification and broken-path semantics. Registration and
// return-address admission are outside this policy.
typedef void (*LOPDurabilityNormalOriginal)(void *, int32_t, bool, bool *, void *);
typedef void (*LOPDurabilityAbnormalOriginal)(void *, int32_t);

static inline void lop_durability_dispatch_normal(LOPDurabilityNormalOriginal original,
                                                   const LOPDurabilityPolicyAPI *api,
                                                   bool enabled, LOPDurabilityOwner owner,
                                                   LOPDurabilityAdmission admission,
                                                   void *item, int32_t cost, bool can_break,
                                                   bool *consumed, void *weapon) {
    original(item, lop_durability_normal_cost(api, enabled, owner, admission,
                                             item, cost, consumed, weapon),
             can_break, consumed, weapon);
}

static inline void lop_durability_dispatch_abnormal(LOPDurabilityAbnormalOriginal original,
                                                     const LOPDurabilityPolicyAPI *api,
                                                     bool enabled, LOPDurabilityOwner owner,
                                                     LOPDurabilityAdmission admission,
                                                     void *item, int32_t cost) {
    original(item, lop_durability_abnormal_cost(api, enabled, owner, admission, item, cost));
}

#endif
