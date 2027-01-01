#ifndef MGT_VS_ACTIONS_H
#define MGT_VS_ACTIONS_H
#include "VSStatus.h"
#include <stdlib.h>

/* Player commands, run one at a time on Unity's main thread. A command checks
 * everything it needs before it sets `started`; from then on it reports what
 * it read back. */

enum { VS_DONE = 0, VS_INVALID = -10, VS_REFUSED = -20, VS_UNCONFIRMED = -21 };

typedef struct {
    bool started, confirmed;
    char entries[1024]; /* restore_preferences only: one outcome per effect */
} VSResult;

typedef int (*VSCommandRun)(const VSLive *live, char **arguments, VSResult *result);

static bool vsParseWhole(const char *text, long minimum, long maximum, int32_t *out) {
    char *end = NULL;
    const long value = strtol(text, &end, 10);
    if (end == text || *end || value < minimum || value > maximum) return false;
    *out = (int32_t)value;
    return true;
}

/* ---------- Held effects ---------- */

static int vsRunClear(const VSLive *live, char **arguments, VSResult *result) {
    (void)live; (void)arguments;
    result->started = true;
    result->confirmed = vsClearAllEffects();
    return VS_DONE;
}

/* Turning an effect off always works, including during online play. */
static int vsApplyEffect(const VSLive *live, const char *name, const char *text, bool apply, VSResult *result) {
    int32_t points = 0;
    if (!strcmp(name, "gameSpeed")) {
        if (!vsParseWhole(text, VS_SPEED_MIN_POINTS, VS_SPEED_MAX_POINTS, &points)) return VS_INVALID;
        if (!apply) return VS_DONE;
        if (points != 100 && live->online != VS_ONLINE_NO) return VS_REFUSED;
        int32_t actual = 0;
        bool hasActual = false;
        const MGTUnitySpeedOutcome outcome = mgtUnitySpeedExecute(&vsSpeedHook, points, &actual, &hasActual);
        if (outcome == MGT_UNITY_SPEED_NOT_STARTED) return VS_REFUSED;
        result->started = true;
        result->confirmed = outcome == MGT_UNITY_SPEED_CONFIRMED && hasActual && actual == points;
        return VS_DONE;
    }
    const int toggle = vsFindToggle(name), multiplier = vsFindMultiplier(name);
    if (toggle >= 0 ? !vsParseWhole(text, 0, 1, &points)
                    : multiplier < 0 || !vsParseWhole(text, 0, 10000, &points) || !vsValidPoints(multiplier, points))
        return VS_INVALID;
    if (!apply) return VS_DONE;
    const bool neutral = points == (toggle >= 0 ? 0 : 100);
    if (!neutral && (live->online != VS_ONLINE_NO ||
                     !vsInstallHooks(toggle >= 0 ? kVSToggleHooks[toggle] : kVSMultiplierHooks[multiplier])))
        return VS_REFUSED;
    result->started = result->confirmed = true;
    if (toggle >= 0) vsEffects.toggles[toggle] = points == 1;
    else vsSetPoints(&vsEffects, multiplier, points);
    return VS_DONE;
}

static int vsRunEffect(const VSLive *live, char **arguments, VSResult *result) {
    return vsApplyEffect(live, arguments[0], arguments[1], true, result);
}

/* restore_preferences:<name>=<points>,... One receipt covers the whole list.
 * An effect that could not start is reported as such and changes nothing. */
static int vsRunRestore(const VSLive *live, char **arguments, VSResult *result) {
    char *names[1 + VS_TOGGLE_COUNT + VS_MULTIPLIER_COUNT], *values[1 + VS_TOGGLE_COUNT + VS_MULTIPLIER_COUNT];
    int count = 0;
    char *cursor = arguments[0], *entry;
    while ((entry = strsep(&cursor, ","))) {
        char *value = strchr(entry, '=');
        if (!value || count == (int)(sizeof(names) / sizeof(*names))) return VS_INVALID;
        *value++ = 0;
        if (vsApplyEffect(live, entry, value, false, result)) return VS_INVALID;
        for (int i = 0; i < count; ++i) if (!strcmp(names[i], entry)) return VS_INVALID;
        names[count] = entry;
        values[count++] = value;
    }
    VSText text = {.text = result->entries, .capacity = sizeof(result->entries)};
    bool started = false, confirmed = true;
    for (int i = 0; i < count; ++i) {
        VSResult one = {0};
        if (vsApplyEffect(live, names[i], values[i], true, &one)) one.started = false;
        started |= one.started;
        confirmed &= !one.started || one.confirmed;
        vsPut(&text, "%s\"%s\":\"%s\"", i ? "," : "", names[i],
              !one.started ? "not_started" : one.confirmed ? "confirmed" : "unconfirmed");
    }
    result->started = started;
    result->confirmed = confirmed && !text.failed;
    return started ? VS_DONE : VS_REFUSED;
}

/* ---------- Values ---------- */

static bool vsSave(const VSLive *live) {
    bool now = true, backup = false;
    return vsCall(vsMethod.save, live->options, (void *[]){&now, &backup}, NULL);
}

static int vsPrepareValue(const VSLive *live, const VSValueSpec *specs, int count, char **arguments,
                          VSValue *value, double *target) {
    const VSValueSpec *spec = NULL;
    for (int i = 0; i < count; ++i) if (!strcmp(specs[i].id, arguments[0])) spec = &specs[i];
    char *end = NULL;
    *target = strtod(arguments[1], &end);
    if (!spec || spec->readOnly || end == arguments[1] || *end || !isfinite(*target) || fabs(*target) > 1e12 ||
        (!strcmp(spec->type, "Int32") && (*target != trunc(*target) || fabs(*target) > INT32_MAX))) return VS_INVALID;
    double before = 0, eggs = 0;
    return vsFindValue(live, spec, value) && vsReadValue(value, &before, &eggs) ? VS_DONE : VS_REFUSED;
}

