#include "CombatFixture.h"
#include <stdio.h>

// Current read-only progression and six actual totals. Removed historical
// temporary Buff setters and auto-repair tests; no fake permanent stats.
int main(void) {
    LOPCombatAPI api;
    assert(!lop_combat_bind(0,&api) && !lop_combat_bind(UINTPTR_MAX,&api));
    assert(lop_combat_bind((uintptr_t)&api,&api));
    assert((uintptr_t)api.get_attribute==(uintptr_t)&api+LOP_GET_ATTRIBUTE);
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
    puts("lies_of_p_readonly_progression_and_six_totals_ok");
    return 0;
}
