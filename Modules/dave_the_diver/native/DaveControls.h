#ifndef MGT_DAVE_CONTROLS_H
#define MGT_DAVE_CONTROLS_H
#include "DaveRuntime.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// Per-session control policy. The callbacks can also be supplied by an
// in-memory scene, independently of Unity and the transport.
enum {
    INVALID_PACKET = -1000, READBACK_FAILED = -1001,
    PROTECTION = DAVE_OXYGEN | DAVE_DAMAGE,
    PERIODIC = DAVE_PATIENCE | DAVE_HARPOON | DAVE_FREEZE,
    EFFECTS = DAVE_WEIGHT | DAVE_STEALTH | DAVE_CATCH | DAVE_WASABI | DAVE_PERFECT_SERVICE | PERIODIC,
    // Owned by one scene, and released with it.
    SCENE_TOGGLES = PROTECTION | EFFECTS | DAVE_AMMO | DAVE_DRONES | DAVE_TRAPS | DAVE_STAMINA | DAVE_BATTERY | DAVE_ITEMS,
    // Owned by the process. Never part of `active`.
    SHARED = DAVE_MONEY_MULT | DAVE_ITEM_MULT | DAVE_NO_CONSUME | DAVE_DENSITY,
    ACTIONS = DAVE_CROPS | DAVE_BREEDING | DAVE_STORAGE,
    TOGGLES = SCENE_TOGGLES | SHARED
};
static DaveRuntime runtime;
static DaveFlags active, requested;
static float requestedRate = 1, moneyRate = 1, itemRate = 1;
static bool deferredSpeedRelease;
static uint32_t locked, lockedReport, releases, requestedLocks, pausedLocks;
static float targetValue[METRIC_COUNT], requestedLockValue[METRIC_COUNT];
// Reasons accumulated between observations. Do not expose profile or equipment identities.
enum {
    LOST_SCENE = 1, LOST_OWNER = 2, LOST_PROTECTION = 4, LOST_WEAPON = 8, LOST_TOOL = 16,
    LOST_SPEED = 32, LOST_BUFFS = 64, LOST_CONTROL = 128, LOST_REPORT = 256
};
static bool hasSettings(void) { return active || requested || locked || requestedLocks || requestedRate != 1 || deferredSpeedRelease; }
static uint64_t actor, weapon, accessory;
static DaveRegion region;
static uint32_t ownerProfile, buffs;
static uintptr_t ownerSaveObject;
static bool extraUse;
// Only the first activation in a service may refill an empty grater. If a
// script subsequently clears it, wait for a refill or an explicit off/on.
static uint64_t wasabiService;
static uint32_t wasabiProfile;
static float minimum[METRIC_COUNT], ownedRate, ownedPower;
static const struct { DaveFlags bit; DaveMetric field; } supplies[] = {
    {DAVE_AMMO, ROUNDS}, {DAVE_DRONES, DRONES}, {DAVE_TRAPS, TRAPS},
    {DAVE_STAMINA, STAMINA}, {DAVE_BATTERY, BATTERY}, {DAVE_ITEMS, ITEMS}
};
#define SUPPLY_COUNT (sizeof(supplies) / sizeof(supplies[0]))
static DaveFrame observed;
// The save the last command saw. Releasing a scene clears `observed`, not this.
static uint64_t observedSaveToken;
static uint32_t generation;

// A receipt for this loaded save instance, not a slot ID. Lease resets and
// scene changes preserve it; another save or a new runtime cannot reuse it.
static uint64_t saveToken;
// A reset releases locks but can leave a durable plan with the worker. Watch
// its owner until the worker actually returns or the save instance ends.
static bool lockRestoreAuthorized;
static uint32_t saveProfile;
static uintptr_t saveObject;
static bool hasSave(DaveFrame f) { return f.profile && f.saveObject && !f.saveUnloaded; }

static void observeSave(DaveFrame f) {
    if (f.saveUnloaded) {
        saveProfile = 0;
        saveObject = 0;
        saveToken = 0;
        lockRestoreAuthorized = false;
        if (requestedLocks) releases |= LOST_OWNER;
        locked = requestedLocks = pausedLocks = 0;
        return;
    }
    if (!hasSave(f)) {
        locked = 0;
        return; // No numeric writes until the original owner can be confirmed.
    }
    if (f.profile == saveProfile && f.saveObject == saveObject) return;
    saveProfile = f.profile;
    saveObject = f.saveObject;
    do { arc4random_buf(&saveToken, sizeof(saveToken)); } while (!saveToken);
    lockRestoreAuthorized = false;
    if (requestedLocks) releases |= LOST_OWNER;
    locked = requestedLocks = pausedLocks = 0;
}

static bool ready(DaveFrame f) {
    if (!f.actor || f.region == NONE) return false;
    if (f.region != DIVING) return f.region == RESTAURANT || f.region == BOAT;
    return f.value[AIR] > 0 && f.value[AIR] <= f.value[CAPACITY] && isfinite(f.value[CAPACITY]) &&
           ((f.protected & PROTECTION) != PROTECTION ||
            (active && f.actor == actor && ((active & PROTECTION) || f.harpoonFight)));
}

