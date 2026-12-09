/* Hades II supported image is selected by the generated module identity header. */
#include "SupportedBuildIdentity.h"
#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include <math.h>
#include <limits.h>
#include <stdio.h>
#ifdef __APPLE__
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <pthread.h>
#endif

#define EXPORT __attribute__((visibility("default")))
#define LIBRARY_ABI 3
#define QUERY_ABI 1
#define MAX_BLOCKS 256
#define MAX_BUCKETS 4096
#define MAX_NAME 256
#define INTERN_CAPACITY 0xC00000

typedef struct lua_State lua_State;
typedef int (*lua_CFunction)(lua_State *);
typedef int (*ReadMemory)(uintptr_t, void *, size_t, void *);
typedef void *(*FindUnit)(void *, int32_t);
typedef void *(*FindProjectile)(int32_t);

typedef struct {
    uintptr_t world, strings, staticStrings, stringLength;
    FindUnit findUnit;
    FindProjectile findProjectile;
} Layout;

typedef struct {
    uintptr_t unit;
    size_t count;
    char names[MAX_BLOCKS][MAX_NAME];
} Snapshot;

static Layout layout;

static int readSelf(uintptr_t address, void *destination, size_t size, void *context) {
    (void)context;
    if (!address || address > UINTPTR_MAX - size) return 0;
#ifdef __APPLE__
    mach_vm_size_t copied = 0;
    return mach_vm_read_overwrite(mach_task_self(), address, size,
        (mach_vm_address_t)destination, &copied) == KERN_SUCCESS && copied == size;
#else
    (void)destination;
    return 0;
#endif
}

/* Return 1 for a validated Unit, 0 for absent, -1 for unreadable/invalid state. */
static int unitIdentity(const Layout *profile, ReadMemory read, void *context,
                        int32_t objectId, uintptr_t *unit) {
    uintptr_t world = 0;
    if (!read(profile->world, &world, sizeof(world), context)) return -1;
    if (!world) return 0;
    uintptr_t target = (uintptr_t)profile->findUnit((void *)world, objectId);
    if (!target) return 0;
    uint32_t type = 0;
    int32_t storedId = 0;
    if (target > UINTPTR_MAX - 0x800
        || !read(target + 0x8, &type, sizeof(type), context)
        || !read(target + 0x48, &storedId, sizeof(storedId), context)
        || (type & 0x111) != 0x111 || storedId != objectId) return -1;
    *unit = target;
    return 1;
}

/* Collect first; Lua table/string allocation can run native game finalizers. */
static int collect(const Layout *profile, ReadMemory read, void *context,
                   int32_t objectId, Snapshot *snapshot) {
    snapshot->count = 0;
    int found = unitIdentity(profile, read, context, objectId, &snapshot->unit);
    if (found != 1) return found;
    uintptr_t buckets = 0, strings = 0;
    uint32_t bucketCount = 0, stringLength = 0;
    uint64_t count = 0;
    uintptr_t unit = snapshot->unit;
    if (!read(unit + 0x770, &buckets, sizeof(buckets), context)
        || !read(unit + 0x778, &bucketCount, sizeof(bucketCount), context)
        || !read(unit + 0x780, &count, sizeof(count), context)
        || !buckets || !bucketCount || bucketCount > MAX_BUCKETS || count > MAX_BLOCKS
        || buckets > UINTPTR_MAX - bucketCount * sizeof(uintptr_t)) return -1;
    if (count && (!read(profile->strings, &strings, sizeof(strings), context)
        || !read(profile->stringLength, &stringLength, sizeof(stringLength), context)
        || strings != profile->staticStrings || stringLength > INTERN_CAPACITY)) return -1;
    uintptr_t visited[MAX_BLOCKS];
    for (uint32_t bucket = 0; bucket < bucketCount; ++bucket) {
        uintptr_t node = 0;
        if (!read(buckets + bucket * sizeof(uintptr_t), &node, sizeof(node), context)) return -1;
        /* The sentinel is at buckets[bucketCount]; it is never traversed. */
        while (node) {
            if (snapshot->count >= count || node > UINTPTR_MAX - 16) return -1;
            for (size_t index = 0; index < snapshot->count; ++index)
                if (visited[index] == node) return -1;
            uint32_t guid = 0;
            uintptr_t next = 0;
            if (!read(node, &guid, sizeof(guid), context)
                || !read(node + 8, &next, sizeof(next), context)
                || guid >= stringLength) return -1;
            size_t available = stringLength - guid;
            if (available > MAX_NAME) available = MAX_NAME;
            char *name = snapshot->names[snapshot->count];
            if (!read(strings + guid, name, available, context)
                || !memchr(name, 0, available)) return -1;
            visited[snapshot->count++] = node;
            node = next;
        }
    }
    return snapshot->count == count ? 1 : -1;
}

