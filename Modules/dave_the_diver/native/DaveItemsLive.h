#ifndef MGT_DAVE_ITEMS_LIVE_H
#define MGT_DAVE_ITEMS_LIVE_H

// Live IL2CPP callbacks for daveItemRuntime (v1.0.6.790.mac).
// Reads DataManager catalogs (IngredientsDataDic, ItemBaseDataDic, FarmCropDataDic)
// with exact DR.Items runtime class filtering and ItemType==4 name preference,
// and reads/writes SaveData inventory & IngredientsData counts safely.

#include <ctype.h>
#include <stdlib.h>

static struct {
    bool bound;
    Class *dataManager;
    Class *drItems, *drIngredients, *drFarmCrop, *ingredientsSave;
    size_t dmIngDic, dmItemDic, dmCropDic;
    size_t ingTid, ingType, ingNameId, ingIsUse;
    size_t itemTid, itemTextId, itemType, itemCat, itemDataId, itemMaxStack, itemDlc;
    size_t cropIngId;
    const Method *saveIngDic;
    const Method *saveInvCount, *saveInvAdd, *saveInvRemove;
    const Method *ingGetCount, *ingSetCount;
    const Method *dmGetText;
} daveLiveItems;

static bool daveFieldOffset(Class *cls, const char *name, size_t *out) {
    if (!cls || !engine.class_get_field_from_name || !engine.field_get_offset) return false;
    Field *f = engine.class_get_field_from_name(cls, name);
    if (!f) return false;
    *out = engine.field_get_offset(f);
    return *out != 0;
}

static const Method *daveFindMethodByNameAndArity(Class *owner, const char *name, bool isStatic, unsigned count, Class *param0) {
    if (!owner) return NULL;
    void *cursor = NULL;
    const Method *m;
    while ((m = engine.class_get_methods(owner, &cursor))) {
        uint32_t impl = 0;
        if (strcmp(engine.method_get_name(m), name) != 0) continue;
        if (engine.method_is_generic(m)) continue;
        if (((engine.method_get_flags(m, &impl) & 0x10) != 0) != isStatic) continue;
        if (engine.method_get_param_count(m) != count) continue;
        if (param0 && count > 0 && engine.class_from_type(engine.method_get_param(m, 0)) != param0) continue;
        return m;
    }
    return NULL;
}

static Object *daveDataManagerInstance(void) {
    if (!daveLiveItems.dataManager || !engine.class_get_parent || !engine.field_static_get_value) return NULL;
    Class *parent = engine.class_get_parent(daveLiveItems.dataManager);
    if (!parent) return NULL;
    static const char *const names[] = {"instance", "_instance", "m_Instance", "s_Instance", "Instance", NULL};
    for (int i = 0; names[i]; ++i) {
        Field *f = engine.class_get_field_from_name(parent, names[i]);
        if (f) {
            Object *inst = NULL;
            engine.field_static_get_value(f, &inst);
            if (inst) return inst;
        }
    }
    return NULL;
}

static Object *daveLiveSaveData(void) {
    if (!gameAPI.save || !gameAPI.saveSystem || !gameAPI.gameLoaded) return NULL;
    Object *system = existing(gameAPI.saveSystem);
    if (system && !flag(system, gameAPI.gameLoaded, true)) return NULL;
    return call(gameAPI.save, NULL, NULL);
}

static inline int32_t daveReadI32(const void *base, size_t off) {
    int32_t v = 0;
    memcpy(&v, (const uint8_t *)base + off, sizeof(v));
    return v;
}

static inline bool daveReadBool(const void *base, size_t off) {
    uint8_t v = 0;
    memcpy(&v, (const uint8_t *)base + off, sizeof(v));
    return v != 0;
}

static inline void *daveReadPtr(const void *base, size_t off) {
    void *v = NULL;
    memcpy(&v, (const uint8_t *)base + off, sizeof(v));
    return v;
}