static uint32_t metrics(DaveFrame f) {
    if (!ready(f)) return 0;
    if (!runtime.scale || (f.value[SPEED] != 1 && !(active & DAVE_SPEED))) f.metrics &= ~(1u << SPEED);
    if (active & DAVE_WEIGHT) f.metrics &= ~(1u << LOAD_LIMIT);
    return f.metrics;
}

static DaveFlags sceneControls(DaveFrame f) {
    if (!ready(f)) return 0;
    DaveFlags mask = f.region == DIVING ? PROTECTION & (~f.protected | active) & ~f.blockedProtection : 0;
    if (runtime.effects) mask |= f.supported & EFFECTS;
    if (f.region != RESTAURANT || !(f.metrics & (1u << WASABI)) ||
        (!f.value[WASABI] && wasabiService == f.actor && wasabiProfile == f.profile) ||
        f.max_wasabi < 1 || f.max_wasabi > 999 || !(f.value[WASABI] >= 0 && f.value[WASABI] <= f.max_wasabi))
        mask &= ~DAVE_WASABI;
    if (metrics(f) & (1u << SPEED)) mask |= DAVE_SPEED;
    if (f.buffs && (metrics(f) & (1u << POWER))) mask |= DAVE_POWER;
    if (f.region != RESTAURANT) mask &= ~DAVE_PERFECT_SERVICE;
    for (size_t i = 0; i < SUPPLY_COUNT; i++) {
        DaveMetric key = supplies[i].field;
        DaveFlags bit = supplies[i].bit;
        if ((key == ROUNDS && !f.weapon) || ((key == BATTERY || key == ITEMS) && !f.accessory)) continue;
        if ((f.metrics & (1u << key)) && (f.value[key] > 0 || (active & bit))) mask |= bit;
    }
    return mask;
}

static DaveFlags available(DaveFrame f) {
    return sceneControls(f) | (runtime.share ? f.sharable & SHARED : 0) | (f.actions & ACTIONS);
}

static bool sameScene(DaveFrame f, DaveFrame previous) {
    return f.region == previous.region && f.actor == previous.actor && f.profile == previous.profile &&
           f.saveObject == previous.saveObject;
}

static void own(DaveFrame f) {
    actor = f.actor;
    region = f.region;
    ownerProfile = f.profile;
    ownerSaveObject = f.saveObject;
}

// The last consumable would otherwise be removed from its slot immediately.
// Only take back a temporary second use from the original, unchanged stack.
static bool releaseExtraUse(DaveFrame frame) {
    if (!extraUse || frame.accessory != accessory || !(frame.metrics & (1u << ITEMS)) || frame.value[ITEMS] != 2)
        return true;
    if (!runtime.edit(frame, ITEMS, 1)) return false;
    DaveFrame after = runtime.read(DAVE_ITEMS);
    return sameScene(after, frame) && after.accessory == accessory &&
           (after.metrics & (1u << ITEMS)) && after.value[ITEMS] == 1;
}

static bool releaseCurrent(void) {
    bool ok = true;
    if (active) {
        DaveFrame frame = runtime.read(0);
        if ((active & DAVE_SPEED) && frame.value[SPEED] == ownedRate) {
            if (frame.speedBlocked) deferredSpeedRelease = true;
            else ok &= runtime.scale(1);
        }
        if (active & EFFECTS) ok &= runtime.effects(frame, 0);
        if (active & DAVE_OXYGEN) ok &= runtime.protect(actor, DAVE_OXYGEN, false);
        if (active & DAVE_DAMAGE) ok &= runtime.protect(actor, DAVE_DAMAGE, false);
        if (frame.actor == actor && frame.region == region && frame.profile == ownerProfile && frame.saveObject == ownerSaveObject) {
            if ((active & DAVE_POWER) && frame.buffs == buffs) ok &= runtime.edit(frame, POWER, 1);
            if (active & DAVE_ITEMS) ok &= releaseExtraUse(frame);
        }
    }
    active = 0;
    locked = 0;
    pausedLocks = 0;
    extraUse = false;
    observed = (DaveFrame){0};
    return ok;
}

static bool reset(void) {
    requested = 0;
    requestedLocks = 0;
    pausedLocks = 0;
    wasabiService = 0;
    requestedRate = 1;
    releases = 0;
    if (runtime.share) runtime.share(0, 1, 1);
    return releaseCurrent();
}

// The game recomputes these values from a relative offset or a fraction.
// Keep counts and balances exact even at the top of their allowed range.
static bool matches(DaveMetric key, float a, float b) {
    if (key == BATTERY) return fabsf(a - b) <= 0.0001f;
    if (key == STAMINA) return fabsf(a - b) <= 0.000001f;
    if (key == LOAD_LIMIT) return fabsf(a - b) <= 0.001f;
    return a == b;
}