static int vsRunRunValue(const VSLive *live, char **arguments, VSResult *result) {
    VSValue value;
    double target = 0;
    const int refused = vsPrepareValue(live, kVSRunValues, VS_RUN_VALUES, arguments, &value, &target);
    if (refused) return refused;
    Object *levels = NULL, *body = NULL;
    const bool level = !strcmp(arguments[0], "level"), magnet = !strcmp(arguments[0], "magnet");
    if (level && (!vsMethod.updateXpFactor ||
                  !(levels = vsGetObject(live->manager, vsField.gmLevelUp, vsClass.levelUpFactory)))) return VS_REFUSED;
    if (magnet && (!vsMethod.updateMagnet || !vsMethod.phaserRadius || !vsField.bodyIsCircle ||
                   !(body = vsMagnetBody(value.owner)))) return VS_REFUSED;
    result->started = true;
    result->confirmed = vsWriteValue(&value, target);
    /* The XP goal and the pickup circle are set once from these values. */
    if (level) result->confirmed &= vsCall(vsMethod.updateXpFactor, levels, NULL, NULL);
    if (magnet) {
        double actual = 0, configured = 0, eggs = 0;
        result->confirmed = result->confirmed && vsCall(vsMethod.updateMagnet, live->character, NULL, NULL) &&
            vsGetObject(live->character, vsField.characterMagnet, vsClass.magnetZone) == value.owner &&
            vsMagnetBody(value.owner) == body &&
            vsReadValue(&value, &configured, &eggs) && vsReadMagnetRange(body, &actual) &&
            fabs(configured - target) <= fmax(1e-4, fabs(target) * 1e-6) &&
            fabs(actual - target) <= fmax(1e-4, fabs(target) * 1e-6);
    }
    return VS_DONE;
}

static int vsRunProfileValue(const VSLive *live, char **arguments, VSResult *result) {
    VSValue value;
    double target = 0, eggs = 0, after = 0;
    const int refused = vsPrepareValue(live, kVSProfileValues, VS_PROFILE_VALUES, arguments, &value, &target);
    if (refused) return refused;
    if (target < 0) return VS_INVALID;
    const bool coins = !strcmp(arguments[0], "coins");
    if (!vsMethod.save || (coins && !vsMethod.setCoins)) return VS_REFUSED;
    float amount = (float)target;
    result->started = true;
    /* SetCoins also refreshes the coin counter on screen. */
    const bool written = coins
        ? vsCall(vsMethod.setCoins, live->options, (void *[]){&amount}, NULL) &&
          vsReadValue(&value, &after, &eggs) && after == amount
        : vsWriteValue(&value, target);
    result->confirmed = written && vsSave(live);
    return VS_DONE;
}

/* ---------- What the game recorded ---------- */

/* A call that returns normally may still have done nothing, so an action is
 * confirmed only by something the game itself keeps about its effect. */
typedef enum {
    VS_PROOF_SCREEN, /* screens waiting to open */
    VS_PROOF_PICKUP, /* pickups and coin drops on the stage */
    VS_PROOF_LIGHTS, /* light sources on the stage */
    VS_PROOF_HOMING, /* gems flying to the player */
    VS_PROOF_DAMAGE, /* health of the enemies on the stage */
    VS_PROOF_FEVER,  /* time left in Gold Fever */
    VS_PROOF_FINGER, /* time since Gold Finger started */
    VS_PROOF_WAVE,   /* what the stage spawns */
} VSProof;

/* `amount` grows with the effect. A wave has no amount and only changes. */
typedef struct {
    bool known;
    double amount;
    const void *list;
    int32_t mode;
} VSRecord;

static bool vsCount(Object *list, double *total) {
    int32_t count = 0;
    Class *type = list ? vsManaged.object_get_class(list) : NULL;
    if (!type || strcmp(vsManaged.class_get_name(type), "List`1") ||
        !vsGet(list, vsFindField(type, "_size", "Int32", false), &count) || count < 0) return false;
    *total += count;
    return true;
}

/* One slot is {int hashCode, int next, T value}; a free one has a negative hash. */
static bool vsCountHoming(Object *owner, Field *field, double *total) {
    typedef struct { int32_t hash, next; Object *value; } Slot;
    Object *set = NULL, *slots = NULL;
    int32_t used = 0;
    if (!vsGet(owner, field, &set) || !set) return false;
    Class *type = vsManaged.object_get_class(set);
    if (!vsGet(set, vsFindField(type, "_lastIndex", "Int32", false), &used) ||
        !vsGet(set, vsFindField(type, "_slots", NULL, false), &slots) || used < 0) return false;
    if (!slots) return used == 0;
    Class *array = vsManaged.object_get_class(slots);
    if (vsManaged.class_get_rank(array) != 1 || vsManaged.array_element_size(array) != (int)sizeof(Slot) ||
        (uint32_t)used > vsManaged.array_length(slots)) return false;
    const Slot *slot = (const Slot *)((const uint8_t *)slots + vsManaged.array_object_header_size());
    for (int32_t i = 0; i < used; ++i) {
        uint8_t homing = 0;
        if (slot[i].hash < 0 || !slot[i].value) continue;
        if (!vsIsObject(slot[i].value, vsClass.pickup) || !vsGet(slot[i].value, vsField.pickupHoming, &homing))
            return false;
        *total += homing != 0;
    }
    return true;
}