// Convert Il2CppString (length@0x10, utf16@0x14) to UTF-8 (ASCII-safe fast path) in caller buffer.
static const char *daveReadIl2CppString(void *strObj, char *arena, size_t arenaCap, size_t *arenaPos) {
    if (!strObj || !arena || !arenaPos) return "";
    int32_t len = daveReadI32(strObj, 0x10);
    if (len <= 0 || len > 512) return "";
    size_t start = *arenaPos;
    if (start + (size_t)len * 3 + 1 >= arenaCap) return "";
    const uint16_t *chars = (const uint16_t *)((const uint8_t *)strObj + 0x14);
    for (int32_t i = 0; i < len; ++i) {
        uint16_t ch = chars[i];
        if (ch < 0x80) {
            arena[(*arenaPos)++] = (char)ch;
        } else if (ch < 0x800) {
            arena[(*arenaPos)++] = (char)(0xC0 | (ch >> 6));
            arena[(*arenaPos)++] = (char)(0x80 | (ch & 0x3F));
        } else {
            arena[(*arenaPos)++] = (char)(0xE0 | (ch >> 12));
            arena[(*arenaPos)++] = (char)(0x80 | ((ch >> 6) & 0x3F));
            arena[(*arenaPos)++] = (char)(0x80 | (ch & 0x3F));
        }
    }
    arena[(*arenaPos)++] = '\0';
    return arena + start;
}

static const char *daveReadLocalizedString(void *keyStrObj, char *arena, size_t arenaCap, size_t *arenaPos) {
    if (!keyStrObj) return "";
    if (daveLiveItems.dmGetText && engine.runtime_invoke) {
        // Static DataManager.GetText(in string) takes a by-ref Il2CppString** (VoidU2A invoker).
        void *args[] = {&keyStrObj};
        Exception *ex = NULL;
        Object *localized = engine.runtime_invoke(daveLiveItems.dmGetText, NULL, args, &ex);
        if (!ex && localized) {
            const char *resolved = daveReadIl2CppString(localized, arena, arenaCap, arenaPos);
            if (resolved && resolved[0]) return resolved;
        }
    }
    return daveReadIl2CppString(keyStrObj, arena, arenaCap, arenaPos);
}

static bool daveDictLayout(void *dict, const uint8_t **entriesBase, int32_t *limit, int32_t *countOut) {
    if (!dict) return false;
    void *arr = daveReadPtr(dict, 0x18);
    int32_t count = daveReadI32(dict, 0x20);
    if (!arr || count < 0 || count > 20000) return false;
    int32_t arrLen = daveReadI32(arr, 0x18);
    if (arrLen < 0 || arrLen > 32768) return false;
    *entriesBase = (const uint8_t *)arr + 0x20;
    *limit = arrLen;
    *countOut = count;
    return true;
}

static bool daveContainsInt(const int32_t *arr, int n, int32_t val) {
    for (int i = 0; i < n; ++i) if (arr[i] == val) return true;
    return false;
}

static bool daveCaseContains(const char *haystack, const char *needle) {
    if (!needle || !needle[0]) return true;
    if (!haystack) return false;
    size_t nlen = strlen(needle);
    for (const char *p = haystack; *p; ++p) {
        size_t i = 0;
        while (i < nlen && p[i] && tolower((unsigned char)p[i]) == tolower((unsigned char)needle[i])) ++i;
        if (i == nlen) return true;
    }
    return false;
}

static Object *daveFindIngredientEntry(Object *save, int32_t ingId) {
    if (!save || !daveLiveItems.saveIngDic) return NULL;
    Object *dict = call(daveLiveItems.saveIngDic, save, NULL);
    const uint8_t *base = NULL;
    int32_t arrLen = 0, count = 0;
    if (!daveDictLayout(dict, &base, &arrLen, &count)) return NULL;
    int seen = 0;
    for (int32_t i = 0; i < arrLen && seen < count; ++i) {
        const uint8_t *entry = base + (size_t)i * 24;
        int32_t hc = daveReadI32(entry, 0);
        int32_t key = daveReadI32(entry, 8);
        void *val = daveReadPtr(entry, 16);
        if (hc >= 0 && val) {
            ++seen;
            if (key == ingId) {
                Object *obj = (Object *)val;
                return (daveLiveItems.ingredientsSave && engine.object_get_class(obj) == daveLiveItems.ingredientsSave)
                    ? obj : NULL;
            }
        }
    }
    return NULL;
}

