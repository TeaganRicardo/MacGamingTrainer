#ifndef MGT_VS_MANAGED_H
#define MGT_VS_MANAGED_H
#include "ManagedMethodMetadata.h"
#include <dlfcn.h>
#include <math.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

/* IL2CPP bindings and live owners for Vampire Survivors 1.17.129.
 * Every field and method is bound by its exact managed type. A binding that
 * does not match stays NULL and only the operation that needs it is refused. */

typedef struct Il2CppClass Class;
typedef struct Il2CppDomain Domain;
typedef struct Il2CppAssembly Assembly;
typedef struct Il2CppImage Image;
typedef struct Il2CppType Type;
typedef struct MethodInfo Method;
typedef struct FieldInfo Field;
typedef struct Il2CppObject Object;
typedef struct Il2CppException Exception;

enum { VS_FIELD_STATIC = 0x10, VS_FIELD_LITERAL = 0x40, VS_LIST_LIMIT = 8192 };

static struct {
    Domain *(*domain_get)(void);
    const Assembly **(*domain_get_assemblies)(Domain *, size_t *);
    const Image *(*assembly_get_image)(const Assembly *);
    const char *(*image_get_name)(const Image *);
    void *(*thread_current)(void);
    Class *(*class_from_name)(const Image *, const char *, const char *);
    Class *(*class_from_type)(const Type *);
    const Type *(*class_get_type)(Class *);
    const char *(*class_get_name)(Class *);
    bool (*class_is_inited)(Class *);
    bool (*class_is_assignable_from)(Class *, Class *);
    int (*class_get_rank)(Class *);
    Class *(*class_get_element_class)(Class *);
    const Method *(*class_get_methods)(Class *, void **);
    Field *(*class_get_fields)(Class *, void **);
    Field *(*class_get_field_from_name)(Class *, const char *);
    Object *(*type_get_object)(const Type *);
    bool (*type_is_byref)(const Type *);
    const char *(*method_get_name)(const Method *);
    uint32_t (*method_get_flags)(const Method *, uint32_t *);
    bool (*method_is_generic)(const Method *);
    uint32_t (*method_get_param_count)(const Method *);
    const Type *(*method_get_param)(const Method *, uint32_t);
    const Type *(*method_get_return_type)(const Method *);
    const char *(*field_get_name)(Field *);
    const Type *(*field_get_type)(Field *);
    uint32_t (*field_get_flags)(Field *);
    void (*field_get_value)(Object *, Field *, void *);
    void (*field_set_value)(Object *, Field *, void *);
    void (*field_static_get_value)(Field *, void *);
    Object *(*runtime_invoke)(const Method *, void *, void **, Exception **);
    Object *(*object_new)(Class *);
    Class *(*object_get_class)(Object *);
    void *(*object_unbox)(Object *);
    const Method *(*object_get_virtual_method)(Object *, const Method *);
    uint32_t (*array_length)(Object *);
    int (*array_element_size)(Class *);
    uint32_t (*array_object_header_size)(void);
} vsManaged;

static bool vsResolveManagedApi(void *image) {
#define BIND(name) if (!(vsManaged.name = dlsym(image, "il2cpp_" #name))) return false
    BIND(domain_get); BIND(domain_get_assemblies); BIND(assembly_get_image); BIND(image_get_name);
    BIND(thread_current); BIND(class_from_name); BIND(class_from_type); BIND(class_get_type);
    BIND(class_get_name); BIND(class_is_inited); BIND(class_is_assignable_from); BIND(class_get_rank);
    BIND(class_get_element_class); BIND(class_get_methods); BIND(class_get_fields);
    BIND(class_get_field_from_name); BIND(type_get_object); BIND(type_is_byref);
    BIND(method_get_name); BIND(method_get_flags); BIND(method_is_generic);
    BIND(method_get_param_count); BIND(method_get_param); BIND(method_get_return_type);
    BIND(field_get_name); BIND(field_get_type); BIND(field_get_flags); BIND(field_get_value);
    BIND(field_set_value); BIND(field_static_get_value); BIND(runtime_invoke); BIND(object_new);
    BIND(object_get_class); BIND(object_unbox); BIND(object_get_virtual_method);
    BIND(array_length); BIND(array_element_size); BIND(array_object_header_size);
#undef BIND
    return true;
}