/* Exact Lua 5.2 ABI and target-image RVAs. UUID validation owns these offsets. */
#define LUA_APIS(X) \
    X(int, gettop, (lua_State *), 0x14248, "080840f9091040f9290140f9080109cb") \
    X(void, settop, (lua_State *, int), 0x14264, "c101f837081040f9080140f90851218b") \
    X(int, checkstack, (lua_State *, int), 0x140dc, "ffc300d1f44f01a9fd7b02a9fd830091") \
    X(const char *, tolstring, (lua_State *, int, size_t *), 0x148dc, "f657bda9f44f01a9fd7b02a9fd830091") \
    X(int, type, (lua_State *, int), 0x14538, "fd7bbfa9fd03009171ffff97481c00d0") \
    X(double, tonumberx, (lua_State *, int, int *), 0x14770, "ffc300d1f44f01a9fd7b02a9fd830091") \
    X(void, pushinteger, (lua_State *, ptrdiff_t), 0x14b04, "080840f92000629e000100fd69008052") \
    X(void, pushnil, (lua_State *), 0x14ad0, "080840f91f0900b908410091080800f9") \
    X(const char *, pushlstring, (lua_State *, const char *, size_t), 0x14b58, "f657bda9f44f01a9fd7b02a9fd830091") \
    X(void, pushcclosure, (lua_State *, lua_CFunction, int), 0x14cfc, "f657bda9f44f01a9fd7b02a9fd830091") \
    X(void, pushboolean, (lua_State *, int), 0x14dc4, "080840f93f000071e9079f1a090100b9") \
    X(void, pushlightuserdata, (lua_State *, void *), 0x14dec, "080840f9010100f949008052090900b9") \
    X(void, createtable, (lua_State *, int, int), 0x14fe0, "f657bda9f44f01a9fd7b02a9fd830091") \
    X(void, setfield, (lua_State *, int, const char *), 0x15214, "f657bda9f44f01a9fd7b02a9fd830091") \
    X(void, rawgeti, (lua_State *, int, int), 0x14f90, "f44fbea9fd7b01a9fd430091f30302aa") \
    X(void, rawset, (lua_State *, int), 0x15290, "f657bda9f44f01a9fd7b02a9fd830091") \
    X(int, pcallk, (lua_State *, int, int, int, int, lua_CFunction), 0x155b4, "ff4301d1f85f01a9f65702a9f44f03a9")

#define DECLARE_API(result, name, arguments, rva, prefix) result (*name) arguments;
typedef struct { LUA_APIS(DECLARE_API) } LuaAPI;
static LuaAPI api;
#undef DECLARE_API

static int queryError(lua_State *state, const char *message) {
    api.pushnil(state);
    api.pushlstring(state, message, strlen(message));
    return 2;
}

static int objectId(lua_State *state, int32_t *result) {
    int numeric = 0;
    double number = api.tonumberx(state, 1, &numeric);
    if (api.type(state, 1) != 3 || !numeric || !isfinite(number)
        || number < 1 || number > INT32_MAX || floor(number) != number) return 0;
    *result = (int32_t)number;
    return 1;
}

