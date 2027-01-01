#ifndef MGT_VS_STATUS_H
#define MGT_VS_STATUS_H
#include "VSHooks.h"

/* Readings and the numeric values a player can edit. One table names each
 * value's owner, field and managed type for both directions. */

typedef enum { VS_FROM_CHARACTER, VS_FROM_STATS, VS_FROM_MAGNET, VS_FROM_MANAGER, VS_FROM_CONFIG, VS_FROM_MAIN_CONFIG } VSOwner;
typedef struct { const char *id; VSOwner owner; const char *field, *type; bool readOnly; } VSValueSpec;

#define VS_STAT(id, name) {id, VS_FROM_STATS, "<" name ">k__BackingField", "EggFloat", false}
static const VSValueSpec kVSRunValues[] = {
    {"health", VS_FROM_CHARACTER, "_currentHp", "Single", false},
    {"level", VS_FROM_CHARACTER, "_level", "Int32", false},
    {"xp", VS_FROM_CHARACTER, "_xp", "Single", false},
    {"maxWeaponSlots", VS_FROM_CHARACTER, "_maxWeaponCount", "Int32", false},
    {"maxPassiveSlots", VS_FROM_CHARACTER, "_maxAccessoryCount", "Int32", false},
    {"stageTime", VS_FROM_MANAGER, "<SurvivedSeconds>k__BackingField", "Single", false},
    {"runCoins", VS_FROM_CONFIG, "<RunCoins>k__BackingField", "Single", false},
    {"kills", VS_FROM_CONFIG, "<RunEnemies>k__BackingField", "Int32", true},
    VS_STAT("maxHealth", "MaxHp"), VS_STAT("rerolls", "ReRolls"), VS_STAT("skips", "Skips"),
    VS_STAT("banishes", "Banish"),
    {"revivals", VS_FROM_STATS, "<Revivals>k__BackingField", "EggDouble", false},
    VS_STAT("might", "Power"), VS_STAT("area", "Area"), VS_STAT("projectileSpeed", "Speed"),
    VS_STAT("duration", "Duration"), VS_STAT("amount", "Amount"), VS_STAT("cooldown", "Cooldown"),
    VS_STAT("armor", "Armor"), VS_STAT("recovery", "Regen"), VS_STAT("moveSpeed", "MoveSpeed"),
    /* The stat called Magnet only adds up bonuses. Pickups, and the number on
     * the pause screen, follow the zone's own radius. */
    {"magnet", VS_FROM_MAGNET, "Radius", "EggFloat", false}, VS_STAT("luck", "Luck"), VS_STAT("growth", "Growth"),
    VS_STAT("greed", "Greed"), VS_STAT("curse", "Curse"),
    {"charm", VS_FROM_STATS, "<Charm>k__BackingField", "Int32", false},
    {"defang", VS_FROM_STATS, "<Defang>k__BackingField", "Single", false},
};
#undef VS_STAT
static const VSValueSpec kVSProfileValues[] = {
    {"coins", VS_FROM_CONFIG, "<Coins>k__BackingField", "Single", false},
    {"adventureStars", VS_FROM_MAIN_CONFIG, "<AdventureStars>k__BackingField", "Single", false},
};
enum {
    VS_RUN_VALUES = sizeof(kVSRunValues) / sizeof(*kVSRunValues),
    VS_PROFILE_VALUES = sizeof(kVSProfileValues) / sizeof(*kVSProfileValues)
};

typedef struct { Object *owner; Field *field; const char *type; } VSValue;

