// Drive the control policy using only value snapshots and in-memory callbacks.
// stdout is a stream of replies for the Swift snapshot decoder.
#include "../../native/DaveControls.h"
#include <stdlib.h>

#define CHECK(test) do { if (!(test)) { \
    fprintf(stderr, "DaveScenes:%d: %s\n", __LINE__, #test); exit(1); \
} } while (0)

static DaveFrame world;
static float clockRate = 1;
static unsigned writes, starts, stops;
static DaveFlags running;
static bool refuseRelease, refuseRefill;

static DaveFrame sample(DaveFlags watch) {
    DaveFrame f = world;
    if (watch) {
        f.metrics &= ~((1u << GOLD) | (1u << TIPS));
        if (!(watch & DAVE_AMMO)) f.weapon = 0;
    }
    if (f.region != NONE) daveRecord(&f, SPEED, clockRate);
    return f;
}

static bool protect(uint64_t owner, DaveFlags bit, bool on) {
    if (on) {
        CHECK(owner == world.actor && world.region == DIVING);
        CHECK(!(world.protected & bit));
        world.protected |= bit;
        starts++;
    } else {
        stops++;
        if (refuseRelease) return false;
        if (owner == world.actor) world.protected &= ~bit;
    }
    return true;
}

static bool setField(DaveFrame before, DaveMetric key, float value) {
    CHECK(sameScene(before, world) && (world.metrics & (1u << key)));
    writes++;
    if (key == WASABI && refuseRefill) return true;
    daveRecord(&world, key, value);
    return true;
}

static bool scale(float rate) {
    CHECK(!world.speedBlocked);
    clockRate = rate;
    return true;
}

static bool updateEffects(DaveFrame f, DaveFlags mask) {
    CHECK(sameScene(f, world) && !(mask & ~world.supported));
    running = mask;
    return true;
}

static void command(DaveFlags action, bool enabled, float value, bool accepted) {
    uint8_t packet[12] = {DAVE_PACKET_TAG, enabled};
    memcpy(packet + 4, &action, sizeof(action));
    memcpy(packet + 8, &value, sizeof(value));
    char reply[DAVE_REPLY_BYTES];
    size_t count = 0;
    CHECK(daveCommand(packet, sizeof(packet), reply, &count) == 0);
    unsigned tag, echo, flag, raw, ok;
    CHECK(count && count < sizeof(reply));
    reply[count] = 0;
    CHECK(sscanf(reply, "[%u,%u,%u,%u,%u,", &tag, &echo, &flag, &raw, &ok) == 5);
    CHECK(tag == DAVE_PACKET_TAG && echo == action && flag == enabled && raw == bits(value) && ok == accepted);
    puts(reply);
}

static void observe(void) { command(0, false, 0, true); }

static DaveFrame diving(unsigned owner, unsigned rounds) {
    DaveFrame dive = {.region = DIVING, .actor = owner, .profile = 11, .weapon = owner + 42,
                      .base_rounds = 6, .supported = DAVE_FREEZE | DAVE_CATCH | DAVE_HARPOON};
    daveRecord(&dive, AIR, 46);
    daveRecord(&dive, CAPACITY, 110);
    daveRecord(&dive, GOLD, 17);
    daveRecord(&dive, ROUNDS, rounds);
    daveRecord(&dive, MAGAZINE, 6);
    daveRecord(&dive, DRONES, 0);
    daveRecord(&dive, TRAPS, 0);
    return dive;
}