static int callableThread(void) {
#ifdef __APPLE__
    return pthread_main_np();
#else
    return 0;
#endif
}

static int queryIdentity(lua_State *state) {
    int32_t id = 0;
    uintptr_t unit = 0;
    if (!callableThread() || !objectId(state, &id)) return queryError(state, "Native Unit query requires MainThread and an integer ObjectId");
    int result = unitIdentity(&layout, readSelf, NULL, id, &unit);
    if (result < 0) return queryError(state, "Native Unit identity is unreadable or invalid");
    if (!result) { api.pushnil(state); return 1; }
    api.pushlightuserdata(state, (void *)unit);
    return 1;
}

static int querySnapshot(lua_State *state) {
    int32_t id = 0;
    Snapshot snapshot;
    if (!callableThread() || !objectId(state, &id)) return queryError(state, "Native effect-block query requires MainThread and an integer ObjectId");
    int result = collect(&layout, readSelf, NULL, id, &snapshot);
    if (result != 1) return queryError(state, result ? "Native effect-block set is unreadable or invalid" : "Native Hero unit is unavailable");
    api.createtable(state, 0, 3);
    api.pushinteger(state, id); api.setfield(state, -2, "objectId");
    api.pushlightuserdata(state, (void *)snapshot.unit); api.setfield(state, -2, "unitToken");
    api.createtable(state, 0, (int)snapshot.count);
    for (size_t index = 0; index < snapshot.count; ++index) {
        api.pushboolean(state, 1); api.setfield(state, -2, snapshot.names[index]);
    }
    api.setfield(state, -2, "blocked");
    return 1;
}


/* PostFire's Lua event runs after FireFx creation. Match only a freshly
 * attached, named animation on the firing Unit, not an AnimationData object.
 * Animation::Init stamps both the world frame and a unique creation serial.
 * Use the same instance scale field and linked-animation walk as Lua Scale. */
enum {
    THING_ATTACHED_ANIMATIONS = 0x630,
    PROJECTILE_HAS_DETONATED = 0x64f,
    WORLD_FRAME = 0x0c,
    ANIM_SERIAL = 0x40,
    ANIM_ATTACHED_THING = 0x98,
    ANIM_DATA = 0x90,
    ANIM_NEXT_LAYER = 0xa8,
    ANIM_SCALE = 0x110,
    ANIM_CREATED_FRAME = 0x6a0,
    ANIM_DATA_NAME = 0x08,
    ANIM_DATA_SCALE_FROM_OWNER = 0x6d,
    MAX_ATTACHED_ANIMATIONS = 256,
    MAX_LINKED_LAYERS = 16,
    MAX_SCALED_PER_FRAME = 32
};

typedef struct {
    uintptr_t world;
    uint32_t frame;
    uint32_t serials[MAX_SCALED_PER_FRAME];
    size_t count;
} FireFxReceipt;
static FireFxReceipt fireFxReceipt, previousFireFxReceipt;

static int receivedFireFx(uint32_t serial) {
    for (size_t i = 0; i < fireFxReceipt.count; ++i)
        if (fireFxReceipt.serials[i] == serial) return 1;
    for (size_t i = 0; i < previousFireFxReceipt.count; ++i)
        if (previousFireFxReceipt.serials[i] == serial) return 1;
    return 0;
}

static int matchesFxName(const char *actual, const char *name, int family) {
    size_t prefix = strlen(name);
    const int directStaff = family && !strcmp(name, "StaffBallProjectileCharged");
    if (family && !strcmp(name, "StaffTerrainCircle")) {
        /* Random rows A-D are the beam footprint, not the magic/trail
         * children. Only an optional single boon suffix follows the letter. */
        if (strncmp(actual, name, prefix) || !actual[prefix]
            || actual[prefix] < 'A' || actual[prefix] > 'D') return 0;
        const char *suffix = actual + prefix + 1;
        return !*suffix || (*suffix == '_' && suffix[1] && !strchr(suffix + 1, '_'));
    }
    if (!strcmp(actual, name)) return !directStaff;
    if (!strcmp(name, "SuitRocketExplosion")) return 0; /* Apollo already uses SetRadius. */
    if (!family || strncmp(actual, name, prefix) || actual[prefix] != '_') return 0;
    /* Only suffixed Charged graphics start directly. The unsuffixed loop
     * receives the intro's scale via ChainTo; shadows are separate effects. */
    return !directStaff || !strchr(actual + prefix + 1, '_');
}