typedef struct {
    int32_t ing_id;
    int32_t item_type;
    const char *text_id;
    void *text_obj;
} DaveNameMap;

static int daveLiveListItems(const char *groupFilter, const char *searchFilter,
                             DaveItemEntry *out, int maxEntries) {
    if (!daveLiveItems.bound || !pthread_main_np() || !engine.thread_current()) return -1;
    Object *dm = daveDataManagerInstance();
    Object *save = daveLiveSaveData();
    if (!dm || !save) return -1;

    void *ingDic = daveReadPtr(dm, daveLiveItems.dmIngDic);
    void *itemDic = daveReadPtr(dm, daveLiveItems.dmItemDic);
    void *cropDic = daveReadPtr(dm, daveLiveItems.dmCropDic);
    if (!ingDic || !itemDic) return -1;

    static char textArena[131072];
    size_t arenaPos = 0;

    // 1. Collect farm crop IngredientIDs.
    int32_t cropIngIds[64];
    int cropCount = 0;
    const uint8_t *base = NULL;
    int32_t arrLen = 0, count = 0;
    if (daveDictLayout(cropDic, &base, &arrLen, &count)) {
        int seen = 0;
        for (int32_t i = 0; i < arrLen && seen < count && cropCount < 64; ++i) {
            const uint8_t *e = base + (size_t)i * 24;
            if (daveReadI32(e, 0) < 0) continue;
            void *val = daveReadPtr(e, 16);
            if (!val) continue;
            ++seen;
            int32_t iid = daveReadI32(val, daveLiveItems.cropIngId);
            if (iid > 0) cropIngIds[cropCount++] = iid;
        }
    }

    // 2. Scan genuine DR.Items once to build ItemDataID -> ItemTextID (preferring ItemType==4).
    enum { MAX_NAME_MAP = 1024 };
    DaveNameMap *nameMap = calloc(MAX_NAME_MAP, sizeof(*nameMap));
    int nameCount = 0;
    if (!nameMap) return -1;

    if (daveDictLayout(itemDic, &base, &arrLen, &count)) {
        int seen = 0;
        for (int32_t i = 0; i < arrLen && seen < count; ++i) {
            const uint8_t *e = base + (size_t)i * 24;
            if (daveReadI32(e, 0) < 0) continue;
            Object *val = (Object *)daveReadPtr(e, 16);
            if (!val) continue;
            ++seen;
            // Enforce exact DR.Items class check before reading DR.Items offsets.
            if (!daveItemIsDRItems(engine.object_get_class(val), daveLiveItems.drItems)) continue;
            int32_t dataId = daveReadI32(val, daveLiveItems.itemDataId);
            if (dataId <= 0) continue;
            int32_t itype = daveReadI32(val, daveLiveItems.itemType);
            int idx = -1;
            for (int j = 0; j < nameCount; ++j) {
                if (nameMap[j].ing_id == dataId) { idx = j; break; }
            }
            if (idx < 0) {
                if (nameCount >= MAX_NAME_MAP) continue;
                idx = nameCount++;
                nameMap[idx].ing_id = dataId;
                nameMap[idx].item_type = itype;
                nameMap[idx].text_obj = daveReadPtr(val, daveLiveItems.itemTextId);
                nameMap[idx].text_id = daveReadIl2CppString(
                    nameMap[idx].text_obj, textArena, sizeof(textArena), &arenaPos);
            } else if (daveItemPreferNameCandidate(true, nameMap[idx].item_type, itype)) {
                nameMap[idx].item_type = itype;
                nameMap[idx].text_obj = daveReadPtr(val, daveLiveItems.itemTextId);
                nameMap[idx].text_id = daveReadIl2CppString(
                    nameMap[idx].text_obj, textArena, sizeof(textArena), &arenaPos);
            }
        }
    }

    // 3. Emit ingredients with resolved names and live counts.
    int written = 0;
    int32_t linkedIngIds[1024];
    int linkedIngCount = 0;
    if (daveDictLayout(ingDic, &base, &arrLen, &count)) {
        int seen = 0;
        for (int32_t i = 0; i < arrLen && seen < count && written < maxEntries; ++i) {
            const uint8_t *e = base + (size_t)i * 24;
            if (daveReadI32(e, 0) < 0) continue;
            void *val = daveReadPtr(e, 16);
            if (!val) continue;
            ++seen;
            int32_t tid = daveReadI32(val, daveLiveItems.ingTid);
            int32_t itype = daveReadI32(val, daveLiveItems.ingType);
            bool isUse = daveReadBool(val, daveLiveItems.ingIsUse);
            bool isDlc = tid >= 400000000;
            bool hasCrop = daveContainsInt(cropIngIds, cropCount, tid);
            if (linkedIngCount < 1024) linkedIngIds[linkedIngCount++] = tid;

            const char *textId = NULL;
            void *textObj = NULL;
            for (int j = 0; j < nameCount; ++j) {
                if (nameMap[j].ing_id == tid) { textId = nameMap[j].text_id; textObj = nameMap[j].text_obj; break; }
            }
            if (!textId || !textId[0]) {
                textObj = daveReadPtr(val, daveLiveItems.ingNameId);
                textId = daveReadIl2CppString(textObj, textArena, sizeof(textArena), &arenaPos);
            }
            const char *grp = daveIngredientGroup(itype, isDlc, hasCrop, textId);
            if (groupFilter && strcmp(grp, groupFilter) != 0) continue;
            const char *displayName = daveReadLocalizedString(textObj, textArena, sizeof(textArena), &arenaPos);
            if (searchFilter && !daveCaseContains(displayName, searchFilter) && !daveCaseContains(textId, searchFilter)) {
                char idBuf[24];
                snprintf(idBuf, sizeof(idBuf), "%d", (int)tid);
                if (!strstr(idBuf, searchFilter)) continue;
            }
            int32_t liveCount = 0;
            Object *ingEntry = daveFindIngredientEntry(save, tid);
            if (ingEntry && daveLiveItems.ingGetCount) {
                integerProperty(ingEntry, daveLiveItems.ingGetCount, &liveCount);
            }
            out[written++] = (DaveItemEntry){
                .item_id = tid,
                .kind = DAVE_ITEM_KIND_INGREDIENT,
                .group = grp,
                .text_id = displayName,
                .count = liveCount,
                .max_count = 9999,
                .is_use = isUse
            };
        }
    }
    free(nameMap);

    // 4. Emit extra genuine DR.Items not linked to IngredientsDataDic.
    if (daveDictLayout(itemDic, &base, &arrLen, &count)) {
        int seen = 0;
        for (int32_t i = 0; i < arrLen && seen < count && written < maxEntries; ++i) {
            const uint8_t *e = base + (size_t)i * 24;
            if (daveReadI32(e, 0) < 0) continue;
            Object *val = (Object *)daveReadPtr(e, 16);
            if (!val) continue;
            ++seen;
            if (!daveItemIsDRItems(engine.object_get_class(val), daveLiveItems.drItems)) continue;
            int32_t dataId = daveReadI32(val, daveLiveItems.itemDataId);
            if (dataId > 0 && daveContainsInt(linkedIngIds, linkedIngCount, dataId)) continue;
            int32_t tid = daveReadI32(val, daveLiveItems.itemTid);
            int32_t itype = daveReadI32(val, daveLiveItems.itemType);
            int32_t icat = daveReadI32(val, daveLiveItems.itemCat);
            int32_t maxStack = daveReadI32(val, daveLiveItems.itemMaxStack);
            int32_t dlcType = daveReadI32(val, daveLiveItems.itemDlc);
            bool isDlc = dlcType != 0 || tid >= 400000000;
            const char *grp = daveExtraItemGroup(itype, icat, isDlc);
            if (groupFilter && strcmp(grp, groupFilter) != 0) continue;
            void *textObj = daveReadPtr(val, daveLiveItems.itemTextId);
            const char *textId = daveReadLocalizedString(textObj, textArena, sizeof(textArena), &arenaPos);
            if (searchFilter && !daveCaseContains(textId, searchFilter)) {
                char idBuf[24];
                snprintf(idBuf, sizeof(idBuf), "%d", (int)tid);
                if (!strstr(idBuf, searchFilter)) continue;
            }
            int32_t liveCount = 0;
            if (daveLiveItems.saveInvCount) {
                void *args[] = {&tid};
                Exception *ex = NULL;
                Object *box = engine.runtime_invoke(daveLiveItems.saveInvCount, save, args, &ex);
                void *raw = (!ex && box) ? engine.object_unbox(box) : NULL;
                if (raw) memcpy(&liveCount, raw, sizeof(liveCount));
            }
            out[written++] = (DaveItemEntry){
                .item_id = tid,
                .kind = DAVE_ITEM_KIND_ITEM,
                .group = grp,
                .text_id = textId,
                .count = liveCount,
                .max_count = maxStack > 0 ? maxStack : 9999,
                .is_use = true
            };
        }
    }
    return written;
}