/* X(member, image, namespace, name) */
#define VS_CLASSES(X) \
    X(unityObject, unity, "UnityEngine", "Object") \
    X(projectContext, zenject, "Zenject", "ProjectContext") \
    X(diContainer, zenject, "Zenject", "DiContainer") \
    X(gm, game, "VampireSurvivors.Framework", "GM") \
    X(gameManager, game, "VampireSurvivors.Framework", "GameManager") \
    X(levelUpFactory, game, "VampireSurvivors.Framework", "LevelUpFactory") \
    X(weaponsFacade, game, "VampireSurvivors.Framework", "WeaponsFacade") \
    X(accessoriesFacade, game, "VampireSurvivors.Framework", "AccessoriesFacade") \
    X(arcanaManager, game, "VampireSurvivors.Framework", "ArcanaManager") \
    X(eggFloat, game, "VampireSurvivors.Framework.NumberTypes", "EggFloat") \
    X(eggDouble, game, "VampireSurvivors.Framework.NumberTypes", "EggDouble") \
    X(eggManager, game, "VampireSurvivors", "EggManager") \
    X(goldFingerManager, game, "VampireSurvivors", "GoldFingerManager") \
    X(goldFeverController, game, "VampireSurvivors", "GoldFeverController") \
    X(playerOptions, game, "VampireSurvivors.Objects", "PlayerOptions") \
    X(playerStats, game, "VampireSurvivors.Objects", "PlayerModifierStats") \
    X(magnetZone, game, "VampireSurvivors.Objects", "MagnetZone") \
    X(phaserGameObject, phaser, "", "PhaserGameObject") \
    X(baseBody, phaser, "", "BaseBody") \
    X(stage, game, "VampireSurvivors.Objects", "Stage") \
    X(stageEventManager, game, "VampireSurvivors.Objects", "StageEventManager") \
    X(destructibles, game, "VampireSurvivors.Objects", "DestructibleManager") \
    X(pickup, game, "VampireSurvivors.Objects.Pickups", "Pickup") \
    X(pickupManager, game, "VampireSurvivors.Objects.Pickups", "PickupManager") \
    X(equipment, game, "VampireSurvivors.Objects", "Equipment") \
    X(equipmentManager, game, "VampireSurvivors.Objects", "EquipmentManager") \
    X(character, game, "VampireSurvivors.Objects.Characters", "CharacterController") \
    X(enemy, game, "VampireSurvivors.Objects.Characters", "EnemyController") \
    X(config, game, "VampireSurvivors.Data", "PlayerOptionsData") \
    X(dataManager, game, "VampireSurvivors.Data", "DataManager") \
    X(treasure, game, "VampireSurvivors.Data.Stage", "Treasure") \
    X(powerUpLevel, game, "VampireSurvivors.Data.PowerUp", "PowerUpLevel") \
    X(weaponType, game, "VampireSurvivors.Data", "WeaponType") \
    X(characterType, game, "VampireSurvivors.Data", "CharacterType") \
    X(stageType, game, "VampireSurvivors.Data", "StageType") \
    X(powerUpType, game, "VampireSurvivors.Data", "PowerUpType") \
    X(arcanaType, game, "VampireSurvivors.Data", "ArcanaType") \
    X(itemType, game, "VampireSurvivors.Data", "ItemType") \
    X(secretType, game, "VampireSurvivors.Data", "SecretType")