static bool sameSource(DaveMetric key, DaveFrame current, DaveFrame previous) {
    switch (key) {
        case TIPS: case OTHER_SALES: return current.report && current.report == previous.report;
        case ROUNDS: case MAGAZINE: return current.weapon && current.weapon == previous.weapon;
        case POWER: return current.buffs && current.buffs == previous.buffs;
        case BATTERY: case ITEMS: return current.accessory && current.accessory == previous.accessory;
        default: return true;
    }
}

static bool toggle(DaveFlags bit, bool enable, DaveFrame f) {
    if (enable == ((active & bit) != 0)) return true;
    if (!active && !locked) own(f);
    DaveFlags next = enable ? active | bit : active & ~bit;
    if (bit & PROTECTION) {
        if (!runtime.protect(f.actor, bit, enable)) return false;
    } else if (bit & EFFECTS) {
        // An empty kitchen cannot start cooking. Refill once through the
        // normal UI-aware game method. Never repeat an unconfirmed edit.
        if (enable && bit == DAVE_WASABI) {
            wasabiService = f.actor;
            wasabiProfile = f.profile;
        }
        if (enable && bit == DAVE_WASABI && f.value[WASABI] == 0) {
            if (!runtime.edit(f, WASABI, f.max_wasabi)) return false;
            DaveFrame after = runtime.read(DAVE_WASABI);
            if (!sameScene(after, f) || !(after.supported & DAVE_WASABI) ||
                after.max_wasabi != f.max_wasabi || after.value[WASABI] != f.max_wasabi) return false;
            f = after;
        }
        if (!runtime.effects(f, next & EFFECTS)) return false;
    } else if (!enable && bit == DAVE_ITEMS) {
        if (!releaseExtraUse(f)) return false;
        extraUse = false;
    } else if (enable) {
        if (bit == DAVE_AMMO) weapon = f.weapon;
        if (bit == DAVE_BATTERY || bit == DAVE_ITEMS) accessory = f.accessory;
        if (bit == DAVE_ITEMS && f.value[ITEMS] == 1) {
            if (!runtime.edit(f, ITEMS, 2)) return false;
            DaveFrame after = runtime.read(DAVE_ITEMS);
            if (!sameScene(after, f) || !sameSource(ITEMS, after, f) ||
                !(after.metrics & (1u << ITEMS)) || after.value[ITEMS] != 2) return false;
            f.value[ITEMS] = 2;
            extraUse = true;
        }
        for (size_t i = 0; i < SUPPLY_COUNT; i++) {
            DaveMetric key = supplies[i].field;
            if (bit == supplies[i].bit) minimum[key] = f.value[key];
        }
    }
    active = next;
    return true;
}

static bool canEdit(DaveFrame f, DaveMetric key, float value) {
    if (!(metrics(f) & observed.metrics & (1u << key)) || !isfinite(value) || !sameScene(f, observed)) return false;
    if ((hasSave(f) && saveToken != observedSaveToken) || !sameSource(key, f, observed) ||
        ((f.readOnly | observed.readOnly) & (1u << key))) return false;
    bool whole = truncf(value) == value;
    switch (key) {
        case AIR: return whole && value >= 1 && value <= f.value[CAPACITY];
        case CAPACITY: return whole && value >= f.value[AIR] && value <= 9999;
        case ROUNDS: return whole && value >= ((active & DAVE_AMMO) ? 1 : 0) && value <= f.value[MAGAZINE];
        case MAGAZINE: return whole && value >= f.base_rounds && value >= f.value[ROUNDS] && value <= 999;
        case DRONES: case TRAPS:
            return whole && value <= 99 && value >= ((active & (key == DRONES ? DAVE_DRONES : DAVE_TRAPS)) ? 1 : 0);
        case SWIM: case SPEED: return value >= 0.1f && value <= 5;
        case POWER: return value >= 0.1f && value <= 100;
        case ITEMS: return whole && value >= ((active & DAVE_ITEMS) ? 2 : 1) && value <= 99;
        case DEPTH: return value >= 0 && value <= 1000;
        case HIT_GRACE: return value >= 0 && value <= 60;
        case BREATH_TIME: case LOOT_PRICE: case CARGO_PRICE: return value >= 0.1f && value <= 10;
        case LOAD_LIMIT: return value >= 1 && value <= 9999;
        case CHARM: return whole && value >= 0 && value <= 9999;
        case GOLD: case BEI: case FOLLOWERS: case TIPS: case OTHER_SALES: return whole && value >= 0 && value <= 9999999;
        case FLAME: case RESEARCH: case TRUST: case LIKES: return whole && value >= 0 && value <= 999999;
        case WASABI: return whole && value >= ((active & DAVE_WASABI) ? 1 : 0) && value <= f.max_wasabi;
        case STAMINA: return value >= ((active & DAVE_STAMINA) ? 0.01f : 0) && value <= 1;
        case BATTERY: return value >= ((active & DAVE_BATTERY) ? 0.01f : 0) && value <= 100;
        case SERVING: return value >= 1 && value <= 9999;
        default: return false;
    }
}

