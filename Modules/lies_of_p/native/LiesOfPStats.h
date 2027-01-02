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
// ULStatComponent::ConsumeStat. The debit interception patches this same entry
// after checking its instructions.
enum { LOP_CONSUME_RVA = 0x12fe3c8 };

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
    // Both take a positive amount and notify the game's own listeners.
    bool (*recover_stat)(void *component, uint8_t stat, int32_t amount);
    bool (*consume_stat)(void *component, uint32_t stat, int32_t amount, bool exceptional);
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
        .recover_stat = (__typeof__(api->recover_stat))mgt_unreal_address(image, LOP_RECOVERY_STAT),
        .consume_stat = (__typeof__(api->consume_stat))mgt_unreal_address(image, LOP_CONSUME_RVA)
    };
    if (!bound.player_class || !bound.is_dead || !bound.stat_component ||
        !bound.get_stat_info || !bound.recover_stat || !bound.consume_stat) return false;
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

static inline bool lop_stats_same_owner(const LOPStatsAPI *api, void *player, LOPStatsOwner owner) {
    LOPStatsOwner fresh;
    return lop_stats_owner(api, player, &fresh) && fresh.component == owner.component && fresh.list == owner.list;
}

// Move one gauge to an absolute value with the game's own credit or debit.
// An edit never empties health, leaves new stamina debt or exceeds the current
// maximum. The caller's return address is not an admitted gameplay debit, so an
// enabled non-consuming effect neither blocks nor reverts the edit.
static inline bool lop_set_gauge_checked(const LOPStatsAPI *api, LOPStatsOwner owner, unsigned index,
                                         int32_t desired, LOPOwnerFence fence, bool *attempted) {
    *attempted = false;
    LOPStatValue value;
    if (index >= LOP_STAT_COUNT || !api->recover_stat || !api->consume_stat || !lop_owner_current(fence) ||
        !lop_stats_sample_one(api, owner, index, &value) || desired < (index == 0 ? 1 : 0) ||
        desired > value.maximum || !lop_owner_current(fence)) return false;
    const int64_t delta = (int64_t)desired - value.current;
    if (delta > INT32_MAX) return false;
    *attempted = delta != 0;
    if (delta > 0) (void)api->recover_stat(owner.component, lop_stat_ids[index], (int32_t)delta);
    if (delta < 0) (void)api->consume_stat(owner.component, lop_stat_ids[index], (int32_t)-delta, false);
    return lop_owner_current(fence) && lop_stats_sample_one(api, owner, index, &value) &&
        value.current == desired && lop_owner_current(fence);
}

#endif
