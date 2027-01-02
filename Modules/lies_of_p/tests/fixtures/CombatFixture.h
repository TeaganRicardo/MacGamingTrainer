#ifndef MGT_LOP_COMBAT_FIXTURE_H
#define MGT_LOP_COMBAT_FIXTURE_H

#include "StatsFixture.h"
#include "../../native/LiesOfPCombat.h"

typedef struct {
    unsigned char player[0x1010], equipment[0x160], weapon[0x100], alternate_weapon[0x100], data[0xb0];
    unsigned char save[0xb0], alternate_save[0xb0], instance[0x1e0];
    int32_t layers[8][4]; // class default, invested, equipment, buff
    int32_t zones[3]; // the weapon's own durability zones
    bool no_item, lose_owner; // the latter while the game recalculates
    unsigned attribute_writes, recalculations, sharpness_writes;
    int level_reads, cost_reads, humanity_reads, humanity_level_reads, weapon_reads;
    unsigned total_reads;
} LOPCombatFixture;
static LOPCombatFixture lop_fighter;

static inline void lop_combat_fixture_link(void *base, int offset, void *value) {
    memcpy((unsigned char *)base + offset, &value, sizeof value);
}
static inline void *lop_combat_fixture_data(void) { return lop_fighter.data; }
static inline int32_t lop_combat_fixture_level(void *d) {
    assert(d == lop_fighter.data);
    ++lop_fighter.level_reads;
    int32_t level;
    memcpy(&level, (unsigned char *)lop_combat_pointer(d, 0xa0) + 0xa0, sizeof level);
    return level;
}
static inline int32_t lop_combat_fixture_cost(void *d, int32_t n) { assert(d == lop_fighter.data && n > 1); ++lop_fighter.cost_reads; return 500; }
static inline int32_t lop_combat_fixture_humanity(void *d) { assert(d == lop_fighter.data); ++lop_fighter.humanity_reads; return 80; }
static inline int32_t lop_combat_fixture_humanity_level(void *d) { assert(d == lop_fighter.data); ++lop_fighter.humanity_level_reads; return 4; }
static inline int32_t lop_combat_fixture_get(void *p, uint8_t layer, uint8_t id) {
    assert(p == lop_fighter.player && id != 3 && id && id <= 7);
    const int32_t *own = lop_fighter.layers[id];
    if (layer < 4) return own[layer];
    assert(layer == 4);
    ++lop_fighter.total_reads;
    return own[0] + own[1] + own[2] + own[3];
}
static inline void lop_combat_fixture_set(void *p, uint32_t id, uint32_t layer, int32_t value, bool recalculate) {
    assert(p == lop_fighter.player && id != 3 && id && id <= 7 && layer == 1);
    ++lop_fighter.attribute_writes;
    lop_fighter.layers[id][layer] = value;
    if (!recalculate) return;
    ++lop_fighter.recalculations;
    if (lop_fighter.lose_owner) lop_fixture.dead = true;
}
static inline void *lop_combat_fixture_manager(void) { return &lop_fighter; }
static inline void *lop_combat_fixture_instance(void *manager) { assert(manager == &lop_fighter); return lop_fighter.instance; }
static inline void *lop_combat_fixture_weapon(void *p) { assert(p == lop_fighter.player); return lop_fighter.equipment; }
static inline void *lop_combat_fixture_item(void *w) {
    assert(w == lop_fighter.equipment);
    return lop_fighter.no_item ? NULL : lop_fighter.weapon;
}
static inline int32_t lop_combat_fixture_capacity(void *i, bool a, uint8_t b, bool c) {
    assert((i == lop_fighter.weapon || i == lop_fighter.alternate_weapon) && a && !b && c);
    ++lop_fighter.weapon_reads;
    int32_t sum = 0;
    for (unsigned z = 0; z < 3; ++z) sum += (int32_t)((float)lop_fixture.sharpness * 1e-4f * (float)lop_fighter.zones[z] + 1e-5f);
    return sum;
}
static inline bool lop_combat_fixture_full(void *i) {
    int32_t n;
    memcpy(&n, lop_fighter.weapon + 0xdc, sizeof n);
    return n == lop_combat_fixture_capacity(i, true, 0, true);
}
// UpdateSharpness clamps what SetSharpnessPoint stores.
static inline void lop_combat_fixture_sharpness(void *i, int32_t point, bool restored) {
    assert((i == lop_fighter.weapon || i == lop_fighter.alternate_weapon) && !restored);
    ++lop_fighter.sharpness_writes;
    const int32_t maximum = lop_combat_fixture_capacity(i, true, 0, true);
    point = point < 0 ? 0 : point > maximum ? maximum : point;
    memcpy((unsigned char *)i + 0xdc, &point, sizeof point);
}
static inline LOPCombatAPI lop_fixture_combat(LOPStatsAPI *stats) {
    // Level 18: the class starts at 10 and eight points are invested.
    lop_fighter = (LOPCombatFixture){.zones = {60, 25, 15}, .layers = {
        {0}, {9, 1, 0, 3}, {10, 1}, {1}, {11, 1}, {11, 2}, {12, 2}, {14, 1}}};
    lop_fighter.instance[0x1d9] = 6;
    lop_fighter.save[0xa0] = lop_fighter.alternate_save[0xa0] = 18;
    *stats = lop_fixture_stats(lop_fighter.player);
    lop_combat_fixture_link(lop_fighter.player, 0x1008, &lop_fighter.save);
    lop_combat_fixture_link(lop_fighter.data, 0xa0, &lop_fighter.save);
    lop_combat_fixture_link(lop_fighter.player, 0x8c0, lop_fixture.component);
    lop_combat_fixture_link(lop_fighter.player, 0x8d0, lop_fighter.equipment);
    lop_combat_fixture_link(lop_fighter.equipment, 0x150, &lop_fighter);
    return (LOPCombatAPI){lop_combat_fixture_data, lop_combat_fixture_level, lop_combat_fixture_cost,
        lop_combat_fixture_humanity, lop_combat_fixture_humanity_level,
        lop_combat_fixture_get, lop_combat_fixture_set, lop_combat_fixture_manager, lop_combat_fixture_instance,
        lop_combat_fixture_weapon, lop_combat_fixture_item, lop_combat_fixture_full,
        lop_combat_fixture_capacity, lop_combat_fixture_sharpness};
}

#endif
