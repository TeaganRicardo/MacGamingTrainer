#include "DaveRuntime.h"
#include <dlfcn.h>
#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>

#include "DaveManaged.h"

static bool resolve(void *image) {
#define BIND(name) if (!(engine.name = dlsym(image, "il2cpp_" #name))) return false
    BIND(domain_get);
    BIND(domain_get_assemblies);
    BIND(assembly_get_image);
    BIND(image_get_name);
    BIND(get_corlib);
    BIND(class_from_name);
    engine.class_get_nested_types = dlsym(image, "il2cpp_class_get_nested_types");
    engine.class_get_name = dlsym(image, "il2cpp_class_get_name");
    BIND(class_get_methods);
    BIND(class_get_type);
    BIND(class_from_type);
    engine.type_is_byref = dlsym(image, "il2cpp_type_is_byref");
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
    engine.field_get_offset = dlsym(image, "il2cpp_field_get_offset");
    BIND(field_get_type);
    BIND(field_static_get_value);
    BIND(class_get_parent);
    BIND(field_get_value_object);
    engine.field_set_value = dlsym(image, "il2cpp_field_set_value");
    BIND(object_get_class);
    BIND(class_is_assignable_from);
    BIND(thread_current);
#undef BIND
    return true;
}

static void bindGameRules(void);
static void bindUnityUI(const Image *unity, Class *object, Class *type);
static void bindGameTime(const Image *game, const Image *core, const Image *unity);
static void bindActivities(const Image *game, const Image *core, Class *object, Class *type);
static void bindItems(const Image *game, const Image *core);
static void bindFarm(const Image *game);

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
    Class *resources = engine.class_from_name(unity, "UnityEngine", "Resources");
    dive.instance = method(resources, "InstanceIDToObject", true, object, integer);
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
        !dive.depleting || !dive.immune) {
        snprintf(error, size, "Missing Unity diving methods");
        return false;
    }
    bindGameRules();
    bindActivities(game, core, object, type);
    bindGameTime(game, core, unity);
    bindUnityUI(unity, object, type);
    bindItems(game, core);
    bindFarm(game);
    return true;
}

#include "DaveActivities.h"
#include "DaveItems.h"
#include "DaveFarm.h"

static void bindUnityUI(const Image *unity, Class *object, Class *type) {
    Class *inactive = engine.class_from_name(unity, "UnityEngine", "FindObjectsInactive");
    if (enumValue(inactive, "Include", &gameAPI.includeInactive))
        gameAPI.findPanel = signature(object, "FindFirstObjectByType", true, object, 2, (Class *[]){type, inactive});
}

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
    if (ruleReady(DAVE_AMMO)) frame->supported |= DAVE_AMMO;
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
    readGuards(player, &frame);
    for (DaveMetric key = DRONES; key <= BREATH_TIME; key++) {
        if (scene->locks && !(key == DRONES && (scene->locks & DAVE_DRONES)) &&
            !(key == TRAPS && (scene->locks & DAVE_TRAPS))) continue;
        if (!dive.get[key] || !dive.set[key]) continue;
        if (key == DRONES || key == TRAPS) {
            int32_t count;
            if (readValue(dive.get[key], player, &count, sizeof(count)) && count >= 0) {
                daveRecord(&frame, key, count);
                DaveFlags bit = key == DRONES ? DAVE_DRONES : DAVE_TRAPS;
                if (ruleReady(bit)) frame.supported |= bit;
            }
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

static DaveFrame sampleRoom(Scene *scene, DaveRegion room) {
    DaveFrame frame = {0};
    if (room == NONE) {
        readSaveIdentity(scene, &frame);
        readGameTime(&frame);
        return frame;
    }
    if (room == DIVING) {
        frame = sampleDive(scene);
        if (frame.actor && frame.actor == actor && active &&
            (frame.protected == PROTECTION || (active & DAVE_HARPOON)))
            frame.harpoonFight = inHarpoonFight(scene->player);
        if (ready(frame)) {
            readBalances(scene, &frame);
            if (!scene->locks || (scene->locks & (DAVE_WEIGHT | DAVE_STEALTH | DAVE_CATCH))) readCargo(scene, &frame);
            if (!scene->locks || (scene->locks & DAVE_TOOLS)) readAccessory(scene, &frame);
            readCombat(scene, &frame);
            if (effects.actor == frame.actor && effects.profile == frame.profile) {
                frame.removedStops = removedStops;
                if (effects.mask & DAVE_FREEZE) frame.frozenFish = (uint32_t)frozenCount;
            }
            readGameTime(&frame);
            return frame;
        }
        // Not actively diving (Farm, Village, Yacht, Boat exterior, Branch, DLC hub,
        // or scene transition): fall through to continuous global save readback.
        frame = (DaveFrame){0};
    }
    frame.region = room == RESTAURANT ? RESTAURANT : BOAT;
    if (frame.region == RESTAURANT) readRestaurant(scene, &frame);
    readPerfectService(&frame);
    readBalances(scene, &frame);
    if (!frame.actor && frame.profile) frame.actor = frame.profile;
    readGameTime(&frame);
    return frame;
}

static DaveFrame sample(Scene *scene) {
    if (!pthread_main_np() || !engine.thread_current() || !engine.domain_get()) return (DaveFrame){0};
    DaveRegion room = currentRoom();
    DaveFrame frame = sampleRoom(scene, room);
    readSharedRules(&frame);
    if (!scene->locks && room != NONE) readActions(&frame);
    return frame;
}

static DaveFrame readScene(DaveFlags locks) { return sample(&(Scene){.locks = locks}); }

static DaveFrame readSaveOnly(void) {
    DaveFrame f = {0};
    if (pthread_main_np() && engine.thread_current() && engine.domain_get())
        readSaveIdentity(&(Scene){0}, &f);
    return f;
}

static bool editDive(DaveFrame expected, DaveMetric key, float value) {
    Scene scene = {0};
    for (size_t i = 0; i < SUPPLY_COUNT; i++)
        if (key == supplies[i].field) scene.locks = supplies[i].bit;
    DaveFrame frame = sample(&scene);
    if (!frame.actor || !sameScene(frame, expected) || !(frame.metrics & (1u << key))) return false;
    if (!sameSource(key, frame, expected) || (frame.readOnly & (1u << key))) return false;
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

static bool updateEffects(DaveFrame expected, DaveFlags mask) {
    Scene scene = {.locks = mask | effects.mask};
    DaveFrame frame = sample(&scene);
    if (!sameScene(frame, expected) || (mask & ~frame.supported)) return false;
    return applyEffects(&scene, frame, mask);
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
                         .scale = scaleDive, .effects = updateEffects, .share = shareRules,
                         .run = runFarm, .stock = setStock, .counts = readCounts,
                         .readSave = readSaveOnly};
    return true;
}
