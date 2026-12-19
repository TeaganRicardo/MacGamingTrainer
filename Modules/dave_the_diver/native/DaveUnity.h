#include "DaveRuntime.h"
#include <dlfcn.h>
#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>

// A small subset of the IL2CPP embedding API. All managed values are opaque.
// Only keep class and method metadata between samples, never scene objects.
typedef struct Il2CppClass Class;
typedef struct Il2CppDomain Domain;
typedef struct Il2CppAssembly Assembly;
typedef struct Il2CppImage Image;
typedef struct Il2CppType Type;
typedef struct MethodInfo Method;
typedef struct FieldInfo Field;
typedef struct Il2CppObject Object;
typedef struct Il2CppException Exception;

typedef struct {
    Domain *(*domain_get)(void);
    const Assembly **(*domain_get_assemblies)(Domain *, size_t *);
    const Image *(*assembly_get_image)(const Assembly *);
    const char *(*image_get_name)(const Image *);
    const Image *(*get_corlib)(void);
    Class *(*class_from_name)(const Image *, const char *, const char *);
    const Method *(*class_get_methods)(Class *, void **);
    const Type *(*class_get_type)(Class *);
    Class *(*class_from_type)(const Type *);
    const char *(*method_get_name)(const Method *);
    uint32_t (*method_get_flags)(const Method *, uint32_t *);
    bool (*method_is_generic)(const Method *);
    uint32_t (*method_get_param_count)(const Method *);
    const Type *(*method_get_param)(const Method *, uint32_t);
    const Type *(*method_get_return_type)(const Method *);
    Object *(*type_get_object)(const Type *);
    Object *(*runtime_invoke)(const Method *, void *, void **, Exception **);
    void *(*object_unbox)(Object *);
    Field *(*class_get_field_from_name)(Class *, const char *);
    const Type *(*field_get_type)(Field *);
    void (*field_static_get_value)(Field *, void *);
    Class *(*class_get_parent)(Class *);
    void (*field_set_value)(Object *, Field *, void *);
    Object *(*field_get_value_object)(Field *, Object *);
    Object *(*object_new)(Class *);
    Class *(*object_get_class)(Object *);
    bool (*class_is_assignable_from)(Class *, Class *);
    void *(*thread_current)(void);
} Engine;

typedef struct {
    Class *player, *gun;
    const Method *find, *identity, *enabled, *initialized, *itemsLoaded;
    const Method *breath, *surface, *tutorial, *hp, *maximum, *depleting, *immune, *airLock, *damageLock;
    const Method *rate, *setRate;
    const Method *inventory, *handler, *spec, *ammo, *base, *extra, *setAmmo;
    const Method *get[METRIC_COUNT], *set[METRIC_COUNT];
    int32_t gunSlot;
    bool hasGun;
} Dive;
static Engine engine;
static Dive dive;

static bool resolve(void *image) {
#define BIND(name) if (!(engine.name = dlsym(image, "il2cpp_" #name))) return false
    BIND(domain_get);
    BIND(domain_get_assemblies);
    BIND(assembly_get_image);
    BIND(image_get_name);
    BIND(get_corlib);
    BIND(class_from_name);
    BIND(class_get_methods);
    BIND(class_get_type);
    BIND(class_from_type);
    BIND(method_get_name);
    BIND(method_get_flags);
    BIND(method_is_generic);
    BIND(method_get_param_count);
    BIND(method_get_param);
    BIND(method_get_return_type);
    BIND(type_get_object);
    BIND(runtime_invoke);
    BIND(object_unbox);
    BIND(class_get_field_from_name);
    BIND(field_get_type);
    BIND(field_static_get_value);
    BIND(class_get_parent);
    BIND(field_get_value_object);
    engine.field_set_value = dlsym(image, "il2cpp_field_set_value");
    BIND(object_new);
    BIND(object_get_class);
    BIND(class_is_assignable_from);
    BIND(thread_current);
#undef BIND
    return true;
}

