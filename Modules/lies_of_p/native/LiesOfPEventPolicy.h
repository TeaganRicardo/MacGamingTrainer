#ifndef MGT_LOP_EVENT_POLICY_H
#define MGT_LOP_EVENT_POLICY_H

#include "LiesOfPStats.h"

// Native event policy, separate from patch installation and the current
// wire. No setting becomes available until its exact hook/call-site and
// owner/lifetime binding are independently verified. In particular the old
// KeepHealth is debit interception only; qualified pre-reaction invulnerability uses independent native query hooks.
enum {
    LOP_EFFECT_KEEP_HEALTH = 1u << 0,
    LOP_EFFECT_INVULNERABLE = 1u << 1, // distinct scoped pre-reaction immunity
    LOP_EFFECT_STAMINA = 1u << 2,
    LOP_EFFECT_FABLE = 1u << 3,
    LOP_EFFECT_LEGION = 1u << 4,
    LOP_EFFECT_DURABILITY = 1u << 5,
    LOP_EFFECT_ERGO_GAIN = 1u << 6,
    LOP_EFFECT_CONSUMABLE = 1u << 7,
    LOP_EFFECT_PULSE = 1u << 8,
    LOP_EFFECT_WEIGHT = 1u << 9,
};

typedef enum {
    LOP_STAT_UNVERIFIED_EVENT,
    LOP_STAT_ADMITTED_DAMAGE,
    LOP_STAT_ADMITTED_SPEND
} LOPStatEvent;

typedef struct {
    void *player;
    LOPStatsOwner owner;
    LOPOwnerFence current; // MUST include verified lease, game thread and weak world/pawn/save/component/list
} LOPEventOwner;

static inline bool lop_event_owner_valid(const LOPStatsAPI *api, LOPEventOwner owner, void *component) {
    // Unlike legacy test-only helper default fences, native interception
    // requires an actual identity proof before even the first read.
    if (!owner.current.current || !owner.player || !owner.owner.component || !owner.owner.list ||
        component != owner.owner.component || !lop_owner_current(owner.current) ||
        !lop_stats_same_owner(api, owner.player, owner.owner)) return false;
    LOPStatValue hp;
    return api && api->get_stat_info && lop_stats_sample_one(api, owner.owner, 0, &hp) &&
        lop_owner_current(owner.current) && lop_stats_same_owner(api, owner.player, owner.owner);
}

// ConsumeStat's verified local developer no-depletion branch returns true
// without calling CalculateStat. A future admitted call-site shim may make
// the same decision for these explicit effects. All unrelated calls must
// pass through to the original, including an unproven HP consumption source.
static inline bool lop_event_skip_consumption(const LOPStatsAPI *api, uint32_t effects, LOPEventOwner owner,
                                             void *component, uint8_t stat, int32_t positive_cost,
                                             LOPStatEvent event) {
    uint32_t bit = 0;
    unsigned index = 0;
    if (positive_cost <= 0) return false;
    switch (stat) {
        case 1: if (event != LOP_STAT_ADMITTED_DAMAGE) return false; bit = LOP_EFFECT_KEEP_HEALTH; break;
        case 2: index = 1; bit = LOP_EFFECT_STAMINA; break;
        case 3: index = 2; bit = LOP_EFFECT_FABLE; break;
        case 5: index = 3; bit = LOP_EFFECT_LEGION; break;
        default: return false;
    }
    if (stat != 1 && event != LOP_STAT_ADMITTED_SPEND) return false;
    if (!(effects & bit) || !lop_event_owner_valid(api, owner, component)) return false;
    LOPStatValue reading;
    return lop_stats_sample_one(api, owner.owner, index, &reading) &&
        lop_owner_current(owner.current) && lop_stats_same_owner(api, owner.player, owner.owner);
}

#endif