/* X(member, class, name, type, static) */
#define VS_FIELDS(X) \
    X(contextInstance, projectContext, "_instance", "ProjectContext", true) \
    X(contextContainer, projectContext, "_container", "DiContainer", false) \
    X(gmCore, gm, "Core", "GameManager", true) \
    X(gmOptions, gameManager, "_playerOptions", "PlayerOptions", false) \
    X(gmStage, gameManager, "_stage", "Stage", false) \
    X(gmCharacters, gameManager, "_mainCharacters", "List`1", false) \
    X(gmLevelUp, gameManager, "_levelUpFactory", "LevelUpFactory", false) \
    X(gmWeapons, gameManager, "_weaponsFacade", "WeaponsFacade", false) \
    X(gmAccessories, gameManager, "_accessoriesFacade", "AccessoriesFacade", false) \
    X(gmArcanas, gameManager, "_arcanaManager", "ArcanaManager", false) \
    X(gmEggs, gameManager, "_eggManager", "EggManager", false) \
    X(gmGoldFinger, gameManager, "<GoldFingerManager>k__BackingField", "GoldFingerManager", false) \
    X(gmData, gameManager, "_dataManager", "DataManager", false) \
    X(gmRunning, gameManager, "_isGameRunning", "Boolean", false) \
    X(gmPaused, gameManager, "_isPaused", "Boolean", false) \
    X(gmGameOver, gameManager, "_inGameOverState", "Boolean", false) \
    X(gmScreens, gameManager, "_queuedUiTransitions", "List`1", false) \
    X(gmCoinDrops, gameManager, "_coinsToSpawn", "List`1", false) \
    X(gmGems, gameManager, "_gems", "HashSet`1", false) \
    X(gmBloodGems, gameManager, "_bloodGems", "HashSet`1", false) \
    X(gmFingerActive, gameManager, "<HasGfBonus>k__BackingField", "Boolean", false) \
    X(fingerElapsed, goldFingerManager, "_elapsedGfBonusTime", "Single", false) \
    X(feverCurrent, goldFeverController, "<Current>k__BackingField", "GoldFeverController", true) \
    X(feverActive, goldFeverController, "_isActive", "Boolean", false) \
    X(feverElapsed, goldFeverController, "_totalTime", "Single", false) \
    X(feverDuration, goldFeverController, "_durationInMS", "Single", false) \
    X(pickupHoming, pickup, "_goToPlayer", "Boolean", false) \
    X(pickupItems, pickupManager, "PickupItems", "List`1", true) \
    X(xpFactor, levelUpFactory, "_currentXpFactor", "Single", false) \
    X(mainConfig, playerOptions, "_mainGameConfig", "PlayerOptionsData", false) \
    X(characterStats, character, "_playerStats", "PlayerModifierStats", false) \
    X(characterMagnet, character, "_magnet", "MagnetZone", false) \
    X(phaserBody, phaserGameObject, "body", "BaseBody", false) \
    X(bodyIsCircle, baseBody, "_isCircle", "Boolean", false) \
    X(characterWeapons, character, "_weaponsManager", "CharacterWeaponsManager", false) \
    X(characterAccessories, character, "_accessoriesManager", "CharacterAccessoriesManager", false) \
    X(characterHealth, character, "_currentHp", "Single", false) \
    X(characterXp, character, "_xp", "Single", false) \
    X(enemyHealth, enemy, "_hp", "Single", false) \
    X(floatValue, eggFloat, "_val", "Single", false) \
    X(floatEggs, eggFloat, "_eggVal", "Single", false) \
    X(doubleValue, eggDouble, "_val", "Double", false) \
    X(doubleEggs, eggDouble, "_eggVal", "Double", false) \
    X(statRerolls, playerStats, "<ReRolls>k__BackingField", "EggFloat", false) \
    X(statSkips, playerStats, "<Skips>k__BackingField", "EggFloat", false) \
    X(statBanishes, playerStats, "<Banish>k__BackingField", "EggFloat", false) \
    X(statRevivals, playerStats, "<Revivals>k__BackingField", "EggDouble", false) \
    X(activeEquipment, equipmentManager, "<ActiveEquipment>k__BackingField", "List`1", false) \
    X(equipmentType, equipment, "_equipmentType", "WeaponType", false) \
    X(equipmentLevel, equipment, "<Level>k__BackingField", "Int32", false) \
    X(equipmentLevels, equipment, "<LevelsNumber>k__BackingField", "Int32", false) \
    X(activeArcanas, arcanaManager, "<ActiveArcanas>k__BackingField", "List`1", false) \
    X(stageEvents, stage, "_stageEventManager", "StageEventManager", false) \
    X(stageEnemies, stage, "_spawnedEnemies", "List`1", false) \
    X(stageSpawnType, stage, "_spawnType", "SpawnType", false) \
    X(stageEnemyTypes, stage, "_enemyTypes", "List`1", false) \
    X(boughtPowerUps, config, "<BoughtPowerups>k__BackingField", "List`1", false) \
    X(powerUpId, powerUpLevel, "PowerUp", "PowerUpType", false) \
    X(powerUpRank, powerUpLevel, "Level", "Int32", false) \
    X(eggInfo, config, "<CharacterEggInfo>k__BackingField", "Dictionary`2", false) \
    X(eggCount, config, "<CharacterEggCount>k__BackingField", "Dictionary`2", false) \
    X(eggTotal, config, "<TotalEggCount>k__BackingField", "Single", false) \
    X(treasureLevel, treasure, "<level>k__BackingField", "Int32", false) \
    X(treasureChances, treasure, "<chances>k__BackingField", "List`1", false) \
    X(treasurePrizes, treasure, "<prizeTypes>k__BackingField", "List`1", false)

