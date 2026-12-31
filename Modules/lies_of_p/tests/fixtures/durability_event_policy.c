#include <assert.h>
#include <stdio.h>
#include "../../native/LiesOfPDurabilityPolicy.h"

typedef struct { int32_t point; bool available; } Item;
typedef struct { void *owner; Item *item; } Weapon;
typedef struct { Weapon *selected; } Player;
typedef struct {
    bool alive;
    unsigned checks, retire_at;
    unsigned read_calls, normal_calls, abnormal_calls;
    bool retire_on_read, no_point_on_read;
    unsigned replace_on_read;
    Item *seen_item;
    int32_t seen_cost;
    bool seen_break;
    bool *seen_output;
    void *seen_weapon;
} Witness;

static Item selected_item, other_item;
static Weapon selected_weapon, other_weapon;
static Player player, other_player;
static Witness witness;
static bool output;

static bool current(void *context) {
    Witness *w = context;
    ++w->checks;
    if (w->retire_at && w->checks >= w->retire_at) w->alive = false;
    return w->alive;
}
static void *get_selected(void *raw) { return ((Player *)raw)->selected; }
static void *get_item(void *raw) { return ((Weapon *)raw)->item; }
static void *get_owner(void *raw) { return ((Weapon *)raw)->owner; }
static bool read_point(void *raw, int32_t *point) {
    Item *item = raw;
    ++witness.read_calls;
    if (witness.retire_on_read) witness.alive = false;
    if (!item->available) return false;
    if (witness.replace_on_read == 1) player.selected = &other_weapon;
    if (witness.replace_on_read == 2) selected_weapon.owner = &other_player;
    if (witness.replace_on_read == 3) selected_weapon.item = &other_item;
    if (!witness.no_point_on_read) *point = item->point;
    return true;
}
static LOPDurabilityPolicyAPI api = {get_selected, get_item, get_owner, read_point};

static void spend(Item *item, int32_t cost) {
    if (cost > 0) item->point = cost < item->point ? item->point - cost : 0;
}
static void normal_original(void *raw, int32_t cost, bool can_break, bool *consumed, void *weapon) {
    Item *item = raw;
    ++witness.normal_calls;
    witness.seen_item = item;
    witness.seen_cost = cost;
    witness.seen_break = can_break;
    witness.seen_output = consumed;
    witness.seen_weapon = weapon;
    spend(item, cost);
    if (consumed) *consumed = item->point > 0; // native output represents actual remaining > 0
}
static void abnormal_original(void *raw, int32_t cost) {
    ++witness.abnormal_calls;
    witness.seen_item = raw;
    witness.seen_cost = cost;
    spend(raw, cost);
}

static LOPDurabilityOwner reset(void) {
    selected_item = (Item){.point=10, .available=true};
    other_item = (Item){.point=10, .available=true};
    selected_weapon = (Weapon){.owner=&player, .item=&selected_item};
    other_weapon = (Weapon){.owner=&other_player, .item=&other_item};
    player = (Player){.selected=&selected_weapon};
    other_player = (Player){.selected=&other_weapon};
    witness = (Witness){.alive=true};
    output = false;
    return (LOPDurabilityOwner){&player, &selected_weapon, &selected_item, {current, &witness}};
}

static void normal(LOPDurabilityOwner owner, bool enabled, LOPDurabilityAdmission event,
                   Item *item, int32_t cost, bool can_break, bool *out, Weapon *weapon) {
    normal_original(item, lop_durability_normal_cost(&api, enabled, owner, event, item, cost, out, weapon),
                    can_break, out, weapon);
    assert(witness.normal_calls == 1 && witness.abnormal_calls == 0);
    assert(witness.seen_item == item && witness.seen_break == can_break &&
           witness.seen_output == out && witness.seen_weapon == weapon);
}
static void ab(LOPDurabilityOwner owner, bool enabled, LOPDurabilityAdmission event, Item *item, int32_t cost) {
    abnormal_original(item, lop_durability_abnormal_cost(&api, enabled, owner, event, item, cost));
    assert(witness.abnormal_calls == 1 && witness.normal_calls == 0 && witness.seen_item == item);
}