static VSRecord vsReadRecord(const VSLive *live, VSProof proof) {
    VSRecord out = {0};
    Object *stage = vsGetObject(live->manager, vsField.gmStage, vsClass.stage), *object = NULL;
    uint8_t active = 0;
    float elapsed = 0, duration = 0;
    switch (proof) {
    case VS_PROOF_SCREEN:
        out.known = vsGet(live->manager, vsField.gmScreens, &object) && vsCount(object, &out.amount);
        break;
    case VS_PROOF_PICKUP:
        if (!vsField.pickupItems || !vsManaged.class_is_inited(vsClass.pickupManager)) break;
        vsManaged.field_static_get_value(vsField.pickupItems, &object);
        out.known = vsCount(object, &out.amount) && vsGet(live->manager, vsField.gmCoinDrops, &object) &&
                    vsCount(object, &out.amount);
        break;
    case VS_PROOF_LIGHTS:
        out.known = vsCall(vsMethod.activeDestructibles, NULL, NULL, &object) && vsCount(object, &out.amount);
        break;
    case VS_PROOF_HOMING:
        out.known = vsCountHoming(live->manager, vsField.gmGems, &out.amount) &&
                    vsCountHoming(live->manager, vsField.gmBloodGems, &out.amount);
        break;
    case VS_PROOF_DAMAGE: {
        VSList enemies;
        out.known = vsOpenList(stage, vsField.stageEnemies, vsClass.enemy, sizeof(Object *), &enemies);
        for (int32_t i = 0; out.known && i < enemies.count; ++i) {
            float health = 0;
            out.known = vsGet(vsListObject(&enemies, i), vsField.enemyHealth, &health) && isfinite(health);
            if (health > 0) out.amount -= health;
        }
        break;
    }
    case VS_PROOF_FEVER:
        if (!vsField.feverCurrent || !vsManaged.class_is_inited(vsClass.goldFeverController)) break;
        vsManaged.field_static_get_value(vsField.feverCurrent, &object);
        out.known = vsIsObject(object, vsClass.goldFeverController) && vsGet(object, vsField.feverActive, &active) &&
                    vsGet(object, vsField.feverElapsed, &elapsed) && vsGet(object, vsField.feverDuration, &duration);
        out.amount = active ? (double)duration - elapsed : 0;
        break;
    case VS_PROOF_FINGER:
        object = vsGetObject(live->manager, vsField.gmGoldFinger, vsClass.goldFingerManager);
        out.known = vsGet(live->manager, vsField.gmFingerActive, &active) &&
                    vsGet(object, vsField.fingerElapsed, &elapsed);
        out.amount = active ? -(double)elapsed : -INFINITY;
        break;
    case VS_PROOF_WAVE:
        out.known = vsGet(stage, vsField.stageSpawnType, &out.mode) &&
                    vsGet(stage, vsField.stageEnemyTypes, &object) && vsCount(object, &out.amount);
        out.list = object;
        break;
    }
    return out;
}

static bool vsRecorded(VSProof proof, VSRecord before, VSRecord after) {
    if (!before.known || !after.known) return false;
    return after.amount > before.amount ||
           (proof == VS_PROOF_WAVE &&
            (after.amount != before.amount || after.list != before.list || after.mode != before.mode));
}

/* ---------- Run actions ---------- */

/* A method that returns what it made proves itself with that object. */
static int vsInvokeAction(const VSLive *live, const Method *method, Object *owner, void **arguments, VSProof proof,
                          VSResult *result) {
    if (!method || !owner) return VS_REFUSED;
    Object *made = NULL;
    int32_t id = 0;
    const VSRecord before = vsReadRecord(live, proof);
    result->started = true;
    result->confirmed = vsCall(method, owner, arguments, &made) &&
                        (vsUnityAlive(made, &id) || vsRecorded(proof, before, vsReadRecord(live, proof)));
    return VS_DONE;
}

/* The arguments are the ones the game passes for the same event. */
static int vsRunAction(const VSLive *live, char **arguments, VSResult *result) {
    const char *action = arguments[0];
    Object *manager = live->manager, *character = live->character;
    if (!strcmp(action, "triggerLevelUp")) {
        /* The game opens its own level-up screen once XP reaches the goal. */
        Object *levels = vsGetObject(manager, vsField.gmLevelUp, vsClass.levelUpFactory);
        float goal = 0, xp = 0;
        if (!vsGet(levels, vsField.xpFactor, &goal) || !isfinite(goal) ||
            !vsGet(character, vsField.characterXp, &xp)) return VS_REFUSED;
        result->started = true;
        if (xp < goal) (void)vsSet(character, vsField.characterXp, &goal);
        result->confirmed = vsGet(character, vsField.characterXp, &xp) && xp >= goal;
        return VS_DONE;
    }
    if (!strcmp(action, "triggerVacuum"))
        return vsInvokeAction(live, vsMethod.vacuum, manager, (void *[]){character}, VS_PROOF_HOMING, result);
    if (!strcmp(action, "clearEnemies")) {
        bool flash = true, dark = false;
        float volume = 1.8f;
        int32_t weapon = 0;
        if (!vsEnumValue(vsClass.weaponType, "ROSARY", &weapon)) return VS_REFUSED;
        return vsInvokeAction(live, vsMethod.rosary, manager, (void *[]){&flash, &volume, &weapon, &dark},
                              VS_PROOF_DAMAGE, result);
    }
    if (!strcmp(action, "triggerGoldFever")) {
        float milliseconds = 10000.0f;
        return vsInvokeAction(live, vsMethod.goldFever, manager, (void *[]){&milliseconds}, VS_PROOF_FEVER, result);
    }
    if (!strcmp(action, "triggerGoldFinger"))
        return vsInvokeAction(live, vsMethod.goldFinger,
                              vsGetObject(manager, vsField.gmGoldFinger, vsClass.goldFingerManager),
                              (void *[]){character}, VS_PROOF_FINGER, result);
    if (!strcmp(action, "openMerchant")) {
        int32_t inventory = 0;
        return vsInvokeAction(live, vsMethod.enterShop, manager, (void *[]){character, &inventory, NULL},
                              VS_PROOF_SCREEN, result);
    }
    if (!strcmp(action, "openArcanaSelection")) {
        int32_t page = 0;
        return vsInvokeAction(live, vsMethod.openArcana, manager, (void *[]){&page, character}, VS_PROOF_SCREEN,
                              result);
    }
    if (!strcmp(action, "openSurvarotSelection")) {
        int32_t cards = 5;
        return vsInvokeAction(live, vsMethod.openSurvarots, manager, (void *[]){&cards, character}, VS_PROOF_SCREEN,
                              result);
    }
    return VS_INVALID;
}

