#ifndef MGT_VS_ACTIONS_H
#define MGT_VS_ACTIONS_H
#include "VSHooks.h"
#include <stdlib.h>

/* Serialized Unity main-thread observation serializer & command executors.
 * Every mutation checks its exact bound owner token before changing game state
 * and returns a fresh status snapshot + receipt. */

static bool vsEnumNameFromInt(Class *enumClass, int32_t val, char *out, size_t cap) {
    if (!enumClass || !vsApi.enumGetName || !out || cap == 0) return false;
    const Type *t = vsManaged.class_get_type(enumClass);
    Object *sysType = t ? vsManaged.type_get_object(t) : NULL;
    Object *boxed = vsManaged.value_box(vsApi.int32Type, &val);
    if (!sysType || !boxed) return false;
    Object *str = NULL;
    if (!vsCallChecked(vsApi.enumGetName, NULL, (void *[]){sysType, boxed}, &str) || !str) return false;
    int32_t len = vsManaged.string_length(str);
    const uint16_t *chars = vsManaged.string_chars(str);
    if (len <= 0 || !chars || (size_t)len >= cap) return false;
    for (int32_t i = 0; i < len; ++i) {
        uint16_t c = chars[i];
        if (c < 0x20 || c > 0x7E || c == '"' || c == '\\') return false;
        out[i] = (char)c;
    }
    out[len] = 0;
    return true;
}

static bool vsResolveEnumInt(Class *enumClass, const char *name, int32_t *outVal) {
    if (!enumClass || !name || !*name || !outVal) return false;
    /* Enum values are static literal fields on the Il2CppClass. */
    Field *f = vsManaged.class_get_field_from_name(enumClass, name);
    if (!f) return false;
    int32_t v = 0;
    vsManaged.field_static_get_value(f, &v);
    *outVal = v;
    return true;
}

static void vsSaveProfileNow(Object *playerOptions) {
    if (!playerOptions || !vsApi.poSave) return;
    uint8_t commit = 1, backup = 0;
    (void)vsCallChecked(vsApi.poSave, playerOptions, (void *[]){&commit, &backup}, NULL);
}

static int vsAppendEquipmentList(Object *manager, const char *kind, char *buf, size_t cap, int pos, int *countOut) {
    if (!manager || !vsApi.eqActiveList) return pos;
    Object *list = NULL;
    if (!vsObjectField(manager, vsApi.eqActiveList, NULL, &list) || !list) return pos;
    Class *listCls = vsManaged.object_get_class(list);
    Field *itemsF = vsField(listCls, "_items");
    Field *sizeF = vsField(listCls, "_size");
    if (!itemsF || !sizeF) return pos;
    int32_t sz = 0;
    vsManaged.field_get_value(list, sizeF, &sz);
    Object *arr = NULL;
    vsManaged.field_get_value(list, itemsF, &arr);
    if (sz <= 0 || !arr) return pos;
    uint32_t arrLen = vsManaged.array_length(arr);
    if ((uint32_t)sz > arrLen) sz = (int32_t)arrLen;
    Object **elems = (Object **)((uint8_t *)arr + 32);
    for (int32_t i = 0; i < sz; ++i) {
        Object *eq = elems[i];
        if (!eq || !vsIsObject(eq, vsApi.equipment)) continue;
        int32_t eqType = 0, lv = 1, maxLv = 8;
        if (vsApi.eqType) vsManaged.field_get_value(eq, vsApi.eqType, &eqType);
        if (vsApi.eqLevel) vsManaged.field_get_value(eq, vsApi.eqLevel, &lv);
        if (vsApi.eqLevelsNumber) vsManaged.field_get_value(eq, vsApi.eqLevelsNumber, &maxLv);
        char typeName[64] = {0};
        if (!vsEnumNameFromInt(vsApi.weaponTypeEnum, eqType, typeName, sizeof(typeName))) {
            snprintf(typeName, sizeof(typeName), "%d", eqType);
        }
        int n = snprintf(buf + pos, cap - (size_t)pos,
            "%s{\"instance\":\"%s:%d:%s\",\"id\":\"%s\",\"kind\":\"%s\",\"level\":%d,\"maxLevel\":%d}",
            *countOut ? "," : "", kind, i, typeName, typeName, kind, lv, maxLv > 0 ? maxLv : 8);
        if (n <= 0 || (size_t)(pos + n) >= cap) return -1;
        pos += n;
        (*countOut)++;
    }
    return pos;
}

