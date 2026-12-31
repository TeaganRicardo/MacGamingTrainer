#ifndef MGT_VS_MANAGED_H
#define MGT_VS_MANAGED_H
#include "ManagedMethodMetadata.h"
#include <dlfcn.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

/* IL2CPP reflection & live owner observation for Vampire Survivors 1.17.129.
 * Pure reads never mutate game objects or trigger static class constructors. */

typedef struct Il2CppClass Class;
typedef struct Il2CppDomain Domain;
typedef struct Il2CppAssembly Assembly;
typedef struct Il2CppImage Image;
typedef struct Il2CppType Type;
typedef struct MethodInfo Method;
typedef struct FieldInfo Field;
typedef struct Il2CppObject Object;
typedef struct Il2CppException Exception;

static struct {
    Domain *(*domain_get)(void);
    const Assembly **(*domain_get_assemblies)(Domain *, size_t *);
    const Image *(*assembly_get_image)(const Assembly *);
    const char *(*image_get_name)(const Image *);
    const Image *(*get_corlib)(void);
    Class *(*class_from_name)(const Image *, const char *, const char *);
    const char *(*class_get_name)(Class *);
    const char *(*class_get_namespace)(Class *);
    int32_t (*string_length)(Object *);
    const uint16_t *(*string_chars)(Object *);
    Object *(*string_new)(const char *);
    uint32_t (*array_length)(Object *);
    const Method *(*class_get_methods)(Class *, void **);
    Class *(*class_from_type)(const Type *);
    const Type *(*class_get_type)(Class *);
    Object *(*type_get_object)(const Type *);
    bool (*type_is_byref)(const Type *);
    bool (*class_is_inited)(Class *);
    bool (*class_is_valuetype)(Class *);
    bool (*class_is_enum)(Class *);
    const char *(*method_get_name)(const Method *);
    uint32_t (*method_get_flags)(const Method *, uint32_t *);
    bool (*method_is_generic)(const Method *);
    uint32_t (*method_get_param_count)(const Method *);
    const Type *(*method_get_param)(const Method *, uint32_t);
    const Type *(*method_get_return_type)(const Method *);
    Object *(*runtime_invoke)(const Method *, void *, void **, Exception **);
    void *(*object_unbox)(Object *);
    Object *(*object_new)(Class *);
    Object *(*value_box)(Class *, void *);
    Field *(*class_get_field_from_name)(Class *, const char *);
    const Type *(*field_get_type)(Field *);
    void (*field_get_value)(Object *, Field *, void *);
    void (*field_set_value)(Object *, Field *, void *);
    size_t (*field_get_offset)(Field *);
    uint32_t (*field_get_flags)(Field *);
    void (*field_static_get_value)(Field *, void *);
    Class *(*object_get_class)(Object *);
    bool (*class_is_assignable_from)(Class *, Class *);
    void *(*thread_current)(void);
} vsManaged;

