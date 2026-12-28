#ifndef MGT_LIES_OF_P_STATS_H
#define MGT_LIES_OF_P_STATS_H

#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#include "LiesOfPOwnerFence.h"
#include "SupportedSymbols.h"
#include "SupportedLayout.h"
#include "Unreal/UnrealImage.h"

// The wire order is HP, stamina, Fable points and Legion points. These are
// ELSecondStat values, not indices into a player's memory.
enum { LOP_STAT_COUNT = 4, LOP_ALL_STATS = (1u << LOP_STAT_COUNT) - 1,
       LOP_STAMINA_DEBT_FLOOR = -100 };
static const uint8_t lop_stat_ids[LOP_STAT_COUNT] = {1, 2, 3, 5};

typedef struct {
    int32_t current, maximum;
} LOPStatValue;

typedef struct {
    LOPStatValue values[LOP_STAT_COUNT];
    uint32_t valid;
} LOPStats;

typedef struct {
    void *(*player_class)(void);
    bool (*is_dead)(void *player);
    void *(*stat_component)(void *player);
    void (*get_stat_info)(void *component, uint8_t stat, int32_t *current, int32_t *maximum, float *ratio);
    bool (*recover_stat)(void *component, uint8_t stat, int32_t amount);
} LOPStatsAPI;

static inline bool lop_stats_bind(MGTUnrealImage image, LOPStatsAPI *api) {
    if (!api) return false;
    *api = (LOPStatsAPI){0};
    if (!image) return false;
    LOPStatsAPI bound = {
        .player_class = (__typeof__(api->player_class))mgt_unreal_address(image, LOP_PC_CLASS),
        .is_dead = (__typeof__(api->is_dead))mgt_unreal_address(image, LOP_IS_DEAD),
        .stat_component = (__typeof__(api->stat_component))mgt_unreal_address(image, LOP_STAT_COMPONENT),
        .get_stat_info = (__typeof__(api->get_stat_info))mgt_unreal_address(image, LOP_STAT_INFO),
        .recover_stat = (__typeof__(api->recover_stat))mgt_unreal_address(image, LOP_RECOVERY_STAT)
    };
    if (!bound.player_class || !bound.is_dead || !bound.stat_component ||
        !bound.get_stat_info || !bound.recover_stat) return false;
    *api = bound;
    return true;
}

typedef struct {
    void *component, *list;
} LOPStatsOwner;

// Called only on the game thread for a verified local ALPCCharacter. The
// game's getter lazily allocates a list before BeginPlay. Inspect readiness
// first, and reject a component returned by the game's fallback search if
// it belongs to another actor. See supportedBuild.referenceDirectory/stats.md for the field sources.
static inline bool lop_stats_owner(const LOPStatsAPI *api, void *player, LOPStatsOwner *out) {
    if (!api || !player || !api->is_dead || !api->stat_component || api->is_dead(player)) return false;
    unsigned char *component = api->stat_component(player);
    if (!component) return false;
    uint32_t flags;
    void *owner, *list;
    memcpy(&flags, component + LOP_STAT_COMPONENT_FLAGS_OFFSET, sizeof flags);
    memcpy(&owner, component + LOP_STAT_COMPONENT_OWNER_OFFSET, sizeof owner);
    memcpy(&list, component + LOP_STAT_COMPONENT_LIST_OFFSET, sizeof list);
    const uint32_t begun = 1u << 24, destroying = 1u << 25;
    if ((flags & (begun | destroying)) != begun || owner != player || !list) return false;
    *out = (LOPStatsOwner){component, list};
    return true;
}

static inline bool lop_stats_sample_one(const LOPStatsAPI *api, LOPStatsOwner owner,
                                        unsigned i, LOPStatValue *value) {
    int32_t current = INT32_MIN, maximum = 0;
    float ratio = 0;
    api->get_stat_info(owner.component, lop_stat_ids[i], &current, &maximum, &ratio);
    // Verified CalculateStat clamps only ELSecondStat 2 to -100 (not -max).
    // Other gauges are nonnegative; never revive a zero-HP player.
    const int32_t minimum = i == 0 ? 1 : i == 1 ? LOP_STAMINA_DEBT_FLOOR : 0;
    if (maximum <= 0 || current < minimum || current > maximum) return false;
    *value = (LOPStatValue){current, maximum};
    return true;
}

static inline bool lop_stats_sample(const LOPStatsAPI *api, LOPStatsOwner owner, LOPStats *stats) {
    *stats = (LOPStats){0};
    for (unsigned i = 0; i < LOP_STAT_COUNT; i++) {
        if (!lop_stats_sample_one(api, owner, i, &stats->values[i])) {
            if (i == 0) return false;
            continue;
        }
        stats->valid |= 1u << i;
    }
    return true;
}

// Idle lifecycle detection requires the very same live, nonzero HP witness
// as a complete sample. Other gauges are optional and cannot change readiness.
static inline bool lop_stats_read_health(const LOPStatsAPI *api, void *player, LOPStats *stats) {
    if (!stats) return false;
    *stats = (LOPStats){0};
    LOPStatsOwner owner;
    if (!lop_stats_owner(api, player, &owner) || !api->get_stat_info ||
        !lop_stats_sample_one(api, owner, 0, &stats->values[0])) return false;
    stats->valid = 1;
    return true;
}

