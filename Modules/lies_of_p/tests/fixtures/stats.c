#include <stdio.h>
#include "StatsFixture.h"
#include "../../native/LiesOfPEventPolicy.h"

static int player;

static void no_result(void *component, uint8_t stat, int32_t *current, int32_t *maximum, float *ratio) {
    if (stat != 3) lop_fixture_info(component, stat, current, maximum, ratio);
}

static bool read_stats(const LOPStatsAPI *api, void *stats_player, LOPStats *stats) {
    LOPStatsOwner owner;
    return lop_stats_owner(api, stats_player, &owner) && lop_stats_sample(api, owner, stats);
}

static void test_readiness(void) {
    LOPStatsAPI api = lop_fixture_stats(&player);
    LOPStats stats;
    assert(read_stats(&api, &player, &stats));
    assert(stats.valid == 15 && stats.values[2].current == 200 && stats.values[3].maximum == 150);
    assert(!read_stats(&api, NULL, &stats));
    lop_fixture.dead = true;
    assert(!read_stats(&api, &player, &stats));
    lop_fixture.dead = false;
    lop_fixture.values[0].current = 0;
    assert(!read_stats(&api, &player, &stats));
    lop_fixture.values[0].current = 1;
    uint32_t flags[] = {0, 3u << 24, 1u << 25};
    for (unsigned i = 0; i < 3; i++) {
        memcpy(lop_fixture.component + 0x88, &flags[i], sizeof flags[i]);
        assert(!read_stats(&api, &player, &stats));
    }
    api = lop_fixture_stats(&player);
    void *stranger = &stats;
    memcpy(lop_fixture.component + 0xa0, &stranger, sizeof stranger);
    assert(!read_stats(&api, &player, &stats));
    api = lop_fixture_stats(&player);
    memset(lop_fixture.component + 0xe0, 0, sizeof(void *));
    assert(!read_stats(&api, &player, &stats));
}

static void test_bounds(void) {
    LOPStatsAPI api = lop_fixture_stats(&player);
    LOPStats stats;
    lop_fixture.values[1].current = -100;
    lop_fixture.values[2].current = 0;
    lop_fixture.values[3].maximum = 0;
    assert(read_stats(&api, &player, &stats) && stats.valid == 7);
    assert(stats.values[1].current == -100 && stats.values[2].current == 0);
    // Native -100 floor is independent of capacity; do not guess -max.
    lop_fixture.values[1] = (LOPStatValue){-100, 500};
    assert(read_stats(&api, &player, &stats) && stats.valid == 7);
    lop_fixture.values[1].current = -101;
    assert(read_stats(&api, &player, &stats) && stats.valid == 5);
    lop_fixture.values[1] = (LOPStatValue){-1, INT32_MAX};
    assert(read_stats(&api, &player, &stats) && stats.valid == 7);
    api.get_stat_info = no_result;
    assert(read_stats(&api, &player, &stats) && stats.valid == 3);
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
    assert(!lop_fixture.reads[0]);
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
    lop_fixture.values[0].current=0;
    assert(!lop_event_skip_consumption(&api,all,owner,stats_owner.component,1,10,LOP_STAT_ADMITTED_DAMAGE));
    puts("lies_of_p_explicit_stat_event_policy_ok");
}

static bool owner_replaced_after_write(void *context) {
    (void)context;
    return !lop_fixture.recoveries[0] && !lop_fixture.debits[0];
}
static bool ignored_recovery(void *component, uint8_t stat, int32_t amount) {
    (void)component;(void)stat;(void)amount;
    return true;
}