static bool edit(DaveFrame f, DaveMetric key, float value) {
    if (key == POWER) {
        if (f.value[key] == value) return true;
        if (!runtime.edit(f, key, value)) return false;
        own(f);
        buffs = f.buffs;
        ownedPower = value;
        if (value == 1) active &= ~DAVE_POWER;
        else active |= DAVE_POWER;
        return true;
    }
    if (key == SPEED) {
        if (f.value[key] == value) return true;
        if (!runtime.scale(value)) return false;
        deferredSpeedRelease = false;
        own(f);
        ownedRate = value;
        if (value == 1) active &= ~DAVE_SPEED;
        else active |= DAVE_SPEED;
        return true;
    }
    if (!matches(key, f.value[key], value) && !runtime.edit(f, key, value)) return false;
    if (key == ITEMS) extraUse = false;
    for (size_t i = 0; i < SUPPLY_COUNT; i++)
        if (key == supplies[i].field && (active & supplies[i].bit)) minimum[key] = value;
    return true;
}

// Supply and vital cards share their gameplay toggle. Other numeric locks
// restore only for the same confirmed save instance.
static bool canLock(DaveMetric key) {
    if (key == WASABI || key == SPEED || key == AIR || key == CAPACITY || key == MAGAZINE) return false;
    for (size_t i = 0; i < SUPPLY_COUNT; ++i)
        if (key == supplies[i].field) return false;
    return true;
}

static bool validLockValue(DaveMetric key, float value) {
    if (!canLock(key) || !isfinite(value)) return false;
    bool whole = truncf(value) == value;
    switch (key) {
        case SWIM: return value >= 0.1f && value <= 5;
        case POWER: return value >= 0.1f && value <= 100;
        case DEPTH: return value >= 0 && value <= 1000;
        case HIT_GRACE: return value >= 0 && value <= 60;
        case BREATH_TIME: case LOOT_PRICE: case CARGO_PRICE: return value >= 0.1f && value <= 10;
        case LOAD_LIMIT: case SERVING: return value >= 1 && value <= 9999;
        case CHARM: return whole && value >= 0 && value <= 9999;
        case GOLD: case BEI: case FOLLOWERS: case TIPS: case OTHER_SALES:
            return whole && value >= 0 && value <= 9999999;
        case FLAME: case RESEARCH: case TRUST: case LIKES:
            return whole && value >= 0 && value <= 999999;
        default: return false;
    }
}

static bool canApplyLock(DaveFrame f, DaveMetric key, float value) {
    uint32_t bit = 1u << key;
    if (!hasSave(f) || !validLockValue(key, value) || !(metrics(f) & bit) || (f.readOnly & bit)) return false;
    if (key == LOAD_LIMIT && (active & DAVE_WEIGHT)) return false;
    if (key == POWER && !f.buffs) return false;
    if ((key == TIPS || key == OTHER_SALES) && !f.report) return false;
    return true;
}

static bool pendingLockReady(DaveFrame f) {
    uint32_t pending = requestedLocks & ~locked & ~pausedLocks;
    for (DaveMetric key = 0; key < METRIC_COUNT && pending; ++key) {
        uint32_t bit = 1u << key;
        if (!(pending & bit)) continue;
        pending &= ~bit;
        if (canApplyLock(f, key, requestedLockValue[key])) return true;
    }
    return false;
}

static bool lockField(DaveFrame f, DaveMetric key, bool enable) {
    uint32_t bit = 1u << key;
    if (!hasSave(f) || saveToken != observedSaveToken || !canLock(key) ||
        !sameScene(f, observed) || !sameSource(key, f, observed)) return false;
    if (!enable) {
        locked &= ~bit;
        requestedLocks &= ~bit;
        if (!requestedLocks) lockRestoreAuthorized = false;
        pausedLocks &= ~bit;
        return true;
    }
    if (!canEdit(f, key, f.value[key]) || !matches(key, observed.value[key], f.value[key])) return false;
    if (!active && !locked) own(f);
    if (key == TIPS || key == OTHER_SALES) lockedReport = f.report;
    if (key == POWER) buffs = f.buffs;
    targetValue[key] = f.value[key];
    requestedLockValue[key] = f.value[key];
    requestedLocks |= bit;
    lockRestoreAuthorized = true;
    pausedLocks &= ~bit;
    locked |= bit;
    return true;
}

static bool keepValues(DaveFrame f) {
    for (DaveMetric key = 0; key < METRIC_COUNT && locked; ++key) {
        uint32_t bit = 1u << key;
        if (!(locked & bit)) continue;
        if ((key == TIPS || key == OTHER_SALES) && f.report != lockedReport) {
            locked &= ~bit;
            pausedLocks |= bit;
            releases |= LOST_REPORT;
            continue;
        }
        if (!(f.metrics & bit) || (f.readOnly & bit) || (key == LOAD_LIMIT && (active & DAVE_WEIGHT)) ||
            (key == POWER && f.buffs != buffs)) {
            locked &= ~bit;
            pausedLocks |= bit;
            releases |= LOST_CONTROL;
            continue;
        }
        if (matches(key, f.value[key], targetValue[key])) continue;
        if (!edit(f, key, targetValue[key])) return false;
        DaveFrame after = runtime.read(0);
        if (!sameScene(after, f) || !sameSource(key, after, f) || !(after.metrics & bit) ||
            !matches(key, after.value[key], targetValue[key])) return false;
        f = after;
    }
    return true;
}