static int freshFireFx(const Layout *profile, ReadMemory read, void *context,
                       uintptr_t unit, uintptr_t world, uint32_t frame, uint32_t maxAge, int family,
                       const char *name, uintptr_t *selected, uint32_t *serial) {
    uintptr_t edges[2], strings;
    uint32_t length;
    *selected = 0;
    if (!read(unit + THING_ATTACHED_ANIMATIONS, edges, sizeof(edges), context)
        || edges[1] < edges[0] || edges[1] - edges[0] > MAX_ATTACHED_ANIMATIONS * sizeof(uintptr_t)
        || (edges[1] - edges[0]) % sizeof(uintptr_t)
        || !read(profile->strings, &strings, sizeof(strings), context)
        || !read(profile->stringLength, &length, sizeof(length), context)
        || strings != profile->staticStrings || length > INTERN_CAPACITY) return 0;
    for (uintptr_t cursor = edges[0]; cursor < edges[1]; cursor += sizeof(uintptr_t)) {
        uintptr_t animation, owner, data;
        uint32_t created, id, guid;
        if (!read(cursor, &animation, sizeof(animation), context)
            || !animation || !read(animation + ANIM_CREATED_FRAME, &created, sizeof(created), context)) return 0;
        if (frame - created > maxAge) continue;
        if (!read(animation + ANIM_ATTACHED_THING, &owner, sizeof(owner), context)
            || !read(animation + ANIM_DATA, &data, sizeof(data), context)
            || !read(animation + ANIM_SERIAL, &id, sizeof(id), context)) return 0;
        if (owner != unit || !data) continue;
        if (!read(data + ANIM_DATA_NAME, &guid, sizeof(guid), context) || guid >= length) return 0;
        char actual[MAX_NAME];
        size_t available = length - guid;
        if (available > sizeof(actual)) available = sizeof(actual);
        if (!read(strings + guid, actual, available, context)) return 0;
        if (!memchr(actual, 0, available)) continue;
        if (!matchesFxName(actual, name, family)) continue;
        if (receivedFireFx(id)) continue;
        if (*selected) {
            /* Every matching beam circle belongs to this exact projectile.
             * The caller drains fresh circles one at a time. For singular
             * FireFx and body roots, two unseen candidates are ambiguous. */
            if (family && !strcmp(name, "StaffTerrainCircle")) continue;
            return 0;
        }
        *selected = animation;
        *serial = id;
    }
    uint32_t observed;
    return read(world + WORLD_FRAME, &observed, sizeof(observed), context) && observed == frame;
}

static int prepareFireFxScale(ReadMemory read, void *context, uintptr_t root, float factor, int projectile,
                              uintptr_t layers[MAX_LINKED_LAYERS], float scales[MAX_LINKED_LAYERS]) {
    int count = 0;
    while (root) {
        if (count == MAX_LINKED_LAYERS) return 0;
        for (int i = 0; i < count; ++i) if (layers[i] == root) return 0;
        layers[count] = root;
        if (!read(root + ANIM_SCALE, &scales[count], sizeof(float), context)
            || !read(root + ANIM_NEXT_LAYER, &root, sizeof(root), context)) return 0;
        float layerFactor = factor;
        if (projectile) {
            uintptr_t data;
            uint8_t scaleFromOwner;
            if (!read(layers[count] + ANIM_DATA, &data, sizeof(data), context) || !data
                || !read(data + ANIM_DATA_SCALE_FROM_OWNER, &scaleFromOwner, sizeof(scaleFromOwner), context)) return 0;
            /* Projectile::Init applies the weapon's ProjectileScaleMultiplier
             * to the projectile body. Animation::GetScale already includes it
             * for layers with ScaleFromOwner=Take, including AxeSpinDouble.
             * Apply the trainer factor only to layers that ignore their body. */
            if (scaleFromOwner == 0) layerFactor = 1;
        }
        scales[count] *= layerFactor;
        if (!isfinite(scales[count])) return 0;
        ++count;
    }
    return count;
}