/* The enum also numbers the Survarot cards. Those belong to a character and
 * come in sets, so neither an arcana's effect nor its unlock applies to them. */
static bool vsIsArcana(int32_t type) {
    return type >= 0 && type <= 43 && vsEnumName(vsClass.arcanaType, type);
}

static int vsRunArcana(const VSLive *live, char **arguments, VSResult *result) {
    int32_t arcana = 0;
    if (!vsParseWhole(arguments[0], 0, INT32_MAX, &arcana) || !vsIsArcana(arcana)) return VS_INVALID;
    Object *manager = vsGetObject(live->manager, vsField.gmArcanas, vsClass.arcanaManager);
    VSList active;
    if (!vsMethod.triggerArcana || !vsOpenList(manager, vsField.activeArcanas, vsClass.arcanaType, 4, &active))
        return VS_REFUSED;
    const Method *add = vsFindMethod(active.type, "Add", "Void(ArcanaType)", false);
    if (!add || vsListHasEnum(&active, arcana)) return VS_REFUSED;
    /* The selection screen does the same two steps for the chosen card. */
    result->started = true;
    result->confirmed = vsCall(add, active.list, (void *[]){&arcana}, NULL) &&
                        vsCall(vsMethod.triggerArcana, manager, (void *[]){&arcana}, NULL) &&
                        vsOpenList(manager, vsField.activeArcanas, vsClass.arcanaType, 4, &active) &&
                        vsListHasEnum(&active, arcana);
    return VS_DONE;
}

/* ---------- Equipment ---------- */

static Object *vsHeldEquipment(const VSLive *live, bool weapon, int32_t type) {
    VSList list;
    int32_t held = 0;
    if (!vsEquipmentList(live, weapon, &list)) return NULL;
    for (int32_t i = 0; i < list.count; ++i)
        if (vsGet(vsListObject(&list, i), vsField.equipmentType, &held) && held == type) return vsListObject(&list, i);
    return NULL;
}

static bool vsParseKind(const char *text, bool *weapon) {
    *weapon = !strcmp(text, "weapon");
    return *weapon || !strcmp(text, "passive");
}

/* The game raises a level at a time so that each level's bonus is applied. */
static bool vsRaiseEquipment(Object *item, int32_t target) {
    int32_t level = 0, before;
    const Method *raise = vsManaged.object_get_virtual_method(item, vsMethod.equipmentLevelUp);
    if (!raise || !vsGet(item, vsField.equipmentLevel, &level)) return false;
    while (level < target) {
        bool silent = false;
        before = level;
        if (!vsCall(raise, item, (void *[]){&silent}, NULL) || !vsGet(item, vsField.equipmentLevel, &level) ||
            level <= before) return false;
    }
    return true;
}

static int vsRunAcquire(const VSLive *live, char **arguments, VSResult *result) {
    bool weapon = false, fromStore = false;
    int32_t type = 0, target = 0;
    if (!vsParseKind(arguments[0], &weapon) || !vsEnumValue(vsClass.weaponType, arguments[1], &type) ||
        !vsParseWhole(arguments[2], 1, 99, &target)) return VS_INVALID;
    Object *facade = weapon ? vsGetObject(live->manager, vsField.gmWeapons, vsClass.weaponsFacade)
                            : vsGetObject(live->manager, vsField.gmAccessories, vsClass.accessoriesFacade);
    const Method *add = weapon ? vsMethod.addWeapon : vsMethod.addAccessory;
    VSList list;
    if (!facade || !add || !vsMethod.equipmentLevelUp || !vsField.equipmentLevel ||
        !vsEquipmentList(live, weapon, &list)) return VS_REFUSED;
    Object *item = vsHeldEquipment(live, weapon, type);
    int32_t highest = 0;
    result->started = true;
    if (!item && vsCall(add, facade, (void *[]){&type, live->character, &fromStore}, NULL))
        item = vsHeldEquipment(live, weapon, type);
    result->confirmed = item && vsGet(item, vsField.equipmentLevels, &highest) &&
                        vsRaiseEquipment(item, target < highest ? target : highest);
    return VS_DONE;
}

/* <kind>:<index>:<type> as the status listed it. */
static int vsFindInstance(const VSLive *live, char **arguments, bool *weapon, VSEquipment *found, Object **item) {
    int32_t index = 0;
    VSList list;
    if (!vsParseKind(arguments[0], weapon) || !vsParseWhole(arguments[1], 0, VS_LIST_LIMIT, &index)) return VS_INVALID;
    if (!vsEquipmentList(live, *weapon, &list) || index >= list.count) return VS_REFUSED;
    *item = vsListObject(&list, index);
    return vsReadEquipment(*item, found) && !strcmp(found->name, arguments[2]) ? VS_DONE : VS_REFUSED;
}

static int vsRunEquipmentLevel(const VSLive *live, char **arguments, VSResult *result) {
    bool weapon = false;
    int32_t target = 0;
    VSEquipment found;
    Object *item = NULL;
    if (!vsParseWhole(arguments[3], 1, 99, &target)) return VS_INVALID;
    const int refused = vsFindInstance(live, arguments, &weapon, &found, &item);
    if (refused) return refused;
    if (!vsMethod.equipmentLevelUp || target < found.level || target > found.levels) return VS_REFUSED;
    result->started = true;
    result->confirmed = vsRaiseEquipment(item, target);
    return VS_DONE;
}