// Match overloads by arity and signature. A NULL result class is only used
// for closed generic return values whose concrete class is checked on use.
static const Method *signature(Class *owner, const char *name, bool isStatic, Class *result,
                               unsigned count, Class *const params[]) {
    if (!owner) return NULL;
    void *cursor = NULL;
    const Method *m;
    while ((m = engine.class_get_methods(owner, &cursor))) {
        uint32_t implementation;
        if (strcmp(engine.method_get_name(m), name) || engine.method_is_generic(m) ||
            ((engine.method_get_flags(m, &implementation) & 0x10) != 0) != isStatic ||
            engine.method_get_param_count(m) != count ||
            (result && engine.class_from_type(engine.method_get_return_type(m)) != result)) continue;
        unsigned i = 0;
        while (i < count && params[i] && engine.class_from_type(engine.method_get_param(m, i)) == params[i]) ++i;
        if (i == count) return m;
    }
    return NULL;
}

static const Method *method(Class *owner, const char *name, bool isStatic, Class *result, Class *input) {
    return result ? signature(owner, name, isStatic, result, input ? 1 : 0, &input) : NULL;
}

static void bindActivities(const Image *game, const Image *core, Class *object, Class *type);

static bool bindDive(char *error, size_t size) {
    Domain *domain = engine.domain_get();
    if (!domain) return false;
    const Image *core = engine.get_corlib(), *unity = NULL, *game = NULL;
    if (!core || !engine.thread_current()) return false;
    size_t count = 0;
    const Assembly **assemblies = engine.domain_get_assemblies(domain, &count);
    for (size_t i = 0; assemblies && i < count; i++) {
        const Image *image = engine.assembly_get_image(assemblies[i]);
        const char *name = image ? engine.image_get_name(image) : NULL;
        if (!name) continue;
        if (!strcmp(name, "UnityEngine.CoreModule.dll")) unity = image;
        if (!strcmp(name, "Assembly-CSharp.dll")) game = image;
    }
    if (!unity || !game) return false;
    Class *object = engine.class_from_name(unity, "UnityEngine", "Object");
    Class *behaviour = engine.class_from_name(unity, "UnityEngine", "Behaviour");
    Class *handler = engine.class_from_name(game, "", "PlayerBreathHandler");
    Class *player = engine.class_from_name(game, "", "PlayerCharacter");
    Class *type = engine.class_from_name(core, "System", "Type");
    Class *integer = engine.class_from_name(core, "System", "Int32");
    Class *single = engine.class_from_name(core, "System", "Single");
    Class *boolean = engine.class_from_name(core, "System", "Boolean");
    Class *empty = engine.class_from_name(core, "System", "Void");
    if (!object || !behaviour || !handler || !player || !type || !integer ||
        !single || !boolean || !empty) return false;

    dive.player = player;
    dive.find = method(object, "FindFirstObjectByType", true, object, type);
    if (!dive.find) dive.find = method(object, "FindObjectOfType", true, object, type);
    dive.identity = method(object, "GetInstanceID", false, integer, NULL);
    dive.enabled = method(behaviour, "get_isActiveAndEnabled", false, boolean, NULL);
    dive.initialized = method(player, "get_IsInitialized", false, boolean, NULL);
    dive.itemsLoaded = method(player, "get_IsInitialItemLoaded", false, boolean, NULL);
    dive.breath = method(player, "get_BreathHandler", false, handler, NULL);
    dive.surface = method(handler, "get_isAboveSealevel", false, boolean, NULL);
    dive.tutorial = method(handler, "get_IsDoingTutorial", false, boolean, NULL);
    dive.hp = method(handler, "get_HP", false, single, NULL);
    dive.maximum = method(handler, "get_MaxHP", false, single, NULL);
    dive.depleting = method(handler, "get_IsOxygenDepleting", false, boolean, NULL);
    dive.immune = method(handler, "get_ImmuneDamage", false, boolean, NULL);
    dive.airLock = method(handler, "SetBreathInvincible", false, empty, boolean);
    dive.damageLock = method(handler, "SetDamageInvicible", false, empty, boolean);
    dive.set[AIR] = method(handler, "SetHP", false, empty, single);
    dive.set[CAPACITY] = method(handler, "SetCustomMaxHP", false, empty, single);
    dive.get[DRONES] = method(player, "get_AvailableLiftDroneCount", false, integer, NULL);
    dive.set[DRONES] = method(player, "set_AvailableLiftDroneCount", false, empty, integer);
    dive.get[TRAPS] = method(player, "get_AvailableCrabTrapCount", false, integer, NULL);
    dive.set[TRAPS] = method(player, "set_AvailableCrabTrapCount", false, empty, integer);
    dive.get[SWIM] = method(player, "get_AbilitySpeedParam", false, single, NULL);
    dive.set[SWIM] = method(player, "set_AbilitySpeedParam", false, empty, single);
    dive.get[DEPTH] = method(player, "get_DiveMaxDepthParameter", false, single, NULL);
    dive.set[DEPTH] = method(player, "set_DiveMaxDepthParameter", false, empty, single);
    dive.get[HIT_GRACE] = method(player, "get_InvicibleDuration", false, single, NULL);
    dive.set[HIT_GRACE] = method(player, "set_InvicibleDuration", false, empty, single);
    dive.get[BREATH_TIME] = method(handler, "get_BreathTimeParameter", false, single, NULL);
    dive.set[BREATH_TIME] = method(handler, "set_BreathTimeParameter", false, empty, single);
    Class *clock = engine.class_from_name(unity, "UnityEngine", "Time");
    if (clock) {
        dive.rate = method(clock, "get_timeScale", true, single, NULL);
        dive.setRate = method(clock, "set_timeScale", true, empty, single);
    }
    Class *inventory = engine.class_from_name(game, "", "InstanceItemInventory");
    Class *equipment = engine.class_from_name(game, "", "EquipmentType");
    Class *item = engine.class_from_name(game, "", "InstanceItemHandler");
    Class *spec = engine.class_from_name(game, "", "GunSpecData");
    dive.gun = engine.class_from_name(game, "", "GunWeaponHandler");
    if (inventory && equipment && item && spec && dive.gun) {
        dive.inventory = method(player, "get_CurrentInstanceItemInventory", false, inventory, NULL);
        dive.handler = method(inventory, "GetHandler", false, item, equipment);
        dive.spec = method(dive.gun, "get_GunSpec", false, spec, NULL);
        dive.ammo = method(dive.gun, "GetAmmo", false, integer, NULL);
        dive.base = method(spec, "get_AmmoCount", false, integer, NULL);
        dive.extra = method(dive.gun, "get_addedMaxAmmo", false, integer, NULL);
        dive.setAmmo = method(dive.gun, "ForceSetBulletCount", false, empty, integer);
        dive.set[MAGAZINE] = method(dive.gun, "set_addedMaxAmmo", false, empty, integer);
        Field *slot = engine.class_get_field_from_name(equipment, "Gun");
        if (slot && engine.class_from_type(engine.field_get_type(slot)) == equipment && dive.inventory &&
            dive.handler && dive.spec && dive.ammo && dive.base && dive.extra && dive.setAmmo && dive.set[MAGAZINE]) {
            engine.field_static_get_value(slot, &dive.gunSlot);
            dive.hasGun = true;
        }
    }
    if (!dive.set[AIR] || !dive.set[CAPACITY] || !dive.find || !dive.identity || !dive.enabled || !dive.initialized || !dive.itemsLoaded ||
        !dive.breath || !dive.surface || !dive.tutorial || !dive.hp || !dive.maximum ||
        !dive.depleting || !dive.immune || !dive.airLock || !dive.damageLock) {
        snprintf(error, size, "Missing Unity diving methods");
        return false;
    }
    bindActivities(game, core, object, type);
    return true;
}