static struct {
    const Image *coreImage;
    const Image *unityImage;
    const Image *gameImage;
    const Image *zenjectImage;
    Class *unityObject, *int32Type, *singleType, *doubleType, *booleanType, *stringType, *voidType, *systemEnum;
    Class *gmClass, *gameManager, *playerOptions, *playerOptionsData, *characterController, *enemyController;
    Class *playerModifierStats, *eggFloat, *eggDouble, *stage, *equipment, *equipmentManager;
    Class *weaponsManager, *accessoriesManager, *arcanaManager, *eggManager, *dataManager;
    Class *adventureManager, *goldFingerManager, *stageEventManager, *weaponsFacade, *accessoriesFacade;
    Class *projectContext, *diContainer, *levelUpFactory;
    Class *weaponTypeEnum, *characterTypeEnum, *stageTypeEnum, *powerUpTypeEnum, *arcanaTypeEnum, *itemTypeEnum, *secretTypeEnum;
    const Method *unityInstanceID, *unityIsAlive, *diTryResolve;
    const Method *enumGetName, *enumTryParse, *enumToObject;
    Field *gmCore;
    Field *projectContextInstance, *projectContextContainer;
    Field *gmPlayerOptions, *gmStage, *gmMainCharacters, *gmLevelUpFactory, *gmWeaponsFacade, *gmAccessoriesFacade;
    Field *gmArcanaManager, *gmEggManager, *gmGoldFingerManager, *gmAdventureManager, *gmDataManager;
    Field *gmSurvivedSeconds, *gmSecondsTickerTimer, *gmUpdateFreq, *gmIsGameRunning, *gmIsPaused, *gmInGameOver;
    Field *poMainConfig, *poAdventureConfig, *poAdventureManager;
    Field *podCoins, *podRunCoins, *podAdventureStars, *podRunKillCount;
    Field *podBoughtPowerups, *podUnlockedChars, *podBoughtChars, *podUnlockedStages, *podUnlockedHypers;
    Field *podUnlockedArcanas, *podUnlockedWeapons, *podCollectedWeapons, *podCollectedItems, *podSecrets;
    Field *ccCurrentHp, *ccLevel, *ccXp, *ccPlayerStats, *ccWeaponsManager, *ccAccessoriesManager;
    Field *ccMaxWeaponCount, *ccMaxAccessoryCount, *ccIgnoreWalls, *ccCharacterType;
    Field *eggFloatVal, *eggFloatEggVal, *eggDoubleVal, *eggDoubleEggVal;
    Field *eqActiveList, *eqType, *eqLevel, *eqLevelsNumber;
    Field *arcanaMaxPerRun, *arcanaActiveList;
    Field *stageEventManagerField;
    /* Stats fields on PlayerModifierStats */
    Field *statPower, *statArea, *statSpeed, *statMoveSpeed, *statGrowth, *statLuck;
    Field *statDuration, *statCooldown, *statAmount, *statArmor, *statGreed, *statRegen;
    Field *statReRolls, *statSkips, *statMaxHp, *statMagnet, *statCurse, *statBanish;
    Field *statRevivals, *statCharm, *statDefang;
    /* Methods on runtime objects */
    const Method *poGetConfig, *poSave, *poSetCoins;
    const Method *gmGetIsOnline, *gmTurnOnVacuum, *gmRosaryDamage, *gmTriggerGoldFever;
    const Method *gmQueueEnterShop, *gmMakeTreasure, *gmMakePickup, *gmQueueOpenArcana, *gmQueueOpenSurvarots;
    const Method *ccLevelUp, *ccUpdateMagnet, *ccUpdateBoxCollider;
    const Method *eqLevelUp;
    const Method *weaponsAdd, *weaponsRemove, *accessoriesAdd, *accessoriesRemove;
    const Method *arcanaTrigger;
    const Method *goldFingerActivate;
    const Method *eggLightForChar, *eggRemoveAll;
    const Method *poUnlockChar, *poBuyChar, *poUnlockStage, *poUnlockHyper, *poUnlockWeapon, *poUnlockItem;
    const Method *poUnlockArcana, *poUnlockSecret, *poReconcilePowerUps;
    bool bound;
} vsApi;

static bool vsResolveManagedApi(void *image) {
#define BIND(name) if (!(vsManaged.name = dlsym(image, "il2cpp_" #name))) return false
    BIND(domain_get); BIND(domain_get_assemblies); BIND(assembly_get_image); BIND(image_get_name);
    BIND(get_corlib); BIND(class_from_name); BIND(class_get_name); BIND(class_get_namespace);
    BIND(string_length); BIND(string_chars); BIND(string_new); BIND(array_length);
    BIND(class_get_methods); BIND(class_from_type); BIND(class_get_type); BIND(type_get_object);
    BIND(type_is_byref); BIND(class_is_inited); BIND(class_is_valuetype); BIND(class_is_enum);
    BIND(method_get_name); BIND(method_get_flags); BIND(method_is_generic);
    BIND(method_get_param_count); BIND(method_get_param); BIND(method_get_return_type);
    BIND(runtime_invoke); BIND(object_unbox); BIND(object_new); BIND(value_box);
    BIND(class_get_field_from_name); BIND(field_get_type); BIND(field_get_value); BIND(field_set_value);
    BIND(field_get_offset); BIND(field_get_flags); BIND(field_static_get_value);
    BIND(object_get_class); BIND(class_is_assignable_from); BIND(thread_current);
#undef BIND
    return true;
}

static bool vsIsObject(Object *value, Class *type) {
    return value && type && vsManaged.class_is_assignable_from(type, vsManaged.object_get_class(value));
}

static bool vsCallChecked(const Method *method, Object *obj, void **args, Object **result) {
    if (!method) return false;
    Exception *ex = NULL;
    Object *ret = vsManaged.runtime_invoke(method, obj, args, &ex);
    if (result) *result = ret;
    return ex == NULL;
}

static const Method *vsFindMethod(Class *cls, const char *name, int paramCount, bool isStatic) {
    if (!cls) return NULL;
    void *cursor = NULL;
    const Method *m;
    const MGTManagedMethodShape shape = {(unsigned)(paramCount < 0 ? 0 : paramCount), isStatic};
    while ((m = vsManaged.class_get_methods(cls, &cursor))) {
        uint32_t impl = 0;
        if (!mgtManagedNameMatches(vsManaged.method_get_name(m), name) || vsManaged.method_is_generic(m)) continue;
        if (!mgtManagedMethodKindMatches(shape, vsManaged.method_get_flags(m, &impl))) continue;
        if (paramCount >= 0 && (int)vsManaged.method_get_param_count(m) != paramCount) continue;
        return m;
    }
    return NULL;
}