enum { FX_WEAPON, FX_PROJECTILE_START, FX_PROJECTILE_BODY };
static int scaleAttachedFx(lua_State *state, int mode) {
    int projectile = mode != FX_WEAPON;
    int32_t id;
    int numeric = 0;
    double factor = api.tonumberx(state, 3, &numeric);
    size_t length = 0;
    const char *name = api.type(state, 2) == 4 ? api.tolstring(state, 2, &length) : NULL;
    if (!callableThread() || !objectId(state, &id) || !name || !length || length >= MAX_NAME
        || memchr(name, 0, length) || api.type(state, 3) != 3 || !numeric
        || !isfinite(factor) || factor <= 0 || factor > 10 || factor == 1) return 0;
    uintptr_t world, thing, chosen, layers[MAX_LINKED_LAYERS];
    uint32_t frame, serial = 0;
    float scales[MAX_LINKED_LAYERS];
    if (!readSelf(layout.world, &world, sizeof(world), NULL) || !world
        || !readSelf(world + WORLD_FRAME, &frame, sizeof(frame), NULL)) return 0;
    if (projectile) {
        /* The Lua creation event supplies the exact projectile ID. Unlike
         * immediate PostFire effects, ARC StartFx may appear next update. */
        int32_t storedId;
        static const char *const supported[] = {
            "AxeSwipeUpper", "AxeSpinDouble", "DaggerSwipe", "SuitPunchBase", "SuitPunch", "SuitPunchLarge",
        };
        static const char *const families[] = {
            "StaffComboAttack1", "StaffComboAttack1Dash", "DaggerProjectileCurved",
            "DaggerThrowMorrigan", "DaggerProjectileFx", "LobSpecialFx",
            "StaffBallProjectileIn", "StaffBallProjectileChargedIn", "StaffBallProjectileCharged",
            "StaffTerrainCircle", "SuitRocketExplosion",
        };
        if (!layout.findProjectile) return 0;
        int body = mode == FX_PROJECTILE_BODY;
        const char *const *names = body ? families : supported;
        size_t count = body ? sizeof(families) / sizeof(families[0]) : sizeof(supported) / sizeof(supported[0]);
        size_t effect = 0;
        while (effect < count && !matchesFxName(name, names[effect], !body)) ++effect;
        if (effect == count) return 0;
        thing = (uintptr_t)layout.findProjectile(id);
        if (!thing || thing > UINTPTR_MAX - 0x800
            || !readSelf(thing + 0x48, &storedId, sizeof(storedId), NULL) || storedId != id) return 0;
        if (!strcmp(name, "SuitRocketExplosion")) {
            uint8_t detonated;
            /* BounceFx can have the same name. Wait for Detonate itself,
             * which sets this flag before creating the damage-area visual. */
            if (!readSelf(thing + PROJECTILE_HAS_DETONATED, &detonated, sizeof(detonated), NULL)
                || detonated != 1) return 0;
        }
    } else if (unitIdentity(&layout, readSelf, NULL, id, &thing) != 1) {
        return 0;
    }
    if (fireFxReceipt.world != world || fireFxReceipt.frame != frame) {
        previousFireFxReceipt = fireFxReceipt.world == world && frame - fireFxReceipt.frame == 1
            ? fireFxReceipt : (FireFxReceipt){0};
        fireFxReceipt = (FireFxReceipt){ .world = world, .frame = frame };
    }
    if (fireFxReceipt.count == MAX_SCALED_PER_FRAME
        || !freshFireFx(&layout, readSelf, NULL, thing, world, frame, projectile ? 1 : 0,
                        mode == FX_PROJECTILE_BODY, name, &chosen, &serial)
        || !chosen) return 0;
    int count = prepareFireFxScale(readSelf, NULL, chosen, (float)factor, projectile, layers, scales);
    if (!count) return 0;
    for (int i = 0; i < count; ++i)
        memcpy((void *)(layers[i] + ANIM_SCALE), &scales[i], sizeof(float));
    fireFxReceipt.serials[fireFxReceipt.count++] = serial;
    api.pushboolean(state, 1);
    return 1;
}

