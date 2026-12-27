#ifndef MGT_LOP_COMBAT_FIXTURE_H
#define MGT_LOP_COMBAT_FIXTURE_H

#include "StatsFixture.h"
#include "../../native/LiesOfPCombat.h"

typedef struct {
    unsigned char player[0x1010], equipment[0x160], weapon[0x100], data[0xb0];
    int save, alternate_save;
    int32_t base[8], buff[8];
    bool no_item;
    int level_reads, cost_reads, humanity_reads, humanity_level_reads, weapon_reads;
    unsigned total_reads;
} LOPCombatFixture;
static LOPCombatFixture lop_fighter;

static inline void lop_combat_fixture_link(void *base, int offset, void *value) {
    memcpy((unsigned char *)base + offset, &value, sizeof value);
}
static inline void *lop_combat_fixture_data(void) { return lop_fighter.data; }
static inline int32_t lop_combat_fixture_level(void *d) { assert(d == lop_fighter.data); ++lop_fighter.level_reads; return 18; }
static inline int32_t lop_combat_fixture_cost(void *d, int32_t n) { assert(d == lop_fighter.data && n == 19); ++lop_fighter.cost_reads; return 500; }
static inline int32_t lop_combat_fixture_humanity(void *d) { assert(d == lop_fighter.data); ++lop_fighter.humanity_reads; return 80; }
static inline int32_t lop_combat_fixture_humanity_level(void *d) { assert(d == lop_fighter.data); ++lop_fighter.humanity_level_reads; return 4; }
static inline int32_t lop_combat_fixture_get(void *p, uint8_t layer, uint8_t id) {
    assert(p == lop_fighter.player && id != 3 && id && id <= 7);
    assert(layer == 4);
    ++lop_fighter.total_reads;
    return lop_fighter.base[id]+lop_fighter.buff[id];
}
static inline void *lop_combat_fixture_weapon(void *p) { assert(p == lop_fighter.player); return lop_fighter.equipment; }
static inline void *lop_combat_fixture_item(void *w) {
    assert(w == lop_fighter.equipment);
    return lop_fighter.no_item ? NULL : lop_fighter.weapon;
}
static inline bool lop_combat_fixture_full(void *i) {
    assert(i == lop_fighter.weapon);
    int32_t n;
    memcpy(&n, lop_fighter.weapon + 0xdc, sizeof n);
    return n == 1000;
}
static inline int32_t lop_combat_fixture_capacity(void *i, bool a, uint8_t b, bool c) {
    assert(i == lop_fighter.weapon && a && !b && c);
    ++lop_fighter.weapon_reads;
    return 1000;
}
static inline LOPCombatAPI lop_fixture_combat(LOPStatsAPI *stats) {
    lop_fighter = (LOPCombatFixture){.base = {0, 10, 11, 0, 12, 13, 14, 15}, .buff = {0, 3}};
    *stats = lop_fixture_stats(lop_fighter.player);
    lop_combat_fixture_link(lop_fighter.player, 0x1008, &lop_fighter.save);
    lop_combat_fixture_link(lop_fighter.data, 0xa0, &lop_fighter.save);
    lop_combat_fixture_link(lop_fighter.player, 0x8c0, lop_fixture.component);
    lop_combat_fixture_link(lop_fighter.player, 0x8d0, lop_fighter.equipment);
    lop_combat_fixture_link(lop_fighter.equipment, 0x150, &lop_fighter);
    return (LOPCombatAPI){lop_combat_fixture_data, lop_combat_fixture_level, lop_combat_fixture_cost,
        lop_combat_fixture_humanity, lop_combat_fixture_humanity_level,
        lop_combat_fixture_get,
        lop_combat_fixture_weapon, lop_combat_fixture_item, lop_combat_fixture_full,
        lop_combat_fixture_capacity};
}

#endif
