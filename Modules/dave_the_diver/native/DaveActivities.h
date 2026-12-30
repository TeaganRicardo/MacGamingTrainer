// All activity methods run on Unity's main queue. Keep managed objects local
// to the sample. Only immutable metadata and numeric identities can outlive it.
typedef struct {
    Class *integer, *boolean, *single, *empty, *object, *type;
    Class *loader, *loot, *signal, *manager, *customer, *staff, *staffData, *rank;
    Class *tool, *toolSlot, *goldPanel, *saveSystem;
    const Method *zoneGold, *refreshGold, *gameInfo, *isJungle, *gameLoaded, *findPanel;
    int32_t includeInactive;
    Field *remaining, *uses;
    const Method *focusedTool, *usesBattery, *duration, *toolType, *inventory, *currentTool, *refreshTools;
    int32_t consumables[6];
    unsigned consumableCount;
    Class *balance, *place, *analytics, *today;
    const Method *room, *changing, *save, *playerInfo, *sns, *sushi, *hash, *toInt, *fromInt;
    const Method *operation, *open, *move, *moveData, *grater, *update, *nowRank, *portions;
    const Method *limitOffset, *setOffset, *refresh, *threshold, *overweight, *player;
    const Method *findAll, *length, *at, *waitFood, *waitDrink, *waitSpeed, *setWaitSpeed, *customerPlace, *staffPlace;
    int32_t lobby, restaurant, title, main, camouflage;
    bool rooms, dining, hasSignal, places;
} Activity;
static Activity gameAPI;
static void bindEconomy(const Image *game);

static bool enumValue(Class *type, const char *name, int32_t *out) {
    Field *f = type ? engine.class_get_field_from_name(type, name) : NULL;
    if (!f || engine.class_from_type(engine.field_get_type(f)) != type) return false;
    engine.field_static_get_value(f, out);
    return true;
}

static Object *existing(Class *type) {
    Class *parent = type ? engine.class_get_parent(type) : NULL;
    if (!parent || !flag(NULL, method(parent, "get_hasInstance", true, gameAPI.boolean, NULL), true)) return NULL;
    const Method *getter = method(parent, "get_Instance", true, type, NULL);
    if (!getter) getter = method(parent, "get_instance", true, type, NULL);
    return call(getter, NULL, NULL);
}

static Object *findActive(Class *type) {
    Object *boxed = type ? engine.type_get_object(engine.class_get_type(type)) : NULL;
    Object *value = boxed ? call(dive.find, NULL, (void *[]){boxed}) : NULL;
    return value && flag(value, dive.enabled, true) ? value : NULL;
}

static Field *typedField(Class *owner, const char *name, Class *expected) {
    Field *field = owner && expected ? engine.class_get_field_from_name(owner, name) : NULL;
    return field && engine.class_from_type(engine.field_get_type(field)) == expected ? field : NULL;
}

static Object *member(Object *owner, const char *name, Class *expected) {
    if (!owner) return NULL;
    Class *type = engine.object_get_class(owner);
    Field *field = expected ? typedField(type, name, expected) : engine.class_get_field_from_name(type, name);
    return field ? engine.field_get_value_object(field, owner) : NULL;
}

static bool unpack(Object *box, Class *type, void *out, size_t size) {
    if (!box || engine.object_get_class(box) != type) return false;
    void *value = engine.object_unbox(box);
    if (!value) return false;
    memcpy(out, value, size);
    return true;
}

// The game's public properties use a managed value type. Always let the
// declared conversions construct and read it. No knowledge of its layout.
static bool integerProperty(Object *owner, const Method *getter, int32_t *out) {
    if (!owner || !getter || !gameAPI.toInt) return false;
    Object *box = call(getter, owner, NULL);
    if (!box || engine.object_get_class(box) != gameAPI.balance) return false;
    Object *number = call(gameAPI.toInt, NULL, (void *[]){engine.object_unbox(box)});
    return unpack(number, gameAPI.integer, out, sizeof(*out));
}

static bool setInteger(Object *owner, const Method *setter, int32_t number) {
    if (!owner || !setter || !gameAPI.fromInt) return false;
    Object *box = call(gameAPI.fromInt, NULL, (void *[]){&number});
    return box && engine.object_get_class(box) == gameAPI.balance && setValue(setter, owner, engine.object_unbox(box));
}

static void property(DaveMetric key, Class *owner, Class *type, const char *get, const char *set) {
    if (owner && type) bindProperty(key, owner, type, gameAPI.empty, get, set);
}

