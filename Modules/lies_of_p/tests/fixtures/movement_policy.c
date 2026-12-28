#include <assert.h>
#include <float.h>
#include <limits.h>
#include <math.h>
#include <stdio.h>
#include "../../native/LiesOfPMovementPolicy.h"

typedef struct {
    bool live;
    unsigned checks;
    unsigned retire_at;
} Fence;

static bool current(void *context) {
    Fence *fence = context;
    ++fence->checks;
    if (fence->retire_at && fence->checks >= fence->retire_at) fence->live = false;
    return fence->live;
}

int main(void) {
    int player = 0, enemy = 0, movement = 0, foreign_movement = 0, manager = 0;
    Fence fence = {.live = true};
    LOPMovementPolicyOwner owner = {&player, &movement, {current, &fence}};
    #define WALK(raw, min, max, factor) lop_movement_ratio(owner, &player, &movement, LOP_MOVEMENT_WALK_RUN, 65, false, raw, min, max, factor)
    assert(WALK(1000, 500, 2500, 1.5) == 1500);
    assert(WALK(1200, 800, 2500, 2.0) == 2400);
    assert(WALK(1000, 800, 2100, 3.0) == 2100);
    assert(WALK(1000, 800, 2100, 0.25) == 800);
    assert(WALK(200, 800, 2500, 2.0) == 1600); // apply against game-clamped baseline
    assert(WALK(2000, 500, 1000, 0.5) == 500);
    assert(WALK(1001, 500, 2000, 1.5) == 1502);
    // At 1050, e.g. 130% is an integer while 129% lands on .5.
    for(int percent=25;percent<=300;percent++) {
        float wire=(float)percent/100.f;
        assert(WALK(1050, 1, 4000, wire)==(1050*percent+50)/100);
    }
    assert(WALK(INT32_MAX, 1, INT32_MAX, 3.0) == INT32_MAX);
    assert(WALK(400, 800, 2100, 1.0) == 400); // original untouched when neutral
    assert(WALK(1000, 0, 2500, 2.0) == 1000);
    assert(WALK(1000, 2000, 1000, 2.0) == 1000);
    assert(WALK(-100, 800, 2500, 2.0) == -100);
    assert(WALK(1000, 800, 2500, 3.01) == 1000);
    assert(WALK(1000, 800, 2500, 0.24) == 1000);
    assert(WALK(1000, 800, 2500, INFINITY) == 1000);
    assert(WALK(1000, 800, 2500, NAN) == 1000);
    assert(lop_movement_ratio(owner, &player, &movement, LOP_MOVEMENT_SPRINT, 74, false, 1300, 900, 2200, 2.0) == 2200);
    assert(lop_movement_ratio(owner, &player, &movement, LOP_MOVEMENT_SPRINT, 65, false, 1300, 900, 2200, 2.0) == 1300);
    assert(lop_movement_ratio(owner, &player, &movement, LOP_MOVEMENT_WALK_RUN, 87, false, 1000, 500, 3000, 2.0) == 1000);
    assert(lop_movement_ratio(owner, &player, &movement, LOP_MOVEMENT_WALK_RUN, 99, false, 10000, 500, 30000, 2.0) == 10000);
    assert(lop_movement_ratio(owner, &player, &movement, LOP_MOVEMENT_UNVERIFIED, 65, false, 1000, 500, 3000, 2.0) == 1000);
    assert(lop_movement_ratio(owner, &player, &movement, LOP_MOVEMENT_WALK_RUN, 65, true, 1000, 500, 3000, 2.0) == 1000);
    assert(lop_movement_ratio(owner, &enemy, &movement, LOP_MOVEMENT_WALK_RUN, 65, false, 1000, 500, 3000, 2.0) == 1000);
    assert(lop_movement_ratio(owner, &player, &foreign_movement, LOP_MOVEMENT_WALK_RUN, 65, false, 1000, 500, 3000, 2.0) == 1000);
    LOPMovementPolicyOwner absent = {&player, &movement, {0}};
    assert(lop_movement_ratio(absent, &player, &movement, LOP_MOVEMENT_WALK_RUN, 65, false, 1000, 500, 3000, 2.0) == 1000);
    fence = (Fence){.live=false};
    assert(WALK(1000, 500, 3000, 2.0) == 1000);
    fence = (Fence){.live=true,.retire_at=2};
    assert(WALK(1000, 500, 3000, 2.0) == 1000 && fence.checks == 2 && !fence.live);
    fence = (Fence){.live=true}; // new exact owner must be independently admitted by caller
    assert(WALK(1000, 500, 3000, 2.0) == 2000);

    owner.object = &manager;
    uint64_t perfect = UINT64_C(0x12345678), other = UINT64_C(0x12345679);
    #define GUARD(event, key, base, factor) lop_perfect_guard_duration(owner, &player, &manager, event, key, perfect, base, factor)
    assert(fabsf(GUARD(LOP_GUARD_NEW_PERFECT_WINDOW, perfect, 0.1f, 3.0) - 0.3f) < 1e-6f);
    assert(fabsf(GUARD(LOP_GUARD_NEW_PERFECT_WINDOW, perfect, 0.2f, 0.5) - 0.1f) < 1e-6f);
    assert(GUARD(LOP_GUARD_NEW_PERFECT_WINDOW, perfect, 0.1f, 1.0) == 0.1f);
    assert(GUARD(LOP_GUARD_EXISTING_WINDOW, perfect, 0.1f, 3.0) == 0.1f);
    assert(GUARD(LOP_GUARD_ORDINARY, perfect, 0.1f, 3.0) == 0.1f);
    assert(GUARD(LOP_GUARD_UNVERIFIED, perfect, 0.1f, 3.0) == 0.1f);
    assert(GUARD(LOP_GUARD_NEW_PERFECT_WINDOW, other, 0.1f, 3.0) == 0.1f);
    assert(GUARD(LOP_GUARD_NEW_PERFECT_WINDOW, perfect, 0.1f, 3.01) == 0.1f);
    assert(GUARD(LOP_GUARD_NEW_PERFECT_WINDOW, perfect, 0.1f, NAN) == 0.1f);
    assert(GUARD(LOP_GUARD_NEW_PERFECT_WINDOW, perfect, 0, 2.0) == 0);
    assert(GUARD(LOP_GUARD_NEW_PERFECT_WINDOW, perfect, -1.0f, 2.0) == -1.0f);
    assert(GUARD(LOP_GUARD_NEW_PERFECT_WINDOW, perfect, FLT_MAX, 3.0) == FLT_MAX);
    assert(isnan(GUARD(LOP_GUARD_NEW_PERFECT_WINDOW, perfect, NAN, 2.0)));
    assert(lop_perfect_guard_duration(owner, &enemy, &manager, LOP_GUARD_NEW_PERFECT_WINDOW, perfect, perfect, 0.1f, 3.0) == 0.1f);
    assert(lop_perfect_guard_duration(owner, &player, &foreign_movement, LOP_GUARD_NEW_PERFECT_WINDOW, perfect, perfect, 0.1f, 3.0) == 0.1f);
    assert(lop_perfect_guard_duration(owner, &player, &manager, LOP_GUARD_NEW_PERFECT_WINDOW, 0, 0, 0.1f, 3.0) == 0.1f);
    fence = (Fence){.live=true,.retire_at=2};
    assert(GUARD(LOP_GUARD_NEW_PERFECT_WINDOW, perfect, 0.1f, 3.0) == 0.1f && fence.checks == 2 && !fence.live);
    puts("lies_of_p_movement_and_perfect_guard_policy_ok");
    return 0;
}