static int vsRunRemove(const VSLive *live, char **arguments, VSResult *result) {
    bool weapon = false, notify = true;
    VSEquipment found;
    Object *item = NULL;
    const int refused = vsFindInstance(live, arguments, &weapon, &found, &item);
    if (refused) return refused;
    Object *facade = weapon ? vsGetObject(live->manager, vsField.gmWeapons, vsClass.weaponsFacade)
                            : vsGetObject(live->manager, vsField.gmAccessories, vsClass.accessoriesFacade);
    const Method *drop = weapon ? vsMethod.removeWeapon : vsMethod.removeAccessory;
    /* The game removes the first item of a type, so it cannot remove a later one. */
    if (!facade || !drop || vsHeldEquipment(live, weapon, found.type) != item) return VS_REFUSED;
    VSList list;
    result->started = true;
    result->confirmed = vsCall(drop, facade, (void *[]){&found.type, live->character, &notify}, NULL) &&
                        vsEquipmentList(live, weapon, &list);
    for (int32_t i = 0; result->confirmed && i < list.count; ++i)
        result->confirmed = vsListObject(&list, i) != item;
    return VS_DONE;
}

/* ---------- Spawns and events ---------- */

typedef struct { float x, y; } VSVector2;
typedef struct { uint8_t present, padding[3]; int32_t value; } VSOptionalPrize;

static bool vsNearPlayer(const VSLive *live, VSVector2 *out) {
    if (!vsCallValue(vsMethod.position, live->character, NULL, out, sizeof(*out)) ||
        !isfinite(out->x) || !isfinite(out->y)) return false;
    out->x += 1.5f;
    return true;
}

/* A list the game fills itself elsewhere, built through its own Add. */
static bool vsAssignList(Object *owner, Field *field, const char *signature, const void *values, size_t stride,
                         int count) {
    Class *type = field ? vsManaged.class_from_type(vsManaged.field_get_type(field)) : NULL;
    const Method *init = vsFindMethod(type, ".ctor", "Void()", false);
    const Method *add = vsFindMethod(type, "Add", signature, false);
    Object *list = init && add ? vsManaged.object_new(type) : NULL;
    if (!list || !vsCall(init, list, NULL, NULL)) return false;
    for (int i = 0; i < count; ++i) {
        uint8_t item[8] = {0};
        memcpy(item, (const uint8_t *)values + (size_t)i * stride, stride);
        if (!vsCall(add, list, (void *[]){item}, NULL)) return false;
    }
    return vsSet(owner, field, list);
}

static int vsRunTreasure(const VSLive *live, char **arguments, VSResult *result) {
    const float chances[] = {3, 33, 100};
    int32_t prize = 0;
    if (!strcmp(arguments[0], "normal") || !strcmp(arguments[0], "evolution")) {
        if (!vsEnumValue(vsManaged.class_from_name(vsGameImage, "VampireSurvivors.Data", "PrizeType"),
                         !strcmp(arguments[0], "normal") ? "EXISTING_ANY" : "EVOLUTION", &prize)) return VS_REFUSED;
    } else return VS_INVALID;
    const VSOptionalPrize one = {.present = 1, .value = prize};
    const VSOptionalPrize prizes[] = {one, one, one, one, one};
    Object *stage = vsGetObject(live->manager, vsField.gmStage, vsClass.stage);
    VSVector2 position;
    if (!stage || !vsMethod.treasureLevel || !vsMethod.makeTreasure || !vsMethod.treasureInit ||
        !vsNearPlayer(live, &position)) return VS_REFUSED;
    /* The chest is not in the game until MakeTreasure takes it. */
    Object *treasure = vsManaged.object_new(vsClass.treasure);
    if (!treasure || !vsCall(vsMethod.treasureInit, treasure, NULL, NULL) ||
        !vsAssignList(treasure, vsField.treasureChances, "Void(Single)", chances, sizeof(*chances), 3) ||
        !vsAssignList(treasure, vsField.treasurePrizes, "Void(Nullable`1)", prizes, sizeof(*prizes), 5))
        return VS_REFUSED;
    /* Rolling the level changes only this chest. */
    bool remote = false;
    if (!vsCall(vsMethod.treasureLevel, stage, (void *[]){treasure}, NULL)) return VS_REFUSED;
    return vsInvokeAction(live, vsMethod.makeTreasure, live->manager, (void *[]){&position, treasure, &remote},
                          VS_PROOF_PICKUP, result);
}

static int vsRunPickup(const VSLive *live, char **arguments, VSResult *result) {
    int32_t item = 0, weapon = 0, relic = 0;
    float value = 0;
    bool validate = true, remote = false, sync = true, food = true;
    VSVector2 position;
    if (!vsEnumValue(vsClass.itemType, arguments[0], &item)) return VS_INVALID;
    if (!vsMethod.makePickup || !vsNearPlayer(live, &position)) return VS_REFUSED;
    return vsInvokeAction(live, vsMethod.makePickup, live->manager,
                          (void *[]){&position, &item, &weapon, &value, &relic, &validate, &remote, &sync, &food},
                          VS_PROOF_PICKUP, result);
}