static int scaleFireFx(lua_State *state) { return scaleAttachedFx(state, FX_WEAPON); }
static int scaleProjectileStartFx(lua_State *state) { return scaleAttachedFx(state, FX_PROJECTILE_START); }
static int scaleProjectileBodyFx(lua_State *state) { return scaleAttachedFx(state, FX_PROJECTILE_BODY); }

static int registerQueries(lua_State *state) {
    api.rawgeti(state, -1001000, 2); /* Lua 5.2 registry -> globals. */
    api.pushlstring(state, "__MGTHadesNativeV1", sizeof("__MGTHadesNativeV1") - 1);
    api.createtable(state, 0, 6);
    api.pushinteger(state, QUERY_ABI); api.setfield(state, -2, "abi");
    api.pushcclosure(state, queryIdentity, 0); api.setfield(state, -2, "unitIdentity");
    api.pushcclosure(state, querySnapshot, 0); api.setfield(state, -2, "snapshotEffectBlocks");
    api.pushcclosure(state, scaleFireFx, 0); api.setfield(state, -2, "scaleFireFx");
    api.pushcclosure(state, scaleProjectileStartFx, 0); api.setfield(state, -2, "scaleProjectileStartFx");
    api.pushcclosure(state, scaleProjectileBodyFx, 0); api.setfield(state, -2, "scaleProjectileBodyFx");
    api.rawset(state, -3); /* Private publication must not invoke __newindex. */
    api.settop(state, -2);
    return 0;
}

/* Library ABI 3 owns the verified image input and bounded failure output. The
 * Lua namespace/query contract remains ABI 1. */
enum {
    INSTALL_WRONG_THREAD = -1,
    INSTALL_STACK_UNAVAILABLE = -2,
    INSTALL_TARGET_HEADER = -3,
    INSTALL_TARGET_UUID = -4,
    INSTALL_UNIT_BINDING = -5,
    INSTALL_UNIT_UNREADABLE = -6,
    INSTALL_LUA_BINDING_BASE = -100,
    INSTALL_LUA_UNREADABLE_BASE = -200,
};

static int rejectedAt(const char **stage, const char *name, int status) {
    if (stage) *stage = name;
    return status;
}

/* Return 1 for a match, 0 for different code, -1 for unreadable code. */
static int prefixMatches(uintptr_t address, const char *hex, ReadMemory read, void *context) {
    uint8_t bytes[16];
    if (!read(address, bytes, sizeof(bytes), context)) return -1;
    for (size_t index = 0; index < sizeof(bytes); ++index) {
        unsigned value = 0;
        for (size_t digit = 0; digit < 2; ++digit) {
            char c = hex[2 * index + digit];
            value = value * 16 + (unsigned)(c <= '9' ? c - '0' : c - 'a' + 10);
        }
        if (bytes[index] != value) return 0;
    }
    return 1;
}

/* Validate one loaded target image before publishing any callback bindings.
 * The same memory-reader seam lets portable fixtures exercise all production
 * profile predicates, without loading or launching the game. */