static bool vsFindValue(const VSLive *live, const VSValueSpec *spec, VSValue *value) {
    Object *owner = NULL;
    Class *type = NULL;
    switch (spec->owner) {
    case VS_FROM_CHARACTER: owner = live->character; type = vsClass.character; break;
    case VS_FROM_STATS: owner = live->stats; type = vsClass.playerStats; break;
    case VS_FROM_MAGNET:
        owner = vsGetObject(live->character, vsField.characterMagnet, vsClass.magnetZone);
        type = vsClass.magnetZone;
        break;
    case VS_FROM_MANAGER: owner = live->manager; type = vsClass.gameManager; break;
    case VS_FROM_CONFIG: owner = live->config; type = vsClass.config; break;
    case VS_FROM_MAIN_CONFIG: owner = live->mainConfig; type = vsClass.config; break;
    }
    *value = (VSValue){owner, owner ? vsFindField(type, spec->field, spec->type, false) : NULL, spec->type};
    return value->owner && value->field;
}

/* The zone's Radius is its requested circle, while Phaser's body owns the
 * applied collision range. The getter converts the body's radius back to the
 * same units the player sees. */
static Object *vsMagnetBody(Object *zone) {
    return vsGetObject(zone, vsField.phaserBody, vsClass.baseBody);
}

static bool vsReadMagnetRange(Object *body, double *actual) {
    uint8_t circle = 0;
    float radius = 0;
    if (!vsGet(body, vsField.bodyIsCircle, &circle) || !circle ||
        !vsCallValue(vsMethod.phaserRadius, body, NULL, &radius, sizeof(radius)) ||
        !isfinite(radius) || radius <= 0) return false;
    *actual = radius;
    return true;
}

/* EggFloat and EggDouble hold the run's own amount and the golden-egg bonus
 * apart. The game uses, and the player sees, their sum. */
static bool vsReadValue(const VSValue *value, double *out, double *eggs) {
    *eggs = 0;
    if (!strcmp(value->type, "Int32")) {
        int32_t raw = 0;
        if (!vsGet(value->owner, value->field, &raw)) return false;
        *out = raw;
    } else if (!strcmp(value->type, "Single")) {
        float raw = 0;
        if (!vsGet(value->owner, value->field, &raw)) return false;
        *out = raw;
    } else if (!strcmp(value->type, "EggFloat")) {
        Object *counter = vsGetObject(value->owner, value->field, vsClass.eggFloat);
        float raw = 0, bonus = 0;
        if (!vsGet(counter, vsField.floatValue, &raw) || !vsGet(counter, vsField.floatEggs, &bonus)) return false;
        *eggs = bonus;
        *out = raw + bonus;
    } else {
        Object *counter = vsGetObject(value->owner, value->field, vsClass.eggDouble);
        double raw = 0;
        if (!vsGet(counter, vsField.doubleValue, &raw) || !vsGet(counter, vsField.doubleEggs, eggs)) return false;
        *out = raw + *eggs;
    }
    return isfinite(*out);
}

static bool vsObservedValue(const VSValueSpec *spec, const VSValue *value, double *out) {
    double eggs = 0;
    if (spec->owner == VS_FROM_MAGNET) return vsReadMagnetRange(vsMagnetBody(value->owner), out);
    return vsReadValue(value, out, &eggs);
}

static bool vsWriteValue(const VSValue *value, double target) {
    double eggs = 0, before = 0, after = 0, ignored = 0;
    if (!vsReadValue(value, &before, &eggs)) return false;
    float single = (float)(target - eggs);
    if (!strcmp(value->type, "Int32")) {
        int32_t whole = (int32_t)target;
        (void)vsSet(value->owner, value->field, &whole);
    } else if (!strcmp(value->type, "Single")) {
        (void)vsSet(value->owner, value->field, &single);
    } else if (!strcmp(value->type, "EggFloat")) {
        (void)vsSet(vsGetObject(value->owner, value->field, vsClass.eggFloat), vsField.floatValue, &single);
    } else {
        double raw = target - eggs;
        (void)vsSet(vsGetObject(value->owner, value->field, vsClass.eggDouble), vsField.doubleValue, &raw);
    }
    return vsReadValue(value, &after, &ignored) && fabs(after - target) <= fmax(1e-4, fabs(target) * 1e-6);
}

static Object *vsEquipmentManager(const VSLive *live, bool weapon) {
    return vsGetObject(live->character, weapon ? vsField.characterWeapons : vsField.characterAccessories,
                       vsClass.equipmentManager);
}