/* X(member, class, name, "Return(Parameter,Parameter)", static) */
#define VS_METHODS(X) \
    X(unityAlive, unityObject, "op_Implicit", "Boolean(Object)", true) \
    X(unityId, unityObject, "GetInstanceID", "Int32()", false) \
    X(tryResolve, diContainer, "TryResolve", "Object(Type)", false) \
    X(isOnline, gameManager, "get_IsOnlineMultiplayer", "Boolean()", false) \
    X(vacuum, gameManager, "TurnOnVacuum", "Void(CharacterController)", false) \
    X(rosary, gameManager, "RosaryDamage", "Void(Boolean,Single,WeaponType,Boolean)", false) \
    X(goldFever, gameManager, "TriggerGoldFever", "Void(Single)", false) \
    X(enterShop, gameManager, "QueueEnterShop", \
      "Void(CharacterController,MerchantInventoryType,PickupCustomMerchant)", false) \
    X(openArcana, gameManager, "QueueOpenArcana", "Void(ArcanaUiType,CharacterController)", false) \
    X(openSurvarots, gameManager, "QueueOpenSurvarots", "Void(Int32,CharacterController)", false) \
    X(makeTreasure, gameManager, "MakeTreasure", "TreasureChest(Vector2,Treasure,Boolean)", false) \
    X(makePickup, gameManager, "MakePickup", \
      "Pickup(Vector2,ItemType,WeaponType,Single,ItemType,Boolean,Boolean,Boolean,Boolean)", false) \
    X(treasureLevel, stage, "SetTreasureLevelFromChance", "Int32(Treasure)", false) \
    X(activeDestructibles, destructibles, "AllActiveDestructibles", "List`1()", true) \
    X(treasureInit, treasure, ".ctor", "Void()", false) \
    X(updateXpFactor, levelUpFactory, "CalculateXpFactor", "Void()", false) \
    X(getConfig, playerOptions, "get_Config", "PlayerOptionsData()", false) \
    X(save, playerOptions, "Save", "Void(Boolean,Boolean)", false) \
    X(setCoins, playerOptions, "SetCoins", "Void(Single)", false) \
    X(reconcilePowerUps, playerOptions, "ReconcilePowerUpsWithData", "Void()", false) \
    X(powerUpInit, powerUpLevel, ".ctor", "Void()", false) \
    X(position, character, "get_CurrentPos", "Vector2()", false) \
    X(updateMagnet, character, "UpdateMagnet", "Void()", false) \
    X(phaserRadius, baseBody, "get_PhaserRadius", "Single()", false) \
    X(addWeapon, weaponsFacade, "AddWeapon", "Weapon(WeaponType,CharacterController,Boolean)", false) \
    X(removeWeapon, weaponsFacade, "RemoveWeapon", "Weapon(WeaponType,CharacterController,Boolean)", false) \
    X(addAccessory, accessoriesFacade, "AddAccessory", "Void(WeaponType,CharacterController,Boolean)", false) \
    X(removeAccessory, accessoriesFacade, "RemoveAccessory", "Void(WeaponType,CharacterController,Boolean)", false) \
    X(equipmentLevelUp, equipment, "LevelUp", "Boolean(Boolean)", false) \
    X(triggerArcana, arcanaManager, "TriggerArcana", "Void(ArcanaType)", false) \
    X(goldFinger, goldFingerManager, "ActivateGoldFinger", "Void(CharacterController)", false) \
    X(lightEgg, eggManager, "LightEggForCharacter", "Void(CharacterType,Single)", false)