static void test_absolute_gauges(void) {
    LOPStatsAPI api = lop_fixture_stats(&player);
    LOPStatsOwner owner;
    assert(lop_stats_owner(&api, &player, &owner));
    const LOPOwnerFence open = {0};
    bool attempted = true;
    // Start in debt: the credit must cover the debt, not only the target.
    lop_fixture.values[1].current = -40;
    for (unsigned i = 0; i < LOP_STAT_COUNT; ++i) {
        const int32_t maximum = lop_fixture.values[i].maximum, lowest = i == 0 ? 1 : 0;
        const int32_t targets[] = {maximum, maximum - 1, lowest, maximum};
        for (unsigned t = 0; t < sizeof targets / sizeof targets[0]; ++t) {
            assert(lop_set_gauge_checked(&api, owner, i, targets[t], open, &attempted) && attempted);
            assert(lop_fixture.values[i].current == targets[t] && lop_fixture.values[i].maximum == maximum);
        }
        assert(lop_fixture.recoveries[i] == 2 && lop_fixture.debits[i] == 2);
        assert(lop_set_gauge_checked(&api, owner, i, maximum, open, &attempted) && !attempted);
        assert(!lop_set_gauge_checked(&api, owner, i, maximum + 1, open, &attempted) && !attempted);
        assert(!lop_set_gauge_checked(&api, owner, i, lowest - 1, open, &attempted) && !attempted);
        assert(lop_fixture.recoveries[i] == 2 && lop_fixture.debits[i] == 2);
    }
    assert(!lop_set_gauge_checked(&api, owner, LOP_STAT_COUNT, 1, open, &attempted) && !attempted);
    // Nobody at zero health is revived.
    lop_fixture.values[0].current = 0;
    assert(!lop_set_gauge_checked(&api, owner, 0, 50, open, &attempted) && !attempted && !lop_fixture.values[0].current);
    // A replaced owner or a write without its exact reading stays unconfirmed.
    api = lop_fixture_stats(&player);
    assert(!lop_set_gauge_checked(&api, owner, 0, 60, (LOPOwnerFence){owner_replaced_after_write, NULL}, &attempted) && attempted);
    api = lop_fixture_stats(&player);
    api.recover_stat = ignored_recovery;
    assert(!lop_set_gauge_checked(&api, owner, 0, 60, open, &attempted) && attempted);
}

static bool owner_replaced_after_add(void *context) {
    return lop_fixture.quiet_adds + lop_fixture.heard_adds < *(unsigned *)context;
}