static int daveLiveSetItemCount(int32_t itemId, DaveItemKind kind, int32_t targetCount,
                                int32_t *previousOut, int32_t *newOut) {
    if (!daveLiveItems.bound || !pthread_main_np() || !engine.thread_current()) return -1;
    Object *save = daveLiveSaveData();
    if (!save) return -1;

    if (kind == DAVE_ITEM_KIND_INGREDIENT) {
        Object *entry = daveFindIngredientEntry(save, itemId);
        if (!entry || !daveLiveItems.ingGetCount || !daveLiveItems.ingSetCount) return 1;
        int32_t prev = 0, applied = 0;
        if (!integerProperty(entry, daveLiveItems.ingGetCount, &prev)) return -1;
        if (!setInteger(entry, daveLiveItems.ingSetCount, targetCount)) return -1;
        if (!integerProperty(entry, daveLiveItems.ingGetCount, &applied)) return -1;
        *previousOut = prev;
        *newOut = applied;
        return 0;
    }

    if (kind == DAVE_ITEM_KIND_ITEM) {
        if (!daveLiveItems.saveInvCount) return -1;
        int32_t prev = 0, applied = 0;
        void *readArgs[] = {&itemId};
        Exception *ex = NULL;
        Object *box = engine.runtime_invoke(daveLiveItems.saveInvCount, save, readArgs, &ex);
        void *raw = (!ex && box) ? engine.object_unbox(box) : NULL;
        if (!raw) return -1;
        memcpy(&prev, raw, sizeof(prev));

        if (targetCount > prev) {
            if (!daveLiveItems.saveInvAdd) return -1;
            int32_t delta = targetCount - prev;
            void *addArgs[] = {&itemId, &delta, NULL};
            ex = NULL;
            engine.runtime_invoke(daveLiveItems.saveInvAdd, save, addArgs, &ex);
            if (ex) return -1;
        } else if (targetCount < prev) {
            if (!daveLiveItems.saveInvRemove) return -1;
            int32_t delta = prev - targetCount;
            void *remArgs[] = {&itemId, &delta};
            ex = NULL;
            engine.runtime_invoke(daveLiveItems.saveInvRemove, save, remArgs, &ex);
            if (ex) return -1;
        }

        ex = NULL;
        box = engine.runtime_invoke(daveLiveItems.saveInvCount, save, readArgs, &ex);
        raw = (!ex && box) ? engine.object_unbox(box) : NULL;
        if (!raw) return -1;
        memcpy(&applied, raw, sizeof(applied));
        *previousOut = prev;
        *newOut = applied;
        return 0;
    }

    return 1;
}