static Field *vsField(Class *cls, const char *name) {
    return cls ? vsManaged.class_get_field_from_name(cls, name) : NULL;
}

static bool vsStaticObject(Class *owner, Field *field, Class *type, Object **out) {
    if (!owner || !field || !vsManaged.class_is_inited(owner)) return false;
    *out = NULL;
    vsManaged.field_static_get_value(field, out);
    return !*out || !type || vsIsObject(*out, type);
}

static bool vsObjectField(Object *owner, Field *field, Class *type, Object **out) {
    if (!owner || !field) return false;
    *out = NULL;
    vsManaged.field_get_value(owner, field, out);
    return !*out || !type || vsIsObject(*out, type);
}

static bool vsReadUnityAlive(Object *obj, int32_t *instanceID) {
    if (!obj || !vsIsObject(obj, vsApi.unityObject)) return false;
    Object *box = NULL;
    if (!vsCallChecked(vsApi.unityIsAlive, NULL, (void *[]){obj}, &box) || !box) return false;
    void *raw = vsManaged.object_unbox(box);
    if (!raw || !*(uint8_t *)raw) return false;
    if (instanceID) {
        Object *idBox = NULL;
        if (!vsCallChecked(vsApi.unityInstanceID, obj, NULL, &idBox) || !idBox) return false;
        void *idRaw = vsManaged.object_unbox(idBox);
        if (!idRaw) return false;
        memcpy(instanceID, idRaw, sizeof(*instanceID));
        if (*instanceID == 0) return false;
    }
    return true;
}