static int configureImage(uintptr_t base, ReadMemory read, void *context, const char **stage) {
    uint32_t header[8] = {0}; /* Little-endian Mach-O mach_header_64. */
    if (!base || base > UINTPTR_MAX - 0x64b8630) return rejectedAt(stage, "base", INSTALL_TARGET_HEADER);
    if (!read(base, header, sizeof(header), context)) return rejectedAt(stage, "header_read", INSTALL_TARGET_HEADER);
    if (header[0] != 0xfeedfacf) return rejectedAt(stage, "header_magic", INSTALL_TARGET_HEADER);
    if (header[1] != 0x100000c) return rejectedAt(stage, "header_cpu", INSTALL_TARGET_HEADER);
    if (header[3] != 2) return rejectedAt(stage, "header_filetype", INSTALL_TARGET_HEADER);
    if (header[5] > 65536) return rejectedAt(stage, "header_table_size", INSTALL_TARGET_HEADER);
    static const uint8_t expected[16] = { MGT_SUPPORTED_GAME_UUID_BYTES };
    uintptr_t cursor = base + sizeof(header), end = cursor + header[5];
    int uuidMatches = 0;
    for (uint32_t index = 0; index < header[4]; ++index) {
        uint32_t command[2] = {0};
        if (end - cursor < sizeof(command)) return rejectedAt(stage, "command_boundary", INSTALL_TARGET_HEADER);
        if (!read(cursor, command, sizeof(command), context)) return rejectedAt(stage, "command_read", INSTALL_TARGET_HEADER);
        if (command[1] < sizeof(command)) return rejectedAt(stage, "command_length_small", INSTALL_TARGET_HEADER);
        if (command[1] > end - cursor) return rejectedAt(stage, "command_length_boundary", INSTALL_TARGET_HEADER);
        if (command[0] == 0x1b) { /* LC_UUID */
            uint8_t uuid[16] = {0};
            if (command[1] != sizeof(command) + sizeof(uuid)) return rejectedAt(stage, "uuid_length", INSTALL_TARGET_HEADER);
            if (!read(cursor + sizeof(command), uuid, sizeof(uuid), context)) return rejectedAt(stage, "uuid_read", INSTALL_TARGET_HEADER);
            uuidMatches = memcmp(uuid, expected, sizeof(uuid)) == 0;
        }
        cursor += command[1];
    }
    if (!uuidMatches) return rejectedAt(stage, "uuid_mismatch", INSTALL_TARGET_UUID);
    int matched = prefixMatches(base + 0x258b70, "287c409309d041f9287d089b088548ca", read, context);
    if (matched < 0) return rejectedAt(stage, "findunit_read", INSTALL_UNIT_UNREADABLE);
    if (!matched) return rejectedAt(stage, "findunit_prefix", INSTALL_UNIT_BINDING);
    LuaAPI candidate;
    int binding = 0;
#define RESOLVE_API(result, name, arguments, rva, prefix) \
    matched = prefixMatches(base + rva, prefix, read, context); \
    if (matched < 0) return rejectedAt(stage, "lua_read", INSTALL_LUA_UNREADABLE_BASE - binding); \
    if (!matched) return rejectedAt(stage, "lua_prefix", INSTALL_LUA_BINDING_BASE - binding); \
    candidate.name = (result (*) arguments)(base + rva); \
    ++binding;
    LUA_APIS(RESOLVE_API)
#undef RESOLVE_API
    api = candidate;
    layout = (Layout){ base + 0x511eaa8, base + 0x64b8630, base + 0x541f2a0,
        base + 0x601f2a0, (FindUnit)(base + 0x258b70),
        prefixMatches(base + 0xe9f9c, "1f040031c00b0054087c4093ea1f00d0", read, context) == 1
            ? (FindProjectile)(base + 0xe9f9c) : NULL };
    return 0;
}