// Bind each plain scalar to the same physical object used for its readback.
typedef enum { SCALAR_NONE, SCALAR_FLOAT, SCALAR_COUNT, SCALAR_BALANCE } ScalarKind;
static ScalarKind scalarKind(DaveMetric key) {
    switch (key) {
        case AIR: case CAPACITY: case SWIM: case DEPTH: case HIT_GRACE: case BREATH_TIME:
        case LOOT_PRICE: case CARGO_PRICE: case SERVING: return SCALAR_FLOAT;
        case ROUNDS: case DRONES: case TRAPS: case CHARM: case TIPS: case OTHER_SALES: return SCALAR_COUNT;
        case GOLD: case BEI: case FLAME: case FOLLOWERS: case RESEARCH: case TRUST: case LIKES: return SCALAR_BALANCE;
        default: return SCALAR_NONE;
    }
}

static void recordOwned(Scene *s, DaveFrame *f, DaveMetric key, Object *owner, float value) {
    s->owner[key] = owner;
    daveRecord(f, key, value);
}

static bool readScalar(Scene *s, DaveFrame *f, DaveMetric key, Object *owner, double low, double high) {
    if (!owner || !metricSet[key]) return false;
    ScalarKind kind = scalarKind(key);
    double value;
    if (kind == SCALAR_FLOAT) {
        float number;
        if (!readValue(metricGet[key], owner, &number, sizeof(number)) || !isfinite(number)) return false;
        value = number;
    } else {
        int32_t count;
        if (!(kind == SCALAR_BALANCE ? integerProperty(owner, metricGet[key], &count) :
              kind == SCALAR_COUNT && readValue(metricGet[key], owner, &count, sizeof(count)))) return false;
        value = count;
    }
    if (!(value >= low && value <= high)) return false;
    recordOwned(s, f, key, owner, (float)value);
    return true;
}

static bool writeScalar(Scene *s, DaveMetric key, float value) {
    Object *owner = s->owner[key];
    switch (scalarKind(key)) {
        case SCALAR_FLOAT: return setValue(metricSet[key], owner, &value);
        case SCALAR_COUNT: return setValue(metricSet[key], owner, &(int32_t){(int32_t)value});
        case SCALAR_BALANCE: return setInteger(owner, metricSet[key], (int32_t)value);
        default: return false;
    }
}

#include "DaveProtection.h"
#include "DaveTime.h"

static void bindCombat(const Image *game, const Image *core, Class *object);
static void bindRestaurant(const Image *game, const Image *core, Class *object);

static void bindConsumables(Class *toolType) {
    Activity *a = &gameAPI;
    a->consumableCount = 0;
    const char *names[] = {"OxygenCapsule", "Ammo", "GunUpgradeKit", "SubO2Tank", "CamouflagePowder", "InstallDevice"};
    _Static_assert(sizeof(names) / sizeof(*names) == sizeof(a->consumables) / sizeof(*a->consumables),
                   "consumable list changed");
    for (size_t i = 0; i < sizeof(names) / sizeof(*names); ++i)
        if (enumValue(toolType, names[i], &a->consumables[a->consumableCount])) ++a->consumableCount;
}