int main(void) {
    LOPDurabilityOwner owner = reset();
    normal(owner, true, LOP_DURABILITY_MELEE_ATTACKER, &selected_item, 3, true, &output, &selected_weapon);
    assert(witness.seen_cost == 0 && selected_item.point == 10 && output && witness.read_calls == 1);

    owner = reset();
    normal(owner, true, LOP_DURABILITY_MELEE_VICTIM, &selected_item, 3, true, &output, NULL);
    assert(witness.seen_cost == 0 && selected_item.point == 10 && output);

    owner = reset();
    normal(owner, true, LOP_DURABILITY_PROJECTILE, &selected_item, 3, false, &output, NULL);
    assert(witness.seen_cost == 0 && selected_item.point == 10 && output);

    owner = reset();
    ab(owner, true, LOP_DURABILITY_ABNORMAL, &selected_item, 3);
    assert(witness.seen_cost == 0 && selected_item.point == 10);

    // Disabled/unknown origin preserves exact cost and native output.
    owner = reset();
    normal(owner, false, LOP_DURABILITY_MELEE_ATTACKER, &selected_item, 10, true, &output, &selected_weapon);
    assert(witness.seen_cost == 10 && selected_item.point == 0 && !output && !witness.checks);

    owner = reset();
    normal(owner, true, LOP_DURABILITY_UNVERIFIED, &selected_item, 3, false, &output, NULL);
    assert(witness.seen_cost == 3 && selected_item.point == 7 && output && !witness.read_calls);

    owner = reset();
    normal(owner, true, LOP_DURABILITY_ABNORMAL, &selected_item, 3, true, &output, NULL);
    assert(witness.seen_cost == 3 && selected_item.point == 7);

    owner = reset();
    ab(owner, true, LOP_DURABILITY_MELEE_VICTIM, &selected_item, 3);
    assert(witness.seen_cost == 3 && selected_item.point == 7);

    owner = reset();
    ab(owner, false, LOP_DURABILITY_ABNORMAL, &selected_item, 3);
    assert(witness.seen_cost == 3 && selected_item.point == 7);

    // Unknown, nonpositive and already broken original semantics.
    owner = reset();
    normal(owner, true, LOP_DURABILITY_MELEE_ATTACKER, &selected_item, -1, true, &output, &selected_weapon);
    assert(witness.seen_cost == -1 && selected_item.point == 10 && !witness.read_calls);

    owner = reset();
    normal(owner, true, LOP_DURABILITY_PROJECTILE, &selected_item, 0, true, &output, NULL);
    assert(witness.seen_cost == 0 && selected_item.point == 10 && !witness.read_calls);

    owner = reset(); selected_item.point = 0;
    normal(owner, true, LOP_DURABILITY_MELEE_ATTACKER, &selected_item, 3, true, &output, &selected_weapon);
    assert(witness.seen_cost == 3 && selected_item.point == 0 && !output);

    owner = reset(); selected_item.point = -1;
    ab(owner, true, LOP_DURABILITY_ABNORMAL, &selected_item, 3);
    assert(witness.seen_cost == 3);

    owner = reset(); selected_item.available = false;
    ab(owner, true, LOP_DURABILITY_ABNORMAL, &selected_item, 3);
    assert(witness.seen_cost == 3 && selected_item.point == 7);

    // Foreign item, old selection, mismatched actor/weapon owner, and missing proof.
    owner = reset();
    normal(owner, true, LOP_DURABILITY_MELEE_ATTACKER, &other_item, 3, true, &output, &other_weapon);
    assert(witness.seen_cost == 3 && selected_item.point == 10 && other_item.point == 7);

    owner = reset();
    player.selected = &other_weapon;
    ab(owner, true, LOP_DURABILITY_ABNORMAL, &selected_item, 3);
    assert(witness.seen_cost == 3 && selected_item.point == 7 && !witness.read_calls);

    owner = reset(); selected_weapon.owner = &other_player;
    normal(owner, true, LOP_DURABILITY_MELEE_ATTACKER, &selected_item, 3, true, &output, &selected_weapon);
    assert(witness.seen_cost == 3 && selected_item.point == 7 && !witness.read_calls);

    owner = reset(); selected_weapon.item = &other_item;
    ab(owner, true, LOP_DURABILITY_ABNORMAL, &selected_item, 3);
    assert(witness.seen_cost == 3 && selected_item.point == 7 && !witness.read_calls);

    owner = reset();
    normal(owner, true, LOP_DURABILITY_MELEE_ATTACKER, &selected_item, 3, true, &output, NULL);
    assert(witness.seen_cost == 3 && selected_item.point == 7 && !witness.read_calls);

    owner = reset();
    normal(owner, true, LOP_DURABILITY_MELEE_VICTIM, &selected_item, 3, true, &output, &selected_weapon);
    assert(witness.seen_cost == 3 && selected_item.point == 7 && !witness.read_calls);

    owner = reset();
    normal(owner, true, LOP_DURABILITY_PROJECTILE, &selected_item, 3, false, NULL, NULL);
    assert(witness.seen_cost == 3 && selected_item.point == 7 && !witness.read_calls);

    owner = reset(); owner.current = (LOPOwnerFence){0};
    ab(owner, true, LOP_DURABILITY_ABNORMAL, &selected_item, 3);
    assert(witness.seen_cost == 3 && selected_item.point == 7 && !witness.read_calls);

    // Scene, save or lease retirement at any fence, including inside the
    // point read, must leave the original cost untouched. No repair/replay.
    for (unsigned retire=1; retire<=8; ++retire) {
        owner = reset(); witness.retire_at = retire;
        ab(owner, true, LOP_DURABILITY_ABNORMAL, &selected_item, 3);
        assert(witness.seen_cost == 3 && selected_item.point == 7 && !witness.alive);
    }

    owner = reset(); witness.retire_on_read = true;
    normal(owner, true, LOP_DURABILITY_MELEE_ATTACKER, &selected_item, 3, true, &output, &selected_weapon);
    assert(witness.seen_cost == 3 && selected_item.point == 7 && output && !witness.alive);

    // Even if all previous weak objects remain alive, a new selected
    // weapon/owner/item within the final observation is not our binding.
    for (unsigned replace=1; replace<=3; ++replace) {
        owner = reset(); witness.replace_on_read = replace;
        ab(owner, true, LOP_DURABILITY_ABNORMAL, &selected_item, 3);
        assert(witness.seen_cost == 3 && selected_item.point == 7 && witness.alive);
    }

    owner = reset(); witness.no_point_on_read = true;
    ab(owner, true, LOP_DURABILITY_ABNORMAL, &selected_item, 3);
    assert(witness.seen_cost == 3 && selected_item.point == 7);

    puts("durability event policy fixture passed");
    return 0;
}