static struct {
#define X(member, image, space, name) Class *member;
    VS_CLASSES(X)
#undef X
} vsClass;

static struct {
#define X(member, owner, name, type, isStatic) Field *member;
    VS_FIELDS(X)
#undef X
} vsField;

static struct {
#define X(member, owner, name, signature, isStatic) const Method *member;
    VS_METHODS(X)
#undef X
} vsMethod;

static bool vsBound;
static const Image *vsGameImage;

/* ---------- Typed lookup ---------- */

static const char *vsTypeName(const Type *type) {
    Class *owner = type ? vsManaged.class_from_type(type) : NULL;
    const char *name = owner ? vsManaged.class_get_name(owner) : NULL;
    return name ? name : "?";
}

static Field *vsFindField(Class *owner, const char *name, const char *type, bool isStatic) {
    Field *field = owner ? vsManaged.class_get_field_from_name(owner, name) : NULL;
    if (!field || (type && strcmp(vsTypeName(vsManaged.field_get_type(field)), type)) ||
        ((vsManaged.field_get_flags(field) & VS_FIELD_STATIC) != 0) != isStatic) return NULL;
    return field;
}

static const Method *vsFindMethod(Class *owner, const char *name, const char *signature, bool isStatic) {
    if (!owner) return NULL;
    void *cursor = NULL;
    const Method *method, *found = NULL;
    while ((method = vsManaged.class_get_methods(owner, &cursor))) {
        uint32_t implementation = 0;
        const unsigned count = vsManaged.method_get_param_count(method);
        const MGTManagedMethodShape shape = {count, isStatic};
        if (!mgtManagedNameMatches(vsManaged.method_get_name(method), name) ||
            vsManaged.method_is_generic(method) ||
            !mgtManagedMethodKindMatches(shape, vsManaged.method_get_flags(method, &implementation))) continue;
        char actual[256];
        int length = snprintf(actual, sizeof(actual), "%s(", vsTypeName(vsManaged.method_get_return_type(method)));
        for (unsigned i = 0; i < count && length > 0 && (size_t)length < sizeof(actual); ++i) {
            const Type *type = vsManaged.method_get_param(method, i);
            length += snprintf(actual + length, sizeof(actual) - (size_t)length, "%s%s%s", i ? "," : "",
                               vsTypeName(type), type && vsManaged.type_is_byref(type) ? "&" : "");
        }
        if (length <= 0 || (size_t)length + 1 >= sizeof(actual)) continue;
        actual[length] = ')';
        actual[length + 1] = 0;
        if (strcmp(actual, signature)) continue;
        if (found) return NULL;
        found = method;
    }
    return found;
}

static bool vsIsObject(Object *value, Class *type) {
    return value && type && vsManaged.class_is_assignable_from(type, vsManaged.object_get_class(value));
}

/* Returns false when the method is unbound or threw. */
static bool vsCall(const Method *method, Object *owner, void **arguments, Object **result) {
    if (!method) return false;
    Exception *thrown = NULL;
    Object *value = vsManaged.runtime_invoke(method, owner, arguments, &thrown);
    if (result) *result = thrown ? NULL : value;
    return !thrown;
}

static bool vsCallValue(const Method *method, Object *owner, void **arguments, void *out, size_t size) {
    Object *boxed = NULL;
    if (!vsCall(method, owner, arguments, &boxed) || !boxed) return false;
    const void *raw = vsManaged.object_unbox(boxed);
    if (!raw) return false;
    memcpy(out, raw, size);
    return true;
}

static bool vsGet(Object *owner, Field *field, void *out) {
    if (!owner || !field) return false;
    vsManaged.field_get_value(owner, field, out);
    return true;
}

static bool vsSet(Object *owner, Field *field, void *value) {
    if (!owner || !field) return false;
    vsManaged.field_set_value(owner, field, value);
    return true;
}

static Object *vsGetObject(Object *owner, Field *field, Class *type) {
    Object *value = NULL;
    return vsGet(owner, field, &value) && vsIsObject(value, type) ? value : NULL;
}

/* ---------- Lists and enums ---------- */

typedef struct {
    Object *list;
    Class *type;
    uint8_t *items;
    int32_t count;
} VSList;

