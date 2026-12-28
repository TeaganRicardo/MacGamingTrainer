#include <assert.h>
#include <stdio.h>
#include "../../native/LiesOfPWeightPolicy.h"

typedef struct {
    bool current, known;
    unsigned calls, checks, retire_at;
    int change_on_second;
    LOPWeightSnapshot snapshot;
} Witness;

static int player, foreign_player, equipment, foreign_equipment;
static int family, special_family, normal_row, heavy_row, new_load_row, foreign_row;
static Witness witness;

static bool current(void *raw) {
    Witness *w = raw;
    if (++w->checks == w->retire_at) w->current = false;
    return w->current;
}

static bool snapshot(void *actor, LOPWeightSnapshot *sample) {
    assert(actor == &player);
    ++witness.calls;
    if (witness.calls == 2) {
        switch (witness.change_on_second) {
            case 1: witness.current = false; break;
            case 2: witness.snapshot.equipment = &foreign_equipment; break;
            case 3: witness.snapshot.family = &special_family; break;
            case 4: witness.snapshot.actual_row = &new_load_row; break;
            case 5: witness.snapshot.neutral_row = &foreign_row; break;
            case 6: witness.snapshot.ordinary = false; break;
            case 7: witness.snapshot.neutral_verified = false; break;
            // Same ratio can survive proportional weight or limit changes.
            case 8: witness.snapshot.mass *= 2; witness.snapshot.effective_limit *= 2; break;
            case 9: witness.snapshot.player = &foreign_player; break;
            default: break;
        }
    }
    if (!witness.known) return false;
    *sample = witness.snapshot;
    return true;
}
static LOPWeightPolicyAPI api = {snapshot};

static LOPWeightOwner reset(void) {
    witness = (Witness){.current = true, .known = true,
        .snapshot = {.player = &player, .equipment = &equipment, .family = &family,
                     .actual_row = &heavy_row, .neutral_row = &normal_row, .mass = 80,
                     .effective_limit = 100, .ordinary = true, .neutral_verified = true}};
    return (LOPWeightOwner){&player, &equipment, {current, &witness}};
}

static const void *select_row(LOPWeightOwner owner, bool enabled, float ratio, const void *actual) {
    return lop_weight_select_row(&api, owner, LOP_WEIGHT_ORDINARY_GAMEPLAY,
                                  &player, ratio, actual, enabled);
}

int main(void) {
    LOPWeightOwner owner = reset();
    assert(select_row(owner, true, .8f, &heavy_row) == &normal_row);
    assert(witness.calls == 2);
    unsigned checks = witness.checks;
    // Disable uses a fresh native row for the current loadout, never the
    // old heavy or neutral pointer. It does not inspect hypothetical rows.
    assert(select_row(owner, false, 1.f, &new_load_row) == &new_load_row);
    assert(witness.calls == 2 && witness.checks == checks);
    assert(lop_weight_select_row(&api, owner, LOP_WEIGHT_PREVIEW, &player,
                                .8f, &heavy_row, true) == &heavy_row);
    assert(lop_weight_select_row(&api, owner, LOP_WEIGHT_UNVERIFIED, &player,
                                .8f, &heavy_row, true) == &heavy_row);
    assert(lop_weight_select_row(&api, owner, LOP_WEIGHT_ORDINARY_GAMEPLAY, &foreign_player,
                                .8f, &heavy_row, true) == &heavy_row);
    assert(witness.calls == 2);

    owner = reset(); witness.snapshot.mass = 0;
    witness.snapshot.actual_row = &normal_row;
    assert(select_row(owner, true, 0.f, &normal_row) == &normal_row); // gearless, known
    owner = reset(); witness.known = false;
    assert(select_row(owner, true, 0.f, &heavy_row) == &heavy_row); // not a zero fallback
    owner = reset(); witness.snapshot.ordinary = false;
    assert(select_row(owner, true, .8f, &heavy_row) == &heavy_row);
    owner = reset(); witness.snapshot.neutral_verified = false;
    assert(select_row(owner, true, .8f, &heavy_row) == &heavy_row);
    owner = reset(); witness.snapshot.neutral_row = NULL;
    assert(select_row(owner, true, .8f, &heavy_row) == &heavy_row);
    owner = reset(); witness.snapshot.family = NULL;
    assert(select_row(owner, true, .8f, &heavy_row) == &heavy_row);
    owner = reset(); witness.snapshot.effective_limit = 0;
    assert(select_row(owner, true, .8f, &heavy_row) == &heavy_row);
    owner = reset(); witness.snapshot.mass = NAN;
    assert(select_row(owner, true, .8f, &heavy_row) == &heavy_row);
    owner = reset(); witness.snapshot.mass = -1;
    assert(select_row(owner, true, .8f, &heavy_row) == &heavy_row);
    owner = reset();
    assert(select_row(owner, true, .7f, &heavy_row) == &heavy_row);
    assert(select_row(owner, true, NAN, &heavy_row) == &heavy_row);
    assert(select_row(owner, true, INFINITY, &heavy_row) == &heavy_row);
    assert(select_row(owner, true, -.1f, &heavy_row) == &heavy_row);
    assert(select_row(owner, true, .8f, NULL) == NULL);
    owner = reset(); owner.current.current = NULL;
    assert(select_row(owner, true, .8f, &heavy_row) == &heavy_row && witness.calls == 0);
    owner = reset();
    assert(select_row(owner, true, .8f, &heavy_row) == &normal_row);
    unsigned fence_positions = witness.checks;
    for (unsigned pos = 1; pos <= fence_positions; ++pos) {
        owner = reset(); witness.retire_at = pos;
        assert(select_row(owner, true, .8f, &heavy_row) == &heavy_row);
    }
    for (int change = 1; change <= 9; ++change) {
        owner = reset(); witness.change_on_second = change;
        assert(select_row(owner, true, .8f, &heavy_row) == &heavy_row);
        assert(witness.calls == 2); // fail closed, no retry
    }
    puts("weight event policy: ordinary selection and exact current native restoration decision passed");
    return 0;
}
