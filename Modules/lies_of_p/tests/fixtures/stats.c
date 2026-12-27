#include <stdio.h>
#include "StatsFixture.h"
#include "../../native/LiesOfPEventPolicy.h"

static int player;

static bool false_receipt(void *component, uint8_t stat, int32_t amount) {
    if (stat == 1) {
        lop_fixture.calls[0]++;
        return true;
    }
    return lop_fixture_recover(component, stat, amount);
}

static bool replace_list(void *component, uint8_t stat, int32_t amount) {
    assert(lop_fixture_recover(component, stat, amount));
    void *list = &player;
    memcpy(lop_fixture.component + 0xe0, &list, sizeof list);
    return true;
}

static bool change_capacity(void *component, uint8_t stat, int32_t amount) {
    if (stat == 1) lop_fixture.values[1].maximum += 20;
    return lop_fixture_recover(component, stat, amount);
}

static bool drain_previous(void *component, uint8_t stat, int32_t amount) {
    if (stat == 5) lop_fixture.values[0].current -= 5;
    return lop_fixture_recover(component, stat, amount);
}

static void no_result(void *component, uint8_t stat, int32_t *current, int32_t *maximum, float *ratio) {
    if (stat != 3) lop_fixture_info(component, stat, current, maximum, ratio);
}

static void test_readiness(void) {
    LOPStatsAPI api = lop_fixture_stats(&player);
    LOPStats stats;
    assert(lop_stats_read(&api, &player, &stats));
    assert(stats.valid == 15 && stats.values[2].current == 200 && stats.values[3].maximum == 150);
    assert(!lop_stats_read(&api, NULL, &stats) && !stats.valid);
    lop_fixture.dead = true;
    assert(!lop_stats_refill(&api, &player, 15, &stats) && !stats.valid);
    lop_fixture.dead = false;
    lop_fixture.values[0].current = 0;
    assert(!lop_stats_refill(&api, &player, 2, &stats) && !stats.valid);
    lop_fixture.values[0].current = 1;
    uint32_t flags[] = {0, 3u << 24, 1u << 25};
    for (unsigned i = 0; i < 3; i++) {
        memcpy(lop_fixture.component + 0x88, &flags[i], sizeof flags[i]);
        assert(!lop_stats_refill(&api, &player, 15, &stats) && !stats.valid);
    }
    api = lop_fixture_stats(&player);
    void *stranger = &stats;
    memcpy(lop_fixture.component + 0xa0, &stranger, sizeof stranger);
    assert(!lop_stats_read(&api, &player, &stats));
    api = lop_fixture_stats(&player);
    memset(lop_fixture.component + 0xe0, 0, sizeof(void *));
    assert(!lop_stats_refill(&api, &player, 1, &stats) && !stats.valid);
    assert(lop_fixture.calls[0] == 0);
}

static void test_idle_health_witness(void) {
    LOPStatsAPI api = lop_fixture_stats(&player);
    LOPStats stats;
    assert(lop_stats_read_health(&api, &player, &stats) && stats.valid == 1);
    assert(stats.values[0].current == 50 && stats.values[0].maximum == 100);
    assert(lop_fixture.reads[0] == 1 && !lop_fixture.reads[1] && !lop_fixture.reads[2] && !lop_fixture.reads[3]);
    lop_fixture.values[1].maximum = 0;
    assert(lop_stats_read_health(&api, &player, &stats) && stats.valid == 1);
    assert(lop_fixture.reads[0] == 2 && !lop_fixture.reads[1]);
    lop_fixture.values[0].current = 0;
    assert(!lop_stats_read_health(&api, &player, &stats) && !stats.valid);
    assert(lop_fixture.reads[0] == 3);
    lop_fixture.dead = true;
    assert(!lop_stats_read_health(&api, &player, &stats) && !stats.valid);
    assert(lop_fixture.reads[0] == 3);
    for (unsigned i = 0; i < 4; ++i) assert(!lop_fixture.calls[i]);
}

static void test_bounds(void) {
    LOPStatsAPI api = lop_fixture_stats(&player);
    LOPStats stats;
    assert(!lop_stats_refill(&api, &player, 0x11, &stats));
    assert(!lop_stats_refill(&api, &player, 0, &stats));
    assert(!lop_fixture.calls[0]);
    lop_fixture.values[1].current = -100;
    lop_fixture.values[2].current = 0;
    lop_fixture.values[3].maximum = 0;
    assert(lop_stats_read(&api, &player, &stats) && stats.valid == 7);
    assert(stats.values[1].current == -100);
    assert(lop_stats_refill(&api, &player, 15, &stats));
    assert(stats.valid == 7 && stats.values[1].current == 80 && stats.values[2].current == 300);
    assert(!lop_fixture.calls[3] && !lop_stats_refill(&api, &player, 8, &stats));
    assert(lop_stats_refill(&api, &player, 7, &stats));
    for (unsigned i = 0; i < 3; i++) assert(lop_fixture.calls[i] == 1);
    // The native -100 floor is independent of capacity; do not guess -max.
    lop_fixture.values[1] = (LOPStatValue){-100, 500};
    assert(lop_stats_read(&api, &player, &stats) && stats.valid == 7);
    lop_fixture.values[1].current = -101;
    assert(lop_stats_read(&api, &player, &stats) && stats.valid == 5);
    assert(!lop_stats_refill(&api, &player, 2, &stats));
    lop_fixture.values[1] = (LOPStatValue){-1, INT32_MAX};
    assert(!lop_stats_refill(&api, &player, 2, &stats));
    assert(lop_fixture.calls[1] == 1);
    api.get_stat_info = no_result;
    assert(lop_stats_read(&api, &player, &stats) && stats.valid == 3);
}