static bool vsBindManaged(void) {
    Domain *domain = vsManaged.domain_get();
    const Image *core = vsManaged.get_corlib(), *unity = NULL, *game = NULL, *zenject = NULL;
    if (!domain || !core || !vsManaged.thread_current()) return false;
    size_t count = 0;
    const Assembly **assemblies = vsManaged.domain_get_assemblies(domain, &count);
    for (size_t i = 0; assemblies && i < count; ++i) {
        const Image *img = vsManaged.assembly_get_image(assemblies[i]);
        const char *name = img ? vsManaged.image_get_name(img) : NULL;
        if (!name) continue;
        if (!strcmp(name, "UnityEngine.CoreModule.dll")) unity = img;
        else if (!strcmp(name, "VampireSurvivors.Runtime.dll")) game = img;
        else if (!strcmp(name, "Zenject.dll")) zenject = img;
    }
    if (!unity || !game) return false;
    memset(&vsApi, 0, sizeof(vsApi));
    vsApi.coreImage = core;
    vsApi.unityImage = unity;
    vsApi.gameImage = game;
    vsApi.zenjectImage = zenject;

    vsApi.unityObject = vsManaged.class_from_name(unity, "UnityEngine", "Object");
    vsApi.int32Type = vsManaged.class_from_name(core, "System", "Int32");
    vsApi.singleType = vsManaged.class_from_name(core, "System", "Single");
    vsApi.doubleType = vsManaged.class_from_name(core, "System", "Double");
    vsApi.booleanType = vsManaged.class_from_name(core, "System", "Boolean");
    vsApi.stringType = vsManaged.class_from_name(core, "System", "String");
    vsApi.voidType = vsManaged.class_from_name(core, "System", "Void");
    vsApi.systemEnum = vsManaged.class_from_name(core, "System", "Enum");

    vsApi.gmClass = vsManaged.class_from_name(game, "VampireSurvivors.Framework", "GM");
    vsApi.gameManager = vsManaged.class_from_name(game, "VampireSurvivors.Framework", "GameManager");
    vsApi.playerOptions = vsManaged.class_from_name(game, "VampireSurvivors.Objects", "PlayerOptions");
    vsApi.playerOptionsData = vsManaged.class_from_name(game, "VampireSurvivors.Data", "PlayerOptionsData");
    vsApi.characterController = vsManaged.class_from_name(game, "VampireSurvivors.Objects.Characters", "CharacterController");
    vsApi.enemyController = vsManaged.class_from_name(game, "VampireSurvivors.Objects.Characters", "EnemyController");
    vsApi.playerModifierStats = vsManaged.class_from_name(game, "VampireSurvivors.Objects", "PlayerModifierStats");
    vsApi.eggFloat = vsManaged.class_from_name(game, "VampireSurvivors.Framework.NumberTypes", "EggFloat");
    vsApi.eggDouble = vsManaged.class_from_name(game, "VampireSurvivors.Framework.NumberTypes", "EggDouble");
    vsApi.stage = vsManaged.class_from_name(game, "VampireSurvivors.Objects", "Stage");
    vsApi.equipment = vsManaged.class_from_name(game, "VampireSurvivors.Objects", "Equipment");
    vsApi.equipmentManager = vsManaged.class_from_name(game, "VampireSurvivors.Objects", "EquipmentManager");
    vsApi.weaponsManager = vsManaged.class_from_name(game, "VampireSurvivors.Objects", "CharacterWeaponsManager");
    vsApi.accessoriesManager = vsManaged.class_from_name(game, "VampireSurvivors.Objects", "CharacterAccessoriesManager");
    vsApi.arcanaManager = vsManaged.class_from_name(game, "VampireSurvivors.Framework", "ArcanaManager");
    vsApi.eggManager = vsManaged.class_from_name(game, "VampireSurvivors", "EggManager");
    vsApi.dataManager = vsManaged.class_from_name(game, "VampireSurvivors.Data", "DataManager");
    vsApi.adventureManager = vsManaged.class_from_name(game, "VampireSurvivors.App.Scripts.Framework.Adventures", "AdventureManager");
    vsApi.goldFingerManager = vsManaged.class_from_name(game, "VampireSurvivors", "GoldFingerManager");
    vsApi.stageEventManager = vsManaged.class_from_name(game, "VampireSurvivors.Objects", "StageEventManager");
    vsApi.weaponsFacade = vsManaged.class_from_name(game, "VampireSurvivors.Framework", "WeaponsFacade");
    vsApi.accessoriesFacade = vsManaged.class_from_name(game, "VampireSurvivors.Framework", "AccessoriesFacade");
    vsApi.levelUpFactory = vsManaged.class_from_name(game, "VampireSurvivors.Framework", "LevelUpFactory");

    vsApi.weaponTypeEnum = vsManaged.class_from_name(game, "VampireSurvivors.Data", "WeaponType");
    vsApi.characterTypeEnum = vsManaged.class_from_name(game, "VampireSurvivors.Data", "CharacterType");
    vsApi.stageTypeEnum = vsManaged.class_from_name(game, "VampireSurvivors.Data", "StageType");
    vsApi.powerUpTypeEnum = vsManaged.class_from_name(game, "VampireSurvivors.Data", "PowerUpType");
    vsApi.arcanaTypeEnum = vsManaged.class_from_name(game, "VampireSurvivors.Data", "ArcanaType");
    vsApi.itemTypeEnum = vsManaged.class_from_name(game, "VampireSurvivors.Data", "ItemType");
    vsApi.secretTypeEnum = vsManaged.class_from_name(game, "VampireSurvivors.Data", "SecretType");

    if (zenject) {
        vsApi.projectContext = vsManaged.class_from_name(zenject, "Zenject", "ProjectContext");
        vsApi.diContainer = vsManaged.class_from_name(zenject, "Zenject", "DiContainer");
        vsApi.projectContextInstance = vsField(vsApi.projectContext, "_instance");
        vsApi.projectContextContainer = vsField(vsApi.projectContext, "_container");
        vsApi.diTryResolve = vsFindMethod(vsApi.diContainer, "TryResolve", 1, false);
    }

    if (!vsApi.unityObject || !vsApi.gmClass || !vsApi.gameManager || !vsApi.playerOptions ||
        !vsApi.playerOptionsData || !vsApi.characterController || !vsApi.playerModifierStats) {
        return false;
    }

    vsApi.unityInstanceID = vsFindMethod(vsApi.unityObject, "GetInstanceID", 0, false);
    vsApi.unityIsAlive = vsFindMethod(vsApi.unityObject, "op_Implicit", 1, true);
    vsApi.enumGetName = vsFindMethod(vsApi.systemEnum, "GetName", 2, true);

    vsApi.gmCore = vsField(vsApi.gmClass, "Core");
    vsApi.gmPlayerOptions = vsField(vsApi.gameManager, "_playerOptions");
    vsApi.gmStage = vsField(vsApi.gameManager, "_stage");
    vsApi.gmMainCharacters = vsField(vsApi.gameManager, "_mainCharacters");
    vsApi.gmLevelUpFactory = vsField(vsApi.gameManager, "_levelUpFactory");
    vsApi.gmWeaponsFacade = vsField(vsApi.gameManager, "_weaponsFacade");
    vsApi.gmAccessoriesFacade = vsField(vsApi.gameManager, "_accessoriesFacade");
    vsApi.gmArcanaManager = vsField(vsApi.gameManager, "_arcanaManager");
    vsApi.gmEggManager = vsField(vsApi.gameManager, "_eggManager");
    vsApi.gmGoldFingerManager = vsField(vsApi.gameManager, "<GoldFingerManager>k__BackingField");
    vsApi.gmAdventureManager = vsField(vsApi.gameManager, "_adventureManager");
    vsApi.gmDataManager = vsField(vsApi.gameManager, "_dataManager");
    vsApi.gmSurvivedSeconds = vsField(vsApi.gameManager, "<SurvivedSeconds>k__BackingField");
    vsApi.gmSecondsTickerTimer = vsField(vsApi.gameManager, "_secondsTickerTimer");
    vsApi.gmUpdateFreq = vsField(vsApi.gameManager, "UpdateFreq");
    vsApi.gmIsGameRunning = vsField(vsApi.gameManager, "_isGameRunning");
    vsApi.gmIsPaused = vsField(vsApi.gameManager, "_isPaused");
    vsApi.gmInGameOver = vsField(vsApi.gameManager, "_inGameOverState");

    vsApi.poMainConfig = vsField(vsApi.playerOptions, "_mainGameConfig");
    vsApi.poAdventureConfig = vsField(vsApi.playerOptions, "_currentAdventureSaveData");
    vsApi.poAdventureManager = vsField(vsApi.playerOptions, "_adventureManager");
    vsApi.poGetConfig = vsFindMethod(vsApi.playerOptions, "get_Config", 0, false);
    vsApi.poSave = vsFindMethod(vsApi.playerOptions, "Save", 2, false);
    vsApi.poSetCoins = vsFindMethod(vsApi.playerOptions, "SetCoins", 1, false);
    vsApi.poUnlockChar = vsFindMethod(vsApi.playerOptions, "UnlockCharacter", 1, false);
    vsApi.poBuyChar = vsFindMethod(vsApi.playerOptions, "BuyCharacter", 2, false);
    vsApi.poUnlockStage = vsFindMethod(vsApi.playerOptions, "UnlockStage", 1, false);
    vsApi.poUnlockHyper = vsFindMethod(vsApi.playerOptions, "UnlockHyper", 1, false);
    vsApi.poUnlockWeapon = vsFindMethod(vsApi.playerOptions, "UnlockWeapon", 1, false);
    vsApi.poUnlockItem = vsFindMethod(vsApi.playerOptions, "UnlockItem", 1, false);
    vsApi.poUnlockArcana = vsFindMethod(vsApi.playerOptions, "UnlockArcana", 1, false);
    vsApi.poUnlockSecret = vsFindMethod(vsApi.playerOptions, "UnlockSecret", 1, false);
    vsApi.poReconcilePowerUps = vsFindMethod(vsApi.playerOptions, "ReconcilePowerUpsWithData", 0, false);

    vsApi.podCoins = vsField(vsApi.playerOptionsData, "<Coins>k__BackingField");
    vsApi.podRunCoins = vsField(vsApi.playerOptionsData, "<RunCoins>k__BackingField");
    vsApi.podAdventureStars = vsField(vsApi.playerOptionsData, "<AdventureStars>k__BackingField");
    vsApi.podRunKillCount = vsField(vsApi.playerOptionsData, "<RunKillCount>k__BackingField");
    vsApi.podBoughtPowerups = vsField(vsApi.playerOptionsData, "<BoughtPowerups>k__BackingField");
    vsApi.podUnlockedChars = vsField(vsApi.playerOptionsData, "<UnlockedCharacters>k__BackingField");
    vsApi.podBoughtChars = vsField(vsApi.playerOptionsData, "<BoughtCharacters>k__BackingField");
    vsApi.podUnlockedStages = vsField(vsApi.playerOptionsData, "<UnlockedStages>k__BackingField");
    vsApi.podUnlockedHypers = vsField(vsApi.playerOptionsData, "<UnlockedHypers>k__BackingField");
    vsApi.podUnlockedArcanas = vsField(vsApi.playerOptionsData, "<UnlockedArcanas>k__BackingField");
    vsApi.podUnlockedWeapons = vsField(vsApi.playerOptionsData, "<UnlockedWeapons>k__BackingField");
    vsApi.podCollectedWeapons = vsField(vsApi.playerOptionsData, "<CollectedWeapons>k__BackingField");
    vsApi.podCollectedItems = vsField(vsApi.playerOptionsData, "<CollectedItems>k__BackingField");
    vsApi.podSecrets = vsField(vsApi.playerOptionsData, "<Secrets>k__BackingField");

    vsApi.ccCurrentHp = vsField(vsApi.characterController, "_currentHp");
    vsApi.ccLevel = vsField(vsApi.characterController, "_level");
    vsApi.ccXp = vsField(vsApi.characterController, "_xp");
    vsApi.ccPlayerStats = vsField(vsApi.characterController, "_playerStats");
    vsApi.ccWeaponsManager = vsField(vsApi.characterController, "_weaponsManager");
    vsApi.ccAccessoriesManager = vsField(vsApi.characterController, "_accessoriesManager");
    vsApi.ccMaxWeaponCount = vsField(vsApi.characterController, "_maxWeaponCount");
    vsApi.ccMaxAccessoryCount = vsField(vsApi.characterController, "_maxAccessoryCount");
    vsApi.ccIgnoreWalls = vsField(vsApi.characterController, "_ignoreWalls");
    vsApi.ccCharacterType = vsField(vsApi.characterController, "_characterType");

    vsApi.eggFloatVal = vsField(vsApi.eggFloat, "_val");
    vsApi.eggFloatEggVal = vsField(vsApi.eggFloat, "_eggVal");
    vsApi.eggDoubleVal = vsField(vsApi.eggDouble, "_val");
    vsApi.eggDoubleEggVal = vsField(vsApi.eggDouble, "_eggVal");

    vsApi.eqActiveList = vsField(vsApi.equipmentManager, "<ActiveEquipment>k__BackingField");
    vsApi.eqType = vsField(vsApi.equipment, "_equipmentType");
    vsApi.eqLevel = vsField(vsApi.equipment, "<Level>k__BackingField");
    vsApi.eqLevelsNumber = vsField(vsApi.equipment, "<LevelsNumber>k__BackingField");

    vsApi.arcanaMaxPerRun = vsField(vsApi.arcanaManager, "<MaxArcanasPerRun>k__BackingField");
    vsApi.arcanaActiveList = vsField(vsApi.arcanaManager, "<ActiveArcanas>k__BackingField");
    vsApi.stageEventManagerField = vsField(vsApi.stage, "_stageEventManager");

    vsApi.statPower = vsField(vsApi.playerModifierStats, "<Power>k__BackingField");
    vsApi.statArea = vsField(vsApi.playerModifierStats, "<Area>k__BackingField");
    vsApi.statSpeed = vsField(vsApi.playerModifierStats, "<Speed>k__BackingField");
    vsApi.statMoveSpeed = vsField(vsApi.playerModifierStats, "<MoveSpeed>k__BackingField");
    vsApi.statGrowth = vsField(vsApi.playerModifierStats, "<Growth>k__BackingField");
    vsApi.statLuck = vsField(vsApi.playerModifierStats, "<Luck>k__BackingField");
    vsApi.statDuration = vsField(vsApi.playerModifierStats, "<Duration>k__BackingField");
    vsApi.statCooldown = vsField(vsApi.playerModifierStats, "<Cooldown>k__BackingField");
    vsApi.statAmount = vsField(vsApi.playerModifierStats, "<Amount>k__BackingField");
    vsApi.statArmor = vsField(vsApi.playerModifierStats, "<Armor>k__BackingField");
    vsApi.statGreed = vsField(vsApi.playerModifierStats, "<Greed>k__BackingField");
    vsApi.statRegen = vsField(vsApi.playerModifierStats, "<Regen>k__BackingField");
    vsApi.statReRolls = vsField(vsApi.playerModifierStats, "<ReRolls>k__BackingField");
    vsApi.statSkips = vsField(vsApi.playerModifierStats, "<Skips>k__BackingField");
    vsApi.statMaxHp = vsField(vsApi.playerModifierStats, "<MaxHp>k__BackingField");
    vsApi.statMagnet = vsField(vsApi.playerModifierStats, "<Magnet>k__BackingField");
    vsApi.statCurse = vsField(vsApi.playerModifierStats, "<Curse>k__BackingField");
    vsApi.statBanish = vsField(vsApi.playerModifierStats, "<Banish>k__BackingField");
    vsApi.statRevivals = vsField(vsApi.playerModifierStats, "<Revivals>k__BackingField");
    vsApi.statCharm = vsField(vsApi.playerModifierStats, "<Charm>k__BackingField");
    vsApi.statDefang = vsField(vsApi.playerModifierStats, "<Defang>k__BackingField");

    vsApi.gmGetIsOnline = vsFindMethod(vsApi.gameManager, "get_IsOnlineMultiplayer", 0, false);
    vsApi.gmTurnOnVacuum = vsFindMethod(vsApi.gameManager, "TurnOnVacuum", 1, false);
    vsApi.gmRosaryDamage = vsFindMethod(vsApi.gameManager, "RosaryDamage", 4, false);
    vsApi.gmTriggerGoldFever = vsFindMethod(vsApi.gameManager, "TriggerGoldFever", 1, false);
    vsApi.gmQueueEnterShop = vsFindMethod(vsApi.gameManager, "QueueEnterShop", 3, false);
    vsApi.gmQueueOpenArcana = vsFindMethod(vsApi.gameManager, "QueueOpenArcana", 2, false);
    vsApi.gmQueueOpenSurvarots = vsFindMethod(vsApi.gameManager, "QueueOpenSurvarots", 2, false);
    vsApi.ccLevelUp = vsFindMethod(vsApi.characterController, "LevelUp", 0, false);
    vsApi.ccUpdateMagnet = vsFindMethod(vsApi.characterController, "UpdateMagnet", 0, false);
    vsApi.ccUpdateBoxCollider = vsFindMethod(vsApi.characterController, "UpdateBoxCollider", 0, false);
    vsApi.eqLevelUp = vsFindMethod(vsApi.equipment, "LevelUp", 1, false);
    vsApi.weaponsAdd = vsFindMethod(vsApi.weaponsFacade, "AddWeapon", 3, false);
    vsApi.weaponsRemove = vsFindMethod(vsApi.weaponsFacade, "RemoveWeapon", 3, false);
    vsApi.accessoriesAdd = vsFindMethod(vsApi.accessoriesFacade, "AddAccessory", 3, false);
    vsApi.accessoriesRemove = vsFindMethod(vsApi.accessoriesFacade, "RemoveAccessory", 3, false);
    vsApi.arcanaTrigger = vsFindMethod(vsApi.arcanaManager, "TriggerArcana", 1, false);
    vsApi.goldFingerActivate = vsFindMethod(vsApi.goldFingerManager, "ActivateGoldFinger", 1, false);
    vsApi.eggLightForChar = vsFindMethod(vsApi.eggManager, "LightEggForCharacter", 2, false);
    vsApi.eggRemoveAll = vsFindMethod(vsApi.eggManager, "RemoveAllEggs", 0, false);

    vsApi.bound = vsApi.unityInstanceID && vsApi.unityIsAlive && vsApi.gmCore;
    return vsApi.bound;
}

