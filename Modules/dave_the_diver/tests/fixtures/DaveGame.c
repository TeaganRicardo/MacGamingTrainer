#include "DaveRuntime.h"
#include <assert.h>
#include <unistd.h>

static DaveFrame frame = {1, 1, 40, 90, 1, 4, 6};
static int delay_scale;
static DaveFrame readFrame(void) { return frame; }
static void refill(uint64_t diver, float oxygen) {
    assert(diver == frame.diver && oxygen == frame.capacity);
    frame.oxygen = oxygen;
}
static void reload(uint64_t diver, uint64_t weapon, int32_t ammo) {
    assert(diver == frame.diver && weapon == frame.weapon && ammo <= frame.magazine);
    frame.ammo = ammo;
}
static void scale(float speed) {
    frame.time_scale = speed;
    if (delay_scale && speed != 1) {
        delay_scale = 0;
        usleep(2400000);
    }
}

int fixtureStart(const char *path, char *diagnostic, size_t capacity) {
    DaveRuntime api = {readFrame, refill, reload, scale};
    return MGTDaveStart(path, api, diagnostic, capacity);
}

int fixtureStep(int step) {
    switch (step) {
        case 1: frame.oxygen -= 1; frame.ammo -= 1; break;
        case 2: frame.weapon++; frame.ammo = 1; break;
        case 3: frame.time_scale = 0; break;
        case 4: frame.time_scale = 1; frame.diver++; frame.oxygen = 20; break;
        case 5: delay_scale = 1; break;
        case 6: frame.oxygen = 0; break;
    }
    MGTDaveUpdate();
    return (int)frame.oxygen * 10000 + frame.ammo * 100 + (int)(frame.time_scale * 10);
}