static int vsFormatStatus(char *reply, size_t capacity) {
    VSLiveContext ctx;
    bool ready = vsObserveLiveContext(&ctx);
    bool speedAvail = false;
    char speedBuf[24];
    vsFormatSpeed(&speedAvail, speedBuf);

    char runJSON[4096] = "null";
    if (ctx.inRun && ctx.character && ctx.stats && ctx.gameManager) {
        float hp = 0, maxHp = 0, xp = 0, stageTime = 0, runCoins = 0;
        int32_t level = 1, kills = 0, maxW = 6, maxP = 6;
        if (vsApi.ccCurrentHp) vsManaged.field_get_value(ctx.character, vsApi.ccCurrentHp, &hp);
        (void)vsReadEggFloat(ctx.stats, vsApi.statMaxHp, &maxHp, NULL);
        if (vsApi.ccLevel) vsManaged.field_get_value(ctx.character, vsApi.ccLevel, &level);
        if (vsApi.ccXp) vsManaged.field_get_value(ctx.character, vsApi.ccXp, &xp);
        if (vsApi.gmSurvivedSeconds) vsManaged.field_get_value(ctx.gameManager, vsApi.gmSurvivedSeconds, &stageTime);
        if (ctx.activeConfig && vsApi.podRunCoins) vsManaged.field_get_value(ctx.activeConfig, vsApi.podRunCoins, &runCoins);
        if (ctx.activeConfig && vsApi.podRunKillCount) vsManaged.field_get_value(ctx.activeConfig, vsApi.podRunKillCount, &kills);
        if (vsApi.ccMaxWeaponCount) vsManaged.field_get_value(ctx.character, vsApi.ccMaxWeaponCount, &maxW);
        if (vsApi.ccMaxAccessoryCount) vsManaged.field_get_value(ctx.character, vsApi.ccMaxAccessoryCount, &maxP);

        float rev = 0, rer = 0, skp = 0, ban = 0;
        float might = 1, area = 1, pspd = 1, dur = 1, amt = 0, cd = 1, arm = 0, rec = 0;
        float mspd = 1, mag = 1, luck = 1, grw = 1, grd = 1, crs = 1, chm = 0, dfg = 0;
        (void)vsReadEggFloat(ctx.stats, vsApi.statRevivals, &rev, NULL);
        (void)vsReadEggFloat(ctx.stats, vsApi.statReRolls, &rer, NULL);
        (void)vsReadEggFloat(ctx.stats, vsApi.statSkips, &skp, NULL);
        (void)vsReadEggFloat(ctx.stats, vsApi.statBanish, &ban, NULL);
        (void)vsReadEggFloat(ctx.stats, vsApi.statPower, &might, NULL);
        (void)vsReadEggFloat(ctx.stats, vsApi.statArea, &area, NULL);
        (void)vsReadEggFloat(ctx.stats, vsApi.statSpeed, &pspd, NULL);
        (void)vsReadEggFloat(ctx.stats, vsApi.statDuration, &dur, NULL);
        (void)vsReadEggFloat(ctx.stats, vsApi.statAmount, &amt, NULL);
        (void)vsReadEggFloat(ctx.stats, vsApi.statCooldown, &cd, NULL);
        (void)vsReadEggFloat(ctx.stats, vsApi.statArmor, &arm, NULL);
        (void)vsReadEggFloat(ctx.stats, vsApi.statRegen, &rec, NULL);
        (void)vsReadEggFloat(ctx.stats, vsApi.statMoveSpeed, &mspd, NULL);
        (void)vsReadEggFloat(ctx.stats, vsApi.statMagnet, &mag, NULL);
        (void)vsReadEggFloat(ctx.stats, vsApi.statLuck, &luck, NULL);
        (void)vsReadEggFloat(ctx.stats, vsApi.statGrowth, &grw, NULL);
        (void)vsReadEggFloat(ctx.stats, vsApi.statGreed, &grd, NULL);
        (void)vsReadEggFloat(ctx.stats, vsApi.statCurse, &crs, NULL);
        (void)vsReadEggFloat(ctx.stats, vsApi.statCharm, &chm, NULL);
        (void)vsReadEggFloat(ctx.stats, vsApi.statDefang, &dfg, NULL);

        char eqBuf[2048];
        int eqPos = 0, eqCount = 0;
        eqBuf[eqPos++] = '[';
        Object *wm = NULL, *am = NULL;
        if (vsObjectField(ctx.character, vsApi.ccWeaponsManager, vsApi.weaponsManager, &wm) && wm) {
            int next = vsAppendEquipmentList(wm, "weapon", eqBuf, sizeof(eqBuf) - 2, eqPos, &eqCount);
            if (next > 0) eqPos = next;
        }
        if (vsObjectField(ctx.character, vsApi.ccAccessoriesManager, vsApi.accessoriesManager, &am) && am) {
            int next = vsAppendEquipmentList(am, "passive", eqBuf, sizeof(eqBuf) - 2, eqPos, &eqCount);
            if (next > 0) eqPos = next;
        }
        eqBuf[eqPos++] = ']';
        eqBuf[eqPos] = 0;

        snprintf(runJSON, sizeof(runJSON),
            "{\"owner\":\"%s\",\"health\":%.2f,\"maxHealth\":%.2f,\"level\":%d,\"xp\":%.2f,"
            "\"stageTime\":%d,\"runCoins\":%.0f,\"kills\":%d,\"revivals\":%d,\"rerolls\":%d,"
            "\"skips\":%d,\"banishes\":%d,\"maxWeaponSlots\":%d,\"maxPassiveSlots\":%d,"
            "\"might\":%.4f,\"area\":%.4f,\"projectileSpeed\":%.4f,\"duration\":%.4f,"
            "\"amount\":%d,\"cooldown\":%.4f,\"armor\":%.2f,\"recovery\":%.2f,"
            "\"moveSpeed\":%.4f,\"magnet\":%.4f,\"luck\":%.4f,\"growth\":%.4f,"
            "\"greed\":%.4f,\"curse\":%.4f,\"charm\":%d,\"defang\":%.4f,"
            "\"forcedLevelUpItem\":%s%s%s,\"equipment\":%s}",
            ctx.runOwner, hp, maxHp, level, xp, (int)stageTime, runCoins, kills,
            (int)rev, (int)rer, (int)skp, (int)ban, maxW, maxP,
            might, area, pspd, dur, (int)amt, cd, arm, rec,
            mspd, mag, luck, grw, grd, crs, (int)chm, dfg,
            vsEffects.forcedLevelUpItem[0] ? "\"" : "",
            vsEffects.forcedLevelUpItem[0] ? vsEffects.forcedLevelUpItem : "null",
            vsEffects.forcedLevelUpItem[0] ? "\"" : "",
            eqBuf);
    }

    char profileJSON[512] = "null";
    if (ctx.profileOwner[0] && ctx.activeConfig) {
        float coins = 0, stars = 0;
        if (vsApi.podCoins) vsManaged.field_get_value(ctx.activeConfig, vsApi.podCoins, &coins);
        if (ctx.mainConfig && vsApi.podAdventureStars) {
            vsManaged.field_get_value(ctx.mainConfig, vsApi.podAdventureStars, &stars);
        }
        snprintf(profileJSON, sizeof(profileJSON),
            "{\"owner\":\"%s\",\"isAdventure\":%s,\"coins\":%.0f,\"adventureStars\":%.0f}",
            ctx.profileOwner, ctx.isAdventure ? "true" : "false", coins, stars);
    }

    char togglesJSON[1024];
    int tp = 0;
    togglesJSON[tp++] = '{';
    for (int i = 0; i < VS_TOGGLE_COUNT; ++i) {
        tp += snprintf(togglesJSON + tp, sizeof(togglesJSON) - (size_t)tp,
                       "%s\"%s\":%s", i ? "," : "", kVSToggleNames[i],
                       vsEffects.toggles[i] ? "true" : "false");
    }
    togglesJSON[tp++] = '}';
    togglesJSON[tp] = 0;

    char multsJSON[512];
    int mp = 0;
    multsJSON[mp++] = '{';
    for (int i = 0; i < VS_MUL_COUNT; ++i) {
        mp += snprintf(multsJSON + mp, sizeof(multsJSON) - (size_t)mp,
                       "%s\"%s\":%d", i ? "," : "", kVSMultiplierNames[i],
                       vsEffects.multipliers[i]);
    }
    multsJSON[mp++] = '}';
    multsJSON[mp] = 0;

    int length = snprintf(reply, capacity,
        "{\"command\":\"status\",\"runtimeReady\":%s,\"isOnline\":%s,\"isPaused\":%s,"
        "\"speedAvailable\":%s,\"speed\":%s,\"profile\":%s,\"run\":%s,"
        "\"toggles\":%s,\"multipliers\":%s}",
        ready ? "true" : "false",
        ctx.isOnline ? "true" : "false",
        ctx.isPaused ? "true" : "false",
        speedAvail ? "true" : "false",
        speedBuf, profileJSON, runJSON, togglesJSON, multsJSON);
    if (length <= 0 || (size_t)length >= capacity) return -1;
    return length;
}

static bool vsSplitColon(const char *src, char *parts[], int maxParts, int *countOut, char *scratch, size_t cap) {
    size_t len = strlen(src);
    if (len >= cap) return false;
    memcpy(scratch, src, len + 1);
    int n = 0;
    char *p = scratch;
    while (n < maxParts) {
        parts[n++] = p;
        char *c = strchr(p, ':');
        if (!c) break;
        *c = 0;
        p = c + 1;
    }
    *countOut = n;
    return true;
}

