#include <mach-o/dyld.h>
#include <math.h>
#include <string.h>
#include "DaveRuntime.h"
#include "SupportedBuildIdentity.h"
#include "MailboxExports.h"

#define MGT_MAILBOX_IMAGE_NAME "DAVE THE DIVER"
#define MGT_MAILBOX_RENDEZVOUS_ENABLED 1
typedef struct {
    MGTMailboxSlot *slot;
    uint64_t hi, lo;
} MailboxLease;
#include "MailboxConsumer.h"

enum {
    INVALID_PACKET = -1000, READBACK_FAILED = -1001,
    PROTECTION = DAVE_OXYGEN | DAVE_DAMAGE,
    EFFECTS = DAVE_WEIGHT | DAVE_STEALTH | DAVE_CATCH | DAVE_PATIENCE,
    TOGGLES = PROTECTION | EFFECTS | DAVE_AMMO | DAVE_DRONES | DAVE_TRAPS | DAVE_WASABI | DAVE_STAMINA | DAVE_BATTERY
};
static DaveRuntime runtime;
static uint16_t active;
static uint64_t actor, weapon, accessory;
static DaveRegion region;
static uint32_t ownerProfile;
static float minimum[METRIC_COUNT], ownedRate;
static const struct { uint16_t bit; DaveMetric field; } supplies[] = {
    {DAVE_AMMO, ROUNDS}, {DAVE_DRONES, DRONES}, {DAVE_TRAPS, TRAPS},
    {DAVE_WASABI, WASABI}, {DAVE_STAMINA, STAMINA}, {DAVE_BATTERY, BATTERY}
};
#define SUPPLY_COUNT (sizeof(supplies) / sizeof(supplies[0]))
static DaveFrame observed;
static uint32_t generation;

static bool ready(DaveFrame f) {
    if (!f.actor || f.region == NONE) return false;
    if (f.region != DIVING) return f.region == RESTAURANT || f.region == BOAT;
    return f.value[AIR] > 0 && f.value[AIR] <= f.value[CAPACITY] && isfinite(f.value[CAPACITY]) &&
           ((active & PROTECTION) || (f.protected & PROTECTION) != PROTECTION);
}

static uint32_t metrics(DaveFrame f) {
    if (!ready(f)) return 0;
    if (!runtime.scale || (f.value[SPEED] != 1 && !(active & DAVE_SPEED))) f.metrics &= ~(1u << SPEED);
    if (active & DAVE_WEIGHT) f.metrics &= ~(1u << LOAD_LIMIT);
    return f.metrics;
}

static uint16_t available(DaveFrame f) {
    if (!ready(f)) return 0;
    uint16_t mask = f.region == DIVING ? PROTECTION & (~f.protected | active) : 0;
    if (runtime.effects) mask |= f.supported & EFFECTS;
    if (metrics(f) & (1u << SPEED)) mask |= DAVE_SPEED;
    for (size_t i = 0; i < SUPPLY_COUNT; i++) {
        DaveMetric key = supplies[i].field;
        uint16_t bit = supplies[i].bit;
        if ((key == ROUNDS && !f.weapon) || (key == BATTERY && !f.accessory)) continue;
        if ((f.metrics & (1u << key)) && (f.value[key] > 0 || (active & bit))) mask |= bit;
    }
    return mask;
}

static bool sameScene(DaveFrame f, DaveFrame previous) {
    return f.region == previous.region && f.actor == previous.actor && f.profile == previous.profile;
}

static void own(DaveFrame f) {
    actor = f.actor;
    region = f.region;
    ownerProfile = f.profile;
}

static bool reset(void) {
    bool ok = true;
    if (active) {
        DaveFrame frame = runtime.read(0);
        if ((active & DAVE_SPEED) && frame.value[SPEED] == ownedRate) ok &= runtime.scale(1);
        if (active & EFFECTS) ok &= runtime.effects(frame, 0);
        if (frame.actor == actor && frame.region == region && frame.profile == ownerProfile) {
            if (active & frame.protected & DAVE_OXYGEN) ok &= runtime.protect(actor, DAVE_OXYGEN, false);
            if (active & frame.protected & DAVE_DAMAGE) ok &= runtime.protect(actor, DAVE_DAMAGE, false);
        }
    }
    active = 0;
    observed = (DaveFrame){0};
    return ok;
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
        case BATTERY: return current.accessory && current.accessory == previous.accessory;
        default: return true;
    }
}