// Switches, Time Warp and saved numeric locks reapply whenever their owner is ready.
static bool applyPlan(DaveFrame f) {
    observeSave(f);
    if (!ready(f)) return true;
    DaveFlags changes = (active & SCENE_TOGGLES) ^ (requested & sceneControls(f));
    if (changes & requested & DAVE_WEIGHT) {
        locked &= ~(1u << LOAD_LIMIT);
        pausedLocks |= 1u << LOAD_LIMIT;
    }
    while (changes) {
        DaveFlags bit = changes & (0u - changes);
        changes &= ~bit;
        if (!toggle(bit, (requested & bit) != 0, f)) return false;
    }
    if (!f.speedBlocked && (metrics(f) & (1u << SPEED)) && f.value[SPEED] != requestedRate &&
        (requestedRate != 1 || (active & DAVE_SPEED))) {
        if (!edit(f, SPEED, requestedRate)) return false;
    }
    for (DaveMetric key = 0; key < METRIC_COUNT && (requestedLocks & ~locked & ~pausedLocks); ++key) {
        uint32_t bit = 1u << key;
        if (!(requestedLocks & bit) || (locked & bit) || (pausedLocks & bit) ||
            !canApplyLock(f, key, requestedLockValue[key])) continue;
        if (!active && !locked) own(f);
        float wanted = requestedLockValue[key];
        bool changed = !matches(key, f.value[key], wanted);
        if (!edit(f, key, wanted)) return false;
        if (changed) {
            DaveFrame after = runtime.read(0);
            if (!sameScene(after, f) || !sameSource(key, after, f) ||
                !(after.metrics & bit) || !matches(key, after.value[key], wanted)) return false;
            f = after;
        } else if (key == POWER) {
            buffs = f.buffs;
            if (wanted != 1) {
                active |= DAVE_POWER;
                ownedPower = wanted;
            }
        }
        if (key == TIPS || key == OTHER_SALES) lockedReport = f.report;
        if (key == POWER) buffs = f.buffs;
        targetValue[key] = wanted;
        locked |= bit;
    }
    return true;
}

static bool maintain(void) {
    if (!active && !locked && !(requested & SCENE_TOGGLES) && !requestedLocks && requestedRate == 1 && !deferredSpeedRelease) {
        if (lockRestoreAuthorized) observeSave(runtime.readSave());
        return true;
    }
    DaveFlags watch = active | (requested & SCENE_TOGGLES) | (requestedRate != 1 || deferredSpeedRelease ? DAVE_SPEED : 0);
    DaveFrame f = runtime.read((locked || requestedLocks) ? 0 : watch);
    observeSave(f);
    // A story lock can outlast the session. Only release a controller that
    // is still ours, and never retry a removal with an unknown result.
    if (deferredSpeedRelease && !f.speedBlocked) {
        deferredSpeedRelease = false;
        if (f.value[SPEED] == ownedRate && !runtime.scale(1)) return false;
        if (!hasSettings()) return true;
        f = runtime.read((locked || requestedLocks) ? 0 : watch);
    }
    if ((active || locked) && (f.region != region || f.actor != actor || !ready(f) || f.profile != ownerProfile ||
                              f.saveObject != ownerSaveObject)) {
        releases |= !ready(f) || f.region != region ? LOST_SCENE : LOST_OWNER;
        if (!releaseCurrent()) return false;
        // Two valid owners can follow each other without an empty frame.
        // Re-read after release: the old guards, clock and supply floors no
        // longer describe this scene. applyPlan still checks entry protection.
        if (!(requested & SCENE_TOGGLES) && requestedRate == 1 && !requestedLocks) return true;
        return applyPlan(runtime.read(0));
    }
    if (!ready(f)) return true;
    if ((active & DAVE_SPEED) && f.value[SPEED] != ownedRate) {
        active &= ~DAVE_SPEED;
        releases |= LOST_SPEED;
    }
    if ((active & DAVE_POWER) && (f.buffs != buffs || f.value[POWER] != ownedPower)) {
        if (f.buffs == buffs && !runtime.edit(f, POWER, 1)) return false;
        active &= ~DAVE_POWER;
        if (locked & (1u << POWER)) pausedLocks |= 1u << POWER;
        locked &= ~(1u << POWER);
        releases |= LOST_BUFFS;
    }
    if (active & PROTECTION & (~f.protected | f.blockedProtection)) releases |= LOST_PROTECTION;
    active &= ~PROTECTION | (f.protected & ~f.blockedProtection);
    if ((active & DAVE_AMMO) && (f.weapon != weapon || minimum[ROUNDS] > f.value[MAGAZINE])) {
        active &= ~DAVE_AMMO;
        releases |= LOST_WEAPON;
    }
    if ((active & (DAVE_BATTERY | DAVE_ITEMS)) && f.accessory != accessory) {
        active &= ~(DAVE_BATTERY | DAVE_ITEMS);
        releases |= LOST_TOOL;
    }
    if (!(f.metrics & (1u << ITEMS)) || f.value[ITEMS] <= 0) active &= ~DAVE_ITEMS;
    if (!(active & DAVE_ITEMS)) extraUse = false;
    DaveFlags effects = active & EFFECTS;
    DaveFlags mask = sceneControls(f);
    if (active & ~mask) releases |= LOST_CONTROL;
    active &= mask;
    DaveFlags remaining = active & EFFECTS;
    if ((effects != remaining || (remaining & PERIODIC)) &&
        !runtime.effects(f, remaining)) return false;
    for (size_t i = 0; i < SUPPLY_COUNT; i++) {
        DaveMetric key = supplies[i].field;
        if (!(active & supplies[i].bit) || f.value[key] >= minimum[key] ||
            matches(key, f.value[key], minimum[key])) continue;
        if (!runtime.edit(f, key, minimum[key])) return false;
        DaveFrame after = runtime.read(supplies[i].bit);
        if (!sameScene(after, f) || !sameSource(key, after, f) ||
            !(after.metrics & (1u << key)) || !matches(key, after.value[key], minimum[key])) {
            active &= ~supplies[i].bit;
            return false;
        }
    }
    if (!keepValues(f)) return false;
    if ((active & DAVE_SPEED) && f.renewSpeed && requestedRate == ownedRate && !runtime.scale(ownedRate)) return false;
    if ((requested & mask & ~active) || (requestedRate != 1 && !(active & DAVE_SPEED)) ||
        ((active & DAVE_SPEED) && requestedRate != ownedRate) || pendingLockReady(f)) return applyPlan(f);
    return true;
}