static void bindLiveItems(const Image *game, const Image *core) {
    memset(&daveLiveItems, 0, sizeof(daveLiveItems));
    if (!engine.field_get_offset) return;
    Class *intClass = engine.class_from_name(core, "System", "Int32");
    daveLiveItems.dataManager = engine.class_from_name(game, "", "DataManager");
    daveLiveItems.drItems = engine.class_from_name(game, "DR", "Items");
    daveLiveItems.drIngredients = engine.class_from_name(game, "DR", "Ingredients");
    daveLiveItems.drFarmCrop = engine.class_from_name(game, "DR", "FarmCrop");
    Class *saveCls = engine.class_from_name(game, "", "SaveData");
    Class *ingSaveCls = engine.class_from_name(game, "", "IngredientsSave");
    daveLiveItems.ingredientsSave = ingSaveCls;
    if (!daveLiveItems.dataManager || !daveLiveItems.drItems || !daveLiveItems.drIngredients ||
        !saveCls || !ingSaveCls || !intClass || !gameAPI.balance) return;

    bool ok = daveFieldOffset(daveLiveItems.dataManager, "<IngredientsDataDic>k__BackingField", &daveLiveItems.dmIngDic)
        && daveFieldOffset(daveLiveItems.dataManager, "ItemBaseDataDic", &daveLiveItems.dmItemDic)
        && daveFieldOffset(daveLiveItems.dataManager, "<FarmCropDataDic>k__BackingField", &daveLiveItems.dmCropDic)
        && daveFieldOffset(daveLiveItems.drIngredients, "<TID>k__BackingField", &daveLiveItems.ingTid)
        && daveFieldOffset(daveLiveItems.drIngredients, "<Type>k__BackingField", &daveLiveItems.ingType)
        && daveFieldOffset(daveLiveItems.drIngredients, "<NameID>k__BackingField", &daveLiveItems.ingNameId)
        && daveFieldOffset(daveLiveItems.drIngredients, "<IsUse>k__BackingField", &daveLiveItems.ingIsUse)
        && daveFieldOffset(daveLiveItems.drItems, "<TID>k__BackingField", &daveLiveItems.itemTid)
        && daveFieldOffset(daveLiveItems.drItems, "<ItemTextID>k__BackingField", &daveLiveItems.itemTextId)
        && daveFieldOffset(daveLiveItems.drItems, "<ItemType>k__BackingField", &daveLiveItems.itemType)
        && daveFieldOffset(daveLiveItems.drItems, "<CategoryType>k__BackingField", &daveLiveItems.itemCat)
        && daveFieldOffset(daveLiveItems.drItems, "<ItemDataID>k__BackingField", &daveLiveItems.itemDataId)
        && daveFieldOffset(daveLiveItems.drItems, "<ItemMaxStackCount>k__BackingField", &daveLiveItems.itemMaxStack)
        && daveFieldOffset(daveLiveItems.drItems, "<DLCType>k__BackingField", &daveLiveItems.itemDlc)
        && daveFieldOffset(daveLiveItems.drFarmCrop, "<IngredientID>k__BackingField", &daveLiveItems.cropIngId);
    if (!ok) return;

    daveLiveItems.saveIngDic = daveFindMethodByNameAndArity(saveCls, "get_IngredientsData", false, 0, NULL);
    daveLiveItems.saveInvCount = daveFindMethodByNameAndArity(saveCls, "GetInventoryItemTotalCount", false, 1, intClass);
    daveLiveItems.saveInvAdd = daveFindMethodByNameAndArity(saveCls, "AddInventoryItemSaveData", false, 3, intClass);
    daveLiveItems.saveInvRemove = daveFindMethodByNameAndArity(saveCls, "RemoveInventoryItemSaveData", false, 2, intClass);
    daveLiveItems.ingGetCount = daveFindMethodByNameAndArity(ingSaveCls, "get_Count", false, 0, NULL);
    daveLiveItems.ingSetCount = daveFindMethodByNameAndArity(ingSaveCls, "set_Count", false, 1, gameAPI.balance);
    Class *strClass = engine.class_from_name(core, "System", "String");
    daveLiveItems.dmGetText = strClass
        ? daveFindMethodByNameAndArity(daveLiveItems.dataManager, "GetText", true, 1, strClass)
        : NULL;

    daveLiveItems.bound = true;
    daveItemRuntime.listItems = daveLiveListItems;
    daveItemRuntime.setItemCount = daveLiveSetItemCount;
}

#endif