static Object *call(const Method *method, Object *target, void **args) {
    if (!method) return NULL;
    Exception *exception = NULL;
    Object *result = engine.runtime_invoke(method, target, args, &exception);
    return exception ? NULL : result;
}

static bool readValue(const Method *method, Object *target, void *value, size_t size) {
    Object *box = call(method, target, NULL);
    void *raw = box ? engine.object_unbox(box) : NULL;
    if (!raw) return false;
    memcpy(value, raw, size);
    return true;
}

static bool flag(Object *target, const Method *method, bool expected) {
    uint8_t result;
    return readValue(method, target, &result, sizeof(result)) && result == expected;
}

typedef struct {
    Object *player, *breath, *gun, *loot, *signal, *save, *movement, *grater;
    Object *owner[METRIC_COUNT];
    float staminaMax, batteryDuration;
    uint16_t locks;
} Scene;

static bool setValue(const Method *setter, Object *target, void *value) {
    Exception *exception = NULL;
    if (!setter) return false;
    void *args[] = {value};
    engine.runtime_invoke(setter, target, args, &exception);
    return exception == NULL;
}

static uint32_t identity(Object *target) {
    uint32_t id;
    return target && readValue(dive.identity, target, &id, sizeof(id)) ? id : 0;
}

#include "DaveActivities.h"