static Object *vsFindEquipmentByInstance(const VSLiveContext *ctx, const char *instance,
                                         bool *isWeaponOut, int32_t *typeOut, int32_t *maxLvOut) {
    if (!ctx || !ctx->inRun || !ctx->character || !instance) return NULL;
    bool isW = strncmp(instance, "weapon:", 7) == 0;
    bool isP = strncmp(instance, "passive:", 8) == 0;
    if (!isW && !isP) return NULL;
    const char *rest = instance + (isW ? 7 : 8);
    char *colon = strchr(rest, ':');
    if (!colon) return NULL;
    char *end = NULL;
    long idx = strtol(rest, &end, 10);
    if (end != colon || idx < 0) return NULL;
    const char *expectedType = colon + 1;
    Object *mgr = NULL;
    if (isW) (void)vsObjectField(ctx->character, vsApi.ccWeaponsManager, vsApi.weaponsManager, &mgr);
    else (void)vsObjectField(ctx->character, vsApi.ccAccessoriesManager, vsApi.accessoriesManager, &mgr);
    if (!mgr || !vsApi.eqActiveList) return NULL;
    Object *list = NULL;
    if (!vsObjectField(mgr, vsApi.eqActiveList, NULL, &list) || !list) return NULL;
    Class *listCls = vsManaged.object_get_class(list);
    Field *itemsF = vsField(listCls, "_items"), *sizeF = vsField(listCls, "_size");
    if (!itemsF || !sizeF) return NULL;
    int32_t sz = 0;
    vsManaged.field_get_value(list, sizeF, &sz);
    Object *arr = NULL;
    vsManaged.field_get_value(list, itemsF, &arr);
    if (!arr || idx >= sz || (uint32_t)idx >= vsManaged.array_length(arr)) return NULL;
    Object *eq = ((Object **)((uint8_t *)arr + 32))[idx];
    if (!eq || !vsIsObject(eq, vsApi.equipment)) return NULL;
    int32_t eqType = 0, maxLv = 8;
    if (vsApi.eqType) vsManaged.field_get_value(eq, vsApi.eqType, &eqType);
    if (vsApi.eqLevelsNumber) vsManaged.field_get_value(eq, vsApi.eqLevelsNumber, &maxLv);
    char actualType[64] = {0};
    if (!vsEnumNameFromInt(vsApi.weaponTypeEnum, eqType, actualType, sizeof(actualType))) {
        snprintf(actualType, sizeof(actualType), "%d", eqType);
    }
    if (strcmp(actualType, expectedType) != 0) return NULL;
    if (isWeaponOut) *isWeaponOut = isW;
    if (typeOut) *typeOut = eqType;
    if (maxLvOut) *maxLvOut = maxLv > 0 ? maxLv : 8;
    return eq;
}

static bool vsSetPowerUpListRank(Object *activeConfig, int32_t puEnum, int32_t targetRank) {
    if (!activeConfig || !vsApi.podBoughtPowerups || targetRank < 0 || targetRank > 20) return false;
    Object *list = NULL;
    if (!vsObjectField(activeConfig, vsApi.podBoughtPowerups, NULL, &list) || !list) return false;
    Class *listCls = vsManaged.object_get_class(list);
    const Method *removeM = vsFindMethod(listCls, "Remove", 1, false);
    const Method *addM = vsFindMethod(listCls, "Add", 1, false);
    if (!removeM || !addM) return false;
    for (int guard = 0; guard < 32; ++guard) {
        Object *removedBox = NULL;
        if (!vsCallChecked(removeM, list, (void *[]){&puEnum}, &removedBox) || !removedBox) break;
        void *raw = vsManaged.object_unbox(removedBox);
        if (!raw || !*(uint8_t *)raw) break;
    }
    for (int32_t i = 0; i < targetRank; ++i) {
        if (!vsCallChecked(addM, list, (void *[]){&puEnum}, NULL)) return false;
    }
    return true;
}

typedef struct { float x, y; } VSVector2;
typedef struct { float x, y, z; } VSVector3;

static bool vsReadPlayerPosition(Object *character, VSVector2 *outPos) {
    if (!character || !outPos) return false;
    Field *tfField = vsField(vsApi.characterController, "_cachedTransform");
    Object *tf = NULL;
    if (!tfField || !vsObjectField(character, tfField, NULL, &tf) || !tf) return false;
    Class *tfCls = vsManaged.object_get_class(tf);
    const Method *getPos = vsFindMethod(tfCls, "get_position", 0, false);
    Object *boxed = NULL;
    if (!getPos || !vsCallChecked(getPos, tf, NULL, &boxed) || !boxed) return false;
    void *raw = vsManaged.object_unbox(boxed);
    if (!raw) return false;
    VSVector3 v3;
    memcpy(&v3, raw, sizeof(v3));
    if (!isfinite(v3.x) || !isfinite(v3.y)) return false;
    outPos->x = v3.x;
    outPos->y = v3.y;
    return true;
}

static bool vsForEachDictIntKey(Object *dict, void (*callback)(int32_t key, void *ctx), void *userCtx) {
    if (!dict || !callback) return false;
    Class *dictCls = vsManaged.object_get_class(dict);
    Field *entriesF = vsField(dictCls, "_entries");
    Field *countF = vsField(dictCls, "_count");
    if (!entriesF || !countF) return false;
    int32_t count = 0;
    vsManaged.field_get_value(dict, countF, &count);
    Object *entries = NULL;
    vsManaged.field_get_value(dict, entriesF, &entries);
    if (!entries || count <= 0) return true;
    /* Use Dictionary.Keys -> IEnumerable iteration via get_Keys / GetEnumerator safely */
    const Method *getKeys = vsFindMethod(dictCls, "get_Keys", 0, false);
    Object *keys = NULL;
    if (!getKeys || !vsCallChecked(getKeys, dict, NULL, &keys) || !keys) return false;
    Class *keysCls = vsManaged.object_get_class(keys);
    const Method *getEnum = vsFindMethod(keysCls, "GetEnumerator", 0, false);
    Object *enumerator = NULL;
    if (!getEnum || !vsCallChecked(getEnum, keys, NULL, &enumerator) || !enumerator) return false;
    Class *enumCls = vsManaged.object_get_class(enumerator);
    const Method *moveNext = vsFindMethod(enumCls, "MoveNext", 0, false);
    const Method *getCurrent = vsFindMethod(enumCls, "get_Current", 0, false);
    if (!moveNext || !getCurrent) return false;
    for (int guard = 0; guard < 2048; ++guard) {
        Object *hasMore = NULL;
        if (!vsCallChecked(moveNext, enumerator, NULL, &hasMore) || !hasMore) break;
        void *mRaw = vsManaged.object_unbox(hasMore);
        if (!mRaw || !*(uint8_t *)mRaw) break;
        Object *cur = NULL;
        if (!vsCallChecked(getCurrent, enumerator, NULL, &cur) || !cur) continue;
        void *kRaw = vsManaged.object_unbox(cur);
        if (!kRaw) continue;
        int32_t keyVal = 0;
        memcpy(&keyVal, kRaw, sizeof(keyVal));
        callback(keyVal, userCtx);
    }
    return true;
}

typedef struct {
    const VSLiveContext *ctx;
    const char *op;
    int applied;
} VSBulkCtx;