static int vsRunEvent(const VSLive *live, char **arguments, VSResult *result) {
    static const struct { const char *id, *method; VSProof proof; } events[] = {
        {"CANDYBOX", "fnCandybox", VS_PROOF_PICKUP}, {"GOLD_FEVER", "fnGoldFever", VS_PROOF_FEVER},
        {"FREE_PASSIVE", "fnPassive", VS_PROOF_PICKUP}, {"CHICKEN_BONANZA", "fnChicken", VS_PROOF_PICKUP},
        {"ROSARY", "fnRosary", VS_PROOF_PICKUP}, {"LUCK_BOOST", "fnClover", VS_PROOF_PICKUP},
        {"FIREBREATHING", "fnNduja", VS_PROOF_PICKUP}, {"PET", "fnPet", VS_PROOF_PICKUP},
        {"LIGHT_SOURCES", "fnLights", VS_PROOF_LIGHTS}, {"PANIC_TIME", "fnMinuteOfPanic", VS_PROOF_WAVE},
        {"CRAB_FEST", "fnCrabFest", VS_PROOF_WAVE}, {"ULTRA_WAVE", "fnUltraWave", VS_PROOF_WAVE},
        {"SUMMON_MOLISE", "fnSummonMolise", VS_PROOF_WAVE}, {"SUMMON_NIGHT", "fnSummonNight", VS_PROOF_WAVE},
    };
    Object *stage = vsGetObject(live->manager, vsField.gmStage, vsClass.stage);
    for (size_t i = 0; i < sizeof(events) / sizeof(*events); ++i)
        if (!strcmp(events[i].id, arguments[0]))
            return vsInvokeAction(live, vsFindMethod(vsClass.stageEventManager, events[i].method, "Void()", false),
                                  vsGetObject(stage, vsField.stageEvents, vsClass.stageEventManager), NULL,
                                  events[i].proof, result);
    return VS_INVALID;
}

/* ---------- Progression ---------- */

static Object *vsGameData(const VSLive *live) {
    Object *data = vsGetObject(live->manager, vsField.gmData, vsClass.dataManager);
    return data ? data : vsService(vsClass.dataManager);
}

static bool vsHasKey(Object *dictionary, Class *type, const char *signature, int32_t key) {
    uint8_t found = 0;
    return vsCallValue(vsFindMethod(type, "ContainsKey", signature, false), dictionary, (void *[]){&key}, &found,
                       sizeof(found)) && found;
}

static bool vsHeldRank(const VSLive *live, int32_t type, VSList *list, int32_t *index, int32_t *rank) {
    *index = -1;
    *rank = 0;
    if (!vsOpenPowerUps(live, list)) return false;
    for (int32_t i = 0; i < list->count; ++i) {
        int32_t held = 0, value = 0;
        if (!vsReadPowerUp(vsListObject(list, i), &held, &value)) return false;
        if (held == type) { *index = i; *rank = value; }
    }
    return true;
}

static bool vsSetRank(const VSLive *live, int32_t type, int32_t rank) {
    VSList list;
    int32_t index = 0, held = 0;
    if (!vsHeldRank(live, type, &list, &index, &held)) return false;
    if (index >= 0 && rank > 0) {
        if (!vsSet(vsListObject(&list, index), vsField.powerUpRank, &rank)) return false;
    } else if (index >= 0) {
        if (!vsCall(vsFindMethod(list.type, "RemoveAt", "Void(Int32)", false), list.list, (void *[]){&index}, NULL))
            return false;
    } else if (rank > 0) {
        Object *entry = vsManaged.object_new(vsClass.powerUpLevel);
        if (!entry || !vsCall(vsMethod.powerUpInit, entry, NULL, NULL) ||
            !vsSet(entry, vsField.powerUpId, &type) || !vsSet(entry, vsField.powerUpRank, &rank) ||
            !vsCall(vsFindMethod(list.type, "Add", "Void(PowerUpLevel)", false), list.list, (void *[]){entry}, NULL))
            return false;
    }
    return vsHeldRank(live, type, &list, &index, &held) && held == rank;
}

/* set_powerup_rank:<owner>:<PowerUp>=<rank>,... The Worker keeps each rank
 * within the game's data. The rank a player has unlocked so far is a rule of the
 * shop, not of the saved profile, so it does not limit this. */
static int vsRunPowerUps(const VSLive *live, char **arguments, VSResult *result) {
    struct { int32_t type, rank; } targets[64];
    int count = 0;
    char *cursor = arguments[0], *entry;
    while ((entry = strsep(&cursor, ","))) {
        char *rank = strchr(entry, '=');
        if (!rank || count == (int)(sizeof(targets) / sizeof(*targets))) return VS_INVALID;
        *rank++ = 0;
        if (!vsEnumValue(vsClass.powerUpType, entry, &targets[count].type) ||
            !vsParseWhole(rank, 0, 99, &targets[count].rank)) return VS_INVALID;
        ++count;
    }
    VSList list;
    int32_t index = 0, held = 0;
    if (!vsMethod.powerUpInit || !vsMethod.reconcilePowerUps || !vsMethod.save ||
        !vsHeldRank(live, targets[0].type, &list, &index, &held)) return VS_REFUSED;
    result->started = result->confirmed = true;
    for (int i = 0; i < count; ++i) result->confirmed &= vsSetRank(live, targets[i].type, targets[i].rank);
    /* The game drops unknown entries and ranks beyond its data here. */
    result->confirmed &= vsCall(vsMethod.reconcilePowerUps, live->options, NULL, NULL) && vsSave(live);
    for (int i = 0; i < count; ++i)
        result->confirmed &= vsHeldRank(live, targets[i].type, &list, &index, &held) && held == targets[i].rank;
    return VS_DONE;
}

/* Each row is one list in the profile, the game data that names its entries,
 * and the game's own method for adding one. The game has no such method for
 * collected weapons, so those are added to the list itself. */
typedef struct { const char *group, *enumName, *data, *method, *list; } VSUnlock;
static const VSUnlock kVSUnlocks[] = {
    {"characters", "CharacterType", "<AllCharacters>k__BackingField", "UnlockCharacter",
     "<UnlockedCharacters>k__BackingField"},
    {"characters", "CharacterType", "<AllCharacters>k__BackingField", "BuyCharacter",
     "<BoughtCharacters>k__BackingField"},
    {"stages", "StageType", "<AllStages>k__BackingField", "UnlockStage", "<UnlockedStages>k__BackingField"},
    {"stages", "StageType", "<AllStages>k__BackingField", "UnlockHyper", "<UnlockedHypers>k__BackingField"},
    {"arcanas", "ArcanaType", "<AllArcanas>k__BackingField", "UnlockArcana", "<UnlockedArcanas>k__BackingField"},
    {"weapons", "WeaponType", "<AllWeaponData>k__BackingField", "UnlockWeapon",
     "<UnlockedWeapons>k__BackingField"},
    {"collection", "WeaponType", "<AllWeaponData>k__BackingField", NULL, "<CollectedWeapons>k__BackingField"},
    {"collection", "ItemType", "<AllItems>k__BackingField", "UnlockItem", "<CollectedItems>k__BackingField"},
    {"secrets", "SecretType", "<AllSecrets>k__BackingField", "UnlockSecret", "<Secrets>k__BackingField"},
};

