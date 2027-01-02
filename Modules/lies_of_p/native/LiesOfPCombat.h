#ifndef MGT_LOP_COMBAT_H
#define MGT_LOP_COMBAT_H

#include "LiesOfPStats.h"

// ELFirstStatDataType: the class default, invested points, equipment and buffs add up to the total.
enum { LOP_ATTRIBUTE_COUNT = 6, LOP_ATTRIBUTE_LIMIT = 100,
       LOP_FIRST_DEFAULT = 0, LOP_FIRST_CHARACTER, LOP_FIRST_EQUIP, LOP_FIRST_BUFF, LOP_FIRST_TOTAL,
       // In this state the game saves without copying the invested points.
       LOP_INSTANCE_KEEPS_SAVED_POINTS = 7 };
// Tenacity (3) is not one of the six player-facing attributes.
static const uint8_t lop_attribute_ids[LOP_ATTRIBUTE_COUNT] = {1, 2, 4, 5, 6, 7};

typedef struct {
    void *(*game_data)(void);
    int32_t (*level)(void *);
    int32_t (*level_cost)(void *, int32_t);
    int32_t (*humanity)(void *);
    int32_t (*humanity_level)(void *);
    int32_t (*get_attribute)(void *, uint8_t layer, uint8_t stat);
    void (*set_attribute)(void *, uint32_t stat, uint32_t layer, int32_t value, bool recalculate);
    void *(*system_manager)(void);
    void *(*game_instance)(void *);
    void *(*selected_weapon)(void *);
    void *(*weapon_item)(void *);
    bool (*weapon_full)(void *);
    int32_t (*weapon_capacity)(void *, bool, uint8_t, bool);
    void (*set_sharpness)(void *, int32_t, bool restored);
} LOPCombatAPI;

typedef struct {
    int32_t lowest, highest;
} LOPRange;

typedef struct {
    int32_t level, next_level_ergo, humanity, humanity_level;
    int32_t attributes[LOP_ATTRIBUTE_COUNT];
    int32_t sharpness, max_sharpness;
    uint64_t weapon_owner; // actual UE item weak index+serial, not an address
    // What the character can be edited to now. Valid only while an edit would be saved.
    LOPRange level_range, attribute_ranges[LOP_ATTRIBUTE_COUNT];
    bool data_valid, attributes_valid, progression_valid, can_repair, weapon_full;
    uint32_t active_attributes;
} LOPCombatReport;

static inline bool lop_combat_bind(MGTUnrealImage image, LOPCombatAPI *api) {
    if (!image || !api) return false;
    LOPCombatAPI bound;
#define LOP_COMBAT_BIND(member, symbol) \
    if (!(bound.member = (__typeof__(bound.member))mgt_unreal_address(image, symbol))) return false
    LOP_COMBAT_BIND(game_data, LOP_GAME_DATA);
    LOP_COMBAT_BIND(level, LOP_LEVEL);
    LOP_COMBAT_BIND(level_cost, LOP_LEVEL_COST);
    LOP_COMBAT_BIND(humanity, LOP_HUMANITY);
    LOP_COMBAT_BIND(humanity_level, LOP_HUMANITY_LEVEL);
    LOP_COMBAT_BIND(get_attribute, LOP_GET_ATTRIBUTE);
    LOP_COMBAT_BIND(set_attribute, LOP_SET_ATTRIBUTE);
    LOP_COMBAT_BIND(system_manager, LOP_SYSTEM_MANAGER);
    LOP_COMBAT_BIND(game_instance, LOP_GAME_INSTANCE);
    LOP_COMBAT_BIND(selected_weapon, LOP_SELECTED_WEAPON);
    LOP_COMBAT_BIND(weapon_item, LOP_WEAPON_ITEM);
    LOP_COMBAT_BIND(weapon_full, LOP_WEAPON_FULL);
    LOP_COMBAT_BIND(weapon_capacity, LOP_WEAPON_CAPACITY);
    LOP_COMBAT_BIND(set_sharpness, LOP_SET_SHARPNESS);
#undef LOP_COMBAT_BIND
    *api = bound;
    return true;
}

// The subsystem locator can return a default object before gameplay starts.
// Accept only the same ULCharacterSaveGame in the subsystem and live pawn.
static inline void *lop_combat_pointer(const void *base, size_t offset) {
    void *value;
    if (!base) return NULL;
    memcpy(&value, (const unsigned char *)base + offset, sizeof value);
    return value;
}

static inline void *lop_live_game_data(const LOPCombatAPI *api, void *player) {
    if (!api || !player) return NULL;
    void *save = lop_combat_pointer(player, LOP_PAWN_SAVE_OFFSET);
    void *data = save ? api->game_data() : NULL;
    return save && lop_combat_pointer(data, LOP_GAME_DATA_SAVE_OFFSET) == save ? data : NULL;
}

// Read only the current pawn's six actual totals from its own component.
static inline bool lop_combat_attributes(const LOPCombatAPI *api, void *player,
                                         LOPStatsOwner owner, LOPCombatReport *out) {
    memset(out->attributes, 0, sizeof out->attributes);
    out->attributes_valid = lop_combat_pointer(player, LOP_PAWN_STAT_COMPONENT_OFFSET) == owner.component;
    for (unsigned i = 0; out->attributes_valid && i < LOP_ATTRIBUTE_COUNT; ++i) {
        int32_t value = api->get_attribute(player, LOP_FIRST_TOTAL, lop_attribute_ids[i]);
        if (value <= 0) out->attributes_valid = false;
        out->attributes[i] = value;
    }
    return out->attributes_valid;
}