static void vsBulkCallback(int32_t key, void *raw) {
    VSBulkCtx *b = (VSBulkCtx *)raw;
    const VSLiveContext *ctx = b->ctx;
    if (!strcmp(b->op, "maxAllPowerUps")) {
        int32_t maxRank = 5;
        const Method *getMax = vsFindMethod(vsApi.playerOptions, "GetPowerUpMaxRank", 1, false);
        if (getMax) {
            Object *box = NULL;
            if (vsCallChecked(getMax, ctx->playerOptions, (void *[]){&key}, &box) && box) {
                void *r = vsManaged.object_unbox(box);
                if (r) memcpy(&maxRank, r, sizeof(maxRank));
            }
        }
        if (maxRank < 1) maxRank = 1;
        if (maxRank > 10) maxRank = 10;
        if (vsSetPowerUpListRank(ctx->activeConfig, key, maxRank)) b->applied++;
    } else if (!strcmp(b->op, "unlockAllCharacters")) {
        if (vsApi.poUnlockChar && vsCallChecked(vsApi.poUnlockChar, ctx->playerOptions, (void *[]){&key}, NULL)) {
            if (vsApi.poBuyChar) (void)vsCallChecked(vsApi.poBuyChar, ctx->playerOptions, (void *[]){&key, ctx->activeConfig}, NULL);
            b->applied++;
        }
    } else if (!strcmp(b->op, "unlockAllStages")) {
        if (vsApi.poUnlockStage && vsCallChecked(vsApi.poUnlockStage, ctx->playerOptions, (void *[]){&key}, NULL)) {
            if (vsApi.poUnlockHyper) (void)vsCallChecked(vsApi.poUnlockHyper, ctx->playerOptions, (void *[]){&key}, NULL);
            b->applied++;
        }
    } else if (!strcmp(b->op, "unlockAllArcanas")) {
        if (vsApi.poUnlockArcana && vsCallChecked(vsApi.poUnlockArcana, ctx->playerOptions, (void *[]){&key}, NULL)) {
            b->applied++;
        }
    } else if (!strcmp(b->op, "unlockAllCollection")) {
        if (vsApi.poUnlockWeapon && vsCallChecked(vsApi.poUnlockWeapon, ctx->playerOptions, (void *[]){&key}, NULL)) {
            b->applied++;
        }
    } else if (!strcmp(b->op, "unlockAllSecrets")) {
        if (vsApi.poUnlockSecret && vsCallChecked(vsApi.poUnlockSecret, ctx->playerOptions, (void *[]){&key}, NULL)) {
            b->applied++;
        }
    }
}