static inline bool lop_stats_read(const LOPStatsAPI *api, void *player, LOPStats *stats) {
    if (!stats) return false;
    *stats = (LOPStats){0};
    LOPStatsOwner owner;
    return lop_stats_owner(api, player, &owner) && api->get_stat_info &&
           lop_stats_sample(api, owner, stats);
}

static inline bool lop_stats_same_owner(const LOPStatsAPI *api, void *player, LOPStatsOwner owner) {
    LOPStatsOwner fresh;
    return lop_stats_owner(api, player, &fresh) && fresh.component == owner.component && fresh.list == owner.list;
}

static inline bool lop_stats_full(const LOPStats *stats, uint32_t targets) {
    if ((stats->valid & targets) != targets) return false;
    for (unsigned i = 0; i < LOP_STAT_COUNT; ++i)
        if ((targets & (1u << i)) && stats->values[i].current != stats->values[i].maximum) return false;
    return true;
}

static inline bool lop_stats_refillable(const LOPStats *stats, uint32_t targets) {
    if ((stats->valid & targets) != targets) return false;
    for (unsigned i = 0; i < LOP_STAT_COUNT; ++i)
        if ((targets & (1u << i)) && (int64_t)stats->values[i].maximum - stats->values[i].current > INT32_MAX) return false;
    return true;
}

typedef enum { LOP_GAUGES_CONFIRMED, LOP_GAUGES_NOT_EVALUATED, LOP_GAUGES_UNKNOWN } LOPGaugeResult;

// Each RecoveryStat can synchronously run game delegates. Re-read before
// touching another gauge and retire the observation if the owner changed.
// An all-gauge one-shot must admit *every* gauge/deficit before any write;
// ongoing independent maintenance may still operate on its available subset.
static inline LOPGaugeResult lop_stats_refill_result(const LOPStatsAPI *api, void *player, uint32_t mask,
                                                     LOPStats *stats, LOPOwnerFence fence,
                                                     bool require_all, LOPStatsOwner *confirmed_owner) {
    if (confirmed_owner) *confirmed_owner = (LOPStatsOwner){0};
    if (!stats) return LOP_GAUGES_NOT_EVALUATED;
    *stats = (LOPStats){0};
    LOPStatsOwner owner;
    if (!mask || (mask & ~LOP_ALL_STATS) || !lop_owner_current(fence) || !lop_stats_owner(api, player, &owner) ||
        !api->get_stat_info || !api->recover_stat || !lop_stats_sample(api, owner, stats) ||
        !lop_owner_current(fence) || !lop_stats_same_owner(api, player, owner)) return LOP_GAUGES_NOT_EVALUATED;
    const uint32_t targets = mask & stats->valid;
    if (!targets || (require_all && (targets != mask || !lop_stats_refillable(stats, targets)))) return LOP_GAUGES_NOT_EVALUATED;
    bool accepted = true, attempted = false;
    uint32_t processed = 0;
    for (unsigned i = 0; i < LOP_STAT_COUNT; i++) {
        const uint32_t bit = 1u << i;
        if (!(targets & bit) || !(stats->valid & bit)) continue;
        const LOPStatValue value = stats->values[i];
        // RecoveryMaxStat adds the full capacity, which underfills negative stamina.
        const int64_t missing = (int64_t)value.maximum - value.current;
        if (!missing) { processed |= bit; continue; }
        if (missing > INT32_MAX || !lop_owner_current(fence) || !lop_stats_same_owner(api, player, owner) || !lop_owner_current(fence)) {
            *stats = (LOPStats){0};
            return attempted ? LOP_GAUGES_UNKNOWN : LOP_GAUGES_NOT_EVALUATED;
        }
        attempted = true;
        if (!api->recover_stat(owner.component, lop_stat_ids[i], (int32_t)missing)) {
            accepted = false;
            if (require_all) return LOP_GAUGES_UNKNOWN;
        }
        if (!lop_owner_current(fence) || !lop_stats_same_owner(api, player, owner) || !lop_stats_sample(api, owner, stats) ||
            !lop_owner_current(fence) || !lop_stats_same_owner(api, player, owner)) {
            *stats = (LOPStats){0};
            return LOP_GAUGES_UNKNOWN;
        }
        processed |= bit;
        if (require_all && (!lop_stats_refillable(stats, targets) || !lop_stats_full(stats, processed))) return LOP_GAUGES_UNKNOWN;
    }
    if (!accepted || !lop_stats_full(stats, targets) || !lop_owner_current(fence) || !lop_stats_same_owner(api, player, owner) || !lop_owner_current(fence))
        return attempted ? LOP_GAUGES_UNKNOWN : LOP_GAUGES_NOT_EVALUATED;
    if (confirmed_owner) *confirmed_owner = owner;
    return LOP_GAUGES_CONFIRMED;
}

static inline bool lop_stats_refill_checked(const LOPStatsAPI *api, void *player, uint32_t mask,
                                             LOPStats *stats, LOPOwnerFence fence) {
    return lop_stats_refill_result(api, player, mask, stats, fence, false, NULL) == LOP_GAUGES_CONFIRMED;
}

static inline bool lop_stats_refill(const LOPStatsAPI *api, void *player, uint32_t mask, LOPStats *stats) {
    return lop_stats_refill_checked(api, player, mask, stats, (LOPOwnerFence){0});
}

#endif