static uint32_t bits(float number) {
    uint32_t raw;
    memcpy(&raw, &number, sizeof(raw));
    return raw;
}

static uint32_t word(const uint8_t *packet, unsigned index) {
    uint32_t raw;
    memcpy(&raw, packet + 4 * index, sizeof(raw));
    return raw;
}

static float fromBits(uint32_t raw) {
    float value;
    memcpy(&value, &raw, sizeof(value));
    return value;
}

static DaveFlags runAvailability(DaveRun action) { return action == BREED_FISH ? DAVE_BREEDING : DAVE_CROPS; }

// Little-endian Dave payload. Keep this private format in sync with DavePacket.swift.
// tag, enable, 0, 0, action, value, first, second.
//   plan:  value = game speed, first and second = money and item rates;
//          optional lock mask, save receipt (low/high), then values in metric order
//   edit:  value = the new number        lock: enable
//   reset: enable discards the saved-lock receipt; disconnect/lease reset retains it
//   stock: action holds the store, first = item, second = count
// Each unsigned 32-bit reply field needs at most ten digits and a separator.
enum {
    DAVE_PACKET_TAG = 0xdb, DAVE_PACKET_BYTES = 20, DAVE_REPLY_HEADER = 27,
    DAVE_REPLY_BYTES = 12 * (DAVE_REPLY_HEADER + 1 + METRIC_COUNT)
};

static bool validPacket(const uint8_t *packet, size_t size) {
    return size == DAVE_PACKET_BYTES && packet[0] == DAVE_PACKET_TAG && packet[1] <= 1 && !packet[2] && !packet[3];
}

static bool validRate(float value) { return value >= 1 && value <= 100; }

