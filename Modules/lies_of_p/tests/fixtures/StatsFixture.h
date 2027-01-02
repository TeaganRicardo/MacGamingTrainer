#ifndef MGT_LOP_STATS_FIXTURE_H
#define MGT_LOP_STATS_FIXTURE_H

#include <assert.h>
#include "../../native/LiesOfPStats.h"

// Game-thread stub with the verified component fields. Pass any distinct
// object as "player" so a caller can exercise its actual scene identity logic.
typedef struct {
    void *player, *player_class;
    bool dead;
    LOPStatValue values[4]; // a maximum is the sum of its layers before the multiplier
    int32_t multiplier, sharpness; // MaxMultiplier, and second stat 83
    unsigned reads[4], recoveries[4], debits[4];
    unsigned quiet_adds, heard_adds;
    struct { uint32_t stat; int32_t amount; } heard; // the last change the game's listeners got
    unsigned char component[0xe8];
} LOPStatsFixture;

static LOPStatsFixture lop_fixture;

static inline void *lop_fixture_class(void) {
    return lop_fixture.player_class;
}

static inline bool lop_fixture_dead(void *player) {
    return player != lop_fixture.player || lop_fixture.dead;
}

static inline void *lop_fixture_component(void *player) {
    return player == lop_fixture.player ? lop_fixture.component : NULL;
}

static inline unsigned lop_fixture_index(void *component, uint8_t stat) {
    assert(component == lop_fixture.component);
    // Independent from the binding table; 4 would be attack speed.
    switch (stat) {
        case 1: return 0;
        case 2: return 1;
        case 3: return 2;
        case 5: return 3;
        default: assert(false); return 0;
    }
}

static inline int32_t lop_fixture_maximum(unsigned index) {
    const int32_t sum = lop_fixture.values[index].maximum;
    return lop_fixture.multiplier == 10000 ? sum : (int32_t)((float)((int64_t)sum * lop_fixture.multiplier) * 1e-4f);
}
static inline void lop_fixture_info(void *component, uint8_t stat, int32_t *current, int32_t *maximum, float *ratio) {
    unsigned index = lop_fixture_index(component, stat);
    lop_fixture.reads[index]++;
    const LOPStatValue value = {lop_fixture.values[index].current, lop_fixture_maximum(index)};
    *current = value.current;
    *maximum = value.maximum;
    *ratio = value.maximum > 0 ? (float)value.current / value.maximum : -1;
}

// CalculateStat's pinned rule: add the signed delta, keep stamina debt down to
// -100, empty any other gauge at zero and stop at the current maximum.
static inline bool lop_fixture_calculate(unsigned index, int64_t delta) {
    LOPStatValue *value = &lop_fixture.values[index];
    int64_t sum = value->current + delta;
    if (sum <= 0) sum = index == 1 ? (sum < -100 ? -100 : sum) : 0;
    const int32_t maximum = lop_fixture_maximum(index);
    value->current = (int32_t)(sum > maximum ? maximum : sum);
    return true;
}
static inline bool lop_fixture_recover(void *component, uint8_t stat, int32_t amount) {
    unsigned index = lop_fixture_index(component, stat);
    assert(amount > 0);
    lop_fixture.recoveries[index]++;
    return lop_fixture_calculate(index, amount);
}
static inline bool lop_fixture_consume(void *component, uint32_t stat, int32_t amount, bool exceptional) {
    unsigned index = lop_fixture_index(component, (uint8_t)stat);
    assert(amount > 0 && !exceptional);
    lop_fixture.debits[index]++;
    return lop_fixture_calculate(index, -(int64_t)amount);
}

// AddStat leaves the current value alone, even above the new maximum.
static inline void lop_fixture_add(void *component, uint32_t layer, uint32_t stat, int32_t amount, bool restore, bool notify) {
    assert(component == lop_fixture.component && layer == 1 && !restore);
    switch (stat) {
        case 71: lop_fixture.values[0].maximum += amount; break;
        case 72: lop_fixture.values[1].maximum += amount; break;
        case 73: lop_fixture.values[2].maximum += amount; break;
        case 75: lop_fixture.values[3].maximum += amount; break;
        case 83: lop_fixture.sharpness += amount; break;
        default: assert(false);
    }
    if (!notify) { lop_fixture.quiet_adds++; return; }
    lop_fixture.heard_adds++;
    lop_fixture.heard.stat = stat;
    lop_fixture.heard.amount = amount;
}

static inline LOPStatsAPI lop_fixture_stats(void *player) {
    lop_fixture = (LOPStatsFixture){
        .player = player,
        .player_class = &lop_fixture,
        .values = {{50, 100}, {30, 80}, {200, 300}, {20, 150}},
        .multiplier = 10000, .sharpness = 10000
    };
    uint32_t flags = 1u << 24;
    void *list = lop_fixture.values;
    memcpy(lop_fixture.component + 0x88, &flags, sizeof flags);
    memcpy(lop_fixture.component + 0xa0, &player, sizeof player);
    memcpy(lop_fixture.component + 0xe0, &list, sizeof list);
    return (LOPStatsAPI){lop_fixture_class, lop_fixture_dead, lop_fixture_component,
                         lop_fixture_info, lop_fixture_recover, lop_fixture_consume, lop_fixture_add};
}

#endif