static bool maintain(void) {
    if (!active) return true;
    DaveFrame f = runtime.read(active);
    if (f.region != region || f.actor != actor || f.profile != ownerProfile || !ready(f)) return reset();
    if ((active & DAVE_SPEED) && f.value[SPEED] != ownedRate) active &= ~DAVE_SPEED;
    active &= ~PROTECTION | f.protected;
    if (f.weapon != weapon || minimum[ROUNDS] > f.value[MAGAZINE]) active &= ~DAVE_AMMO;
    if (f.accessory != accessory) active &= ~DAVE_BATTERY;
    if (minimum[WASABI] > f.max_wasabi) active &= ~DAVE_WASABI;
    uint16_t effects = active & EFFECTS;
    active &= available(f);
    // Weight and camouflage are game state. Only catch processing and
    // customer waits require ongoing work if capability ownership is stable.
    uint16_t remaining = active & EFFECTS;
    if ((effects != remaining || (remaining & (DAVE_CATCH | DAVE_PATIENCE))) &&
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
    return true;
}

static bool toggle(uint16_t bit, bool enable, DaveFrame f) {
    if (enable == ((active & bit) != 0)) return true;
    if (!active) own(f);
    uint16_t next = enable ? active | bit : active & ~bit;
    if (bit & PROTECTION) {
        if (!runtime.protect(f.actor, bit, enable)) return false;
    } else if (bit & EFFECTS) {
        if (!runtime.effects(f, next & EFFECTS)) return false;
    } else if (enable) {
        if (bit == DAVE_AMMO) weapon = f.weapon;
        if (bit == DAVE_BATTERY) accessory = f.accessory;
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
    if (!sameSource(key, f, observed)) return false;
    bool whole = truncf(value) == value;
    switch (key) {
        case AIR: return whole && value >= 1 && value <= f.value[CAPACITY];
        case CAPACITY: return whole && value >= f.value[AIR] && value <= 9999;
        case ROUNDS: return whole && value >= ((active & DAVE_AMMO) ? 1 : 0) && value <= f.value[MAGAZINE];
        case MAGAZINE: return whole && value >= f.base_rounds && value >= f.value[ROUNDS] && value <= 999;
        case DRONES: case TRAPS:
            return whole && value <= 99 && value >= ((active & (key == DRONES ? DAVE_DRONES : DAVE_TRAPS)) ? 1 : 0);
        case SWIM: case SPEED: return value >= 0.1f && value <= 5;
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
    if (key == SPEED) {
        if (f.value[key] == value) return true;
        if (!runtime.scale(value)) return false;
        own(f);
        ownedRate = value;
        if (value == 1) active &= ~DAVE_SPEED;
        else active |= DAVE_SPEED;
        return true;
    }
    if (!matches(key, f.value[key], value) && !runtime.edit(f, key, value)) return false;
    for (size_t i = 0; i < SUPPLY_COUNT; i++)
        if (key == supplies[i].field && (active & supplies[i].bit)) minimum[key] = value;
    return true;
}

static int mgtMailboxStatusProvesUnevaluated(int32_t status) { return status == INVALID_PACKET; }
static int mgtMailboxIsReady(void) { return runtime.read != NULL; }

static uint32_t bits(float number) {
    uint32_t raw;
    memcpy(&raw, &number, sizeof(raw));
    return raw;
}

// Fixed ARM64 packet. Echo the complete request, including the exact float,
// before the observed capability masks and values.
static void mgtMailboxExecute(MailboxLease *lease, const MGTMailboxRequest *request, uint64_t started) {
    const uint8_t *packet = (const uint8_t *)request->source;
    if (request->length != 8 || packet[0] != 0xd5 || packet[2] > 1) goto invalid;
    uint16_t action = packet[1] | ((uint16_t)packet[3] << 8);
    bool enable = packet[2];
    bool numeric = (action & DAVE_EDIT) != 0;
    DaveMetric key = (DaveMetric)(action & ~DAVE_EDIT);
    float value;
    memcpy(&value, packet + 4, sizeof(value));
    if (numeric) {
        if (key >= METRIC_COUNT || enable || !isfinite(value)) goto invalid;
    } else if (bits(value) || (action & ~(TOGGLES | DAVE_RESET)) || (action & (action - 1)) ||
               ((action == 0 || action == DAVE_RESET) && enable)) goto invalid;

    DaveFrame frame = runtime.read(0);
    bool accepted = true, ok = true;
    if (numeric) {
        accepted = canEdit(frame, key, value);
        if (accepted) ok = edit(frame, key, value);
    } else if (action == DAVE_RESET) {
        ok = reset();
    } else if (action) {
        accepted = (available(frame) & available(observed) & action) && sameScene(frame, observed) &&
                   (action != DAVE_AMMO || frame.weapon == observed.weapon) &&
                   (action != DAVE_BATTERY || frame.accessory == observed.accessory);
        if (accepted) ok = toggle(action, enable, frame);
    }
    DaveFrame next = action ? runtime.read(0) : frame;
    if (!sameScene(next, observed) || next.weapon != observed.weapon ||
        next.accessory != observed.accessory || next.report != observed.report) ++generation;
    observed = next;
    uint16_t mask = available(observed);
    uint32_t fields = metrics(observed);
    if (!ok || (active & ~mask) || (active & PROTECTION & ~observed.protected) ||
        ((active & DAVE_SPEED) && observed.value[SPEED] != ownedRate) ||
        (accepted && numeric && (!sameScene(observed, frame) || !sameSource(key, observed, frame) ||
                                 !(fields & (1u << key)) || !matches(key, observed.value[key], value))) ||
        (accepted && !numeric && action && ((active & action) != 0) != enable)) {
        finishRequest(lease, request, MGT_MAILBOX_ERROR, READBACK_FAILED, "readback", 8, started);
        return;
    }
    // Each unsigned 32-bit integer takes at most 10 digits plus one comma.
    char reply[12 * (14 + METRIC_COUNT)];
    int length = snprintf(reply, sizeof(reply), "[213,%u,%u,%u,%u,%u,%u,%u,%u,%u,%u,%u,%u",
                          action, enable, bits(value), accepted, mask, active, observed.protected, fields,
                          (fields & (1u << MAGAZINE)) ? (unsigned)observed.base_rounds : 0, generation,
                          fields ? (unsigned)observed.region : 0,
                          (fields & (1u << WASABI)) ? (unsigned)observed.max_wasabi : 0);
    for (unsigned i = 0; i < METRIC_COUNT; i++)
        length += snprintf(reply + length, sizeof(reply) - (size_t)length, ",%u",
                           (fields & (1u << i)) ? bits(observed.value[i]) : 0);
    reply[length++] = ']';
    finishRequest(lease, request, MGT_MAILBOX_SUCCESS, 0, reply, (size_t)length, started);
    return;
invalid:
    finishRequest(lease, request, MGT_MAILBOX_ERROR, INVALID_PACKET, "invalid", 7, started);
}

static int mgtMailboxRendezvousInstallSlot(int fd, int wake, uint64_t hi, uint64_t lo,
                                          uint32_t owner, char *output, size_t size) {
    int rc = mgtMailboxBeginInstall(output, size);
    if (rc) {
        close(fd);
        if (wake >= 0) close(wake);
        return rc;
    }
    MGTMailboxSlot *slot = NULL;
    rc = mgtMailboxMapSlotFd(fd, hi, lo, owner, &slot, output, size);
    if (rc) {
        if (wake >= 0) close(wake);
        return rc;
    }
    installing = 1;
    MailboxLease candidate = {slot, hi, lo};
    if (!reset()) {
        process_tainted = 1;
        return mgtMailboxFinishInstallWithWake(&candidate, wake, INSTALL_RESTART_REQUIRED);
    }
    return mgtMailboxFinishInstallWithWake(&candidate, wake, 0);
}

#include "MailboxRendezvous.h"

// Early Unity plugins can precede the executable in dyld's image list.
static int verifyGame(char *diagnostic, size_t size) {
    uint32_t count = _dyld_image_count();
    for (uint32_t index = 0; index < count; ++index) {
        const struct mach_header *header = _dyld_get_image_header(index);
        if (header && header->filetype == MH_EXECUTE)
            return mgtMailboxVerifyImage((uintptr_t)header, CPU_TYPE_ARM64, 0, mgt_rdv_game_uuid,
                                         MGT_SUPPORTED_GAME_DESCRIPTION, diagnostic, size);
    }
    return failure(diagnostic, size, INSTALL_FAILURE, "Cannot identify the Dave executable");
}

EXPORT int MGTDaveStart(const char *path, DaveRuntime api, char *diagnostic, size_t size) {
    if (!pthread_main_np() || runtime.read || !api.read || !api.protect || !api.edit)
        return failure(diagnostic, size, INSTALL_FAILURE, "Invalid or duplicate Dave runtime");
    if (verifyGame(diagnostic, size)) return INSTALL_FAILURE;
    runtime = api;
    int rc = mgtRdvStart(path, diagnostic, size);
    if (rc) runtime = (DaveRuntime){0};
    return rc;
}

EXPORT void MGTDaveUpdate(void) {
    if (!pthread_main_np() || !runtime.read || in_pump || installing) return;
    MGTMailboxSlot *slot = active_lease.slot;
    if (active && (!slot || mgt_mailbox_flags(slot) || process_tainted || !producerAlive(slot->producer_pid)))
        { if (!reset()) process_tainted = 1; }
    if (!maintain()) process_tainted = 1;
    mgtCommandMailboxPump();
}

#include <dispatch/dispatch.h>
#include "DaveUnity.h"

static dispatch_source_t playerTimer;

static void tickUnity(void *context) {
    (void)context;
    MGTDaveUpdate();
}

// The Unity player owns the main queue. Never attach a second thread to
// IL2CPP, change the game loop, or retain a player across frames.
EXPORT int MGTDaveUnityStart(const char *path, char *diagnostic, size_t size) {
    if (!pthread_main_np() || runtime.read)
        return failure(diagnostic, size, INSTALL_FAILURE, "Invalid or duplicate Unity startup");
    if (verifyGame(diagnostic, size)) return INSTALL_FAILURE;
    DaveRuntime api;
    if (!MGTDaveUnityRuntime(&api, diagnostic, size)) return INSTALL_FAILURE;
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    if (!timer) return failure(diagnostic, size, INSTALL_FAILURE, "Cannot create Unity timer");
    int result = MGTDaveStart(path, api, diagnostic, size);
    if (result) {
        dispatch_source_cancel(timer);
        dispatch_resume(timer);
        dispatch_release(timer);
        return result;
    }
    playerTimer = timer;
    dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC, 5 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler_f(timer, tickUnity);
    dispatch_resume(timer);
    return 0;
}

// Unity loads this plug-in through its normal startup callback. No
// worker or game launcher is needed in the launching process.
static bool playerLoaded;
static void startPlayer(void *unused) {
    (void)unused;
    if (!playerLoaded) return;
    static unsigned attempts;
    char path[PATH_MAX], directory[PATH_MAX], detail[256] = {0};
    size_t count = confstr(_CS_DARWIN_USER_TEMP_DIR, directory, sizeof(directory));
    if (!count || count > sizeof(directory) || verifyGame(detail, sizeof(detail))) return;
    int length = snprintf(path, sizeof(path), "%smgt-r-dave-%d.sock", directory, getpid());
    if (length < 1 || (size_t)length >= sizeof(path)) return;
    if (!MGTDaveUnityStart(path, detail, sizeof(detail))) return;
    if (++attempts < 60 && !runtime.read)
        dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), NULL, startPlayer);
    else fprintf(stderr, "MGT Dave Unity startup failed: %s\n", detail);
}

EXPORT void UnityPluginLoad(void *interfaces) {
    if (!interfaces || playerLoaded || strcmp(getprogname(), MGT_MAILBOX_IMAGE_NAME)) return;
    playerLoaded = true;
    dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), NULL, startPlayer);
}

EXPORT void UnityPluginUnload(void) {
    playerLoaded = false;
    if (playerTimer) {
        dispatch_source_cancel(playerTimer);
        dispatch_release(playerTimer);
        playerTimer = NULL;
    }
}