static bool vsOpenList(Object *owner, Field *field, Class *element, size_t stride, VSList *out) {
    memset(out, 0, sizeof(*out));
    Object *list = NULL, *items = NULL;
    if (!element || !vsGet(owner, field, &list) || !list) return false;
    Class *type = vsManaged.object_get_class(list);
    const char *name = vsManaged.class_get_name(type);
    int32_t count = 0;
    if (!name || strcmp(name, "List`1") ||
        !vsGet(list, vsFindField(type, "_size", "Int32", false), &count) ||
        !vsGet(list, vsFindField(type, "_items", NULL, false), &items) || !items) return false;
    Class *array = vsManaged.object_get_class(items);
    if (vsManaged.class_get_rank(array) != 1 || vsManaged.class_get_element_class(array) != element ||
        vsManaged.array_element_size(array) != (int)stride || count < 0 || count > VS_LIST_LIMIT ||
        (uint32_t)count > vsManaged.array_length(items)) return false;
    *out = (VSList){list, type, (uint8_t *)items + vsManaged.array_object_header_size(), count};
    return true;
}

static Object *vsListObject(const VSList *list, int32_t index) {
    return ((Object **)list->items)[index];
}

static bool vsListHasEnum(const VSList *list, int32_t value) {
    for (int32_t i = 0; i < list->count; ++i)
        if (((int32_t *)list->items)[i] == value) return true;
    return false;
}

/* Walks an enum's constants. Reading a constant never runs managed code. */
static const char *vsNextEnum(Class *type, void **cursor, int32_t *value) {
    Field *field;
    while (type && (field = vsManaged.class_get_fields(type, cursor))) {
        if (!(vsManaged.field_get_flags(field) & VS_FIELD_LITERAL)) continue;
        vsManaged.field_static_get_value(field, value);
        return vsManaged.field_get_name(field);
    }
    return NULL;
}

static const char *vsEnumName(Class *type, int32_t value) {
    void *cursor = NULL;
    int32_t candidate = 0;
    const char *name;
    while ((name = vsNextEnum(type, &cursor, &candidate)))
        if (candidate == value) return name;
    return NULL;
}

static bool vsEnumValue(Class *type, const char *name, int32_t *value) {
    void *cursor = NULL;
    const char *candidate;
    while ((candidate = vsNextEnum(type, &cursor, value)))
        if (!strcmp(candidate, name)) return true;
    return false;
}

/* ---------- Binding ---------- */

static bool vsBindManaged(void) {
    Domain *domain = vsManaged.domain_get();
    if (!domain || !vsManaged.thread_current()) return false;
    const Image *unity = NULL, *game = NULL, *zenject = NULL, *phaser = NULL;
    size_t count = 0;
    const Assembly **assemblies = vsManaged.domain_get_assemblies(domain, &count);
    for (size_t i = 0; assemblies && i < count; ++i) {
        const Image *image = vsManaged.assembly_get_image(assemblies[i]);
        const char *name = image ? vsManaged.image_get_name(image) : NULL;
        if (!name) continue;
        if (!strcmp(name, "UnityEngine.CoreModule.dll")) unity = image;
        else if (!strcmp(name, "VampireSurvivors.Runtime.dll")) game = image;
        else if (!strcmp(name, "Zenject.dll")) zenject = image;
        else if (!strcmp(name, "PhaserPort.dll")) phaser = image;
    }
    if (!unity || !game || !zenject) return false;
    vsGameImage = game;
#define X(member, image, space, name) vsClass.member = image ? vsManaged.class_from_name(image, space, name) : NULL;
    VS_CLASSES(X)
#undef X
#define X(member, owner, name, type, isStatic) vsField.member = vsFindField(vsClass.owner, name, type, isStatic);
    VS_FIELDS(X)
#undef X
#define X(member, owner, name, signature, isStatic) \
    vsMethod.member = vsFindMethod(vsClass.owner, name, signature, isStatic);
    VS_METHODS(X)
#undef X
    vsBound = vsMethod.unityAlive && vsMethod.unityId && vsMethod.isOnline && vsMethod.getConfig &&
              vsField.gmCore && vsField.gmOptions;
    return vsBound;
}

/* ---------- Live owners ---------- */

typedef enum { VS_ONLINE_NO, VS_ONLINE_YES, VS_ONLINE_UNKNOWN } VSOnline;