static Object *vsResolveFromProjectContext(Class *targetClass) {
    if (!vsApi.projectContext || !vsApi.projectContextInstance || !vsApi.projectContextContainer ||
        !vsApi.diTryResolve || !targetClass) return NULL;
    Object *ctx = NULL;
    if (!vsStaticObject(vsApi.projectContext, vsApi.projectContextInstance, vsApi.projectContext, &ctx) || !ctx)
        return NULL;
    if (!vsReadUnityAlive(ctx, NULL)) return NULL;
    Object *container = NULL;
    if (!vsObjectField(ctx, vsApi.projectContextContainer, vsApi.diContainer, &container) || !container)
        return NULL;
    const Type *t = vsManaged.class_get_type(targetClass);
    Object *sysType = t ? vsManaged.type_get_object(t) : NULL;
    if (!sysType) return NULL;
    Object *resolved = NULL;
    if (!vsCallChecked(vsApi.diTryResolve, container, (void *[]){sysType}, &resolved)) return NULL;
    return vsIsObject(resolved, targetClass) ? resolved : NULL;
}

static bool vsReadEggFloat(Object *stats, Field *statField, float *outVal, float *outEgg) {
    Object *ef = NULL;
    if (!vsObjectField(stats, statField, vsApi.eggFloat, &ef) || !ef || !vsApi.eggFloatVal) return false;
    float v = 0.0f, e = 0.0f;
    vsManaged.field_get_value(ef, vsApi.eggFloatVal, &v);
    if (vsApi.eggFloatEggVal) vsManaged.field_get_value(ef, vsApi.eggFloatEggVal, &e);
    if (outVal) *outVal = v;
    if (outEgg) *outEgg = e;
    return isfinite(v);
}

