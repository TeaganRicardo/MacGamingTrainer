#include "DaveRuntime.h"
#include <assert.h>
#include <unistd.h>

static DaveFrame frame = {
    .diver = 1, .weapon = 1, .base_rounds = 6, .metrics = (1u << METRIC_COUNT) - 1,
    .value = {[AIR] = 40, [CAPACITY] = 90, [SPEED] = 1, [ROUNDS] = 4, [MAGAZINE] = 6,
              [SWIM] = 1, [HIT_GRACE] = 2, [BREATH_TIME] = 1}
};
static int delay_scale;
static DaveFrame readFrame(void) { return frame; }
static int switches;
static bool protect(uint64_t diver, uint8_t bit, bool enabled) {
    assert(diver == frame.diver && ((frame.protected & bit) != 0) != enabled);
    frame.protected ^= bit;
    ++switches;
    return true;
}
static bool edit(uint64_t diver, uint64_t weapon, DaveMetric key, float value) {
    assert(diver == frame.diver && key != SPEED && key < METRIC_COUNT);
    if (key == ROUNDS || key == MAGAZINE) assert(weapon == frame.weapon);
    frame.value[key] = value;
    return true;
}
static bool scale(float speed) {
    frame.value[SPEED] = speed;
    if (delay_scale && speed != 1) {
        delay_scale = 0;
        usleep(2400000);
    }
    return true;
}

int fixtureStart(const char *path, char *diagnostic, size_t capacity) {
    DaveRuntime api = {readFrame, protect, edit, scale};
    return MGTDaveStart(path, api, diagnostic, capacity);
}

int fixtureStep(int step) {
    switch (step) {
        case 1:
            if (!(frame.protected & DAVE_OXYGEN)) frame.value[AIR] -= 1;
            if (frame.value[ROUNDS] > 0) frame.value[ROUNDS] -= 1;
            break;
        case 2: frame.weapon++; frame.value[ROUNDS] = 1; break;
        case 3: frame.value[SPEED] = 0; break;
        case 4: frame.value[SPEED] = 1; frame.diver++; frame.protected = 0; frame.value[AIR] = 20; break;
        case 5: delay_scale = 1; break;
        case 6: frame.value[AIR] = 0; break;
        case 7: return switches;
        case 8: return frame.protected;
        case 9: frame.protected = DAVE_OXYGEN | DAVE_DAMAGE; break;
        case 10: frame.protected = 0; break;
        case 11: frame.value[DRONES]--; frame.value[TRAPS]--; break;
        case 12: return (int)(frame.value[DRONES] * 100 + frame.value[TRAPS]);
    }
    MGTDaveUpdate();
    return (int)frame.value[AIR] * 10000 + frame.value[ROUNDS] * 100 + (int)(frame.value[SPEED] * 10);
}