static void bindActivities(const Image *game, const Image *core, Class *object, Class *type) {
    Activity *a = &gameAPI;
    a->integer = engine.class_from_name(core, "System", "Int32");
    a->boolean = engine.class_from_name(core, "System", "Boolean");
    a->single = engine.class_from_name(core, "System", "Single");
    a->empty = engine.class_from_name(core, "System", "Void");
    a->object = engine.class_from_name(core, "System", "Object");
    a->type = type;
    a->loader = engine.class_from_name(game, "", "SceneLoader");
    Class *room = engine.class_from_name(game, "", "SceneType");
    a->room = method(a->loader, "get_CurrentSceneType", false, room, NULL);
    a->changing = method(a->loader, "get_IsChangingScene", false, a->boolean, NULL);
    a->rooms = a->room && enumValue(room, "lobby", &a->lobby) &&
               enumValue(room, "zone_sushi", &a->restaurant) && enumValue(room, "title", &a->title);
    Class *save = engine.class_from_name(game, "", "SaveData");
    Class *info = engine.class_from_name(game, "", "PlayerInfoSave");
    Class *sns = engine.class_from_name(game, "", "SNSInfoSave");
    Class *sushi = engine.class_from_name(game, "", "SushiBarInfoSave");
    Class *system = engine.class_from_name(game, "DR.Save", "SaveSystem");
    Class *helpers = engine.class_from_name(core, "System.Runtime.CompilerServices", "RuntimeHelpers");
    a->hash = method(helpers, "GetHashCode", true, a->integer, a->object);
    a->save = method(system, "GetGameSave", true, save, NULL);
    a->saveSystem = system;
    a->gameLoaded = method(system, "get_IsGameLoaded", false, a->boolean, NULL);
    a->goldPanel = engine.class_from_name(game, "", "LobbyGoldInfoPanelUI");
    a->zoneGold = method(a->goldPanel, "GetCurrentZoneGold", false, a->integer, NULL);
    a->refreshGold = method(a->goldPanel, "ApplyNowGold", false, a->empty, NULL);
    Class *gameInfo = engine.class_from_name(game, "", "GameInfoSave");
    a->gameInfo = method(save, "get_GameInfo", false, gameInfo, NULL);
    a->isJungle = method(gameInfo, "IsJungleZone", false, a->boolean, NULL);
    a->playerInfo = method(save, "get_playerInfo", false, info, NULL);
    a->sns = method(save, "get_snsInfo", false, sns, NULL);
    a->sushi = method(save, "get_SushiBarInfo", false, sushi, NULL);
    a->balance = engine.class_from_name(game, "CodeStage.AntiCheat.ObscuredTypes", "ObscuredInt");
    a->toInt = method(a->balance, "op_Implicit", true, a->integer, a->balance);
    a->fromInt = method(a->balance, "op_Implicit", true, a->balance, a->integer);
    property(GOLD, info, a->balance, "get_gold", "set_gold");
    property(BEI, info, a->balance, "get_bei", "set_bei");
    property(FLAME, info, a->balance, "get_ChefFlame", "set_ChefFlame");
    property(RESEARCH, info, a->balance, "get_ResearchPoint", "set_ResearchPoint");
    property(TRUST, info, a->balance, "get_TrustPoint", "set_TrustPoint");
    property(FOLLOWERS, sns, a->balance, "get_followerCount", "set_followerCount");
    property(LIKES, sushi, a->balance, "get_NowSessionEarnedLikeCount", "set_NowSessionEarnedLikeCount");
    a->loot = engine.class_from_name(game, "", "LootBox");
    property(LOAD_LIMIT, a->loot, a->single, "get_weightMax", "set_weightMax");
    property(LOOT_PRICE, a->loot, a->single, "get_PriceParameter", "set_PriceParameter");
    property(CARGO_PRICE, a->loot, a->single, "get_CargoPriceParameter", "set_CargoPriceParameter");
    a->limitOffset = method(a->loot, "get_WeightParameter", false, a->single, NULL);
    a->setOffset = method(a->loot, "set_WeightParameter", false, a->empty, a->single);
    a->refresh = method(a->loot, "RefreshOverweight", false, a->empty, NULL);
    a->overweight = method(a->loot, "get_isOverweightState", false, a->boolean, NULL);
    a->threshold = method(a->loot, "get_overloadedThreshold", false, a->single, NULL);
    a->tool = engine.class_from_name(game, "", "SubHelperSpecData");
    a->toolSlot = engine.class_from_name(game, "", "SubHelperSlotData");
    a->focusedTool = method(dive.player, "GetFocusedSubHelperItem", false, a->toolSlot, NULL);
    a->usesBattery = method(a->tool, "get_IsBatteryType", false, a->boolean, NULL);
    a->duration = method(a->tool, "get_BatteryDuration", false, a->single, NULL);
    a->remaining = typedField(a->toolSlot, "remainTime", a->single);
    a->uses = typedField(a->toolSlot, "remainCount", a->integer);
    Class *inventory = engine.class_from_name(game, "", "SubHelperItemInventory");
    Class *toolType = engine.class_from_name(game, "", "SubHelperType");
    a->toolType = method(a->tool, "get_subHelperType", false, toolType, NULL);
    a->inventory = method(dive.player, "get_CurrentSubHelperItemInventory", false, inventory, NULL);
    a->currentTool = method(inventory, "get_currentSlot", false, a->toolSlot, NULL);
    a->refreshTools = method(inventory, "RefreshUIData", false, a->empty, NULL);
    bindConsumables(toolType);
    a->manager = engine.class_from_name(game, "", "InGameManager");
    a->player = method(a->manager, "get_playerCharacter", false, dive.player, NULL);
    a->signal = engine.class_from_name(game, "DR.AI", "InGameSignal");
    a->hasSignal = enumValue(a->signal, "PlayerCamouflage", &a->camouflage);
    bindProtection(game);
    bindRestaurant(game, core, object);
    bindEconomy(game);
    bindCombat(game, core, object);
}

