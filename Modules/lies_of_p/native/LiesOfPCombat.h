#ifndef MGT_LOP_COMBAT_H
#define MGT_LOP_COMBAT_H

#include "LiesOfPStats.h"

enum { LOP_ATTRIBUTE_COUNT = 6, LOP_FIRST_TOTAL = 4 };
// Tenacity (3) is not one of the six player-facing attributes.
static const uint8_t lop_attribute_ids[LOP_ATTRIBUTE_COUNT] = {1, 2, 4, 5, 6, 7};

typedef struct {
    void *(*game_data)(void);
    int32_t (*level)(void *);
    int32_t (*level_cost)(void *, int32_t);
    int32_t (*humanity)(void *);
    int32_t (*humanity_level)(void *);
    int32_t (*get_attribute)(void *, uint8_t layer, uint8_t stat);
    void *(*selected_weapon)(void *);
    void *(*weapon_item)(void *);
    bool (*weapon_full)(void *);
    int32_t (*weapon_capacity)(void *, bool, uint8_t, bool);
} LOPCombatAPI;

typedef struct {
    int32_t level, next_level_ergo, humanity, humanity_level;
    int32_t attributes[LOP_ATTRIBUTE_COUNT];
    int32_t sharpness, max_sharpness;
    bool data_valid, attributes_valid, can_repair, weapon_full;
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
    LOP_COMBAT_BIND(selected_weapon, LOP_SELECTED_WEAPON);
    LOP_COMBAT_BIND(weapon_item, LOP_WEAPON_ITEM);
    LOP_COMBAT_BIND(weapon_full, LOP_WEAPON_FULL);
    LOP_COMBAT_BIND(weapon_capacity, LOP_WEAPON_CAPACITY);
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

#endif
