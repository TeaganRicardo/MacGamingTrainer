#include "DaveRuntime.h"
#include <assert.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

static DaveFrame frame = {
    .region = DIVING, .actor = 1, .weapon = 1, .accessory = 101, .profile = 7, .saveObject = 1, .base_rounds = 6,
    .buffs = 22, .supported = DAVE_TOOLS | DAVE_WEIGHT | DAVE_STEALTH | DAVE_CATCH | DAVE_HARPOON | DAVE_FREEZE | DAVE_AMMO | DAVE_DRONES | DAVE_TRAPS,
    .metrics = ((1u << METRIC_COUNT) - 1) & ~((1u << STAMINA) | (1u << WASABI) | (1u << SERVING) | (1u << LIKES) |
        (1u << CHARM) | (1u << TIPS) | (1u << OTHER_SALES) | (1u << ITEMS)),
    .value = {[AIR] = 40, [CAPACITY] = 90, [SPEED] = 1, [ROUNDS] = 4, [MAGAZINE] = 6,
              [SWIM] = 1, [HIT_GRACE] = 2, [BREATH_TIME] = 1, [LOAD_LIMIT] = 185, [LOOT_PRICE] = 1,
              [CARGO_PRICE] = 1, [GOLD] = 100, [BEI] = 7, [BATTERY] = 75, [POWER] = 1}
};
static DaveFrame unloadedFrame;
static int delay_scale;
static bool loading;
// The in-process Host fixture can suspend the game-thread consumer without
// suspending Core's main queue, including when a mailbox event requests it.
bool fixtureGameThreadAvailable(void) { return !loading; }
static const DaveFlags sharable = DAVE_MONEY_MULT | DAVE_ITEM_MULT | DAVE_NO_CONSUME | DAVE_DENSITY;
static DaveFlags shared;
static float moneyNow = 1, itemsNow = 1;
static int32_t ore = 4;
static int jobs, refusals, menuPortions = 2;
static DaveFrame readFrame(DaveFlags locks) {
    (void)locks;
    DaveFrame f = frame;
    f.sharable = sharable;
    f.shared = shared;
    f.moneyRate = moneyNow;
    f.itemRate = itemsNow;
    f.actions = DAVE_STORAGE | DAVE_CROPS;
    return f;
}
// Once this file exists, another save is loaded for the next count only. Any text
// in the file means that the game cannot say yet which save that is.
static bool visiting;
static int saveReads;
static DaveFrame readSave(void) {
    ++saveReads;
    const char *path = getenv("MGT_DAVE_FIXTURE_VISITED");
    FILE *file = path ? fopen(path, "r") : NULL;
    bool unnamed = file && fgetc(file) != EOF;
    visiting = file != NULL;
    if (file) { fclose(file); unlink(path); }
    return (DaveFrame){.profile = unnamed ? 0 : frame.profile, .saveObject = unnamed ? 0 : frame.saveObject + visiting,
                       .saveUnloaded = frame.saveUnloaded};
}
static int switches, valueEdits;
static bool refuseProtection;
static bool protect(uint64_t diver, DaveFlags bit, bool enabled) {
    if (enabled && refuseProtection) return false;
    if (!enabled && (diver != frame.actor || !(frame.protected & bit))) return true;
    assert(diver == frame.actor && ((frame.protected & bit) != 0) != enabled);
    frame.protected ^= bit;
    ++switches;
    return true;
}
static bool edit(DaveFrame expected, DaveMetric key, float value) {
    assert(expected.profile == frame.profile && (frame.metrics & (1u << key)));
    uint64_t diver = expected.actor, weapon = expected.weapon;
    assert(diver == frame.actor && key != SPEED && key < METRIC_COUNT);
    if (key == ROUNDS || key == MAGAZINE) assert(weapon == frame.weapon);
    frame.value[key] = value;
    ++valueEdits;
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

static DaveFlags running;
static bool effects(DaveFrame expected, DaveFlags mask) {
    assert(frame.actor == expected.actor && !(mask & ~frame.supported));
    running = mask;
    frame.frozenFish = mask & DAVE_FREEZE ? 4 : 0;
    frame.removedStops = mask & DAVE_FREEZE ? 3 : 0;
    return true;
}

static void share(DaveFlags mask, float money, float items) {
    shared = mask & sharable;
    moneyNow = shared & DAVE_MONEY_MULT ? money : 1;
    itemsNow = shared & DAVE_ITEM_MULT ? items : 1;
}

static int farm(DaveRun action, uint32_t *changed) {
    assert(action == RIPEN_CROPS);
    *changed = 6;
    ++jobs;
    return 0;
}

// Amethyst stacks to 99. The restaurant refuses every change.
static int stock(DaveStock wanted, int32_t *before, int32_t *after) {
    *before = *after = 12;
    if (wanted.store == STORE_INGREDIENTS) { ++refusals; return 1; }
    assert(wanted.store == STORE_INVENTORY && wanted.id == 1015001);
    *before = ore;
    *after = ore = wanted.count > 99 ? 99 : wanted.count;
    return 0;
}

// Kill the worker named in this file, so nobody acknowledges the read's reply.
static void loseReader(void) {
    const char *path = getenv("MGT_DAVE_FIXTURE_READER");
    FILE *file = path ? fopen(path, "r") : NULL;
    int reader = 0;
    if (!file) return;
    if (fscanf(file, "%d", &reader) != 1) reader = 0;
    fclose(file);
    if (reader <= 1) return;
    kill(reader, SIGKILL);
    for (int attempt = 0; attempt < 500 && kill(reader, 0) == 0; ++attempt) usleep(10000);
}

int fixtureStep(int step);
// Once this file exists, another save opens right before the items are counted.
static void replaceSave(void) {
    const char *path = getenv("MGT_DAVE_FIXTURE_REPLACED");
    if (path && unlink(path) == 0) fixtureStep(34);
}

// A late save with thousands of entries crosses the mailbox in one reply.
static uint32_t counts(DaveStock *out, unsigned capacity, unsigned *count) {
    unsigned n = 0;
    loseReader();
    replaceSave();
    int32_t loaded = visiting ? 55 : ore;
    out[n++] = (DaveStock){STORE_INGREDIENTS, 1023001, 12};
    if (loaded) out[n++] = (DaveStock){STORE_INVENTORY, 1015001, loaded};
    while (n < capacity) {
        out[n] = (DaveStock){STORE_JUNGLE_ITEMS, 410000000 + (int32_t)n, 9999};
        ++n;
    }
    *count = n;
    return 1u << STORE_INGREDIENTS | 1u << STORE_INVENTORY | 1u << STORE_JUNGLE_ITEMS;
}

int fixtureStart(const char *path, char *diagnostic, size_t capacity) {
    DaveRuntime api = {readFrame, protect, edit, scale, effects, share, farm, stock, counts, readSave};
    return MGTDaveStart(path, api, diagnostic, capacity);
}

#ifdef MGT_DAVE_DIRECT_FIXTURE
#include <dispatch/dispatch.h>
static dispatch_source_t fixtureTimer;

// Once this file exists, the game drops its protection and refuses it again,
// so maintain() fails. Retire the native lease before acknowledging the
// fixture trigger: the next hot read must classify the closed route, rather
// than randomly racing the upkeep tick and its cancellation result.
static const char *failUpkeep(void) {
    const char *path = getenv("MGT_DAVE_FIXTURE_UPKEEP");
    if (!path || access(path, F_OK) != 0) return NULL;
    frame.protected = 0;
    refuseProtection = true;
    return path;
}

static void fixtureTick(void *unused) {
    (void)unused;
    const char *fault = failUpkeep();
    MGTDaveUpdate();
    if (fault) {
        MGTDaveUpdate();
        assert(unlink(fault) == 0);
    }
}

int fixtureDirectStart(const char *path, char *diagnostic, size_t capacity) {
    const char *gate = getenv("MGT_DAVE_FIXTURE_INIT");
    if (gate) {
        FILE *entered = fopen(gate, "w");
        assert(entered);
        fclose(entered);
        for (int i = 0; i < 2000 && access(gate, F_OK) == 0; ++i) usleep(10000);
    }
    int status = fixtureStart(path, diagnostic, capacity);
    if (gate && status == 0) {
        FILE *completed = fopen(getenv("MGT_DAVE_FIXTURE_STARTED"), "w");
        assert(completed);
        fclose(completed);
    }
    if (status != 0) return status;
    // Normal cold fixtures rely entirely on the shipped mailbox events.
    // Only the explicit upkeep fault needs to inject a simulated game frame.
    if (getenv("MGT_DAVE_FIXTURE_UPKEEP") && !fixtureTimer) {
        fixtureTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        if (fixtureTimer) {
            dispatch_source_set_timer(fixtureTimer, DISPATCH_TIME_NOW, 10 * NSEC_PER_MSEC, 2 * NSEC_PER_MSEC);
            dispatch_source_set_event_handler_f(fixtureTimer, fixtureTick);
            dispatch_resume(fixtureTimer);
        }
    }
    return 0;
}
#endif

int fixtureStep(int step) {
    static DaveFrame dive;
    switch (step) {
        case 1:
            if (!(frame.protected & DAVE_OXYGEN)) frame.value[AIR] -= 1;
            if (!(running & DAVE_AMMO) && frame.value[ROUNDS] > 0) frame.value[ROUNDS] -= 1;
            break;
        case 2: frame.weapon++; frame.value[ROUNDS] = 1; break;
        case 3: frame.value[SPEED] = 0; break;
        case 4: frame.value[SPEED] = 1; frame.actor++; frame.protected = 0; frame.value[AIR] = 20; break;
        case 5: delay_scale = 1; break;
        case 6: frame.value[AIR] = 0; break;
        case 7: return switches;
        case 8: return frame.protected;
        case 9: frame.protected = DAVE_OXYGEN | DAVE_DAMAGE; break;
        case 10: frame.protected = 0; break;
        case 11: if (!(running & DAVE_DRONES)) frame.value[DRONES]--; if (!(running & DAVE_TRAPS)) frame.value[TRAPS]--; break;
        case 13: return running;
        case 14:
            dive = frame;
            frame = (DaveFrame){.actor = 5, .region = BOAT, .profile = 7, .saveObject = 1,
                .metrics = (1u << GOLD) | (1u << BEI) | (1u << FLAME) | (1u << RESEARCH) |
                           (1u << TRUST) | (1u << FOLLOWERS) | (1u << SPEED),
                .value = {[GOLD] = 111, [BEI] = 100, [SPEED] = 1}};
            break;
        case 15:
            frame.actor = (UINT64_C(7) << 32) | 5; frame.region = RESTAURANT; frame.report = 44;
            frame.metrics |= (1u << WASABI) | (1u << STAMINA) | (1u << LIKES) | (1u << SERVING);
            frame.metrics |= (1u << CHARM) | (1u << TIPS) | (1u << OTHER_SALES);
            frame.supported = DAVE_PATIENCE | DAVE_WASABI | DAVE_MENU | DAVE_STAMINA;
            frame.value[WASABI] = 5; frame.max_wasabi = 12;
            frame.value[STAMINA] = 1; frame.value[SERVING] = 100;
            break;
        case 16:
            if (!(running & DAVE_WASABI)) frame.value[WASABI]--;
            if (!(running & DAVE_STAMINA)) frame.value[STAMINA] -= 0.25f;
            break;
        case 17: return (int)(frame.value[WASABI] * 1000 + frame.value[STAMINA] * 100);
        case 18: frame = dive; break;
        case 19: frame.profile++; frame.value[GOLD] = 200; break;
        case 20: return (int)frame.value[GOLD];
        case 21: frame.report++; frame.value[TIPS] = 14; break;
        case 22: if (!(running & DAVE_TOOLS)) frame.value[BATTERY] -= 10; break;
        case 23:
            frame.accessory++;
            frame.metrics &= ~(1u << ITEMS);
            frame.value[ITEMS] = 0;
            daveRecord(&frame, BATTERY, 25);
            break;
        case 24: return (int)frame.value[BATTERY];
        case 25: frame.value[GOLD] -= 12; break;
        case 26: return (int)(moneyNow * 10000 + itemsNow * 100);
        case 27: return jobs;
        case 28: ore = 0; break;
        case 29: return ore;
        case 30: return refusals;
        // A loading game starts nothing it was sent.
        case 31: loading = true; break;
        case 32: loading = false; break;
        case 33: ore = 9; break;
        // Another save opens, with its own items and a character that has its own buffs.
        case 34: frame.saveObject++; frame.buffs++; frame.value[POWER] = 1; ore = 9; break;
        // Unloading a save can precede reusing its object with other data.
        case 35: unloadedFrame = frame; frame = (DaveFrame){.saveUnloaded = true}; break;
        case 36: frame = unloadedFrame; frame.value[GOLD] = 200; break;
        case 37:
            frame.accessory++;
            frame.metrics &= ~(1u << BATTERY);
            frame.value[BATTERY] = 0;
            daveRecord(&frame, ITEMS, 1);
            break;
        case 38:
            if (!(running & DAVE_TOOLS) && --frame.value[ITEMS] == 0) {
                frame.metrics &= ~(1u << ITEMS);
                frame.accessory = 0;
            }
            break;
        case 39: return (int)frame.value[ITEMS];
        case 41: return valueEdits;
        case 42: frame.metrics &= ~(1u << SWIM); frame.value[SWIM] = 0; break;
        case 43: daveRecord(&frame, SWIM, 1.3f); break;
        case 44: frame.speedBlocked = true; break;
        case 45: frame.speedBlocked = false; break;
        // Restaurant room is loaded but Main service has not opened. This
        // is the profile fallback actor, not the composite staff owner.
        case 46: frame.region = RESTAURANT; frame.actor = frame.profile; break;
        case 47: return saveReads;
        case 40: return (running & DAVE_MENU) ? menuPortions : --menuPortions;
        case 12: return (int)(frame.value[DRONES] * 100 + frame.value[TRAPS]);
    }
    if (!loading) MGTDaveUpdate();
    return (int)frame.value[AIR] * 10000 + frame.value[ROUNDS] * 100 + (int)(frame.value[SPEED] * 10);
}
