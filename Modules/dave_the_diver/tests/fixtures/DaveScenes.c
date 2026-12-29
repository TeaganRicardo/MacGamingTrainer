// Drive the control policy using only value snapshots and in-memory callbacks.
// stdout is a stream of replies for the Swift snapshot decoder.
#define _DEFAULT_SOURCE
#include "../../native/DaveControls.h"
#include <stdlib.h>

#define CHECK(test) do { if (!(test)) { \
    fprintf(stderr, "DaveScenes:%d: %s\n", __LINE__, #test); exit(1); \
} } while (0)

static DaveFrame world;
static float clockRate = 1;
static unsigned writes, starts, stops, fullReads, saveReads;
static DaveFlags running, shared;
static float moneyNow = 1, itemsNow = 1;
static bool refuseRelease, refuseShare;
static int32_t shells = 4;
static int outcome;
static unsigned jobs, stockWrites;

static DaveFrame sampleSave(void) {
    ++saveReads;
    return (DaveFrame){.profile = world.profile, .saveObject = world.saveObject, .saveUnloaded = world.saveUnloaded};
}

static DaveFrame sample(DaveFlags watch) {
    ++fullReads;
    DaveFrame f = world;
    if (watch) {
        f.metrics &= ~((1u << GOLD) | (1u << TIPS));
        if (!(watch & DAVE_AMMO)) f.weapon = 0;
    }
    if (f.region != NONE) daveRecord(&f, SPEED, clockRate);
    f.sharable = SHARED & ~DAVE_NO_CONSUME;
    f.shared = shared;
    f.moneyRate = moneyNow;
    f.itemRate = itemsNow;
    if (f.region != NONE && !watch) f.actions |= DAVE_STORAGE | DAVE_CROPS;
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

static void share(DaveFlags mask, float money, float items) {
    if (refuseShare) return;
    shared = mask & SHARED & ~DAVE_NO_CONSUME;
    moneyNow = shared & DAVE_MONEY_MULT ? money : 1;
    itemsNow = shared & DAVE_ITEM_MULT ? items : 1;
}

static int farm(DaveRun job, uint32_t *changed) {
    CHECK(job == WATER_CROPS || job == RIPEN_CROPS || job == BREED_FISH);
    ++jobs;
    *changed = 6;
    return outcome;
}

static int stock(DaveStock wanted, int32_t *before, int32_t *after) {
    CHECK(wanted.store == STORE_INVENTORY && wanted.id == 1015001);
    ++stockWrites;
    *before = *after = shells;
    if (outcome) return outcome;
    *after = shells = wanted.count > 99 ? 99 : wanted.count; // The game's own stack limit.
    return 0;
}

static uint32_t counts(DaveStock *out, unsigned capacity, unsigned *count) {
    CHECK(capacity == DAVE_STOCK_CAPACITY);
    out[0] = (DaveStock){STORE_INGREDIENTS, 1023001, 12};
    out[1] = (DaveStock){STORE_INVENTORY, 1015001, shells};
    *count = 2;
    return 1u << STORE_INGREDIENTS | 1u << STORE_INVENTORY | 1u << STORE_JUNGLE_ITEMS;
}

static int request(DaveFlags action, bool enabled, float value, uint32_t first, uint32_t second,
                   char reply[DAVE_REPLY_BYTES], size_t *count) {
    uint8_t packet[DAVE_PACKET_BYTES] = {DAVE_PACKET_TAG, enabled};
    const uint32_t words[] = {action, bits(value), first, second};
    memcpy(packet + 4, words, sizeof(words));
    bool observation;
    int result = daveExchange(packet, sizeof(packet), reply, count, &observation);
    CHECK(observation == (!result && !action));
    return result;
}

static void send(DaveFlags action, bool enabled, float value, uint32_t first, uint32_t second, bool accepted) {
    char reply[DAVE_REPLY_BYTES];
    size_t count = 0;
    CHECK(request(action, enabled, value, first, second, reply, &count) == 0);
    unsigned tag, echo, flag, raw, one, two, ok;
    CHECK(count && count < sizeof(reply));
    reply[count] = 0;
    CHECK(sscanf(reply, "[%u,%u,%u,%u,%u,%u,%u,", &tag, &echo, &flag, &raw, &one, &two, &ok) == 7);
    CHECK(tag == DAVE_PACKET_TAG && echo == action && flag == enabled && raw == bits(value));
    CHECK(one == first && two == second && ok == accepted);
    puts(reply);
}

static void command(DaveFlags action, bool enabled, float value, bool accepted) {
    uint32_t rate = action & DAVE_PLAN ? bits(1) : 0;
    send(action, enabled, value, rate, rate, accepted);
}

static int fails(DaveFlags action, bool enabled, float value, uint32_t first, uint32_t second) {
    char reply[DAVE_REPLY_BYTES];
    size_t count;
    return request(action, enabled, value, first, second, reply, &count);
}

static void observe(void) { command(0, false, 0, true); }

static DaveFrame diving(unsigned owner, unsigned rounds) {
    DaveFrame dive = {.region = DIVING, .actor = owner, .profile = 11, .saveObject = 1, .weapon = owner + 42,
                      .base_rounds = 6, .supported = DAVE_FREEZE | DAVE_CATCH | DAVE_HARPOON | DAVE_AMMO | DAVE_DRONES | DAVE_TRAPS};
    daveRecord(&dive, AIR, 46);
    daveRecord(&dive, CAPACITY, 110);
    daveRecord(&dive, GOLD, 17);
    daveRecord(&dive, ROUNDS, rounds);
    daveRecord(&dive, MAGAZINE, 6);
    daveRecord(&dive, DRONES, 0);
    daveRecord(&dive, TRAPS, 0);
    return dive;
}

// Gains and breeding follow their switches through loading screens, other
// scenes and a different save. Only a switch or a reset turns them off.
static void sharedRules(void) {
    const DaveFlags rules = DAVE_MONEY_MULT | DAVE_ITEM_MULT | DAVE_DENSITY;
    world = (DaveFrame){0};
    clockRate = 1;
    send(DAVE_PLAN | rules | DAVE_NO_CONSUME | DAVE_OXYGEN, false, 1, bits(2), bits(3.5f), true);
    CHECK(shared == rules && moneyNow == 2 && itemsNow == 3.5f && !active);
    world = diving(51, 2);
    CHECK(maintain() && active == DAVE_OXYGEN && shared == rules);
    observe();
    world = (DaveFrame){.region = BOAT, .actor = 52, .profile = 12, .saveObject = 1};
    CHECK(maintain() && !active && shared == rules && moneyNow == 2 && itemsNow == 3.5f);
    observe();
    // The rate stays with its switch, and never runs on its own.
    send(DAVE_PLAN | DAVE_MONEY_MULT, false, 1, bits(100), bits(3.5f), true);
    CHECK(shared == DAVE_MONEY_MULT && moneyNow == 100 && itemsNow == 1);
    refuseShare = true;
    CHECK(fails(DAVE_PLAN | DAVE_MONEY_MULT, false, 1, bits(50), bits(1)) == READBACK_FAILED);
    CHECK(fails(DAVE_RESET, false, 0, 0, 0) == READBACK_FAILED);
    refuseShare = false;
    command(DAVE_RESET, false, 0, true);
    CHECK(!shared && moneyNow == 1 && itemsNow == 1);
    const float low = 0.99f, high = 100.5f;
    CHECK(fails(DAVE_PLAN, false, 1, bits(low), bits(1)) == INVALID_PACKET);
    CHECK(fails(DAVE_PLAN, false, 1, bits(1), bits(high)) == INVALID_PACKET);
    CHECK(fails(DAVE_PLAN, false, 1, bits(NAN), bits(1)) == INVALID_PACKET);
    CHECK(fails(DAVE_PLAN | DAVE_CROPS, false, 1, bits(1), bits(1)) == INVALID_PACKET);
    CHECK(fails(0, false, 0, bits(1), 0) == INVALID_PACKET);
}

static void oneShots(void) {
    const DaveFlags shellsStock = DAVE_STOCK | STORE_INVENTORY;
    send(shellsStock, false, 0, 1015001, 40, true);
    send(shellsStock, false, 0, 1015001, 5000, true);
    CHECK(shells == 99 && stockWrites == 2);
    outcome = 1;
    send(shellsStock, false, 0, 1015001, 7, false);
    CHECK(shells == 99 && stockWrites == 3);
    outcome = -1;
    CHECK(fails(shellsStock, false, 0, 1015001, 7) == READBACK_FAILED && stockWrites == 4);
    CHECK(fails(DAVE_RUN | RIPEN_CROPS, false, 0, 0, 0) == READBACK_FAILED && jobs == 1);
    outcome = 0;
    send(DAVE_RUN | RIPEN_CROPS, false, 0, 0, 0, true);
    CHECK(jobs == 2);
    // No tank is open. The request must not reach the game.
    send(DAVE_RUN | BREED_FISH, false, 0, 0, 0, false);
    CHECK(fails(DAVE_STOCK | STORE_COUNT, false, 0, 1015001, 7) == INVALID_PACKET);
    CHECK(fails(shellsStock, false, 0, 0, 7) == INVALID_PACKET);
    CHECK(fails(shellsStock, false, 0, 1015001, DAVE_STOCK_LIMIT + 1) == INVALID_PACKET);
    CHECK(fails(shellsStock, false, 1, 1015001, 7) == INVALID_PACKET);
    CHECK(fails(DAVE_RUN, false, 0, 0, 0) == INVALID_PACKET && fails(DAVE_RUN | RUN_COUNT, false, 0, 0, 0) == INVALID_PACKET);
    CHECK(fails(DAVE_RUN | DAVE_STOCK, false, 0, 1, 1) == INVALID_PACKET);
    CHECK(stockWrites == 4 && jobs == 2);
    world = (DaveFrame){0};
    send(shellsStock, false, 0, 1015001, 7, false);
    CHECK(stockWrites == 4);

    static char reply[DAVE_COUNTS_BYTES];
    uint8_t packet[DAVE_PACKET_BYTES] = {DAVE_PACKET_TAG};
    const uint32_t action = DAVE_COUNTS;
    size_t count = 0;
    memcpy(packet + 4, &action, sizeof(action));
    // No save is confirmed here, so no store is readable.
    char none[64];
    snprintf(none, sizeof(none), "[%u,%u,0,0]", DAVE_PACKET_TAG, DAVE_COUNTS);
    CHECK(!daveCounts(packet, sizeof(packet), reply, &count) && count == strlen(none) && !memcmp(reply, none, count));
    world = (DaveFrame){.region = BOAT, .actor = 1, .profile = 1, .saveObject = 1};
    bool observation;
    CHECK(!daveExchange(packet, sizeof(packet), reply, &count, &observation) && observation);
    reply[count] = 0;
    puts(reply);
    packet[8] = 1;
    CHECK(daveExchange(packet, sizeof(packet), reply, &count, &observation) == INVALID_PACKET && !observation);

    // Save ownership can change during a count. Losing that result must
    // neither restore an old lock nor drop the one-shot owner-loss report.
    packet[8] = 0;
    requestedLocks = locked = 1u << GOLD;
    ++world.saveObject;
    CHECK(!daveExchange(packet, sizeof(packet), reply, &count, &observation) && observation);
    CHECK(!requestedLocks && !locked && (releases & LOST_OWNER));
    CHECK(resetForWorker(true) && (releases & LOST_OWNER));
    CHECK(!fails(0, false, 0, 0, 0) && statusReleases == LOST_OWNER && !releases);
    releases |= LOST_SCENE;
    CHECK(resetForWorker(true) && resetForWorker(true)); // watchdog followed by replacement
    CHECK(!fails(0, false, 0, 0, 0) && statusReleases == (LOST_OWNER | LOST_SCENE) && !releases);
    CHECK(resetForWorker(false)); // this time the Worker acknowledged the status
    CHECK(!fails(0, false, 0, 0, 0) && !statusReleases && !releases);
}

// An item count belongs to the save it was read from. Another scene of that save
// still accepts an edit. Another save refuses it once, and its reply shows that save.
static void replacedSave(void) {
    const DaveFlags shellsStock = DAVE_STOCK | STORE_INVENTORY;
    const unsigned previous = stockWrites;
    world = diving(61, 2);
    observe();
    world.profile = 12;
    send(shellsStock, false, 0, 1015001, 20, false);
    CHECK(stockWrites == previous && shells == 99);
    send(shellsStock, false, 0, 1015001, 21, true);
    CHECK(stockWrites == previous + 1 && shells == 21);
    // Upkeep releases the old scene's controls before the edit arrives.
    command(DAVE_PLAN, false, 1.5f, true);
    world = (DaveFrame){.region = BOAT, .actor = 62, .profile = 12, .saveObject = 1};
    CHECK(maintain() && !observed.actor);
    send(shellsStock, false, 0, 1015001, 22, true);
    CHECK(stockWrites == previous + 2 && shells == 22);
    world.profile = 13;
    CHECK(maintain() && !observed.actor);
    send(shellsStock, false, 0, 1015001, 23, false);
    CHECK(stockWrites == previous + 2 && shells == 22);
    send(shellsStock, false, 0, 1015001, 24, true);
    CHECK(stockWrites == previous + 3 && shells == 24);
    // Identical RuntimeHelpers hash does not prove the same save object.
    world.saveObject++;
    send(shellsStock, false, 0, 1015001, 25, false);
    CHECK(stockWrites == previous + 3 && shells == 24);
    send(shellsStock, false, 0, 1015001, 26, true);
    CHECK(stockWrites == previous + 4 && shells == 26);
    world.saveObject++;
    CHECK(maintain() && !observed.actor);
    send(shellsStock, false, 0, 1015001, 27, false);
    CHECK(stockWrites == previous + 4 && shells == 26);
    send(shellsStock, false, 0, 1015001, 28, true);
    CHECK(stockWrites == previous + 5 && shells == 28);

    // All three farm operations bind the observed save, not merely a valid
    // action on whichever save happens to be loaded when the request arrives.
    world.actions = DAVE_BREEDING;
    observe();
    const unsigned previousJobs = jobs;
    for (DaveRun job = WATER_CROPS; job < RUN_COUNT; ++job) {
        world.saveObject++;
        send(DAVE_RUN | job, false, 0, 0, 0, false);
        CHECK(jobs == previousJobs + (unsigned)(job - WATER_CROPS));
        send(DAVE_RUN | job, false, 0, 0, 0, true);
        CHECK(jobs == previousJobs + (unsigned)(job - WATER_CROPS) + 1);
    }
}

static void sendPlanWithLocks(DaveFlags action, float speed, float money, float item,
                              uint64_t owner, uint32_t lockMask, const float *lockValues, size_t lockCount, bool accepted) {
    uint8_t packet[DAVE_PACKET_BYTES + 12 + 4 * METRIC_COUNT] = {DAVE_PACKET_TAG, 0};
    const uint32_t headerWords[] = {action, bits(speed), bits(money), bits(item), lockMask, (uint32_t)owner, (uint32_t)(owner >> 32)};
    memcpy(packet + 4, headerWords, sizeof(headerWords));
    for (size_t i = 0; i < lockCount; ++i) {
        uint32_t raw = bits(lockValues[i]);
        memcpy(packet + DAVE_PACKET_BYTES + 12 + 4 * i, &raw, sizeof(raw));
    }
    char reply[DAVE_REPLY_BYTES];
    size_t count = 0;
    CHECK(daveCommand(packet, DAVE_PACKET_BYTES + 12 + 4 * lockCount, reply, &count) == 0);
    unsigned tag, echo, flag, raw, one, two, ok;
    CHECK(count && count < sizeof(reply));
    reply[count] = 0;
    CHECK(sscanf(reply, "[%u,%u,%u,%u,%u,%u,%u,", &tag, &echo, &flag, &raw, &one, &two, &ok) == 7);
    CHECK(tag == DAVE_PACKET_TAG && echo == action && flag == 0 && raw == bits(speed));
    CHECK(one == bits(money) && two == bits(item) && ok == accepted);
    puts(reply);
}

static void fixedMenu(void) {
    world = diving(51, 3);
    // The old battery bit must never activate a restaurant rule on a dive.
    world.supported |= DAVE_MENU;
    command(DAVE_PLAN | DAVE_MENU, false, 1, true);
    CHECK(requested == DAVE_MENU && !active && !running && !shared);
    world = (DaveFrame){.region = RESTAURANT, .actor = 52, .profile = 11, .saveObject = 1};
    CHECK(maintain() && !active && !running);
    world.supported = DAVE_MENU;
    CHECK(maintain() && active == DAVE_MENU && running == DAVE_MENU && !shared);
    observe();
    world.supported = 0;
    CHECK(maintain() && !running && !active && requested == DAVE_MENU);
    observe();
    world.supported = DAVE_MENU;
    CHECK(maintain() && active == DAVE_MENU);
    world = diving(53, 3);
    CHECK(maintain() && !running && !active && requested == DAVE_MENU);
    command(DAVE_RESET, true, 0, true);
}

static void unlimitedTools(void) {
    world = diving(50, 3);
    command(DAVE_PLAN | DAVE_TOOLS, false, 1, true);
    CHECK(requested == DAVE_TOOLS && !active && !running);
    CHECK(!canLock(ITEMS) && !canLock(BATTERY));
    unsigned previous = writes;
    world.supported |= DAVE_TOOLS;
    world.accessory = 1;
    daveRecord(&world, ITEMS, 1);
    CHECK(maintain() && active == DAVE_TOOLS && running == DAVE_TOOLS && writes == previous);
    observe();
    CHECK(observed.value[ITEMS] == 1);
    command(DAVE_EDIT | ITEMS, false, 3, true);
    command(DAVE_EDIT | ITEMS, false, 1, true);
    CHECK(world.value[ITEMS] == 1 && active == DAVE_TOOLS);
    world.accessory++;
    world.metrics &= ~(1u << ITEMS);
    world.value[ITEMS] = 0;
    daveRecord(&world, BATTERY, 23);
    CHECK(maintain() && active == DAVE_TOOLS && running == DAVE_TOOLS);
    observe();
    CHECK(observed.value[BATTERY] == 23 && writes == previous + 2);
    world.value[BATTERY] = 0;
    CHECK(maintain() && !active && !running && requested == DAVE_TOOLS);
    observe();
    command(DAVE_EDIT | BATTERY, false, 45, true);
    CHECK(active == DAVE_TOOLS && running == DAVE_TOOLS);
    world.accessory = 0;
    world.supported &= ~DAVE_TOOLS;
    world.metrics &= ~(1u << BATTERY);
    world.value[BATTERY] = 0;
    CHECK(maintain() && !active && !running && requested == DAVE_TOOLS);
    observe();
    command(DAVE_RESET, true, 0, true);
    CHECK(!running && !requested && writes == previous + 3);
}

static void weightAndCapacity(void) {
    world = diving(49, 3);
    world.supported |= DAVE_WEIGHT;
    daveRecord(&world, LOAD_LIMIT, 155);
    observe();
    command(DAVE_LOCK | LOAD_LIMIT, true, 0, true);
    uint32_t limitBit = 1u << LOAD_LIMIT;
    float target[] = {155};
    unsigned previous = writes;
    sendPlanWithLocks(DAVE_PLAN | DAVE_WEIGHT, 1, 1, 1, saveToken, limitBit, target, 1, true);
    CHECK((active & DAVE_WEIGHT) && locked == limitBit && writes == previous);
    command(DAVE_EDIT | LOAD_LIMIT, false, 190, true);
    CHECK(locked == limitBit && world.value[LOAD_LIMIT] == 190);
    world.value[LOAD_LIMIT] = 175;
    CHECK(maintain() && world.value[LOAD_LIMIT] == 190);
    command(DAVE_RESET, true, 0, true);
    CHECK(!running && !locked && world.value[LOAD_LIMIT] == 190);
}

static void savedLocks(void) {
    // Saved locks follow scene changes, update when edited, clear on Reset/Disconnect,
    // and restore atomically via an extended DAVE_PLAN from title screen or live scenes.
    command(DAVE_RESET, false, 0, true);
    world = diving(41, 3);
    daveRecord(&world, SWIM, 1.0f);
    observe();
    command(DAVE_LOCK | GOLD, true, 0, true);
    command(DAVE_LOCK | SWIM, true, 0, true);
    command(DAVE_EDIT | GOLD, false, 42, true);
    CHECK(requestedLocks == ((1u << GOLD) | (1u << SWIM)));
    CHECK(requestedLockValue[GOLD] == 42 && requestedLockValue[SWIM] == 1.0f);

    // Scene transition clears active locks momentarily, then reapply restores them.
    world = diving(42, 4);
    daveRecord(&world, SWIM, 2.5f);
    world.value[GOLD] = 5;
    CHECK(maintain() && locked == ((1u << GOLD) | (1u << SWIM)));
    CHECK(world.value[GOLD] == 42 && world.value[SWIM] == 1.0f);
    observe();

    // Explicit Disconnect / Disable All drops both active and saved locks.
    command(DAVE_RESET, false, 0, true);
    CHECK(!locked && !requestedLocks && !hasSettings());
    world = diving(43, 4);
    daveRecord(&world, SWIM, 1.5f);
    CHECK(maintain() && !locked && world.value[GOLD] == 17 && world.value[SWIM] == 1.5f);

    // Reconnect on title screen (region == NONE) queues locks without touching any scene yet,
    // then restores each field as its scene opens.
    world = (DaveFrame){0};
    const uint32_t planMask = (1u << SWIM) | (1u << GOLD) | (1u << TIPS);
    const float planValues[] = {2.25f, 500.0f, 88.0f}; // Ordered by DaveMetric enum index: SWIM(6), GOLD(12), TIPS(25).
    sendPlanWithLocks(DAVE_PLAN, 1, 1, 1, saveToken, planMask, planValues, 3, true);
    CHECK(!locked && requestedLocks == planMask);
    observe();

    world = (DaveFrame){.region = BOAT, .actor = 44, .profile = 11, .saveObject = 1};
    daveRecord(&world, GOLD, 10);
    CHECK(maintain() && locked == (1u << GOLD) && world.value[GOLD] == 500);
    observe();

    world = diving(45, 2);
    daveRecord(&world, SWIM, 1.0f);
    CHECK(maintain() && locked == ((1u << SWIM) | (1u << GOLD)));
    CHECK(world.value[SWIM] == 2.25f && world.value[GOLD] == 500);
    observe();

    world = (DaveFrame){.region = RESTAURANT, .actor = 46, .profile = 11, .saveObject = 1, .report = 9};
    daveRecord(&world, TIPS, 0);
    CHECK(maintain() && locked == (1u << TIPS) && world.value[TIPS] == 88);
    observe();

    // Explicit unlock removes the field from saved locks too.
    command(DAVE_LOCK | TIPS, false, 0, true);
    CHECK(requestedLocks == ((1u << SWIM) | (1u << GOLD)));
    world = (DaveFrame){.region = RESTAURANT, .actor = 47, .profile = 11, .saveObject = 1, .report = 10};
    daveRecord(&world, TIPS, 12);
    CHECK(maintain() && !locked && world.value[TIPS] == 12);

    // Malformed extended DAVE_PLAN packets are refused before changing any state.
    char reply[DAVE_REPLY_BYTES];
    size_t count = 0;
    uint8_t bad[DAVE_PACKET_BYTES + 20] = {DAVE_PACKET_TAG, 0};
    const uint32_t planWord = DAVE_PLAN, one = bits(1);
    memcpy(bad + 4, &planWord, 4);
    memcpy(bad + 8, &one, 4);
    memcpy(bad + 12, &one, 4);
    memcpy(bad + 16, &one, 4);
    uint32_t mask = 1u << GOLD, val = bits(500);
    memcpy(bad + 20, &mask, 4);
    memcpy(bad + 24, &saveToken, 8);
    memcpy(bad + 32, &val, 4);
    CHECK(daveCommand(bad, 22, reply, &count) == INVALID_PACKET);
    CHECK(daveCommand(bad, 24, reply, &count) == INVALID_PACKET);
    CHECK(daveCommand(bad, 32, reply, &count) == INVALID_PACKET);
    uint32_t badMask = 1u << AIR;
    memcpy(bad + 20, &badMask, 4);
    CHECK(daveCommand(bad, 36, reply, &count) == INVALID_PACKET);
    uint32_t nanBits = bits(NAN);
    memcpy(bad + 20, &mask, 4);
    memcpy(bad + 32, &nanBits, 4);
    CHECK(daveCommand(bad, 36, reply, &count) == INVALID_PACKET);
    uint32_t fracBits = bits(1.5f);
    memcpy(bad + 32, &fracBits, 4);
    CHECK(daveCommand(bad, 36, reply, &count) == INVALID_PACKET);
    uint32_t swimMask = 1u << SWIM, lowSwim = bits(0.05f);
    memcpy(bad + 20, &swimMask, 4);
    memcpy(bad + 32, &lowSwim, 4);
    CHECK(daveCommand(bad, 36, reply, &count) == INVALID_PACKET);
    // Save A: the game must protect B even if no host command intervenes.
    world = diving(48, 4);
    world.value[GOLD] = 333;
    command(DAVE_RESET, false, 0, true);
    command(DAVE_PLAN | DAVE_OXYGEN, false, 1.5f, true);
    observe();
    command(DAVE_LOCK | GOLD, true, 0, true);
    uint64_t a = saveToken;
    float gold[] = {333};
    world.value[GOLD] = 5000;
    world.profile = 0; // A metric can be readable before its owner is verifiable.
    CHECK(maintain() && !locked && world.value[GOLD] == 5000);
    world.profile = 12;
    CHECK(maintain() && !locked && !requestedLocks && world.value[GOLD] == 5000);
    CHECK((requested & DAVE_OXYGEN) && requestedRate == 1.5f && saveToken != a);
    // Reconnecting, or changing an unrelated setting with the old plan, may
    // not re-arm it. Switching back cannot revive an already discarded lock.
    sendPlanWithLocks(DAVE_PLAN | DAVE_OXYGEN, 1.5f, 2, 3, a, 1u << GOLD, gold, 1, true);
    CHECK(!locked && !requestedLocks && moneyRate == 2 && itemRate == 3 && world.value[GOLD] == 5000);
    world.profile = 11;
    observe();
    sendPlanWithLocks(DAVE_PLAN, 1, 1, 1, a, 1u << GOLD, gold, 1, true);
    CHECK(!locked && !requestedLocks && world.value[GOLD] == 5000);
    command(DAVE_LOCK | GOLD, true, 0, true);
    CHECK(locked == (1u << GOLD) && targetValue[GOLD] == 5000);
    // A save with the same hash but a distinct object reaches a settings
    // command before upkeep. Retire the old plan before its first write.
    uint64_t prior = saveToken;
    world.saveObject = 24;
    world.value[GOLD] = 7342;
    sendPlanWithLocks(DAVE_PLAN, 1, 1, 1, prior, 1u << GOLD, gold, 1, true);
    CHECK(!locked && !requestedLocks && world.value[GOLD] == 7342);
    // A confirmed unload invalidates the receipt even if the object and
    // its hash are reused. Unproven scene transitions do not.
    observe();
    command(DAVE_LOCK | GOLD, true, 0, true);
    uint64_t beforeUnload = saveToken;
    DaveFrame priorInstance = world;
    world = (DaveFrame){.saveUnloaded = true};
    CHECK(maintain() && !saveToken && !locked && !requestedLocks);
    world = priorInstance;
    world.value[GOLD] = 8192;
    sendPlanWithLocks(DAVE_PLAN, 1, 1, 1, beforeUnload, 1u << GOLD, gold, 1, true);
    CHECK(!locked && !requestedLocks && saveToken != beforeUnload && world.value[GOLD] == 8192);
    // Clean up state for any trailing checks.
    command(DAVE_RESET, false, 0, true);
}

static void disconnectedSave(void) {
    // A receipt remains recoverable after a lease reset, while active values
    // are no longer maintained. An idle tick should read only the save owner.
    world = diving(71, 2);
    world.value[GOLD] = 333;
    observe();
    command(DAVE_LOCK | GOLD, true, 0, true);
    uint64_t a = saveToken;
    const float amount[] = {333};
    command(DAVE_RESET, false, 0, true);
    world.actor++;
    world.value[GOLD] = 500;
    unsigned beforeFull = fullReads, beforeSave = saveReads;
    CHECK(maintain() && fullReads == beforeFull && saveReads == beforeSave + 1);
    CHECK(!hasSettings() && world.value[GOLD] == 500 && saveToken == a);
    sendPlanWithLocks(DAVE_PLAN, 1, 1, 1, a, 1u << GOLD, amount, 1, true);
    CHECK(locked == (1u << GOLD) && world.value[GOLD] == 333);

    // Disconnect from A. The game is known to unload it before B reuses
    // the same object and RuntimeHelpers hash. B must retain its own gold.
    command(DAVE_RESET, false, 0, true);
    DaveFrame instance = world;
    world = (DaveFrame){.saveUnloaded = true};
    beforeFull = fullReads;
    beforeSave = saveReads;
    CHECK(maintain() && fullReads == beforeFull && saveReads == beforeSave + 1 && !saveToken);
    world = instance;
    world.value[GOLD] = 5000;
    CHECK(maintain() && fullReads == beforeFull && saveReads == beforeSave + 1); // No old receipt to monitor.
    unsigned beforeWrites = writes;
    sendPlanWithLocks(DAVE_PLAN, 1, 1, 1, a, 1u << GOLD, amount, 1, true);
    CHECK(!locked && !requestedLocks && world.value[GOLD] == 5000 && writes == beforeWrites);

    // A -> B -> A while disconnected also invalidates the original receipt,
    // even when the final save is represented by the original object.
    command(DAVE_EDIT | GOLD, false, 333, true);
    command(DAVE_LOCK | GOLD, true, 0, true);
    a = saveToken;
    command(DAVE_RESET, false, 0, true);
    instance = world;
    world.saveObject++;
    beforeFull = fullReads;
    beforeSave = saveReads;
    CHECK(maintain() && fullReads == beforeFull && saveReads == beforeSave + 1);
    CHECK(!lockRestoreAuthorized && saveToken != a);
    world = instance;
    world.value[GOLD] = 9000;
    beforeWrites = writes;
    sendPlanWithLocks(DAVE_PLAN, 1, 1, 1, a, 1u << GOLD, amount, 1, true);
    CHECK(!locked && !requestedLocks && world.value[GOLD] == 9000 && writes == beforeWrites);
    command(DAVE_LOCK | GOLD, true, 0, true);
    a = saveToken;
    command(DAVE_RESET, true, 0, true); // Disable All, unlike Disconnect, revokes recovery.
    CHECK(!hasSettings() && !lockRestoreAuthorized);
    beforeFull = fullReads;
    beforeSave = saveReads;
    CHECK(maintain() && fullReads == beforeFull && saveReads == beforeSave);
    beforeWrites = writes;
    sendPlanWithLocks(DAVE_PLAN, 1, 1, 1, a, 1u << GOLD, amount, 1, true);
    CHECK(!locked && !requestedLocks && world.value[GOLD] == 9000 && writes == beforeWrites);
    command(DAVE_RESET, true, 0, true);
}

int main(void) {
    runtime = (DaveRuntime){sample, protect, setField, scale, updateEffects, share, farm, stock, counts, sampleSave};
    const DaveFlags dive = DAVE_OXYGEN | DAVE_AMMO | DAVE_CATCH | DAVE_HARPOON | DAVE_FREEZE;
    const DaveFlags service = DAVE_STAMINA | DAVE_WASABI | DAVE_PATIENCE;
    const DaveFlags preset = dive | service | DAVE_DRONES | DAVE_TRAPS;
    command(DAVE_PLAN | preset, false, 1.5f, true);
    CHECK(!active && !writes && !starts);
    world = (DaveFrame){.region = BOAT, .actor = 11, .profile = 11, .saveObject = 1};
    daveRecord(&world, GOLD, 20);
    CHECK(maintain() && active == DAVE_SPEED && clockRate == 1.5f);
    observe();
    command(DAVE_LOCK | GOLD, true, 0, true);
    command(DAVE_LOCK | GOLD, false, 0, true);

    // The arrival animation owns both protections. Do not force the entry
    // gauge or carry a previous balance through the loading interval.
    world = diving(21, 5);
    world.protected = PROTECTION;
    world.removedStops = 2;
    CHECK(maintain() && !active && !locked && requested == preset && !starts && !writes);
    observe();
    world.removedStops = 0;
    world.protected = 0;
    const DaveFlags diveAll = dive | DAVE_DRONES | DAVE_TRAPS;
    CHECK(maintain() && active == (diveAll | DAVE_SPEED) && starts == 1 && !writes);
    CHECK(running == (diveAll & EFFECTS) && world.value[GOLD] == 17);
    CHECK(!world.value[DRONES] && !world.value[TRAPS]);
    observe();

    // Explicit edits still update the balance without triggering periodic writes.
    command(DAVE_EDIT | DRONES, false, 3, true);
    CHECK((active & DAVE_DRONES) && (active & DAVE_TRAPS) && writes == 1);
    command(DAVE_EDIT | TRAPS, false, 2, true);
    CHECK((active & DAVE_TRAPS) && writes == 2);
    world.value[DRONES] = 2;
    CHECK(maintain() && writes == 2 && world.value[DRONES] == 2);
    command(DAVE_LOCK | GOLD, true, 0, true);
    command(DAVE_LOCK | GOLD, false, 0, true);

    // A scene can change directly between two valid observations, including
    // a replacement player within the same region. No old rule state may follow.
    world = diving(22, 1);
    world.value[GOLD] = 3;
    CHECK(maintain() && active == (diveAll | DAVE_SPEED) && starts == 2 && stops == 1);
    CHECK(!locked && writes == 2 && world.value[ROUNDS] == 1 && world.value[GOLD] == 3);
    command(DAVE_EDIT | GOLD, false, 999, false);
    CHECK(writes == 2 && world.value[GOLD] == 3);
    observe();
    world = (DaveFrame){.region = RESTAURANT, .actor = 31, .profile = 11, .saveObject = 1, .report = 1,
                        .max_wasabi = 20, .supported = DAVE_PATIENCE | DAVE_WASABI | DAVE_STAMINA};
    daveRecord(&world, TIPS, 123);
    daveRecord(&world, WASABI, 8);
    daveRecord(&world, STAMINA, 0.5f);
    CHECK(maintain() && active == (service | DAVE_SPEED) && running == (DAVE_PATIENCE | DAVE_WASABI | DAVE_STAMINA));
    CHECK(writes == 2 && stops == 2 && requested == preset);
    observe();
    command(DAVE_LOCK | TIPS, true, 0, true);
    world.report++;
    world.value[TIPS] = 0;
    CHECK(maintain() && !locked && writes == 2 && (releases & LOST_REPORT));
    observe();

    world = (DaveFrame){0};
    clockRate = 1;
    CHECK(maintain() && !active && !running && !locked);
    observe();
    world = diving(35, 2);
    CHECK(maintain() && active == (diveAll | DAVE_SPEED) && starts == 3 && writes == 2);
    CHECK(world.value[ROUNDS] == 2 && !world.value[DRONES] && !world.value[TRAPS]);
    observe();
    command(DAVE_RESET, false, 0, true);
    CHECK(!hasSettings() && !running && clockRate == 1 && stops == 3);
    world = diving(36, 2);
    CHECK(maintain() && !active && !world.protected);
    observe();

    // A sole ammo patch must be released even if the next weapon cannot offer it.
    world = diving(37, 2);
    observe();
    unsigned beforeAmmo = writes;
    command(DAVE_PLAN | DAVE_AMMO, false, 1, true);
    CHECK(active == DAVE_AMMO && running == DAVE_AMMO && writes == beforeAmmo);
    command(DAVE_EDIT | ROUNDS, false, 0, true);
    CHECK(active == DAVE_AMMO && world.value[ROUNDS] == 0 && writes == beforeAmmo + 1);
    world.weapon = 0;
    world.supported &= ~DAVE_AMMO;
    world.metrics &= ~((1u << ROUNDS) | (1u << MAGAZINE));
    world.base_rounds = 0;
    CHECK(maintain() && !active && !running && requested == DAVE_AMMO);
    observe();
    command(DAVE_RESET, false, 0, true);
    CHECK(!running && !active);
    // Readings remain valid even when their debit hook is unavailable.
    world = diving(38, 2);
    world.supported &= ~(DAVE_DRONES | DAVE_TRAPS);
    world.value[DRONES] = 4;
    world.value[TRAPS] = 3;
    observe();
    CHECK(!(available(world) & (DAVE_DRONES | DAVE_TRAPS)));

    // Empty at opening: enabling DAVE_WASABI installs the debit guard without
    // conjuring wasabi. Ordinary gains and explicit edits remain native.
    world = (DaveFrame){.region = RESTAURANT, .actor = 41, .profile = 11, .saveObject = 1,
                        .max_wasabi = 20, .supported = DAVE_WASABI};
    daveRecord(&world, WASABI, 0);
    observe();
    unsigned previous = writes;
    command(DAVE_PLAN | DAVE_WASABI, false, 1, true);
    CHECK(writes == previous && world.value[WASABI] == 0 && running == DAVE_WASABI && active == DAVE_WASABI);
    world.value[WASABI] = 7;
    CHECK(maintain() && writes == previous && world.value[WASABI] == 7);
    world.value[WASABI] = 0;
    CHECK(maintain() && active == DAVE_WASABI && running == DAVE_WASABI && writes == previous);
    observe();
    command(DAVE_EDIT | WASABI, false, 7, true);
    command(DAVE_EDIT | WASABI, false, 0, true);
    CHECK(maintain() && active == DAVE_WASABI && running == DAVE_WASABI && writes == previous + 2);
    world.supported |= DAVE_STAMINA;
    daveRecord(&world, STAMINA, 0.5f);
    observe();
    command(DAVE_PLAN | DAVE_WASABI | DAVE_STAMINA, false, 1, true);
    command(DAVE_EDIT | STAMINA, false, 0, true);
    CHECK(maintain() && active == (DAVE_WASABI | DAVE_STAMINA) && world.value[STAMINA] == 0 && writes == previous + 3);
    command(DAVE_RESET, false, 0, true);
    CHECK(!running && !active);
    CHECK(reset());
    sharedRules();
    oneShots();
    replacedSave();
    savedLocks();
    disconnectedSave();
    weightAndCapacity();
    unlimitedTools();
    fixedMenu();
    world = diving(36, 2);
    // A failed release is a hard stop, never permission to try a new owner.
    command(DAVE_PLAN | DAVE_OXYGEN, false, 1, true);
    refuseRelease = true;
    unsigned beforeStarts = starts, beforeStops = stops;
    world = diving(37, 2);
    CHECK(!maintain() && !world.protected && starts == beforeStarts && stops == beforeStops + 1);
    return 0;
}