// The level is the class's own level plus every invested point, so the six
// attributes and the level only ever change together.
typedef struct {
    int32_t level;
    int32_t base[LOP_ATTRIBUTE_COUNT], invested[LOP_ATTRIBUTE_COUNT], added[LOP_ATTRIBUTE_COUNT]; // card order
} LOPProgression;

static inline int32_t lop_progression_start(const LOPProgression *p) {
    int32_t level = p->level;
    for (unsigned i = 0; i < LOP_ATTRIBUTE_COUNT; ++i) level -= p->invested[i];
    return level;
}

// Invest exactly what makes one attribute's total the target.
static inline bool lop_plan_attribute(LOPProgression *p, unsigned index, int32_t total) {
    const int64_t invested = (int64_t)total - p->base[index] - p->added[index];
    if (total < 1 || invested < 0 || invested > LOP_ATTRIBUTE_LIMIT - p->base[index]) return false;
    p->level += (int32_t)invested - p->invested[index];
    p->invested[index] = (int32_t)invested;
    return true;
}

// Move one point at a time: a higher level raises the lowest attribute, a lower
// one takes from the highest that still has points to give back.
static inline bool lop_plan_level(LOPProgression *p, int32_t level) {
    while (p->level != level) {
        const int32_t step = level > p->level ? 1 : -1;
        int pick = -1;
        int32_t best = 0;
        for (int i = 0; i < LOP_ATTRIBUTE_COUNT; ++i) {
            const int32_t value = p->base[i] + p->invested[i];
            if (step > 0 ? value >= LOP_ATTRIBUTE_LIMIT : !p->invested[i]) continue;
            if (pick < 0 || (step > 0 ? value < best : value > best)) { pick = i; best = value; }
        }
        if (pick < 0) return false;
        p->invested[pick] += step;
        p->level += step;
    }
    return true;
}

static inline bool lop_progression_read(const LOPCombatAPI *api, void *player, LOPStatsOwner owner,
                                        int32_t level, LOPProgression *out) {
    void *instance = api->game_instance(api->system_manager());
    uint8_t state = LOP_INSTANCE_KEEPS_SAVED_POINTS;
    if (!instance || lop_combat_pointer(player, LOP_PAWN_STAT_COMPONENT_OFFSET) != owner.component) return false;
    memcpy(&state, (const unsigned char *)instance + LOP_GAME_INSTANCE_STATE_OFFSET, sizeof state);
    if (state == LOP_INSTANCE_KEEPS_SAVED_POINTS) return false;
    out->level = level;
    for (unsigned i = 0; i < LOP_ATTRIBUTE_COUNT; ++i) {
        int32_t layers[LOP_FIRST_TOTAL + 1];
        for (uint8_t layer = 0; layer <= LOP_FIRST_TOTAL; ++layer)
            layers[layer] = api->get_attribute(player, layer, lop_attribute_ids[i]);
        const int32_t equip = layers[LOP_FIRST_EQUIP], buff = layers[LOP_FIRST_BUFF];
        out->base[i] = layers[LOP_FIRST_DEFAULT];
        out->invested[i] = layers[LOP_FIRST_CHARACTER];
        if (out->base[i] < 1 || out->base[i] > LOP_ATTRIBUTE_LIMIT || out->invested[i] < 0 ||
            out->invested[i] > LOP_ATTRIBUTE_LIMIT - out->base[i] ||
            equip < -LOP_ATTRIBUTE_LIMIT || equip > LOP_ATTRIBUTE_LIMIT ||
            buff < -LOP_ATTRIBUTE_LIMIT || buff > LOP_ATTRIBUTE_LIMIT) return false;
        out->added[i] = equip + buff;
        if (layers[LOP_FIRST_TOTAL] < 1 || layers[LOP_FIRST_TOTAL] != out->base[i] + out->invested[i] + out->added[i]) return false;
    }
    return lop_progression_start(out) >= 1;
}

static inline void lop_progression_ranges(const LOPProgression *p, LOPCombatReport *out) {
    out->level_range.lowest = out->level_range.highest = lop_progression_start(p);
    for (unsigned i = 0; i < LOP_ATTRIBUTE_COUNT; ++i) {
        const int32_t lowest = p->base[i] + p->added[i];
        out->level_range.highest += LOP_ATTRIBUTE_LIMIT - p->base[i];
        out->attribute_ranges[i] = (LOPRange){lowest < 1 ? 1 : lowest, LOP_ATTRIBUTE_LIMIT + p->added[i]};
    }
}

// The game's own level-up writes these two places, then recalculates once. Its
// next save stores both. No Ergo changes hands.
static inline bool lop_set_progression_checked(const LOPCombatAPI *api, void *player, void *data, LOPStatsOwner owner,
                                               const LOPProgression *now, const LOPProgression *next,
                                               LOPOwnerFence fence, bool *attempted) {
    *attempted = false;
    int last = -1;
    for (int i = 0; i < LOP_ATTRIBUTE_COUNT; ++i) if (next->invested[i] != now->invested[i]) last = i;
    if (!lop_owner_current(fence)) return false;
    if (last < 0) return true;
    unsigned char *save = lop_combat_pointer(data, LOP_GAME_DATA_SAVE_OFFSET);
    *attempted = true;
    memcpy(save + LOP_SAVE_LEVEL_OFFSET, &next->level, sizeof next->level);
    for (int i = 0; i <= last; ++i) {
        if (next->invested[i] == now->invested[i]) continue;
        api->set_attribute(player, lop_attribute_ids[i], LOP_FIRST_CHARACTER, next->invested[i], i == last);
    }
    LOPProgression after;
    return lop_owner_current(fence) && lop_progression_read(api, player, owner, api->level(data), &after) &&
        after.level == next->level && !memcmp(after.invested, next->invested, sizeof after.invested) &&
        lop_owner_current(fence);
}

#endif