int main(void) {
    runtime = (DaveRuntime){sample, protect, setField, scale, updateEffects, NULL};
    const DaveFlags dive = DAVE_OXYGEN | DAVE_AMMO | DAVE_CATCH | DAVE_HARPOON | DAVE_FREEZE;
    const DaveFlags service = DAVE_STAMINA | DAVE_WASABI | DAVE_PATIENCE;
    const DaveFlags preset = dive | service | DAVE_DRONES | DAVE_TRAPS;
    command(DAVE_PLAN | preset, false, 1.5f, true);
    CHECK(!active && !writes && !starts);
    world = (DaveFrame){.region = BOAT, .actor = 11, .profile = 11};
    daveRecord(&world, GOLD, 20);
    CHECK(maintain() && active == DAVE_SPEED && clockRate == 1.5f);
    observe();
    command(DAVE_LOCK | GOLD, true, 0, true);

    // The arrival animation owns both protections. Do not force the entry
    // gauge or carry a previous balance through the loading interval.
    world = diving(21, 5);
    world.protected = PROTECTION;
    world.removedStops = 2;
    CHECK(maintain() && !active && !locked && requested == preset && !starts && !writes);
    observe();
    world.removedStops = 0;
    world.protected = 0;
    CHECK(maintain() && active == (dive | DAVE_SPEED) && starts == 1 && !writes);
    CHECK(running == (dive & EFFECTS) && world.value[GOLD] == 17);
    observe();

    // A successful refill can satisfy an armed switch in its own receipt.
    command(DAVE_EDIT | DRONES, false, 3, true);
    CHECK((active & DAVE_DRONES) && !(active & DAVE_TRAPS) && writes == 1);
    command(DAVE_EDIT | TRAPS, false, 2, true);
    CHECK((active & DAVE_TRAPS) && writes == 2);
    world.value[DRONES] = 2;
    CHECK(maintain() && writes == 3 && world.value[DRONES] == 3);
    command(DAVE_LOCK | GOLD, true, 0, true);

    // A scene can change directly between two valid observations, including
    // a replacement player within the same region. No old floor may follow.
    world = diving(22, 1);
    world.value[GOLD] = 3;
    CHECK(maintain() && active == (dive | DAVE_SPEED) && starts == 2 && stops == 1);
    CHECK(!locked && writes == 3 && minimum[ROUNDS] == 1 && world.value[GOLD] == 3);
    command(DAVE_EDIT | GOLD, false, 999, false);
    CHECK(writes == 3 && world.value[GOLD] == 3);
    observe();
    world = (DaveFrame){.region = RESTAURANT, .actor = 31, .profile = 11, .report = 1,
                        .max_wasabi = 20, .supported = DAVE_PATIENCE | DAVE_WASABI};
    daveRecord(&world, TIPS, 123);
    daveRecord(&world, WASABI, 8);
    daveRecord(&world, STAMINA, 0.5f);
    CHECK(maintain() && active == (service | DAVE_SPEED) && running == (DAVE_PATIENCE | DAVE_WASABI));
    CHECK(writes == 3 && stops == 2 && requested == preset);
    observe();
    command(DAVE_LOCK | TIPS, true, 0, true);
    world.report++;
    world.value[TIPS] = 0;
    CHECK(maintain() && !locked && writes == 3 && (releases & LOST_REPORT));
    observe();

    world = (DaveFrame){0};
    clockRate = 1;
    CHECK(maintain() && !active && !running && !locked);
    observe();
    world = diving(35, 2);
    CHECK(maintain() && active == (dive | DAVE_SPEED) && starts == 3 && writes == 3);
    CHECK(minimum[ROUNDS] == 2 && !world.value[DRONES] && !world.value[TRAPS]);
    observe();
    command(DAVE_RESET, false, 0, true);
    CHECK(!hasSettings() && !running && clockRate == 1 && stops == 3);
    world = diving(36, 2);
    CHECK(maintain() && !active && !world.protected);
    observe();

    // Empty at opening: refill once and verify before enabling. Subsequent
    // reads must never write a stale floor, even after an external change.
    world = (DaveFrame){.region = RESTAURANT, .actor = 41, .profile = 11,
                        .max_wasabi = 20, .supported = DAVE_WASABI};
    daveRecord(&world, WASABI, 0);
    observe();
    unsigned previous = writes;
    command(DAVE_PLAN | DAVE_WASABI, false, 1, true);
    CHECK(writes == previous + 1 && world.value[WASABI] == 20 && running == DAVE_WASABI);
    world.value[WASABI] = 7;
    CHECK(maintain() && writes == previous + 1 && world.value[WASABI] == 7);
    world.value[WASABI] = 0;
    CHECK(maintain() && !active && !running && writes == previous + 1);
    observe();
    CHECK(maintain() && !active && writes == previous + 1);
    world.value[WASABI] = 3;
    CHECK(maintain() && active == DAVE_WASABI && writes == previous + 1);
    command(DAVE_RESET, false, 0, true);
    CHECK(!running && !active);
    world.value[WASABI] = 0;
    refuseRefill = true;
    CHECK(!toggle(DAVE_WASABI, true, world) && writes == previous + 2 && !active);
    CHECK(!(available(world) & DAVE_WASABI));
    CHECK(reset());
    world = diving(36, 2);
    // A failed release is a hard stop, never permission to try a new owner.
    command(DAVE_PLAN | DAVE_OXYGEN, false, 1, true);
    refuseRelease = true;
    world = diving(37, 2);
    CHECK(!maintain() && !world.protected && starts == 4 && stops == 4);
    return 0;
}