static void test_readback(void) {
    LOPStatsAPI api = lop_fixture_stats(&player);
    LOPStats stats;
    lop_fixture.refused = 4;
    assert(!lop_stats_refill(&api, &player, 5, &stats));
    assert(lop_fixture.calls[2] == 1 && !lop_fixture.calls[1] && !lop_fixture.calls[3]);
    assert(stats.values[0].current == 100 && stats.values[2].current == 200);
    api = lop_fixture_stats(&player);
    api.recover_stat = false_receipt;
    assert(!lop_stats_refill(&api, &player, 1, &stats));
    assert(lop_fixture.calls[0] == 1 && stats.values[0].current == 50);
    api.recover_stat = change_capacity;
    assert(lop_stats_refill(&api, &player, 3, &stats));
    assert(stats.values[1].current == 100);
    api.recover_stat = drain_previous;
    assert(!lop_stats_refill(&api, &player, 9, &stats) && stats.values[0].current == 95);
    api = lop_fixture_stats(&player);
    api.recover_stat = replace_list;
    assert(!lop_stats_refill(&api, &player, 15, &stats));
    assert(!stats.valid && lop_fixture.calls[0] == 1 && lop_fixture.calls[1] == 0);
}

static bool event_owner_current(void *witness) { return *(bool *)witness; }
static void test_explicit_event_policy(void) {
    LOPStatsAPI api = lop_fixture_stats(&player);
    LOPStatsOwner stats_owner;
    assert(lop_stats_owner(&api, &player, &stats_owner));
    bool live = true;
    LOPEventOwner owner = {.player = &player, .owner = stats_owner,
        .current = {event_owner_current, &live}};
    const uint32_t all = LOP_EFFECT_KEEP_HEALTH |
        LOP_EFFECT_STAMINA | LOP_EFFECT_FABLE | LOP_EFFECT_LEGION;
    // Disabled/unproven calls never modify state. Distinct invulnerability
    // is not admitted by this health-debit-only interceptor.
    assert(!lop_event_skip_consumption(&api, 0, owner, stats_owner.component, 1, 10, LOP_STAT_ADMITTED_DAMAGE));
    assert(!lop_event_skip_consumption(&api, LOP_EFFECT_INVULNERABLE, owner, stats_owner.component, 1, 10, LOP_STAT_ADMITTED_DAMAGE));
    assert(!lop_event_skip_consumption(&api, all, owner, stats_owner.component, 1, 10, LOP_STAT_ADMITTED_SPEND));
    assert(!lop_event_skip_consumption(&api, all, owner, stats_owner.component, 1, 10, LOP_STAT_UNVERIFIED_EVENT));
    assert(!lop_fixture.reads[0] && !lop_fixture.calls[0]);
    assert(lop_event_skip_consumption(&api, all, owner, stats_owner.component, 1, 1000, LOP_STAT_ADMITTED_DAMAGE));
    assert(lop_event_skip_consumption(&api, all, owner, stats_owner.component, 2, 10, LOP_STAT_ADMITTED_SPEND));
    assert(lop_event_skip_consumption(&api, all, owner, stats_owner.component, 3, 10, LOP_STAT_ADMITTED_SPEND));
    assert(lop_event_skip_consumption(&api, all, owner, stats_owner.component, 5, 10, LOP_STAT_ADMITTED_SPEND));
    assert(!lop_event_skip_consumption(&api, all, owner, stats_owner.component, 4, 10, LOP_STAT_ADMITTED_SPEND));
    assert(!lop_event_skip_consumption(&api, all, owner, stats_owner.component, 2, 0, LOP_STAT_ADMITTED_SPEND));
    assert(!lop_event_skip_consumption(&api, all, owner, &player, 2, 10, LOP_STAT_ADMITTED_SPEND));
    LOPEventOwner unproved = owner; unproved.current = (LOPOwnerFence){0};
    assert(!lop_event_skip_consumption(&api, all, unproved, stats_owner.component, 2, 10, LOP_STAT_ADMITTED_SPEND));
    live = false;
    assert(!lop_event_skip_consumption(&api, all, owner, stats_owner.component, 1, 1000, LOP_STAT_ADMITTED_DAMAGE));
    live = true;
    // Interception preserves an existing positive HP reading; it never
    // performs an automatic refill or revives a dead owner.
    assert(lop_fixture.values[0].current==50);
    for(unsigned i=0;i<4;++i) assert(!lop_fixture.calls[i]);
    lop_fixture.values[0].current=0;
    assert(!lop_event_skip_consumption(&api,all,owner,stats_owner.component,1,10,LOP_STAT_ADMITTED_DAMAGE));
    puts("lies_of_p_explicit_stat_event_policy_ok");
}

int main(void) {
    LOPStatsAPI api;
    assert(!lop_stats_bind(0, &api) && !api.is_dead);
    assert(!lop_stats_bind(UINTPTR_MAX, &api) && !api.stat_component);
    assert(lop_stats_bind((uintptr_t)&player, &api));
    assert((uintptr_t)api.get_stat_info == (uintptr_t)&player + LOP_STAT_INFO);
    test_readiness();
    test_idle_health_witness();
    test_bounds();
    test_readback();
    test_explicit_event_policy();
    puts("Lies of P vital readings, owner checks, safe recovery and readback passed");
    return 0;
}
