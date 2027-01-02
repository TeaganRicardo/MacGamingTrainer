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
static const uint8_t lop_maximum_ids[LOP_STAT_COUNT] = {71, 72, 73, 75};
// ELStatDataType's Buff layer, and the widest contribution an edit tries.
enum { LOP_STAT_BUFF = 1, LOP_BUFF_LIMIT = 1 << 29 };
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
    // Adds a signed amount to one layer of a maximum or of an unpaired stat.
    void (*add_stat)(void *component, uint32_t layer, uint32_t stat, int32_t amount, bool restore, bool notify);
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
        .consume_stat = (__typeof__(api->consume_stat))mgt_unreal_address(image, LOP_CONSUME_RVA),
        .add_stat = (__typeof__(api->add_stat))mgt_unreal_address(image, LOP_ADD_STAT)
    };
    if (!bound.player_class || !bound.is_dead || !bound.stat_component ||
        !bound.get_stat_info || !bound.recover_stat || !bound.consume_stat || !bound.add_stat) return false;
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

// A Buff contribution under adjustment. The game's own getter measures it, so
// the game's multiplier and rounding never have to be copied here.
typedef struct {
    const LOPStatsAPI *api;
    LOPStatsOwner owner;
    uint8_t stat;
    bool (*read)(void *context, int32_t *reading);
    void *context;
    LOPOwnerFence fence;
    int32_t amount; // what this edit has added so far
} LOPStatBuff;

static inline bool lop_buff_try(LOPStatBuff *buff, int32_t amount, int32_t *reading) {
    if (!lop_owner_current(buff->fence)) return false;
    buff->api->add_stat(buff->owner.component, LOP_STAT_BUFF, buff->stat, amount - buff->amount, false, false);
    buff->amount = amount;
    return lop_owner_current(buff->fence) && buff->read(buff->context, reading) && lop_owner_current(buff->fence);
}

// Silently find the contribution whose reading is exactly the target. At
// 100% that is the plain difference; otherwise pass the target and halve the
// gap. A skipped or unreachable integer is refused only after restoring and
// reading the original contribution under the same owner.
typedef enum { LOP_MAX_EXACT, LOP_MAX_NOT_READY, LOP_MAX_UNREPRESENTABLE, LOP_MAX_UNKNOWN } LOPMaximumResult;

static inline LOPMaximumResult lop_buff_settle(LOPStatBuff *buff, int32_t target, bool *attempted) {
    int32_t before = 0, reading = 0;
    *attempted = false;
    if (!buff->api->add_stat || target < 1 || !lop_owner_current(buff->fence) ||
        !buff->read(buff->context, &before) || !lop_owner_current(buff->fence)) return LOP_MAX_NOT_READY;
    if (before == target) return LOP_MAX_EXACT;
    const bool raise = target > before;
    const int64_t difference = (int64_t)target - before;
    if (difference > LOP_BUFF_LIMIT || difference < -LOP_BUFF_LIMIT) return LOP_MAX_UNREPRESENTABLE;
    int32_t near = 0, far = (int32_t)difference; // near stays on the original side of the target
    *attempted = true;
    if (!lop_buff_try(buff, far, &reading)) return LOP_MAX_UNKNOWN;
    while (reading != target && (reading < target) == raise) {
        if (far == LOP_BUFF_LIMIT || far == -LOP_BUFF_LIMIT) break;
        near = far;
        far = far > LOP_BUFF_LIMIT / 2 ? LOP_BUFF_LIMIT : far < -LOP_BUFF_LIMIT / 2 ? -LOP_BUFF_LIMIT : far * 2;
        if (!lop_buff_try(buff, far, &reading)) return LOP_MAX_UNKNOWN;
    }
    const bool bracketed = (reading < target) != raise;
    while (reading != target && bracketed && (raise ? far - near : near - far) > 1) {
        const int32_t middle = near + (far - near) / 2;
        if (!lop_buff_try(buff, middle, &reading)) return LOP_MAX_UNKNOWN;
        if ((reading < target) == raise) near = middle;
        else far = middle;
    }
    if (reading == target) return LOP_MAX_EXACT;
    if (!lop_buff_try(buff, 0, &reading) || reading != before) return LOP_MAX_UNKNOWN;
    *attempted = false;
    return LOP_MAX_UNREPRESENTABLE;
}

// Repeat the settled contribution as one change, so the game's listeners hear
// it once, with its whole amount and the value it replaced.
static inline bool lop_buff_announce(LOPStatBuff *buff, int32_t reached) {
    int32_t reading = 0;
    const int32_t amount = buff->amount;
    if (!amount) return lop_owner_current(buff->fence);
    if (!lop_buff_try(buff, 0, &reading)) return false;
    buff->api->add_stat(buff->owner.component, LOP_STAT_BUFF, buff->stat, amount, false, true);
    buff->amount = amount;
    return lop_owner_current(buff->fence) && buff->read(buff->context, &reading) && reading == reached &&
        lop_owner_current(buff->fence);
}

typedef struct {
    const LOPStatsAPI *api;
    LOPStatsOwner owner;
    unsigned index;
} LOPMaximumReading;

static inline bool lop_maximum_read(void *context, int32_t *reading) {
    const LOPMaximumReading *of = context;
    int32_t current = 0;
    float ratio = 0;
    of->api->get_stat_info(of->owner.component, lop_stat_ids[of->index], &current, reading, &ratio);
    return true;
}

// Set a gauge's maximum. The game does not lower the current value with it, so
// that happens first, before any listener hears of the smaller maximum.
static inline LOPMaximumResult lop_set_maximum_checked(const LOPStatsAPI *api, LOPStatsOwner owner, unsigned index,
                                                        int32_t desired, LOPOwnerFence fence, bool *attempted) {
    *attempted = false;
    LOPStatValue before, value;
    if (index >= LOP_STAT_COUNT || !api->consume_stat || !lop_owner_current(fence) ||
        !lop_stats_sample_one(api, owner, index, &before)) return LOP_MAX_NOT_READY;
    LOPMaximumReading measured = {api, owner, index};
    LOPStatBuff buff = {.api = api, .owner = owner, .stat = lop_maximum_ids[index],
        .read = lop_maximum_read, .context = &measured, .fence = fence};
    const LOPMaximumResult result = lop_buff_settle(&buff, desired, attempted);
    if (result == LOP_MAX_UNREPRESENTABLE) {
        // The quiet probes must not have changed the gauge itself.
        if (!lop_owner_current(fence) || !lop_stats_sample_one(api, owner, index, &value) || value.current != before.current ||
            value.maximum != before.maximum || !lop_owner_current(fence)) {
            *attempted = true;
            return LOP_MAX_UNKNOWN;
        }
    }
    if (result != LOP_MAX_EXACT) return result;
    const int32_t current = before.current > desired ? desired : before.current;
    if (current < before.current)
        (void)api->consume_stat(owner.component, lop_stat_ids[index], before.current - current, false);
    if (lop_buff_announce(&buff, desired) && lop_stats_sample_one(api, owner, index, &value) &&
        value.current == current && value.maximum == desired && lop_owner_current(fence)) return LOP_MAX_EXACT;
    return *attempted ? LOP_MAX_UNKNOWN : LOP_MAX_NOT_READY;
}

#endif