static bool vsWriteEggFloatVal(Object *stats, Field *statField, float val) {
    Object *ef = NULL;
    if (!vsObjectField(stats, statField, vsApi.eggFloat, &ef) || !ef || !vsApi.eggFloatVal || !isfinite(val))
        return false;
    vsManaged.field_set_value(ef, vsApi.eggFloatVal, &val);
    return true;
}

typedef struct {
    Object *gameManager;
    int32_t gmInstanceID;
    Object *playerOptions;
    Object *activeConfig;
    Object *mainConfig;
    Object *character;
    int32_t charInstanceID;
    Object *stats;
    bool inRun;
    bool isOnline;
    bool isPaused;
    bool isAdventure;
    char profileOwner[33];
    char runOwner[33];
} VSLiveContext;

static void vsFormatOwnerHex(char out[33], uint64_t hi, uint64_t lo) {
    snprintf(out, 33, "%016llx%016llx", (unsigned long long)hi, (unsigned long long)lo);
}

static bool vsObserveLiveContext(VSLiveContext *ctx) {
    memset(ctx, 0, sizeof(*ctx));
    if (!vsApi.bound) return false;
    Object *gm = NULL;
    int32_t gmID = 0;
    if (vsStaticObject(vsApi.gmClass, vsApi.gmCore, vsApi.gameManager, &gm) && gm && vsReadUnityAlive(gm, &gmID)) {
        ctx->gameManager = gm;
        ctx->gmInstanceID = gmID;
        (void)vsObjectField(gm, vsApi.gmPlayerOptions, vsApi.playerOptions, &ctx->playerOptions);
        uint8_t running = 0, paused = 0, gameOver = 0;
        if (vsApi.gmIsGameRunning) vsManaged.field_get_value(gm, vsApi.gmIsGameRunning, &running);
        if (vsApi.gmIsPaused) vsManaged.field_get_value(gm, vsApi.gmIsPaused, &paused);
        if (vsApi.gmInGameOver) vsManaged.field_get_value(gm, vsApi.gmInGameOver, &gameOver);
        ctx->isPaused = paused != 0;
        if (vsApi.gmGetIsOnline) {
            Object *box = NULL;
            if (vsCallChecked(vsApi.gmGetIsOnline, gm, NULL, &box) && box) {
                void *raw = vsManaged.object_unbox(box);
                if (raw && *(uint8_t *)raw) ctx->isOnline = true;
            }
        }
        /* Resolve primary local CharacterController from GameManager._mainCharacters[0] */
        Object *list = NULL;
        if (running && !gameOver && vsObjectField(gm, vsApi.gmMainCharacters, NULL, &list) && list) {
            Class *listCls = vsManaged.object_get_class(list);
            Field *itemsF = vsField(listCls, "_items");
            Field *sizeF = vsField(listCls, "_size");
            if (itemsF && sizeF) {
                int32_t sz = 0;
                vsManaged.field_get_value(list, sizeF, &sz);
                Object *arr = NULL;
                vsManaged.field_get_value(list, itemsF, &arr);
                if (sz > 0 && arr && vsManaged.array_length(arr) > 0) {
                    /* Il2CppArray header is 32 bytes on 64-bit */
                    Object *ch = *(Object **)((uint8_t *)arr + 32);
                    int32_t chID = 0;
                    if (ch && vsIsObject(ch, vsApi.characterController) && vsReadUnityAlive(ch, &chID)) {
                        ctx->character = ch;
                        ctx->charInstanceID = chID;
                        (void)vsObjectField(ch, vsApi.ccPlayerStats, vsApi.playerModifierStats, &ctx->stats);
                        ctx->inRun = ctx->stats != NULL && !ctx->isOnline;
                        if (ctx->inRun) {
                            vsFormatOwnerHex(ctx->runOwner, (uint64_t)(uintptr_t)gm ^ ((uint64_t)(uint32_t)gmID << 32),
                                             (uint64_t)(uintptr_t)ch ^ ((uint64_t)(uint32_t)chID << 32));
                        }
                    }
                }
            }
        }
    }
    if (!ctx->playerOptions) {
        ctx->playerOptions = vsResolveFromProjectContext(vsApi.playerOptions);
    }
    if (ctx->playerOptions) {
        (void)vsObjectField(ctx->playerOptions, vsApi.poMainConfig, vsApi.playerOptionsData, &ctx->mainConfig);
        Object *advCfg = NULL;
        (void)vsObjectField(ctx->playerOptions, vsApi.poAdventureConfig, vsApi.playerOptionsData, &advCfg);
        if (advCfg) {
            ctx->activeConfig = advCfg;
            ctx->isAdventure = true;
        } else {
            ctx->activeConfig = ctx->mainConfig;
            ctx->isAdventure = false;
        }
        if (ctx->activeConfig && !ctx->isOnline) {
            vsFormatOwnerHex(ctx->profileOwner,
                             (uint64_t)(uintptr_t)ctx->playerOptions ^ (ctx->isAdventure ? UINT64_C(0xA5A5000000000001) : UINT64_C(0x5A5A000000000002)),
                             (uint64_t)(uintptr_t)ctx->activeConfig);
        }
    }
    return ctx->playerOptions != NULL || ctx->gameManager != NULL;
}

#endif