static void test_maximums(void) {
    const LOPOwnerFence open = {0};
    LOPStatsOwner owner;
    LOPStatsAPI api;
    bool attempted = true;
#define MAXIMUM(i, value) lop_set_maximum_checked(&api, owner, i, value, open, &attempted)
    for (unsigned i = 0; i < LOP_STAT_COUNT; ++i) {
        api = lop_fixture_stats(&player);
        assert(lop_stats_owner(&api, &player, &owner));
        const LOPStatValue before = lop_fixture.values[i];
        // At 100% the difference is exact, heard once, and a raise keeps the current value.
        assert(MAXIMUM(i, 999999) == LOP_MAX_EXACT && attempted);
        assert(lop_fixture.values[i].maximum == 999999 && lop_fixture.values[i].current == before.current);
        assert(lop_fixture.heard_adds == 1 && lop_fixture.heard.amount == 999999 - before.maximum && !lop_fixture.debits[i]);
        // A smaller maximum takes the current value down with it.
        assert(MAXIMUM(i, before.current - 5) == LOP_MAX_EXACT && lop_fixture.values[i].current == before.current - 5);
        assert(lop_fixture.values[i].maximum == before.current - 5 && lop_fixture.debits[i] == 1 && !lop_fixture.recoveries[i]);
        assert(MAXIMUM(i, 1) == LOP_MAX_EXACT && lop_fixture.values[i].current == 1 && lop_fixture.values[i].maximum == 1);
        const unsigned heard = lop_fixture.heard_adds;
        assert(MAXIMUM(i, 1) == LOP_MAX_EXACT && !attempted && lop_fixture.heard_adds == heard);
        assert(MAXIMUM(i, 0) == LOP_MAX_NOT_READY && !attempted && lop_fixture.heard_adds == heard);
    }
    // Independently enumerate the fixture's native integer readings. Skipped
    // targets must leave both the underlying contribution and current gauge
    // unchanged, with no native consume or notified write.
    const int32_t multipliers[] = {15000, 2000, 12345, 9999};
    for (unsigned m = 0; m < 4; ++m) for (int32_t target = 1; target < 400; target += 7) for (unsigned i = 0; i < LOP_STAT_COUNT; ++i) {
        api = lop_fixture_stats(&player);
        lop_fixture.multiplier = multipliers[m];
        lop_fixture.values[i].current = 1;
        const int32_t from = lop_fixture.values[i].maximum;
        bool possible = false;
        for (int32_t candidate = 1; candidate <= 2000; ++candidate) {
            lop_fixture.values[i].maximum = candidate;
            if (lop_fixture_maximum(i) == target) { possible = true; break; }
        }
        lop_fixture.values[i].maximum = from;
        const LOPMaximumResult result = MAXIMUM(i, target);
        if (possible) {
            assert(result == LOP_MAX_EXACT && lop_fixture_maximum(i) == target);
            assert(lop_fixture.heard_adds == (lop_fixture.values[i].maximum != from));
        } else {
            assert(result == LOP_MAX_UNREPRESENTABLE && !attempted && lop_fixture.values[i].maximum == from);
            assert(!lop_fixture.heard_adds && !lop_fixture.debits[i]);
        }
        assert(lop_fixture.values[i].current == 1 && lop_fixture.quiet_adds < 80);
    }
    // 1 is skipped at 250%: leave the underlying contribution and HP intact.
    api = lop_fixture_stats(&player);
    lop_fixture.multiplier = 25000;
    const LOPStatValue original = lop_fixture.values[0];
    assert(MAXIMUM(0, 1) == LOP_MAX_UNREPRESENTABLE && !attempted);
    assert(lop_fixture.values[0].maximum == original.maximum && lop_fixture.values[0].current == original.current &&
           !lop_fixture.heard_adds && !lop_fixture.debits[0]);
    const unsigned restore = lop_fixture.quiet_adds;
    // The nearest representable target can still be accepted normally.
    assert(MAXIMUM(0, 2) == LOP_MAX_EXACT && lop_fixture_maximum(0) == 2 && lop_fixture.values[0].current == 2);
    // Losing ownership even on the final rollback cannot prove a refusal.
    api = lop_fixture_stats(&player);
    lop_fixture.multiplier = 25000;
    assert(lop_set_maximum_checked(&api, owner, 0, 1, (LOPOwnerFence){owner_replaced_after_add, (void *)&restore},
                                   &attempted) == LOP_MAX_UNKNOWN && attempted);
    assert(lop_fixture.quiet_adds == restore && !lop_fixture.heard_adds && !lop_fixture.debits[0]);
    // A target out of reach keeps the original contribution.
    api = lop_fixture_stats(&player);
    lop_fixture.multiplier = 1;
    lop_fixture.values[0] = (LOPStatValue){1, 50000};
    assert(MAXIMUM(0, 500000) == LOP_MAX_UNREPRESENTABLE && !attempted && lop_fixture.values[0].maximum == 50000 && !lop_fixture.heard_adds);
#undef MAXIMUM
    // Losing the owner at any addition leaves the result unconfirmed.
    for (unsigned lost = 1; lost <= 3; ++lost) {
        api = lop_fixture_stats(&player);
        assert(lop_set_maximum_checked(&api, owner, 0, 40, (LOPOwnerFence){owner_replaced_after_add, &lost}, &attempted) == LOP_MAX_UNKNOWN);
        assert(attempted && lop_fixture.quiet_adds + lop_fixture.heard_adds == lost);
    }
}

int main(void) {
    LOPStatsAPI api;
    assert(!lop_stats_bind(0, &api) && !api.is_dead);
    assert(!lop_stats_bind(UINTPTR_MAX, &api) && !api.stat_component);
    assert(lop_stats_bind((uintptr_t)&player, &api));
    assert((uintptr_t)api.get_stat_info == (uintptr_t)&player + LOP_STAT_INFO);
    assert((uintptr_t)api.recover_stat == (uintptr_t)&player + LOP_RECOVERY_STAT);
    assert((uintptr_t)api.consume_stat == (uintptr_t)&player + LOP_CONSUME_RVA);
    assert((uintptr_t)api.add_stat == (uintptr_t)&player + LOP_ADD_STAT);
    test_readiness();
    test_bounds();
    test_absolute_gauges();
    test_maximums();
    test_explicit_event_policy();
    puts("Lies of P vital readings, owner checks, gauge and maximum edits, readback and debit prevention passed");
    return 0;
}
