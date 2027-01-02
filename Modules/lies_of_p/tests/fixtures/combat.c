#include "CombatFixture.h"
#include <stdio.h>

static int32_t sum(const int32_t *values) {
    int32_t total = 0;
    for (unsigned i = 0; i < LOP_ATTRIBUTE_COUNT; ++i) total += values[i];
    return total;
}

static void test_plans(void) {
    const LOPProgression start = {.level = 18, .base = {9, 10, 11, 11, 12, 14}, .invested = {1, 1, 1, 2, 2, 1}, .added = {3}};
    LOPProgression p = start;
    assert(lop_progression_start(&start) == 10);
    // An attribute's target is its total, and the level moves with the points.
    assert(lop_plan_attribute(&p, 0, 20) && p.invested[0] == 8 && p.level == 25);
    assert(lop_plan_attribute(&p, 0, 12) && p.invested[0] == 0 && p.level == 17);
    assert(!lop_plan_attribute(&p, 0, 11)); // below class and equipment
    assert(lop_plan_attribute(&p, 0, 103) && !lop_plan_attribute(&p, 0, 104));
    assert(!lop_plan_attribute(&p, 5, INT32_MAX) && !lop_plan_attribute(&p, 5, 0));
    // Up: the lowest gets the point, in card order between equals.
    p = start;
    assert(lop_plan_level(&p, 19) && p.invested[0] == 2);
    assert(lop_plan_level(&p, 20) && p.invested[0] == 3);
    assert(lop_plan_level(&p, 22) && p.invested[0] == 4 && p.invested[1] == 2);
    // Down: the highest that has points gives one back.
    p = start;
    assert(lop_plan_level(&p, 17) && !p.invested[5] && lop_plan_level(&p, 16) && p.invested[4] == 1);
    assert(lop_plan_level(&p, 10) && !sum(p.invested) && !lop_plan_level(&p, 9) && p.level == 10);
    LOPCombatReport out;
    lop_progression_ranges(&start, &out);
    assert(out.level_range.lowest == 10 && out.level_range.highest == 10 + 600 - 67);
    assert(out.attribute_ranges[0].lowest == 12 && out.attribute_ranges[0].highest == 103 && out.attribute_ranges[5].lowest == 14);
    for (int32_t level = 10; level <= out.level_range.highest; ++level) {
        p = start;
        assert(lop_plan_level(&p, level) && p.level == level && sum(p.invested) == level - 10);
        for (unsigned i = 0; i < LOP_ATTRIBUTE_COUNT; ++i)
            assert(p.invested[i] >= 0 && p.base[i] + p.invested[i] <= LOP_ATTRIBUTE_LIMIT);
    }
    assert(!lop_plan_level(&p, out.level_range.highest + 1) && !lop_plan_level(&p, INT32_MAX));
}

static bool alive(void *player) { return !lop_fixture_dead(player); }

static void test_progression_writes(void) {
    LOPStatsAPI stats;
    LOPStatsOwner owner;
    LOPCombatAPI api = lop_fixture_combat(&stats);
    void *player = lop_fighter.player;
    const LOPOwnerFence fence = {alive, player};
    LOPProgression now, next, after;
    bool attempted = true;
    assert(lop_stats_owner(&stats, player, &owner) && lop_progression_read(&api, player, owner, 18, &now));
    assert(now.base[0] == 9 && now.invested[3] == 2 && now.added[0] == 3);
    assert(lop_set_progression_checked(&api, player, lop_fighter.data, owner, &now, &now, fence, &attempted) && !attempted);
    // Every changed layer is stored before the one recalculation.
    next = now;
    assert(lop_plan_level(&next, 30));
    assert(lop_set_progression_checked(&api, player, lop_fighter.data, owner, &now, &next, fence, &attempted) && attempted);
    assert(api.level(lop_fighter.data) == 30 && lop_fighter.recalculations == 1 && lop_fighter.attribute_writes > 1);
    assert(lop_progression_read(&api, player, owner, 30, &after) && !memcmp(&after, &next, sizeof after));
    // A character lost during the recalculation leaves the edit unconfirmed.
    now = next;
    assert(lop_plan_attribute(&next, 2, 50));
    lop_fighter.lose_owner = true;
    assert(!lop_set_progression_checked(&api, player, lop_fighter.data, owner, &now, &next, fence, &attempted) && attempted);

    // Nothing is editable while the game would not save it or a layer is out of range.
    api = lop_fixture_combat(&stats);
    lop_fighter.instance[0x1d9] = 7;
    assert(!lop_progression_read(&api, player, owner, 18, &now));
    lop_fighter.instance[0x1d9] = 6;
    assert(!lop_progression_read(&api, player, owner, 8, &now)); // fewer levels than points
    const struct { unsigned layer; int32_t value; } bad[] = {{0, 0}, {0, 101}, {1, -1}, {1, 92}, {2, 101}, {3, -101}};
    for (unsigned i = 0; i < sizeof bad / sizeof bad[0]; ++i) {
        api = lop_fixture_combat(&stats);
        lop_fighter.layers[1][bad[i].layer] = bad[i].value;
        assert(!lop_progression_read(&api, player, owner, 200, &now));
    }
    // Extreme negative equipment + buff layers that drive the total non-positive must be rejected.
    api = lop_fixture_combat(&stats);
    lop_fighter.layers[1][2] = -50;
    lop_fighter.layers[1][3] = -60;
    assert(!lop_progression_read(&api, player, owner, 18, &now));
}

// Progression, its coupled edits and the six actual totals.
int main(void) {
    LOPCombatAPI api;
    assert(!lop_combat_bind(0,&api) && !lop_combat_bind(UINTPTR_MAX,&api));
    assert(lop_combat_bind((uintptr_t)&api,&api));
    assert((uintptr_t)api.get_attribute==(uintptr_t)&api+LOP_GET_ATTRIBUTE);
    assert((uintptr_t)api.set_attribute==(uintptr_t)&api+LOP_SET_ATTRIBUTE);
    test_plans();
    test_progression_writes();
    LOPStatsAPI stats;
    api=lop_fixture_combat(&stats);
    LOPStatsOwner owner;
    assert(lop_stats_owner(&stats,lop_fighter.player,&owner));
    LOPCombatReport out={0};
    assert(lop_combat_attributes(&api,lop_fighter.player,owner,&out));
    assert(out.attributes[0]==13 && out.attributes[2]==12 && out.attributes[5]==15);
    assert(api.level(lop_fighter.data)==18 && api.humanity(lop_fighter.data)==80);
    assert(lop_live_game_data(&api,lop_fighter.player)==lop_fighter.data);
    lop_combat_fixture_link(lop_fighter.data,0xa0,&lop_fighter.alternate_save);
    assert(!lop_live_game_data(&api,lop_fighter.player));
    puts("lies_of_p_progression_edits_and_six_totals_ok");
    return 0;
}