static int vsExecuteMutationPacket(const char *packet, char *receiptBuf, size_t receiptCap, bool *startedOut) {
    *startedOut = false;
    char scratch[512];
    char *parts[8];
    int n = 0;
    if (!vsSplitColon(packet, parts, 8, &n, scratch, sizeof(scratch)) || n < 1) return -10;

    VSLiveContext ctx;
    bool ready = vsObserveLiveContext(&ctx);
    if (!ready) return -20;
    if (ctx.isOnline) return -20;

    const char *cmd = parts[0];
    bool confirmed = false;

    if (!strcmp(cmd, "clear_effects") && n == 1) {
        *startedOut = true;
        vsClearAllEffects();
        confirmed = true;
    } else if (!strcmp(cmd, "speed") && n == 2) {
        int32_t pts = 0;
        if (!vsParseSpeedPacket((const unsigned char *)packet, strlen(packet), &pts)) return -10;
        int32_t actual = 0;
        bool hasActual = false;
        VSSpeedOutcome rc = vsExecuteSpeed(pts, &actual, &hasActual);
        if (rc == VS_SPEED_NOT_STARTED) return -20;
        *startedOut = true;
        confirmed = (rc == VS_SPEED_CONFIRMED && hasActual && actual == pts);
    } else if (!strcmp(cmd, "toggle") && n == 3) {
        int idx = vsFindToggle(parts[1]);
        if (idx < 0 || (strcmp(parts[2], "0") && strcmp(parts[2], "1"))) return -10;
        bool enable = parts[2][0] == '1';
        if (enable && !vsInstallHooksForToggle((VSToggleKind)idx)) return -20;
        *startedOut = true;
        vsEffects.toggles[idx] = enable;
        vsApplyDirectFieldToggles(&ctx);
        confirmed = (vsEffects.toggles[idx] == enable);
    } else if (!strcmp(cmd, "multiplier") && n == 3) {
        int idx = vsFindMultiplier(parts[1]);
        char *end = NULL;
        long pts = strtol(parts[2], &end, 10);
        if (idx < 0 || !end || *end || !vsValidMultiplierPoints((VSMultiplierKind)idx, (int32_t)pts)) return -10;
        if (pts != 100 && !vsInstallHooksForMultiplier((VSMultiplierKind)idx)) return -20;
        *startedOut = true;
        vsEffects.multipliers[idx] = (int32_t)pts;
        confirmed = (vsEffects.multipliers[idx] == (int32_t)pts);
    } else if (!strcmp(cmd, "profile_value") && n == 4) {
        if (!ctx.profileOwner[0] || strcmp(ctx.profileOwner, parts[1]) || !ctx.activeConfig) return -20;
        char *end = NULL;
        double val = strtod(parts[3], &end);
        if (!end || *end || !isfinite(val) || val < 0) return -10;
        float fv = (float)val;
        *startedOut = true;
        if (!strcmp(parts[2], "coins") && vsApi.podCoins) {
            vsManaged.field_set_value(ctx.activeConfig, vsApi.podCoins, &fv);
            vsSaveProfileNow(ctx.playerOptions);
            confirmed = true;
        } else if (!strcmp(parts[2], "adventureStars") && ctx.mainConfig && vsApi.podAdventureStars) {
            vsManaged.field_set_value(ctx.mainConfig, vsApi.podAdventureStars, &fv);
            vsSaveProfileNow(ctx.playerOptions);
            confirmed = true;
        } else {
            return -10;
        }
    } else if (!strcmp(cmd, "run_value") && n == 4) {
        if (!ctx.inRun || strcmp(ctx.runOwner, parts[1]) || !ctx.character || !ctx.stats) return -20;
        char *end = NULL;
        double val = strtod(parts[3], &end);
        if (!end || *end || !isfinite(val)) return -10;
        float fv = (float)val;
        int32_t iv = (int32_t)llround(val);
        *startedOut = true;
        const char *field = parts[2];
        if (!strcmp(field, "health") && vsApi.ccCurrentHp) {
            vsManaged.field_set_value(ctx.character, vsApi.ccCurrentHp, &fv); confirmed = true;
        } else if (!strcmp(field, "maxHealth")) {
            confirmed = vsWriteEggFloatVal(ctx.stats, vsApi.statMaxHp, fv);
        } else if (!strcmp(field, "level") && vsApi.ccLevel) {
            vsManaged.field_set_value(ctx.character, vsApi.ccLevel, &iv); confirmed = true;
        } else if (!strcmp(field, "xp") && vsApi.ccXp) {
            vsManaged.field_set_value(ctx.character, vsApi.ccXp, &fv); confirmed = true;
        } else if (!strcmp(field, "stageTime") && ctx.gameManager && vsApi.gmSurvivedSeconds) {
            vsManaged.field_set_value(ctx.gameManager, vsApi.gmSurvivedSeconds, &fv); confirmed = true;
        } else if (!strcmp(field, "runCoins") && ctx.activeConfig && vsApi.podRunCoins) {
            vsManaged.field_set_value(ctx.activeConfig, vsApi.podRunCoins, &fv); confirmed = true;
        } else if (!strcmp(field, "revivals")) {
            confirmed = vsWriteEggFloatVal(ctx.stats, vsApi.statRevivals, fv);
        } else if (!strcmp(field, "rerolls")) {
            confirmed = vsWriteEggFloatVal(ctx.stats, vsApi.statReRolls, fv);
        } else if (!strcmp(field, "skips")) {
            confirmed = vsWriteEggFloatVal(ctx.stats, vsApi.statSkips, fv);
        } else if (!strcmp(field, "banishes")) {
            confirmed = vsWriteEggFloatVal(ctx.stats, vsApi.statBanish, fv);
        } else if (!strcmp(field, "maxWeaponSlots") && vsApi.ccMaxWeaponCount) {
            vsManaged.field_set_value(ctx.character, vsApi.ccMaxWeaponCount, &iv); confirmed = true;
        } else if (!strcmp(field, "maxPassiveSlots") && vsApi.ccMaxAccessoryCount) {
            vsManaged.field_set_value(ctx.character, vsApi.ccMaxAccessoryCount, &iv); confirmed = true;
        } else {
            return -10;
        }
    } else if (!strcmp(cmd, "player_stat") && n == 4) {
        if (!ctx.inRun || strcmp(ctx.runOwner, parts[1]) || !ctx.stats) return -20;
        char *end = NULL;
        double val = strtod(parts[3], &end);
        if (!end || *end || !isfinite(val)) return -10;
        float fv = (float)val;
        Field *target = NULL;
        const char *st = parts[2];
        if (!strcmp(st, "might")) target = vsApi.statPower;
        else if (!strcmp(st, "area")) target = vsApi.statArea;
        else if (!strcmp(st, "projectileSpeed")) target = vsApi.statSpeed;
        else if (!strcmp(st, "duration")) target = vsApi.statDuration;
        else if (!strcmp(st, "amount")) target = vsApi.statAmount;
        else if (!strcmp(st, "cooldown")) target = vsApi.statCooldown;
        else if (!strcmp(st, "armor")) target = vsApi.statArmor;
        else if (!strcmp(st, "recovery")) target = vsApi.statRegen;
        else if (!strcmp(st, "moveSpeed")) target = vsApi.statMoveSpeed;
        else if (!strcmp(st, "magnet")) target = vsApi.statMagnet;
        else if (!strcmp(st, "luck")) target = vsApi.statLuck;
        else if (!strcmp(st, "growth")) target = vsApi.statGrowth;
        else if (!strcmp(st, "greed")) target = vsApi.statGreed;
        else if (!strcmp(st, "curse")) target = vsApi.statCurse;
        else if (!strcmp(st, "charm")) target = vsApi.statCharm;
        else if (!strcmp(st, "defang")) target = vsApi.statDefang;
        else return -10;
        *startedOut = true;
        confirmed = vsWriteEggFloatVal(ctx.stats, target, fv);
        if (confirmed && !strcmp(st, "magnet") && vsApi.ccUpdateMagnet) {
            (void)vsCallChecked(vsApi.ccUpdateMagnet, ctx.character, NULL, NULL);
        }
    } else if (!strcmp(cmd, "run_action") && n == 3) {
        if (!ctx.inRun || strcmp(ctx.runOwner, parts[1]) || !ctx.gameManager || !ctx.character) return -20;
        *startedOut = true;
        const char *act = parts[2];
        if (!strcmp(act, "triggerLevelUp") && vsApi.ccLevelUp) {
            confirmed = vsCallChecked(vsApi.ccLevelUp, ctx.character, NULL, NULL);
        } else if (!strcmp(act, "triggerVacuum") && vsApi.gmTurnOnVacuum) {
            confirmed = vsCallChecked(vsApi.gmTurnOnVacuum, ctx.gameManager, (void *[]){ctx.character}, NULL);
        } else if (!strcmp(act, "clearEnemies") && vsApi.gmRosaryDamage) {
            uint8_t showVfx = 1, setDark = 0;
            float vol = 1.0f;
            int32_t dmgType = 0;
            confirmed = vsCallChecked(vsApi.gmRosaryDamage, ctx.gameManager,
                                      (void *[]){&showVfx, &vol, &dmgType, &setDark}, NULL);
        } else if (!strcmp(act, "triggerGoldFever") && vsApi.gmTriggerGoldFever) {
            float duration = 10000.0f;
            confirmed = vsCallChecked(vsApi.gmTriggerGoldFever, ctx.gameManager, (void *[]){&duration}, NULL);
        } else if (!strcmp(act, "triggerGoldFinger") && vsApi.gmGoldFingerManager && vsApi.goldFingerActivate) {
            Object *gfm = NULL;
            if (vsObjectField(ctx.gameManager, vsApi.gmGoldFingerManager, vsApi.goldFingerManager, &gfm) && gfm) {
                confirmed = vsCallChecked(vsApi.goldFingerActivate, gfm, (void *[]){ctx.character}, NULL);
            }
        } else if (!strcmp(act, "openMerchant") && vsApi.gmQueueEnterShop) {
            int32_t invType = 0;
            Object *custom = NULL;
            confirmed = vsCallChecked(vsApi.gmQueueEnterShop, ctx.gameManager,
                                      (void *[]){ctx.character, &invType, custom}, NULL);
        } else if (!strcmp(act, "openArcanaSelection") && vsApi.gmQueueOpenArcana) {
            int32_t uiType = 0;
            confirmed = vsCallChecked(vsApi.gmQueueOpenArcana, ctx.gameManager,
                                      (void *[]){&uiType, ctx.character}, NULL);
        } else if (!strcmp(act, "openSurvarotSelection") && vsApi.gmQueueOpenSurvarots) {
            int32_t cards = 4;
            confirmed = vsCallChecked(vsApi.gmQueueOpenSurvarots, ctx.gameManager,
                                      (void *[]){&cards, ctx.character}, NULL);
        } else {
            return -10;
        }
    } else if (!strcmp(cmd, "force_level_up") && n == 3) {
        if (!ctx.inRun || strcmp(ctx.runOwner, parts[1])) return -20;
        if (strcmp(parts[2], "CLEAR") && !vsInstallForceLevelUpHook()) return -20;
        *startedOut = true;
        if (!strcmp(parts[2], "CLEAR") || !strcmp(vsEffects.forcedLevelUpItem, parts[2])) {
            vsEffects.forcedLevelUpItem[0] = 0;
            vsEffects.forcedLevelUpOwner[0] = 0;
        } else {
            snprintf(vsEffects.forcedLevelUpItem, sizeof(vsEffects.forcedLevelUpItem), "%s", parts[2]);
            snprintf(vsEffects.forcedLevelUpOwner, sizeof(vsEffects.forcedLevelUpOwner), "%s", ctx.runOwner);
        }
        confirmed = true;
    } else if (!strcmp(cmd, "grant_arcana") && n == 3) {
        if (!ctx.inRun || strcmp(ctx.runOwner, parts[1]) || !ctx.gameManager) return -20;
        int32_t arcanaVal = (int32_t)strtol(parts[2], NULL, 10);
        Object *am = NULL;
        if (!vsObjectField(ctx.gameManager, vsApi.gmArcanaManager, vsApi.arcanaManager, &am) || !am || !vsApi.arcanaTrigger)
            return -20;
        *startedOut = true;
        confirmed = vsCallChecked(vsApi.arcanaTrigger, am, (void *[]){&arcanaVal}, NULL);
    } else if (!strcmp(cmd, "acquire_equipment") && n == 4) {
        if (!ctx.inRun || strcmp(ctx.runOwner, parts[1]) || !ctx.gameManager || !ctx.character) return -20;
        int32_t wt = 0;
        if (!vsResolveEnumInt(vsApi.weaponTypeEnum, parts[2], &wt)) return -10;
        long targetLv = strtol(parts[3], NULL, 10);
        if (targetLv < 1 || targetLv > 8) return -10;
        uint8_t removeFromStore = 0;
        Object *wf = NULL, *af = NULL;
        bool hasW = vsObjectField(ctx.gameManager, vsApi.gmWeaponsFacade, vsApi.weaponsFacade, &wf) && wf && vsApi.weaponsAdd;
        bool hasA = vsObjectField(ctx.gameManager, vsApi.gmAccessoriesFacade, vsApi.accessoriesFacade, &af) && af && vsApi.accessoriesAdd;
        if (!hasW && !hasA) return -20;
        *startedOut = true;
        confirmed = hasW && vsCallChecked(vsApi.weaponsAdd, wf, (void *[]){&wt, ctx.character, &removeFromStore}, NULL);
        if (!confirmed && hasA) {
            confirmed = vsCallChecked(vsApi.accessoriesAdd, af, (void *[]){&wt, ctx.character, &removeFromStore}, NULL);
        }
        if (confirmed && targetLv > 1 && vsApi.eqLevel) {
            Object *mgrs[2] = {NULL, NULL};
            (void)vsObjectField(ctx.character, vsApi.ccWeaponsManager, vsApi.weaponsManager, &mgrs[0]);
            (void)vsObjectField(ctx.character, vsApi.ccAccessoriesManager, vsApi.accessoriesManager, &mgrs[1]);
            for (int m = 0; m < 2; ++m) {
                Object *list = NULL;
                if (!mgrs[m] || !vsApi.eqActiveList || !vsObjectField(mgrs[m], vsApi.eqActiveList, NULL, &list) || !list) continue;
                Class *listCls = vsManaged.object_get_class(list);
                Field *itemsF = vsField(listCls, "_items"), *sizeF = vsField(listCls, "_size");
                if (!itemsF || !sizeF) continue;
                int32_t sz = 0;
                vsManaged.field_get_value(list, sizeF, &sz);
                Object *arr = NULL;
                vsManaged.field_get_value(list, itemsF, &arr);
                if (sz <= 0 || !arr) continue;
                uint32_t arrLen = vsManaged.array_length(arr);
                if ((uint32_t)sz > arrLen) sz = (int32_t)arrLen;
                Object **elems = (Object **)((uint8_t *)arr + 32);
                for (int32_t i = sz - 1; i >= 0; --i) {
                    Object *eq = elems[i];
                    if (!eq || !vsIsObject(eq, vsApi.equipment)) continue;
                    int32_t eqType = 0, curLv = 1;
                    if (vsApi.eqType) vsManaged.field_get_value(eq, vsApi.eqType, &eqType);
                    if (eqType != wt) continue;
                    vsManaged.field_get_value(eq, vsApi.eqLevel, &curLv);
                    if (curLv < (int32_t)targetLv) {
                        int32_t lv = (int32_t)targetLv;
                        vsManaged.field_set_value(eq, vsApi.eqLevel, &lv);
                    }
                    break;
                }
            }
        }
    } else if (!strcmp(cmd, "set_equipment_level") && n == 6) {
        /* Format: set_equipment_level:<runOwner>:<kind>:<idx>:<type>:<level> */
        if (!ctx.inRun || strcmp(ctx.runOwner, parts[1])) return -20;
        char inst[96];
        snprintf(inst, sizeof(inst), "%s:%s:%s", parts[2], parts[3], parts[4]);
        int32_t maxLv = 8;
        Object *eq = vsFindEquipmentByInstance(&ctx, inst, NULL, NULL, &maxLv);
        if (!eq || !vsApi.eqLevel) return -20;
        long targetLv = strtol(parts[5], NULL, 10);
        if (targetLv < 1 || targetLv > 99) return -10;
        *startedOut = true;
        int32_t lv = (int32_t)targetLv;
        vsManaged.field_set_value(eq, vsApi.eqLevel, &lv);
        confirmed = true;
    } else if (!strcmp(cmd, "max_equipment_level") && n == 5) {
        /* Format: max_equipment_level:<runOwner>:<kind>:<idx>:<type> */
        if (!ctx.inRun || strcmp(ctx.runOwner, parts[1])) return -20;
        char inst[96];
        snprintf(inst, sizeof(inst), "%s:%s:%s", parts[2], parts[3], parts[4]);
        int32_t maxLv = 8;
        Object *eq = vsFindEquipmentByInstance(&ctx, inst, NULL, NULL, &maxLv);
        if (!eq || !vsApi.eqLevel) return -20;
        *startedOut = true;
        vsManaged.field_set_value(eq, vsApi.eqLevel, &maxLv);
        confirmed = true;
    } else if (!strcmp(cmd, "remove_equipment") && n == 5) {
        /* Format: remove_equipment:<runOwner>:<kind>:<idx>:<type> */
        if (!ctx.inRun || strcmp(ctx.runOwner, parts[1]) || !ctx.gameManager || !ctx.character) return -20;
        char inst[96];
        snprintf(inst, sizeof(inst), "%s:%s:%s", parts[2], parts[3], parts[4]);
        bool isW = false;
        int32_t eqType = 0;
        Object *eq = vsFindEquipmentByInstance(&ctx, inst, &isW, &eqType, NULL);
        if (!eq) return -20;
        uint8_t notify = 1;
        *startedOut = true;
        if (isW) {
            Object *wf = NULL;
            if (vsObjectField(ctx.gameManager, vsApi.gmWeaponsFacade, vsApi.weaponsFacade, &wf) && wf && vsApi.weaponsRemove) {
                confirmed = vsCallChecked(vsApi.weaponsRemove, wf, (void *[]){&eqType, ctx.character, &notify}, NULL);
            }
        } else {
            Object *af = NULL;
            if (vsObjectField(ctx.gameManager, vsApi.gmAccessoriesFacade, vsApi.accessoriesFacade, &af) && af && vsApi.accessoriesRemove) {
                confirmed = vsCallChecked(vsApi.accessoriesRemove, af, (void *[]){&eqType, ctx.character, &notify}, NULL);
            }
        }
    } else if (!strcmp(cmd, "spawn_treasure") && n == 3) {
        if (!ctx.inRun || strcmp(ctx.runOwner, parts[1]) || !ctx.gameManager || !ctx.character) return -20;
        if (strcmp(parts[2], "normal") && strcmp(parts[2], "evolution") && strcmp(parts[2], "arcana")) return -10;
        VSVector2 pos = {0, 0};
        if (!vsReadPlayerPosition(ctx.character, &pos)) return -20;
        pos.x += 1.5f;
        const Method *makeTreasure = vsFindMethod(vsApi.gameManager, "MakeTreasure", 3, false);
        Class *tdCls = vsManaged.class_from_name(vsApi.gameImage, "VampireSurvivors.Data", "TreasureData");
        if (!makeTreasure || !tdCls) return -20;
        Object *td = vsManaged.object_new(tdCls);
        if (!td) return -20;
        uint8_t isEvo = !strcmp(parts[2], "evolution") ? 1 : 0;
        uint8_t isArc = !strcmp(parts[2], "arcana") ? 1 : 0;
        Field *fEvo = vsField(tdCls, "canEvolve"), *fArc = vsField(tdCls, "isArcana"), *fLv = vsField(tdCls, "level");
        int32_t lv = vsEffects.toggles[VS_TOGGLE_BEST_TREASURE] ? 3 : 1;
        if (fLv) vsManaged.field_set_value(td, fLv, &lv);
        if (fEvo) vsManaged.field_set_value(td, fEvo, &isEvo);
        if (fArc) vsManaged.field_set_value(td, fArc, &isArc);
        uint8_t isRemote = 0;
        *startedOut = true;
        confirmed = vsCallChecked(makeTreasure, ctx.gameManager, (void *[]){&pos, td, &isRemote}, NULL);
    } else if (!strcmp(cmd, "spawn_pickup") && n == 3) {
        if (!ctx.inRun || strcmp(ctx.runOwner, parts[1]) || !ctx.gameManager || !ctx.character) return -20;
        int32_t itemVal = 0;
        if (!vsResolveEnumInt(vsApi.itemTypeEnum, parts[2], &itemVal)) return -10;
        VSVector2 pos = {0, 0};
        if (!vsReadPlayerPosition(ctx.character, &pos)) return -20;
        pos.x += 1.5f;
        const Method *makePickup = vsFindMethod(vsApi.gameManager, "MakePickup", 9, false);
        if (!makePickup) return -20;
        int32_t weaponType = 0, relicType = 0;
        float val = 0.0f;
        uint8_t validate = 1, isRemote = 0, onlineSync = 0, foodToCoins = 0;
        *startedOut = true;
        confirmed = vsCallChecked(makePickup, ctx.gameManager,
            (void *[]){&pos, &itemVal, &weaponType, &val, &relicType, &validate, &isRemote, &onlineSync, &foodToCoins}, NULL);
    } else if (!strcmp(cmd, "trigger_random_event") && n == 3) {
        if (!ctx.inRun || strcmp(ctx.runOwner, parts[1]) || !ctx.gameManager) return -20;
        Object *stageObj = NULL, *sem = NULL;
        if (!vsObjectField(ctx.gameManager, vsApi.gmStage, vsApi.stage, &stageObj) || !stageObj ||
            !vsObjectField(stageObj, vsApi.stageEventManagerField, vsApi.stageEventManager, &sem) || !sem) {
            return -20;
        }
        const char *ev = parts[2];
        const char *fnName = NULL;
        if (!strcmp(ev, "CANDYBOX")) fnName = "fnCandybox";
        else if (!strcmp(ev, "GOLD_FEVER")) fnName = "fnGoldFever";
        else if (!strcmp(ev, "FREE_PASSIVE")) fnName = "fnPassive";
        else if (!strcmp(ev, "CHICKEN_BONANZA")) fnName = "fnChicken";
        else if (!strcmp(ev, "ROSARY")) fnName = "fnRosary";
        else if (!strcmp(ev, "LUCK_BOOST")) fnName = "fnClover";
        else if (!strcmp(ev, "FIREBREATHING")) fnName = "fnNduja";
        else if (!strcmp(ev, "PET")) fnName = "fnPet";
        else if (!strcmp(ev, "LIGHT_SOURCES")) fnName = "fnLights";
        else if (!strcmp(ev, "PANIC_TIME")) fnName = "fnMinuteOfPanic";
        else if (!strcmp(ev, "CRAB_FEST")) fnName = "fnCrabFest";
        else if (!strcmp(ev, "ULTRA_WAVE")) fnName = "fnUltraWave";
        else if (!strcmp(ev, "SUMMON_MOLISE")) fnName = "fnSummonMolise";
        else if (!strcmp(ev, "SUMMON_NIGHT")) fnName = "fnSummonNight";
        const Method *fn = fnName ? vsFindMethod(vsApi.stageEventManager, fnName, 0, false) : NULL;
        if (!fn) return -20;
        *startedOut = true;
        confirmed = vsCallChecked(fn, sem, NULL, NULL);
    } else if ((!strcmp(cmd, "set_powerup_rank") && n == 4) || (!strcmp(cmd, "max_powerup_rank") && n == 4)) {
        if (!ctx.profileOwner[0] || strcmp(ctx.profileOwner, parts[1]) || !ctx.activeConfig || !ctx.playerOptions) return -20;
        int32_t puVal = 0;
        if (!vsResolveEnumInt(vsApi.powerUpTypeEnum, parts[2], &puVal)) return -10;
        long rank = strtol(parts[3], NULL, 10);
        if (rank < 0 || rank > 10) return -10;
        *startedOut = true;
        confirmed = vsSetPowerUpListRank(ctx.activeConfig, puVal, (int32_t)rank);
        if (confirmed) {
            if (vsApi.poReconcilePowerUps) (void)vsCallChecked(vsApi.poReconcilePowerUps, ctx.playerOptions, NULL, NULL);
            vsSaveProfileNow(ctx.playerOptions);
        }
    } else if (!strcmp(cmd, "bulk_progression") && n == 3) {
        if (!ctx.profileOwner[0] || strcmp(ctx.profileOwner, parts[1]) || !ctx.playerOptions || !ctx.activeConfig) return -20;
        const char *op = parts[2];
        const char *dictFieldName = NULL;
        if (!strcmp(op, "maxAllPowerUps")) dictFieldName = "<AllPowerUps>k__BackingField";
        else if (!strcmp(op, "unlockAllCharacters")) dictFieldName = "<AllCharacters>k__BackingField";
        else if (!strcmp(op, "unlockAllStages")) dictFieldName = "<AllStages>k__BackingField";
        else if (!strcmp(op, "unlockAllArcanas")) dictFieldName = "<AllArcanas>k__BackingField";
        else if (!strcmp(op, "unlockAllCollection")) dictFieldName = "<AllWeaponData>k__BackingField";
        else if (!strcmp(op, "unlockAllSecrets")) dictFieldName = "<AllSecrets>k__BackingField";
        else return -10;
        Object *dm = NULL;
        if (ctx.gameManager) (void)vsObjectField(ctx.gameManager, vsApi.gmDataManager, vsApi.dataManager, &dm);
        if (!dm) dm = vsResolveFromProjectContext(vsApi.dataManager);
        Field *df = dm ? vsField(vsApi.dataManager, dictFieldName) : NULL;
        Object *dict = NULL;
        if (!dm || !df || !vsObjectField(dm, df, NULL, &dict) || !dict) return -20;
        *startedOut = true;
        VSBulkCtx bctx = {&ctx, op, 0};
        bool ok = vsForEachDictIntKey(dict, vsBulkCallback, &bctx);
        if (!strcmp(op, "maxAllPowerUps") && vsApi.poReconcilePowerUps) {
            (void)vsCallChecked(vsApi.poReconcilePowerUps, ctx.playerOptions, NULL, NULL);
        }
        if (ok && bctx.applied > 0) {
            vsSaveProfileNow(ctx.playerOptions);
            confirmed = true;
        }
    } else if (!strcmp(cmd, "unlock_single") && n == 4) {
        if (!ctx.profileOwner[0] || strcmp(ctx.profileOwner, parts[1]) || !ctx.playerOptions) return -20;
        const char *cat = parts[2], *target = parts[3];
        int32_t enumVal = 0;
        *startedOut = true;
        if (!strcmp(cat, "characters") && vsResolveEnumInt(vsApi.characterTypeEnum, target, &enumVal)) {
            confirmed = vsCallChecked(vsApi.poUnlockChar, ctx.playerOptions, (void *[]){&enumVal}, NULL);
            if (vsApi.poBuyChar) (void)vsCallChecked(vsApi.poBuyChar, ctx.playerOptions, (void *[]){&enumVal, ctx.activeConfig}, NULL);
        } else if (!strcmp(cat, "stages") && vsResolveEnumInt(vsApi.stageTypeEnum, target, &enumVal)) {
            confirmed = vsCallChecked(vsApi.poUnlockStage, ctx.playerOptions, (void *[]){&enumVal}, NULL);
            if (vsApi.poUnlockHyper) (void)vsCallChecked(vsApi.poUnlockHyper, ctx.playerOptions, (void *[]){&enumVal}, NULL);
        } else if (!strcmp(cat, "weapons") && vsResolveEnumInt(vsApi.weaponTypeEnum, target, &enumVal)) {
            confirmed = vsCallChecked(vsApi.poUnlockWeapon, ctx.playerOptions, (void *[]){&enumVal}, NULL);
        } else if (!strcmp(cat, "arcanas")) {
            enumVal = (int32_t)strtol(target, NULL, 10);
            confirmed = vsCallChecked(vsApi.poUnlockArcana, ctx.playerOptions, (void *[]){&enumVal}, NULL);
        } else if (!strcmp(cat, "secrets") && vsResolveEnumInt(vsApi.secretTypeEnum, target, &enumVal)) {
            confirmed = vsCallChecked(vsApi.poUnlockSecret, ctx.playerOptions, (void *[]){&enumVal}, NULL);
        } else if (!strcmp(cat, "collection") && vsResolveEnumInt(vsApi.weaponTypeEnum, target, &enumVal)) {
            confirmed = vsCallChecked(vsApi.poUnlockWeapon, ctx.playerOptions, (void *[]){&enumVal}, NULL);
        } else {
            return -10;
        }
        if (confirmed) vsSaveProfileNow(ctx.playerOptions);
    } else if (!strcmp(cmd, "add_golden_eggs") && n == 4) {
        if (!ctx.profileOwner[0] || strcmp(ctx.profileOwner, parts[1]) || !ctx.playerOptions) return -20;
        int32_t chVal = 0;
        if (!vsResolveEnumInt(vsApi.characterTypeEnum, parts[2], &chVal)) return -10;
        int32_t amount = (int32_t)strtol(parts[3], NULL, 10);
        if (amount < 1 || amount > 1000000) return -10;
        Object *eggMgr = ctx.gameManager ? NULL : vsResolveFromProjectContext(vsApi.eggManager);
        if (ctx.gameManager) (void)vsObjectField(ctx.gameManager, vsApi.gmEggManager, vsApi.eggManager, &eggMgr);
        if (!eggMgr || !vsApi.eggLightForChar) return -20;
        *startedOut = true;
        confirmed = vsCallChecked(vsApi.eggLightForChar, eggMgr, (void *[]){&chVal, &amount}, NULL);
        if (confirmed) vsSaveProfileNow(ctx.playerOptions);
    } else if (!strcmp(cmd, "clear_character_eggs") && n == 3) {
        if (!ctx.profileOwner[0] || strcmp(ctx.profileOwner, parts[1]) || !ctx.playerOptions || !ctx.activeConfig) return -20;
        int32_t chVal = 0;
        if (!vsResolveEnumInt(vsApi.characterTypeEnum, parts[2], &chVal)) return -10;
        *startedOut = true;
        bool removedAny = false;
        const char *eggDictNames[2] = {"<CharacterEggInfo>k__BackingField", "<CharacterEggCount>k__BackingField"};
        for (int i = 0; i < 2; ++i) {
            Field *df = vsField(vsApi.playerOptionsData, eggDictNames[i]);
            Object *dict = NULL;
            if (!df || !vsObjectField(ctx.activeConfig, df, NULL, &dict) || !dict) continue;
            const Method *rm = vsFindMethod(vsManaged.object_get_class(dict), "Remove", 1, false);
            if (rm && vsCallChecked(rm, dict, (void *[]){&chVal}, NULL)) removedAny = true;
        }
        if (removedAny) {
            vsSaveProfileNow(ctx.playerOptions);
            confirmed = true;
        } else {
            Object *eggMgr = ctx.gameManager ? NULL : vsResolveFromProjectContext(vsApi.eggManager);
            if (ctx.gameManager) (void)vsObjectField(ctx.gameManager, vsApi.gmEggManager, vsApi.eggManager, &eggMgr);
            if (eggMgr && vsApi.eggRemoveAll) {
                confirmed = vsCallChecked(vsApi.eggRemoveAll, eggMgr, NULL, NULL);
                if (confirmed) vsSaveProfileNow(ctx.playerOptions);
            }
        }
    } else {
        return -10;
    }

    static char statusBuf[MGT_MAILBOX_RESULT_CAPACITY - 2048];
    int sLen = vsFormatStatus(statusBuf, sizeof(statusBuf));
    if (sLen <= 0 || (size_t)sLen >= sizeof(statusBuf)) {
        memcpy(statusBuf, "null", 5);
        confirmed = false;
    }
    int rLen = snprintf(receiptBuf, receiptCap,
        "{\"command\":\"%s\",\"confirmed\":%s,\"status\":%s}",
        cmd, confirmed ? "true" : "false", statusBuf);
    if (rLen <= 0 || (size_t)rLen >= receiptCap) return -21;
    return confirmed ? 0 : -21;
}

#endif