typedef struct {
    Object *manager, *options, *config, *mainConfig, *character, *stats;
    VSOnline online;
    bool paused, adventure;
    char profileOwner[33], runOwner[33];
} VSLive;

static bool vsUnityAlive(Object *value, int32_t *id) {
    uint8_t alive = 0;
    return vsIsObject(value, vsClass.unityObject) &&
           vsCallValue(vsMethod.unityAlive, NULL, (void *[]){value}, &alive, sizeof(alive)) && alive &&
           vsCallValue(vsMethod.unityId, value, NULL, id, sizeof(*id)) && *id;
}

static Object *vsStaticObject(Class *owner, Field *field, Class *type, int32_t *id) {
    Object *value = NULL;
    if (!owner || !field || !vsManaged.class_is_inited(owner)) return NULL;
    vsManaged.field_static_get_value(field, &value);
    return vsIsObject(value, type) && vsUnityAlive(value, id) ? value : NULL;
}

/* Services the game keeps before a run exists, such as in the main menu. */
static Object *vsService(Class *type) {
    int32_t id = 0;
    Object *context = vsStaticObject(vsClass.projectContext, vsField.contextInstance, vsClass.projectContext, &id);
    Object *container = vsGetObject(context, vsField.contextContainer, vsClass.diContainer), *found = NULL;
    Object *managedType = container && type ? vsManaged.type_get_object(vsManaged.class_get_type(type)) : NULL;
    if (!managedType || !vsCall(vsMethod.tryResolve, container, (void *[]){managedType}, &found)) return NULL;
    return vsIsObject(found, type) ? found : NULL;
}

static VSOnline vsReadOnline(Object *manager) {
    uint8_t online = 0;
    if (!manager) return VS_ONLINE_NO;
    if (!vsCallValue(vsMethod.isOnline, manager, NULL, &online, sizeof(online))) return VS_ONLINE_UNKNOWN;
    return online ? VS_ONLINE_YES : VS_ONLINE_NO;
}

static Object *vsManager(int32_t *id) {
    return vsStaticObject(vsClass.gm, vsField.gmCore, vsClass.gameManager, id);
}

static bool vsObserve(VSLive *live) {
    memset(live, 0, sizeof(*live));
    live->online = VS_ONLINE_UNKNOWN;
    if (!vsBound) return false;
    int32_t managerId = 0, characterId = 0;
    live->manager = vsManager(&managerId);
    live->online = vsReadOnline(live->manager);
    if (live->manager) {
        uint8_t running = 0, paused = 0, over = 0;
        live->options = vsGetObject(live->manager, vsField.gmOptions, vsClass.playerOptions);
        live->paused = vsGet(live->manager, vsField.gmPaused, &paused) && paused;
        VSList players;
        if (vsGet(live->manager, vsField.gmRunning, &running) && running &&
            vsGet(live->manager, vsField.gmGameOver, &over) && !over &&
            vsOpenList(live->manager, vsField.gmCharacters, vsClass.character, sizeof(Object *), &players) &&
            players.count > 0) {
            Object *character = vsListObject(&players, 0);
            Object *stats = vsUnityAlive(character, &characterId)
                ? vsGetObject(character, vsField.characterStats, vsClass.playerStats) : NULL;
            if (stats) {
                live->character = character;
                live->stats = stats;
                snprintf(live->runOwner, sizeof(live->runOwner), "%016llx%08x%08x",
                         (unsigned long long)(uintptr_t)character, (uint32_t)managerId, (uint32_t)characterId);
            }
        }
    }
    if (!live->options) live->options = vsService(vsClass.playerOptions);
    Object *config = NULL;
    if (live->options && vsCall(vsMethod.getConfig, live->options, NULL, &config) &&
        vsIsObject(config, vsClass.config)) {
        live->config = config;
        live->mainConfig = vsGetObject(live->options, vsField.mainConfig, vsClass.config);
        live->adventure = config != live->mainConfig;
        snprintf(live->profileOwner, sizeof(live->profileOwner), "%016llx%016llx",
                 (unsigned long long)(uintptr_t)live->options, (unsigned long long)(uintptr_t)config);
    }
    return live->options || live->manager;
}

#endif