static int daveCommand(const uint8_t *packet, size_t size, char reply[DAVE_REPLY_BYTES], size_t *written) {
    if (size < DAVE_PACKET_BYTES || packet[0] != DAVE_PACKET_TAG || packet[1] > 1 || packet[2] || packet[3])
        return INVALID_PACKET;
    bool enable = packet[1];
    DaveFlags action = word(packet, 1);
    float value = fromBits(word(packet, 2));
    uint32_t first = word(packet, 3), second = word(packet, 4);
    bool numeric = (action & DAVE_EDIT) != 0, locking = (action & DAVE_LOCK) != 0;
    bool plan = (action & DAVE_PLAN) != 0, running = (action & DAVE_RUN) != 0, stocking = (action & DAVE_STOCK) != 0;
    if (numeric + locking + plan + running + stocking > 1) return INVALID_PACKET;
    if (!plan && size != DAVE_PACKET_BYTES) return INVALID_PACKET;
    DaveMetric key = (DaveMetric)(action & ~(DAVE_EDIT | DAVE_LOCK));
    DaveRun job = (DaveRun)(action & ~DAVE_RUN);
    DaveStock wanted = {action & ~DAVE_STOCK, (int32_t)first, (int32_t)second};
    if (!plan && !stocking && (first || second)) return INVALID_PACKET;
    if (enable && !locking && action != DAVE_RESET) return INVALID_PACKET;
    uint32_t planLocks = 0;
    uint64_t planToken = 0;
    float planLockValues[METRIC_COUNT] = {0};
    if (plan) {
        if ((action & ~(DAVE_PLAN | TOGGLES)) || !(value >= 0.1f && value <= 5) ||
            !validRate(fromBits(first)) || !validRate(fromBits(second))) return INVALID_PACKET;
        if (size != DAVE_PACKET_BYTES) {
            if (size < DAVE_PACKET_BYTES + 12) return INVALID_PACKET;
            planLocks = word(packet, 5);
            planToken = word(packet, 6) | ((uint64_t)word(packet, 7) << 32);
            if (!planLocks || !planToken) return INVALID_PACKET;
            uint32_t remaining = planLocks;
            size_t count = 0;
            for (DaveMetric lockKey = 0; lockKey < METRIC_COUNT; ++lockKey) {
                uint32_t bit = 1u << lockKey;
                if (!(planLocks & bit)) continue;
                if (!canLock(lockKey)) return INVALID_PACKET;
                remaining &= ~bit;
                ++count;
            }
            if (remaining != 0 || size != DAVE_PACKET_BYTES + 12 + 4 * count) return INVALID_PACKET;
            size_t index = 0;
            for (DaveMetric lockKey = 0; lockKey < METRIC_COUNT; ++lockKey) {
                if (!(planLocks & (1u << lockKey))) continue;
                float lockValue = fromBits(word(packet, 8 + (unsigned)index));
                if (!validLockValue(lockKey, lockValue)) return INVALID_PACKET;
                planLockValues[lockKey] = lockValue;
                ++index;
            }
        }
    } else if (numeric || locking) {
        if (key >= METRIC_COUNT || key == SPEED || (numeric && !isfinite(value)) ||
            (locking && (!canLock(key) || bits(value)))) return INVALID_PACKET;
    } else if (bits(value)) {
        return INVALID_PACKET;
    } else if (running) {
        if (job < WATER_CROPS || job >= RUN_COUNT) return INVALID_PACKET;
    } else if (stocking) {
        if (wanted.store >= STORE_COUNT || wanted.id <= 0 || wanted.count < 0 || wanted.count > DAVE_STOCK_LIMIT)
            return INVALID_PACKET;
    } else if (action && action != DAVE_RESET) return INVALID_PACKET;

    DaveFrame frame = runtime.read(0);
    observeSave(frame);
    bool accepted = true, ok = true;
    uint32_t results[2] = {0};
    if (numeric) {
        accepted = canEdit(frame, key, value);
        if (accepted) {
            ok = edit(frame, key, value);
            if (ok && (locked & (1u << key))) {
                targetValue[key] = value;
                requestedLockValue[key] = value;
            }
        }
    } else if (locking) {
        accepted = lockField(frame, key, enable);
    } else if (running) {
        int outcome = runtime.run && (frame.actions & runAvailability(job)) ? runtime.run(job, &results[0]) : 1;
        accepted = outcome == 0;
        ok = outcome >= 0;
    } else if (stocking) {
        int32_t before = 0, after = 0;
        // The count was chosen from one save's items. Never write it to another save.
        bool allowed = (frame.actions & DAVE_STORAGE) && hasSave(frame) &&
                       saveToken == observedSaveToken;
        int outcome = runtime.stock && allowed ? runtime.stock(wanted, &before, &after) : 1;
        accepted = outcome == 0;
        ok = outcome >= 0;
        results[0] = (uint32_t)before;
        results[1] = (uint32_t)after;
    } else if (action == DAVE_RESET) {
        if (enable) lockRestoreAuthorized = false;
        moneyRate = itemRate = 1;
        ok = reset();
    } else if (plan) {
        requested = action & TOGGLES;
        if (!(requested & DAVE_WASABI)) wasabiService = 0;
        requestedRate = value;
        moneyRate = fromBits(first);
        itemRate = fromBits(second);
        if (!lockRestoreAuthorized || planToken != saveToken) planLocks = 0;
        requestedLocks = planLocks;
        lockRestoreAuthorized = planLocks != 0;
        pausedLocks = 0;
        for (DaveMetric lockKey = 0; lockKey < METRIC_COUNT; ++lockKey) {
            uint32_t bit = 1u << lockKey;
            if (planLocks & bit) {
                if ((locked & bit) && !matches(lockKey, targetValue[lockKey], planLockValues[lockKey]))
                    locked &= ~bit;
                requestedLockValue[lockKey] = planLockValues[lockKey];
            } else {
                locked &= ~bit;
            }
        }
        if (runtime.share) runtime.share(requested & SHARED, moneyRate, itemRate);
        ok = applyPlan(frame);
    }
    DaveFrame next = action ? runtime.read(0) : frame;
    // A refill from zero can make an armed supply eligible. Start it only
    // after the new amount has been verified on the original stack. This
    // changes the floor, not the amount, and never replays the edit.
    if (ok && numeric && accepted && value > 0 && frame.value[key] == 0 &&
        sameScene(next, frame) && sameSource(key, next, frame) && matches(key, next.value[key], value)) {
        for (size_t i = 0; i < SUPPLY_COUNT; ++i) {
            DaveFlags bit = supplies[i].bit;
            if (key == supplies[i].field && key != ITEMS && (requested & ~active & bit & sceneControls(next))) {
                ok = toggle(bit, true, next);
                break;
            }
        }
    }
    observeSave(next);
    uint64_t nextSaveToken = hasSave(next) ? saveToken : 0;
    if (!sameScene(next, observed) || next.weapon != observed.weapon ||
        next.accessory != observed.accessory || next.report != observed.report || next.buffs != observed.buffs ||
        nextSaveToken != observedSaveToken) ++generation;
    observed = next;
    observedSaveToken = nextSaveToken;
    DaveFlags mask = available(observed), shared = observed.shared & SHARED;
    uint32_t fields = metrics(observed);
    if (!ok || (active & ~mask) || (active & PROTECTION & ~observed.protected) ||
        shared != (requested & SHARED & mask) ||
        ((shared & DAVE_MONEY_MULT) && observed.moneyRate != moneyRate) ||
        ((shared & DAVE_ITEM_MULT) && observed.itemRate != itemRate) ||
        ((active & DAVE_SPEED) && observed.value[SPEED] != ownedRate) ||
        ((active & DAVE_POWER) && (observed.buffs != buffs || observed.value[POWER] != ownedPower)) ||
        ((active & DAVE_ITEMS) && (observed.accessory != accessory || observed.value[ITEMS] < 2)) ||
        (accepted && numeric && (!sameScene(observed, frame) || !sameSource(key, observed, frame) ||
                                 !(fields & (1u << key)) || !matches(key, observed.value[key], value))) ||
        (accepted && locking && ((locked & (1u << key)) != 0) != enable) ||
        (locked & (~fields | observed.readOnly)) || (active & TOGGLES & ~requested)) {
        return READBACK_FAILED;
    }
    // Keep the previous controller internally until the story lock clears.
    // The pending edit has no confirmed speed to report to the worker yet.
    if (observed.speedBlocked && observed.value[SPEED] != requestedRate) {
        mask &= ~DAVE_SPEED;
        fields &= ~(1u << SPEED);
    }
    const uint32_t header[] = {
        DAVE_PACKET_TAG, action, enable, bits(value), first, second,
        accepted, mask, (active & mask) | shared, observed.protected, fields,
        (fields & (1u << MAGAZINE)) ? (uint32_t)observed.base_rounds : 0, generation,
        fields ? (uint32_t)observed.region : 0,
        (fields & (1u << WASABI)) ? (uint32_t)observed.max_wasabi : 0,
        locked, observed.readOnly & fields, releases, requested,
        (active & DAVE_FREEZE) ? observed.frozenFish : 0,
        fields && observed.region == DIVING ? observed.removedStops : 0,
        bits((shared & DAVE_MONEY_MULT) ? observed.moneyRate : 1), bits((shared & DAVE_ITEM_MULT) ? observed.itemRate : 1),
        results[0], results[1], (uint32_t)observedSaveToken, (uint32_t)(observedSaveToken >> 32),
    };
    _Static_assert(sizeof(header) / sizeof(*header) == DAVE_REPLY_HEADER, "Dave reply header changed");
    int length = 0;
    for (unsigned i = 0; i < DAVE_REPLY_HEADER + METRIC_COUNT; ++i) {
        unsigned metric = i - DAVE_REPLY_HEADER;
        uint32_t field = i < DAVE_REPLY_HEADER ? header[i] : (fields & (1u << metric)) ? bits(observed.value[metric]) : 0;
        length += snprintf(reply + length, DAVE_REPLY_BYTES - (size_t)length, "%c%u", i ? ',' : '[', field);
    }
    releases = 0;
    reply[length++] = ']';
    *written = (size_t)length;
    return 0;
}