static void readWeapon(Scene *scene, DaveFrame *frame) {
    if (!dive.hasGun) return;
    Object *inventory = call(dive.inventory, scene->player, NULL);
    void *args[] = {&dive.gunSlot};
    Object *gun = inventory ? call(dive.handler, inventory, args) : NULL;
    if (!gun || !engine.class_is_assignable_from(dive.gun, engine.object_get_class(gun))) return;
    Object *spec = call(dive.spec, gun, NULL);
    uint32_t instance = identity(gun), model = identity(spec);
    int32_t rounds, base, extra;
    if (!instance || !model || !readValue(dive.ammo, gun, &rounds, sizeof(rounds)) ||
        !readValue(dive.base, spec, &base, sizeof(base)) || !readValue(dive.extra, gun, &extra, sizeof(extra)) ||
        base <= 0 || extra < 0 || base > INT32_MAX - extra || rounds < 0 || rounds > base + extra) return;
    scene->gun = gun;
    frame->weapon = ((uint64_t)instance << 32) | model;
    frame->base_rounds = base;
    daveRecord(frame, ROUNDS, rounds);
    daveRecord(frame, MAGAZINE, base + extra);
}

// Unity publishes the player before the game finishes initializing it.
// Reading breath properties during construction can affect the first dive.
static DaveFrame sampleDive(Scene *scene) {
    DaveFrame frame = {0};
    Object *type = engine.type_get_object(engine.class_get_type(dive.player));
    void *args[] = {type};
    Object *player = type ? call(dive.find, NULL, args) : NULL;
    if (!player || !flag(player, dive.enabled, true) || !flag(player, dive.initialized, true) ||
        !flag(player, dive.itemsLoaded, true)) return frame;
    Object *breath = call(dive.breath, player, NULL);
    if (!breath || !flag(breath, dive.enabled, true) || !flag(breath, dive.surface, false) ||
        !flag(breath, dive.tutorial, false)) return frame;
    uint32_t actor = identity(player), gauge = identity(breath);
    float hp, maximum;
    bool depleting, immune;
    if (!actor || !gauge || !readValue(dive.hp, breath, &hp, sizeof(hp)) || !(hp > 0) ||
        !readValue(dive.maximum, breath, &maximum, sizeof(maximum)) || !(hp <= maximum && isfinite(maximum)) ||
        !readValue(dive.depleting, breath, &depleting, sizeof(depleting)) ||
        !readValue(dive.immune, breath, &immune, sizeof(immune))) return frame;
    scene->player = player;
    scene->breath = breath;
    frame.region = DIVING;
    frame.actor = ((uint64_t)actor << 32) | gauge;
    daveRecord(&frame, AIR, hp);
    daveRecord(&frame, CAPACITY, maximum);
    frame.protected = (depleting ? 0 : DAVE_OXYGEN) | (immune ? DAVE_DAMAGE : 0);
    for (DaveMetric key = DRONES; key <= BREATH_TIME; key++) {
        if (scene->locks && !(key == DRONES && (scene->locks & DAVE_DRONES)) &&
            !(key == TRAPS && (scene->locks & DAVE_TRAPS))) continue;
        if (!dive.get[key] || !dive.set[key]) continue;
        if (key == DRONES || key == TRAPS) {
            int32_t count;
            if (readValue(dive.get[key], player, &count, sizeof(count)) && count >= 0)
                daveRecord(&frame, key, count);
        } else {
            float value;
            Object *owner = key == BREATH_TIME ? breath : player;
            if (readValue(dive.get[key], owner, &value, sizeof(value)) && isfinite(value))
                daveRecord(&frame, key, value);
        }
    }
    if (!scene->locks || (scene->locks & DAVE_AMMO)) readWeapon(scene, &frame);
    return frame;
}