static bool vsEquipmentList(const VSLive *live, bool weapon, VSList *list) {
    return vsOpenList(vsEquipmentManager(live, weapon), vsField.activeEquipment, vsClass.equipment,
                      sizeof(Object *), list);
}

typedef struct { int32_t type, level, levels; const char *name; } VSEquipment;

static bool vsReadEquipment(Object *item, VSEquipment *out) {
    memset(out, 0, sizeof(*out));
    if (!vsIsObject(item, vsClass.equipment) || !vsGet(item, vsField.equipmentType, &out->type) ||
        !vsGet(item, vsField.equipmentLevel, &out->level) ||
        !vsGet(item, vsField.equipmentLevels, &out->levels)) return false;
    return (out->name = vsEnumName(vsClass.weaponType, out->type)) != NULL;
}

static bool vsOpenPowerUps(const VSLive *live, VSList *list) {
    return vsOpenList(live->config, vsField.boughtPowerUps, vsClass.powerUpLevel, sizeof(Object *), list);
}

static bool vsReadPowerUp(Object *entry, int32_t *type, int32_t *rank) {
    return vsIsObject(entry, vsClass.powerUpLevel) && vsGet(entry, vsField.powerUpId, type) &&
           vsGet(entry, vsField.powerUpRank, rank);
}

static Object *vsDictionary(Object *owner, Field *field, Class **type) {
    Object *value = NULL;
    if (!vsGet(owner, field, &value) || !value) return NULL;
    *type = vsManaged.object_get_class(value);
    const char *name = vsManaged.class_get_name(*type);
    return name && !strcmp(name, "Dictionary`2") ? value : NULL;
}

/* A character with no eggs has no entry, which reads as zero. */
static bool vsReadEggCount(const VSLive *live, int32_t character, float *count) {
    Class *type = NULL;
    Object *eggs = vsDictionary(live->config, vsField.eggCount, &type);
    uint8_t found = 0;
    *count = 0;
    return eggs && vsCallValue(vsFindMethod(type, "TryGetValue", "Boolean(CharacterType,Single&)", false), eggs,
                               (void *[]){&character, count}, &found, sizeof(found)) && (found || *count == 0);
}

/* ---------- JSON ---------- */

typedef struct { char *text; size_t capacity, length; bool failed; } VSText;

__attribute__((format(printf, 2, 3))) static void vsPut(VSText *out, const char *format, ...) {
    if (out->failed) return;
    va_list arguments;
    va_start(arguments, format);
    const int added = vsnprintf(out->text + out->length, out->capacity - out->length, format, arguments);
    va_end(arguments);
    if (added < 0 || (size_t)added >= out->capacity - out->length) out->failed = true;
    else out->length += (size_t)added;
}

/* A value that cannot be read is left out rather than shown as a number. */
static void vsPutValues(VSText *out, const VSLive *live, const VSValueSpec *specs, int count) {
    bool first = true;
    vsPut(out, "{");
    for (int i = 0; i < count; ++i) {
        VSValue value;
        double actual = 0;
        if (!vsFindValue(live, &specs[i], &value) || !vsObservedValue(&specs[i], &value, &actual)) continue;
        vsPut(out, "%s\"%s\":%.9g", first ? "" : ",", specs[i].id, actual);
        first = false;
    }
    vsPut(out, "}");
}

static void vsPutEquipment(VSText *out, const VSLive *live) {
    VSList lists[2];
    if (!vsEquipmentList(live, true, &lists[0]) || !vsEquipmentList(live, false, &lists[1])) {
        vsPut(out, "null");
        return;
    }
    bool first = true;
    vsPut(out, "[");
    for (int kind = 0; kind < 2; ++kind)
        for (int32_t i = 0; i < lists[kind].count; ++i) {
            VSEquipment item;
            if (!vsReadEquipment(vsListObject(&lists[kind], i), &item)) continue;
            vsPut(out, "%s{\"instance\":\"%s:%d:%s\",\"id\":\"%s\",\"kind\":\"%s\",\"level\":%d,\"maxLevel\":%d}",
                  first ? "" : ",", kind ? "passive" : "weapon", i, item.name, item.name,
                  kind ? "passive" : "weapon", item.level, item.levels);
            first = false;
        }
    vsPut(out, "]");
}