// tag, action, mask of readable stores, entries, then store, item and count for
// each owned item. Read-only: a full inventory needs no paging or session state.
enum { DAVE_COUNTS_BYTES = 12 * (5 + 3 * DAVE_STOCK_CAPACITY) };
static bool isCountsRequest(const uint8_t *packet, size_t size) {
    return validPacket(packet, size) && word(packet, 1) == DAVE_COUNTS;
}

static int daveCounts(const uint8_t *packet, size_t size, char reply[DAVE_COUNTS_BYTES], size_t *written) {
    if (!isCountsRequest(packet, size) || packet[1] || word(packet, 2) || word(packet, 3) || word(packet, 4))
        return INVALID_PACKET;
    static DaveStock items[DAVE_STOCK_CAPACITY];
    unsigned count = 0;
    uint32_t stores = runtime.counts ? runtime.counts(items, DAVE_STOCK_CAPACITY, &count) : 0;
    if (!stores) count = 0;
    int length = snprintf(reply, DAVE_COUNTS_BYTES, "[%u,%u,%u,%u", DAVE_PACKET_TAG, DAVE_COUNTS, stores, count);
    for (unsigned i = 0; i < count; ++i)
        length += snprintf(reply + length, DAVE_COUNTS_BYTES - (size_t)length, ",%u,%u,%u",
                           items[i].store, (uint32_t)items[i].id, (uint32_t)items[i].count);
    reply[length++] = ']';
    *written = (size_t)length;
    return 0;
}
#endif