typedef struct {
    Class *entries, *dataType;
    Object *data, *owner;
    const Method *method;
    Field *list;
    char contains[64];
} VSUnlockPlan;

static bool vsPlanUnlock(const VSLive *live, const VSUnlock *row, VSUnlockPlan *plan) {
    char signature[64];
    VSList list;
    memset(plan, 0, sizeof(*plan));
    plan->entries = vsManaged.class_from_name(vsGameImage, "VampireSurvivors.Data", row->enumName);
    plan->data = vsDictionary(vsGameData(live), vsFindField(vsClass.dataManager, row->data, "Dictionary`2", false),
                              &plan->dataType);
    plan->list = vsFindField(vsClass.config, row->list, "List`1", false);
    if (!plan->data || !vsOpenList(live->config, plan->list, plan->entries, 4, &list)) return false;
    snprintf(plan->contains, sizeof(plan->contains), "Boolean(%s)", row->enumName);
    snprintf(signature, sizeof(signature), "%s(%s)", !strcmp(row->group, "secrets") ? "Boolean" : "Void", row->enumName);
    plan->owner = row->method ? live->options : list.list;
    plan->method = vsFindMethod(row->method ? vsClass.playerOptions : list.type, row->method ? row->method : "Add",
                                signature, false);
    return plan->method != NULL;
}

static bool vsUnlock(const VSLive *live, const VSUnlockPlan *plan, int32_t entry) {
    VSList list;
    if (!vsOpenList(live->config, plan->list, plan->entries, 4, &list)) return false;
    if (vsListHasEnum(&list, entry)) return true;
    return vsCall(plan->method, plan->owner, (void *[]){&entry}, NULL) &&
           vsOpenList(live->config, plan->list, plan->entries, 4, &list) && vsListHasEnum(&list, entry);
}

/* `only` is one entry's name, or NULL for everything the game data lists.
 * `family` keeps one enum's rows, or NULL for all of the group. */
static int vsRunUnlocks(const VSLive *live, const char *group, const char *family, const char *only,
                        VSResult *result) {
    enum { rows = sizeof(kVSUnlocks) / sizeof(*kVSUnlocks) };
    VSUnlockPlan plans[rows];
    int planned = 0, known = 0;
    for (int i = 0; i < rows; ++i) {
        if (strcmp(kVSUnlocks[i].group, group) || (family && strcmp(kVSUnlocks[i].enumName, family))) continue;
        if (!vsMethod.save || !vsPlanUnlock(live, &kVSUnlocks[i], &plans[planned])) return VS_REFUSED;
        known++;
        int32_t entry = 0;
        if (only && (!vsEnumValue(plans[planned].entries, only, &entry) ||
                     !vsHasKey(plans[planned].data, plans[planned].dataType, plans[planned].contains, entry))) continue;
        planned++;
    }
    if (!known) return VS_INVALID;
    if (!planned) return VS_REFUSED;
    result->started = result->confirmed = true;
    for (int i = 0; i < planned; ++i) {
        void *cursor = NULL;
        const char *name;
        int32_t entry = 0;
        while ((name = vsNextEnum(plans[i].entries, &cursor, &entry)))
            if (only ? !strcmp(name, only)
                     : (plans[i].entries != vsClass.arcanaType || vsIsArcana(entry)) &&
                       vsHasKey(plans[i].data, plans[i].dataType, plans[i].contains, entry))
                result->confirmed &= vsUnlock(live, &plans[i], entry);
    }
    result->confirmed &= vsSave(live);
    return VS_DONE;
}

static int vsRunBulk(const VSLive *live, char **arguments, VSResult *result) {
    return vsRunUnlocks(live, arguments[0], NULL, NULL, result);
}

static int vsRunUnlock(const VSLive *live, char **arguments, VSResult *result) {
    const char *entry = arguments[1], *family = NULL;
    /* A weapon and an item can share a name, so a Collection entry is
     * <enum>.<name>. */
    if (!strcmp(arguments[0], "collection")) {
        char *name = strchr(arguments[1], '.');
        if (!name) return VS_INVALID;
        *name = 0;
        family = arguments[1];
        entry = name + 1;
    }
    /* Arcana names are numbered in the game data; the enum holds their names. */
    int32_t arcana = 0;
    if (!strcmp(arguments[0], "arcanas") &&
        (!vsParseWhole(entry, 0, INT32_MAX, &arcana) || !vsIsArcana(arcana) ||
         !(entry = vsEnumName(vsClass.arcanaType, arcana))))
        return VS_INVALID;
    return vsRunUnlocks(live, arguments[0], family, entry, result);
}

static int vsRunAddEggs(const VSLive *live, char **arguments, VSResult *result) {
    int32_t character = 0, whole = 0;
    if (!vsEnumValue(vsClass.characterType, arguments[0], &character) ||
        !vsParseWhole(arguments[1], 1, 1000000, &whole)) return VS_INVALID;
    Object *eggs = vsGetObject(live->manager, vsField.gmEggs, vsClass.eggManager);
    if (!eggs) eggs = vsService(vsClass.eggManager);
    float before = 0, after = 0, amount = (float)whole;
    if (!eggs || !vsMethod.lightEgg || !vsMethod.save || !vsReadEggCount(live, character, &before)) return VS_REFUSED;
    /* The game counts in single precision, which cannot hold every large sum. */
    const double sum = (double)before + whole;
    if (!isfinite(sum) || sum - before != whole || (double)(float)sum != sum) return VS_REFUSED;
    result->started = true;
    result->confirmed = vsCall(vsMethod.lightEgg, eggs, (void *[]){&character, &amount}, NULL) &&
                        vsReadEggCount(live, character, &after) && (double)after == sum && vsSave(live);
    return VS_DONE;
}