static void vsPutPowerUps(VSText *out, const VSLive *live) {
    VSList list;
    if (!vsOpenPowerUps(live, &list)) {
        vsPut(out, "null");
        return;
    }
    vsPut(out, "{");
    void *cursor = NULL;
    const char *name;
    int32_t type = 0;
    bool first = true;
    while ((name = vsNextEnum(vsClass.powerUpType, &cursor, &type)))
        for (int32_t i = 0; i < list.count; ++i) {
            int32_t held = 0, rank = 0;
            if (!vsReadPowerUp(vsListObject(&list, i), &held, &rank) || held != type) continue;
            vsPut(out, "%s\"%s\":%d", first ? "" : ",", name, rank);
            first = false;
            break;
        }
    vsPut(out, "}");
}

static void vsPutEggs(VSText *out, const VSLive *live) {
    bool first = true;
    void *cursor = NULL;
    const char *name;
    int32_t character = 0;
    float count = 0;
    if (!vsReadEggCount(live, 0, &count)) {
        vsPut(out, "null");
        return;
    }
    vsPut(out, "{");
    while ((name = vsNextEnum(vsClass.characterType, &cursor, &character))) {
        if (!vsReadEggCount(live, character, &count) || !isfinite(count) || count == 0) continue;
        vsPut(out, "%s\"%s\":%.9g", first ? "" : ",", name, count);
        first = false;
    }
    vsPut(out, "}");
}

static void vsPutStatus(VSText *out) {
    VSLive live;
    const bool ready = vsObserve(&live);
    bool speedAvailable = false;
    char speed[24];
    mgtUnitySpeedFormat(&vsSpeedHook, &speedAvailable, speed);
    vsPut(out, "{\"command\":\"status\",\"runtimeReady\":%s,\"isOnline\":%s,\"isPaused\":%s,"
               "\"speedAvailable\":%s,\"speed\":%s,\"profile\":",
          ready ? "true" : "false",
          live.online == VS_ONLINE_UNKNOWN ? "null" : live.online == VS_ONLINE_YES ? "true" : "false",
          live.paused ? "true" : "false", speedAvailable ? "true" : "false", speed);
    if (live.config) {
        vsPut(out, "{\"owner\":\"%s\",\"isAdventure\":%s,\"values\":", live.profileOwner,
              live.adventure ? "true" : "false");
        vsPutValues(out, &live, kVSProfileValues, VS_PROFILE_VALUES);
        vsPut(out, ",\"powerUps\":");
        vsPutPowerUps(out, &live);
        vsPut(out, ",\"eggs\":");
        vsPutEggs(out, &live);
        vsPut(out, "}");
    } else vsPut(out, "null");
    vsPut(out, ",\"run\":");
    if (live.character) {
        vsPut(out, "{\"owner\":\"%s\",\"values\":", live.runOwner);
        vsPutValues(out, &live, kVSRunValues, VS_RUN_VALUES);
        vsPut(out, ",\"equipment\":");
        vsPutEquipment(out, &live);
        vsPut(out, "}");
    } else vsPut(out, "null");
    vsPut(out, ",\"toggles\":{");
    for (int i = 0; i < VS_TOGGLE_COUNT; ++i)
        vsPut(out, "%s\"%s\":%s", i ? "," : "", kVSToggleNames[i], vsEffects.toggles[i] ? "true" : "false");
    vsPut(out, "},\"multipliers\":{");
    for (int i = 0; i < VS_MULTIPLIER_COUNT; ++i)
        vsPut(out, "%s\"%s\":%d", i ? "," : "", kVSMultipliers[i].name, vsEffects.points[i]);
    vsPut(out, "}}");
}

#endif