static DaveFrame sample(Scene *scene) {
    DaveFrame frame = {0};
    if (!pthread_main_np() || !engine.thread_current() || !engine.domain_get()) return frame;
    DaveRegion room = currentRoom();
    if (room == RESTAURANT || room == BOAT) {
        frame.region = room;
        if (room == RESTAURANT) readRestaurant(scene, &frame);
        readBalances(scene, &frame);
        if (!frame.actor && frame.profile) frame.actor = frame.profile;
    } else if (room != NONE) {
        frame = sampleDive(scene);
        if (frame.actor && (frame.protected != PROTECTION || (active & PROTECTION))) {
            readBalances(scene, &frame);
            if (!scene->locks || (scene->locks & (DAVE_WEIGHT | DAVE_STEALTH | DAVE_CATCH))) readCargo(scene, &frame);
            if (!scene->locks || (scene->locks & DAVE_BATTERY)) readBattery(scene, &frame);
        }
    }
    float speed;
    if (dive.rate && dive.setRate && readValue(dive.rate, NULL, &speed, sizeof(speed)) &&
        speed > 0 && isfinite(speed)) daveRecord(&frame, SPEED, speed);
    return frame;
}

static DaveFrame readScene(uint16_t locks) { return sample(&(Scene){.locks = locks}); }

static bool protectDive(uint64_t diver, uint16_t bit, bool enable) {
    Scene scene = {0};
    DaveFrame frame = sample(&scene);
    if (!scene.breath || frame.actor != diver || ((frame.protected & bit) != 0) == enable) return false;
    const Method *set = bit == DAVE_OXYGEN ? dive.airLock : dive.damageLock;
    const Method *get = bit == DAVE_OXYGEN ? dive.depleting : dive.immune;
    return setValue(set, scene.breath, &enable) && flag(scene.breath, get, bit == DAVE_OXYGEN ? !enable : enable);
}

static bool editDive(DaveFrame expected, DaveMetric key, float value) {
    Scene scene = {0};
    for (size_t i = 0; i < SUPPLY_COUNT; i++)
        if (key == supplies[i].field) scene.locks = supplies[i].bit;
    DaveFrame frame = sample(&scene);
    if (!frame.actor || !sameScene(frame, expected) || !(frame.metrics & (1u << key))) return false;
    if (!sameSource(key, frame, expected)) return false;
    if (key >= LOAD_LIMIT) return editActivity(&scene, frame, key, value);
    if (key == ROUNDS || key == MAGAZINE) {
        if (!scene.gun || frame.weapon != expected.weapon) return false;
        int32_t amount = (int32_t)value;
        if (key == ROUNDS) return setValue(dive.setAmmo, scene.gun, &amount);
        amount -= frame.base_rounds;
        return amount >= 0 && dive.set[MAGAZINE] && setValue(dive.set[MAGAZINE], scene.gun, &amount);
    }
    if (!dive.set[key]) return false;
    if (key == DRONES || key == TRAPS) {
        int32_t count = (int32_t)value;
        return setValue(dive.set[key], scene.player, &count);
    }
    Object *owner = key == AIR || key == CAPACITY || key == BREATH_TIME ? scene.breath : scene.player;
    return setValue(dive.set[key], owner, &value);
}

static bool updateEffects(DaveFrame expected, uint16_t mask) {
    Scene scene = {.locks = mask | effects.mask};
    DaveFrame frame = sample(&scene);
    if (!sameScene(frame, expected) || (mask & ~frame.supported)) return false;
    return applyEffects(&scene, frame, mask);
}

static bool scaleDive(float rate) {
    float observedRate;
    return setValue(dive.setRate, NULL, &rate) &&
           readValue(dive.rate, NULL, &observedRate, sizeof(observedRate)) && observedRate == rate;
}

static bool MGTDaveUnityRuntime(DaveRuntime *api, char *error, size_t size) {
    if (!pthread_main_np()) return false;
    void *library = dlopen("@executable_path/../Frameworks/GameAssembly.dylib",
                           RTLD_LAZY | RTLD_NOLOAD | RTLD_FIRST);
    bool loaded = library && resolve(library);
    if (library) dlclose(library);
    if (!loaded) {
        snprintf(error, size, "IL2CPP unavailable");
        return false;
    }
    snprintf(error, size, "Unity diving classes unavailable");
    if (!bindDive(error, size)) return false;
    if (size) error[0] = 0;
    *api = (DaveRuntime){.read = readScene, .protect = protectDive, .edit = editDive,
                         .scale = scaleDive, .effects = updateEffects};
    return true;
}