static DaveRegion currentRoom(void) {
    const Activity *a = &gameAPI;
    Object *loader = a->rooms ? findActive(a->loader) : NULL;
    int32_t room;
    if (!loader || !readValue(a->room, loader, &room, sizeof(room))) return DIVING;
    if (room == a->title || flag(loader, a->changing, true)) return NONE;
    if (room == a->lobby) return BOAT;
    if (room == a->restaurant) return RESTAURANT;
    return DIVING; // The diver and breath checks are still mandatory.
}

// The HUD selects the current zone's currency. Never present a Blue Hole
// balance as Jungle gold or write through a mismatch between the two owners.
static void readGold(Scene *scene, DaveFrame *f, Object *player) {
    const Activity *a = &gameAPI;
    Object *info = call(a->gameInfo, scene->save, NULL);
    bool blueHole = info && flag(info, a->isJungle, false);
    int32_t amount, displayed;
    bool wallet = blueHole && integerProperty(player, metricGet[GOLD], &amount) &&
                  amount >= 0 && amount <= 9999999;
    Object *panel = a->zoneGold ? findActive(a->goldPanel) : NULL;
    if (!panel && a->findPanel && a->zoneGold) {
        Object *type = engine.type_get_object(engine.class_get_type(a->goldPanel));
        int32_t include = a->includeInactive;
        Object *found = type ? call(a->findPanel, NULL, (void *[]){type, &include}) : NULL;
        if (found && engine.class_is_assignable_from(a->goldPanel, engine.object_get_class(found))) panel = found;
    }
    if (panel) {
        if (!readValue(a->zoneGold, panel, &displayed, sizeof(displayed)) ||
            displayed < 0 || displayed > 9999999) return;
        scene->goldPanel = panel;
        if (!wallet || displayed != amount) {
            f->readOnly |= 1u << GOLD;
            daveRecord(f, GOLD, displayed);
            return;
        }
    } else if (!wallet) return;
    if (metricSet[GOLD]) scene->owner[GOLD] = player;
    else f->readOnly |= 1u << GOLD;
    daveRecord(f, GOLD, amount);
}

// GetGameSave can return an object on the title screen. Require affirmative
// loading evidence before using its identity to authorize stored values.
static Object *loadedSave(bool *unloaded) {
    const Activity *a = &gameAPI;
    Object *system = existing(a->saveSystem);
    uint8_t loaded;
    if (!system || !readValue(a->gameLoaded, system, &loaded, sizeof(loaded))) return NULL;
    if (unloaded) *unloaded = loaded == 0;
    return loaded == 1 ? call(a->save, NULL, NULL) : NULL;
}

static bool readSaveIdentity(Scene *scene, DaveFrame *f) {
    const Activity *a = &gameAPI;
    Object *save = loadedSave(&f->saveUnloaded);
    if (!save) return false;
    Object *hash = call(a->hash, NULL, (void *[]){save});
    if (!unpack(hash, a->integer, &f->profile, sizeof(f->profile)) || !f->profile) return false;
    f->saveObject = (uintptr_t)save;
    scene->save = save;
    return true;
}

static void readBalances(Scene *scene, DaveFrame *f) {
    const Activity *a = &gameAPI;
    if (!readSaveIdentity(scene, f) || !a->fromInt || !a->toInt || scene->locks) return;
    Object *save = scene->save;
    Object *player = call(a->playerInfo, save, NULL);
    Object *sns = call(a->sns, save, NULL);
    Object *sushi = f->region == RESTAURANT && f->actor ? call(a->sushi, save, NULL) : NULL;
    readGold(scene, f, player);
    const DaveMetric balances[] = {BEI, FLAME, RESEARCH, TRUST, FOLLOWERS, LIKES};
    for (size_t i = 0; i < sizeof(balances) / sizeof(*balances); i++) {
        DaveMetric key = balances[i];
        Object *owner = key == LIKES ? sushi : key == FOLLOWERS ? sns : player;
        (void)readScalar(scene, f, key, owner, 0, 16777216);
    }
}

#include "DaveCatch.h"
#include "DaveRestaurant.h"
#include "DaveCombat.h"
#include "DaveEconomy.h"
#include "DaveCargo.h"