static int vsRunClearEggs(const VSLive *live, char **arguments, VSResult *result) {
    int32_t character = 0;
    if (!vsEnumValue(vsClass.characterType, arguments[0], &character)) return VS_INVALID;
    Class *countType = NULL, *infoType = NULL;
    Object *counts = vsDictionary(live->config, vsField.eggCount, &countType);
    Object *bonuses = vsDictionary(live->config, vsField.eggInfo, &infoType);
    const Method *dropCount = vsFindMethod(countType, "Remove", "Boolean(CharacterType)", false);
    const Method *dropBonus = vsFindMethod(infoType, "Remove", "Boolean(CharacterType)", false);
    float held = 0, total = 0, left = 0;
    if (!counts || !bonuses || !dropCount || !dropBonus || !vsMethod.save ||
        !vsReadEggCount(live, character, &held) || !vsGet(live->config, vsField.eggTotal, &total)) return VS_REFUSED;
    total = fmaxf(0, total - held);
    result->started = true;
    result->confirmed = vsCall(dropCount, counts, (void *[]){&character}, NULL) &&
                        vsCall(dropBonus, bonuses, (void *[]){&character}, NULL) &&
                        vsSet(live->config, vsField.eggTotal, &total) &&
                        vsReadEggCount(live, character, &left) && left == 0 &&
                        !vsHasKey(bonuses, infoType, "Boolean(CharacterType)", character) && vsSave(live);
    return VS_DONE;
}

/* ---------- Dispatch ---------- */

typedef enum { VS_NEEDS_NOTHING, VS_NEEDS_RUN, VS_NEEDS_PROFILE } VSNeeds;

/* <command>[:<owner>]:<arguments>. A run or profile command names the owner it
 * was shown, so it cannot reach a later run or another profile. */
static const struct { const char *name; VSNeeds needs; int arguments; VSCommandRun run; } kVSCommands[] = {
    {"clear_effects", VS_NEEDS_NOTHING, 0, vsRunClear},
    {"set_effect", VS_NEEDS_NOTHING, 2, vsRunEffect},
    {"restore_preferences", VS_NEEDS_NOTHING, 1, vsRunRestore},
    {"run_value", VS_NEEDS_RUN, 2, vsRunRunValue},
    {"run_action", VS_NEEDS_RUN, 1, vsRunAction},
    {"grant_arcana", VS_NEEDS_RUN, 1, vsRunArcana},
    {"acquire_equipment", VS_NEEDS_RUN, 3, vsRunAcquire},
    {"set_equipment_level", VS_NEEDS_RUN, 4, vsRunEquipmentLevel},
    {"remove_equipment", VS_NEEDS_RUN, 3, vsRunRemove},
    {"spawn_treasure", VS_NEEDS_RUN, 1, vsRunTreasure},
    {"spawn_pickup", VS_NEEDS_RUN, 1, vsRunPickup},
    {"trigger_random_event", VS_NEEDS_RUN, 1, vsRunEvent},
    {"profile_value", VS_NEEDS_PROFILE, 2, vsRunProfileValue},
    {"set_powerup_rank", VS_NEEDS_PROFILE, 1, vsRunPowerUps},
    {"bulk_progression", VS_NEEDS_PROFILE, 1, vsRunBulk},
    {"unlock_single", VS_NEEDS_PROFILE, 2, vsRunUnlock},
    {"add_golden_eggs", VS_NEEDS_PROFILE, 2, vsRunAddEggs},
    {"clear_character_eggs", VS_NEEDS_PROFILE, 1, vsRunClearEggs},
};

/* `packet` is consumed. The receipt is written only for a started command. */
static int vsExecute(char *packet, char *receipt, size_t capacity, bool *started) {
    char *parts[8], *part;
    int count = 0;
    *started = false;
    while ((part = strsep(&packet, ":"))) {
        if (count == (int)(sizeof(parts) / sizeof(*parts)) || !*part) return VS_INVALID;
        parts[count++] = part;
    }
    for (size_t i = 0; count && i < sizeof(kVSCommands) / sizeof(*kVSCommands); ++i) {
        if (strcmp(kVSCommands[i].name, parts[0])) continue;
        const VSNeeds needs = kVSCommands[i].needs;
        const int skipped = needs == VS_NEEDS_NOTHING ? 1 : 2;
        if (count != skipped + kVSCommands[i].arguments) return VS_INVALID;
        VSLive live;
        if (!vsObserve(&live)) return VS_REFUSED;
        if (needs != VS_NEEDS_NOTHING) {
            const char *owner = needs == VS_NEEDS_RUN ? live.runOwner : live.profileOwner;
            if (live.online != VS_ONLINE_NO || !*owner || strcmp(owner, parts[1])) return VS_REFUSED;
        }
        VSResult result = {0};
        const int refused = kVSCommands[i].run(&live, parts + skipped, &result);
        if (refused || !result.started) return refused ? refused : VS_REFUSED;
        *started = true;
        VSText out = {.text = receipt, .capacity = capacity};
        vsPut(&out, "{\"command\":\"%s\",\"confirmed\":%s,", parts[0], result.confirmed ? "true" : "false");
        if (*result.entries) vsPut(&out, "\"entries\":{%s},", result.entries);
        vsPut(&out, "\"status\":");
        vsPutStatus(&out);
        vsPut(&out, "}");
        return result.confirmed && !out.failed ? VS_DONE : VS_UNCONFIRMED;
    }
    return VS_INVALID;
}

#endif