static int configure(uintptr_t targetHeaderBase, const char **stage) {
#ifdef __APPLE__
    /* Loaded index zero can be a startup-inserted dylib on arm64. Only the
     * transport's independently UUID-verified game module authorizes offsets. */
    static uintptr_t configuredBase = 0;
    if (targetHeaderBase != 0 && targetHeaderBase == configuredBase) return 0;
    int status = configureImage(targetHeaderBase, readSelf, NULL, stage);
    if (status == 0) configuredBase = targetHeaderBase;
    return status;
#else
    (void)targetHeaderBase;
    return rejectedAt(stage, "unsupported_platform", INSTALL_TARGET_HEADER);
#endif
}

EXPORT uint32_t MGTNativeEffectQueryABI(void) { return LIBRARY_ABI; }

/* Pure static failure text copied within the existing leased expression. */
EXPORT const char *MGTNativeEffectQueryStatusMessage(int status) {
    switch (status) {
        case 0: return "Native query registration accepted the verified game image";
        case INSTALL_WRONG_THREAD: return "Native query registration requires Darwin MainThread";
        case INSTALL_STACK_UNAVAILABLE: return "Native query registration cannot reserve Lua stack space";
        case INSTALL_TARGET_HEADER: return "Native query target header is unreadable or is not a supported arm64 executable";
        case INSTALL_TARGET_UUID: return "Native query target UUID does not match " MGT_SUPPORTED_GAME_DESCRIPTION;
        case INSTALL_UNIT_BINDING: return "Native query target binding mismatch: FindUnit";
        case INSTALL_UNIT_UNREADABLE: return "Native query target binding is unreadable: FindUnit";
    }
#define MISMATCH_TEXT(result, name, arguments, rva, prefix) "Native query target binding mismatch: lua_" #name,
    static const char *mismatches[] = { LUA_APIS(MISMATCH_TEXT) };
#undef MISMATCH_TEXT
#define UNREADABLE_TEXT(result, name, arguments, rva, prefix) "Native query target binding is unreadable: lua_" #name,
    static const char *unreadable[] = { LUA_APIS(UNREADABLE_TEXT) };
#undef UNREADABLE_TEXT
    int count = (int)(sizeof(mismatches) / sizeof(mismatches[0]));
    if (status <= INSTALL_LUA_BINDING_BASE && status > INSTALL_LUA_BINDING_BASE - count)
        return mismatches[INSTALL_LUA_BINDING_BASE - status];
    if (status <= INSTALL_LUA_UNREADABLE_BASE && status > INSTALL_LUA_UNREADABLE_BASE - count)
        return unreadable[INSTALL_LUA_UNREADABLE_BASE - status];
    return "Native query registration returned an unknown rejection status";
}

static void writeFailure(int status, const char *stage, char *output, size_t capacity) {
    if (!output || !capacity) return;
    snprintf(output, capacity, "%s (%s)", MGTNativeEffectQueryStatusMessage(status), stage);
    output[capacity - 1] = 0;
}

/* The image remains loaded for process lifetime. No scratch/JIT code is retained.
 * On success preserve the Lua stack; on protected Lua error leave its diagnostic
 * for the transport to copy and pop. Negative results never touched Lua. */
static int installQueries(lua_State *state) {
    if (!api.checkstack(state, 1)) return INSTALL_STACK_UNAVAILABLE;
    int top = api.gettop(state);
    api.pushcclosure(state, registerQueries, 0); /* zero upvalues: no allocation */
    int result = api.pcallk(state, 0, 0, 0, 0, NULL);
    if (!result) api.settop(state, top);
    return result;
}

EXPORT int MGTNativeEffectQueryInstall(lua_State *state, uintptr_t targetHeaderBase,
                                     char *diagnosticOut, size_t capacity) {
    const char *stage = "thread";
    if (diagnosticOut && capacity) diagnosticOut[0] = 0;
    int status;
    if (!callableThread()) status = INSTALL_WRONG_THREAD;
    else {
        status = configure(targetHeaderBase, &stage);
        if (!status) {
            stage = "lua_stack";
            status = installQueries(state);
        }
    }
    if (status < 0) writeFailure(status, stage, diagnosticOut, capacity);
    return status;
}
