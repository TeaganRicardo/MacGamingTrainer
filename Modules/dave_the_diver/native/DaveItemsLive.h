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
    Class *ingStorage, *ingData, *mvStorage, *jungleIngStorage;
    size_t dmIngDic, dmItemDic, dmCropDic, dmTextDic, dmPreTextDic;
    size_t ingTid, ingType, ingNameId, ingIsUse;
    size_t itemTid, itemTextId, itemType, itemCat, itemDataId, itemMaxStack, itemDlc;
    size_t cropIngId;
    size_t storageDicOff, ingDataMaskOff, jungleStorageDicOff;
    const Method *saveIngDic;
    const Method *saveInvCount, *saveInvAdd, *saveInvRemove;
    bool saveInvAddArg2IsByref;
    const Method *ingGetCount, *ingSetCount;
    const Method *storageAdd, *storageSendNewNotif, *ingDataGetCount, *ingDataSetCount, *ingDataUpdateSave;
    const Method *jungleStorageAdd;
    const Method *mvGetCount, *mvUpsert, *mvRemove;
    int32_t placeMain, placeBranch;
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

static Object *daveSingletonInstance(Class *cls) {
    if (!cls || !engine.class_get_parent) return NULL;
    Class *parent = engine.class_get_parent(cls);
    if (!parent) return NULL;
    // Try get_Instance / get_instance property first (supports Singleton<T> and SingletonNoMono<T>).
    const Method *hasInst = daveFindMethodByNameAndArity(parent, "get_hasInstance", true, 0, NULL);
    bool canCall = true;
    if (hasInst) canCall = flag(NULL, hasInst, true);
    if (canCall) {
        const Method *getter = daveFindMethodByNameAndArity(parent, "get_Instance", true, 0, NULL);
        if (!getter) getter = daveFindMethodByNameAndArity(parent, "get_instance", true, 0, NULL);
        if (getter) {
            Object *inst = call(getter, NULL, NULL);
            if (inst) return inst;
        }
    }
    if (!engine.field_static_get_value) return NULL;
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

static Object *daveDataManagerInstance(void) {
    return daveSingletonInstance(daveLiveItems.dataManager);
}

static Object *daveIngredientsStorageInstance(void) {
    return daveSingletonInstance(daveLiveItems.ingStorage);
}

static Object *daveMVStorageInstance(void) {
    return daveSingletonInstance(daveLiveItems.mvStorage);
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

static bool daveDictLayoutCapped(void *dict, const uint8_t **entriesBase, int32_t *limit, int32_t *countOut, int32_t maxCount, int32_t maxArrLen) {
    if (!dict) return false;
    void *arr = daveReadPtr(dict, 0x18);
    int32_t count = daveReadI32(dict, 0x20);
    if (!arr || count < 0 || count > maxCount) return false;
    int32_t arrLen = daveReadI32(arr, 0x18);
    if (arrLen < 0 || arrLen > maxArrLen) return false;
    *entriesBase = (const uint8_t *)arr + 0x20;
    *limit = arrLen;
    *countOut = count;
    return true;
}

static bool daveDictLayout(void *dict, const uint8_t **entriesBase, int32_t *limit, int32_t *countOut) {
    return daveDictLayoutCapped(dict, entriesBase, limit, countOut, 20000, 32768);
}

static uint32_t daveHashStr(const char *s) {
    uint32_t h = 2166136261u;
    for (const unsigned char *p = (const unsigned char *)s; *p; ++p) {
        h ^= *p;
        h *= 16777619u;
    }
    return h;
}

static size_t daveIl2CppStringToBuf(void *strObj, char *buf, size_t cap) {
    if (!strObj || !buf || cap < 2) return 0;
    int32_t len = daveReadI32(strObj, 0x10);
    if (len <= 0 || len > 512) { buf[0] = '\0'; return 0; }
    const uint16_t *chars = (const uint16_t *)((const uint8_t *)strObj + 0x14);
    size_t pos = 0;
    for (int32_t i = 0; i < len; ++i) {
        uint16_t ch = chars[i];
        if (ch < 0x80) {
            if (pos + 2 > cap) break;
            buf[pos++] = (char)ch;
        } else if (ch < 0x800) {
            if (pos + 3 > cap) break;
            buf[pos++] = (char)(0xC0 | (ch >> 6));
            buf[pos++] = (char)(0x80 | (ch & 0x3F));
        } else {
            if (pos + 4 > cap) break;
            buf[pos++] = (char)(0xE0 | (ch >> 12));
            buf[pos++] = (char)(0x80 | ((ch >> 6) & 0x3F));
            buf[pos++] = (char)(0x80 | (ch & 0x3F));
        }
    }
    buf[pos] = '\0';
    return pos;
}

typedef struct {
    Class *cls;
    size_t enOff, zhOff;
    const Method *getEn, *getZh;
} DaveTextClassInfo;

typedef struct {
    uint32_t hash;
    void *keyObj;
    Object *valObj;
} DaveTextSlot;

enum { DAVE_TEXT_HASH_CAP = 131072, DAVE_TEXT_HASH_MASK = DAVE_TEXT_HASH_CAP - 1 };

static bool daveIl2CppStringEqualsUtf8(void *strObj, const char *utf8) {
    char buf[520];
    if (!daveIl2CppStringToBuf(strObj, buf, sizeof(buf))) return false;
    return strcmp(buf, utf8) == 0;
}

static void daveTextTableInsertDict(DaveTextSlot *table, void *dict) {
    const uint8_t *base = NULL;
    int32_t arrLen = 0, count = 0;
    if (!daveDictLayoutCapped(dict, &base, &arrLen, &count, 131072, 262144)) return;
    int seen = 0;
    char keyBuf[520];
    for (int32_t i = 0; i < arrLen && seen < count; ++i) {
        const uint8_t *e = base + (size_t)i * 24;
        if (daveReadI32(e, 0) < 0) continue;
        void *keyObj = daveReadPtr(e, 8);
        Object *valObj = (Object *)daveReadPtr(e, 16);
        if (!keyObj || !valObj) continue;
        ++seen;
        if (!daveIl2CppStringToBuf(keyObj, keyBuf, sizeof(keyBuf))) continue;
        uint32_t h = daveHashStr(keyBuf);
        uint32_t slot = h & DAVE_TEXT_HASH_MASK;
        for (uint32_t step = 0; step < DAVE_TEXT_HASH_CAP; ++step) {
            DaveTextSlot *s = &table[(slot + step) & DAVE_TEXT_HASH_MASK];
            if (!s->keyObj) {
                s->hash = h;
                s->keyObj = keyObj;
                s->valObj = valObj;
                break;
            }
            if (s->hash == h && daveIl2CppStringEqualsUtf8(s->keyObj, keyBuf)) {
                s->valObj = valObj;
                break;
            }
        }
    }
}

static Object *daveTextTableLookupKey(const DaveTextSlot *table, const char *key) {
    if (!table || !key || !key[0]) return NULL;
    uint32_t h = daveHashStr(key);
    uint32_t slot = h & DAVE_TEXT_HASH_MASK;
    for (uint32_t step = 0; step < DAVE_TEXT_HASH_CAP; ++step) {
        const DaveTextSlot *s = &table[(slot + step) & DAVE_TEXT_HASH_MASK];
        if (!s->keyObj) return NULL;
        if (s->hash == h && daveIl2CppStringEqualsUtf8(s->keyObj, key)) return s->valObj;
    }
    return NULL;
}

static const DaveTextClassInfo *daveTextClassInfo(Class *cls, DaveTextClassInfo *cache, int *cacheCount, int cacheCap) {
    if (!cls) return NULL;
    for (int i = 0; i < *cacheCount; ++i) {
        if (cache[i].cls == cls) return &cache[i];
    }
    if (*cacheCount >= cacheCap) return NULL;
    DaveTextClassInfo *info = &cache[(*cacheCount)++];
    memset(info, 0, sizeof(*info));
    info->cls = cls;
    // Cover all 72 DR.ITextBase classes: backing fields, lowercase *TextData fields, then 0-arg getters.
    if (!daveFieldOffset(cls, "<English>k__BackingField", &info->enOff) &&
        !daveFieldOffset(cls, "english", &info->enOff))
        info->getEn = daveFindMethodByNameAndArity(cls, "get_English", false, 0, NULL);
    if (!daveFieldOffset(cls, "<Chinese>k__BackingField", &info->zhOff) &&
        !daveFieldOffset(cls, "chinese", &info->zhOff))
        info->getZh = daveFindMethodByNameAndArity(cls, "get_Chinese", false, 0, NULL);
    return info;
}

static void daveResolveBilingualNames(const DaveTextSlot *table, DaveTextClassInfo *cache, int *cacheCount, int cacheCap,
                                      const char *textId, char *arena, size_t arenaCap, size_t *arenaPos,
                                      const char **enOut, const char **zhOut) {
    *enOut = "";
    *zhOut = "";
    if (!table || !textId || !textId[0]) return;
    Object *textObj = daveTextTableLookupKey(table, textId);
    if (!textObj) {
        size_t len = strlen(textId);
        if (len + 6 < 256 && (len < 5 || strcmp(textId + len - 5, "_Name") != 0)) {
            char altKey[256];
            snprintf(altKey, sizeof(altKey), "%s_Name", textId);
            textObj = daveTextTableLookupKey(table, altKey);
        }
    }
    if (!textObj) return;
    const DaveTextClassInfo *info = daveTextClassInfo(engine.object_get_class(textObj), cache, cacheCount, cacheCap);
    if (!info) return;

    void *enStr = info->enOff ? daveReadPtr(textObj, info->enOff) : NULL;
    if (!enStr && info->getEn && engine.runtime_invoke) {
        Exception *ex = NULL;
        Object *res = engine.runtime_invoke(info->getEn, textObj, NULL, &ex);
        if (!ex) enStr = res;
    }
    void *zhStr = info->zhOff ? daveReadPtr(textObj, info->zhOff) : NULL;
    if (!zhStr && info->getZh && engine.runtime_invoke) {
        Exception *ex = NULL;
        Object *res = engine.runtime_invoke(info->getZh, textObj, NULL, &ex);
        if (!ex) zhStr = res;
    }
    *enOut = daveReadIl2CppString(enStr, arena, arenaCap, arenaPos);
    *zhOut = daveReadIl2CppString(zhStr, arena, arenaCap, arenaPos);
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

static Object *daveFindStorageIngredientEntry(Object *storage, int32_t ingId) {
    if (!storage || !daveLiveItems.storageDicOff) return NULL;
    void *dict = daveReadPtr(storage, daveLiveItems.storageDicOff);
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
                return (daveLiveItems.ingData && engine.object_get_class(obj) == daveLiveItems.ingData)
                    ? obj : NULL;
            }
        }
    }
    return NULL;
}

static bool daveInvokeIngDataGetCount(Object *ingData, int32_t place, int32_t *out) {
    if (!ingData || !daveLiveItems.ingDataGetCount || !out) return false;
    void *args[] = {&place};
    Exception *ex = NULL;
    Object *box = engine.runtime_invoke(daveLiveItems.ingDataGetCount, ingData, args, &ex);
    void *raw = (!ex && box) ? engine.object_unbox(box) : NULL;
    if (!raw) return false;
    memcpy(out, raw, sizeof(*out));
    return true;
}

static bool daveInvokeIngDataSetCount(Object *ingData, int32_t place, int32_t count) {
    if (!ingData || !daveLiveItems.ingDataSetCount) return false;
    void *args[] = {&place, &count};
    Exception *ex = NULL;
    engine.runtime_invoke(daveLiveItems.ingDataSetCount, ingData, args, &ex);
    return ex == NULL;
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
    void *textDic = daveLiveItems.dmTextDic ? daveReadPtr(dm, daveLiveItems.dmTextDic) : NULL;
    void *preTextDic = daveLiveItems.dmPreTextDic ? daveReadPtr(dm, daveLiveItems.dmPreTextDic) : NULL;
    if (!ingDic || !itemDic) return -1;

    static char textArena[1048576];
    size_t arenaPos = 0;

    // Index PreTextDataDic then TextDataDic (TextDataDic wins on key collision).
    DaveTextSlot *textTable = calloc(DAVE_TEXT_HASH_CAP, sizeof(*textTable));
    DaveTextClassInfo textClassCache[64];
    int textClassCount = 0;
    if (textTable) {
        if (preTextDic) daveTextTableInsertDict(textTable, preTextDic);
        if (textDic) daveTextTableInsertDict(textTable, textDic);
    }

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
    enum { MAX_NAME_MAP = 2048 };
    DaveNameMap *nameMap = calloc(MAX_NAME_MAP, sizeof(*nameMap));
    int nameCount = 0;
    if (!nameMap) { free(textTable); return -1; }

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
    Object *storage = daveIngredientsStorageInstance();
    int written = 0;
    int32_t linkedIngIds[2048];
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
            if (linkedIngCount < 2048) linkedIngIds[linkedIngCount++] = tid;
            // IngredientsStorage.Add itself rejects ingredients where IsUse != 1.
            if (!isUse) continue;
            bool isDlc = tid >= 400000000;
            bool hasCrop = daveContainsInt(cropIngIds, cropCount, tid);

            const char *textId = NULL;
            void *textObj = NULL;
            bool hasItemMapping = false;
            for (int j = 0; j < nameCount; ++j) {
                if (nameMap[j].ing_id == tid) {
                    hasItemMapping = true;
                    textId = nameMap[j].text_id;
                    textObj = nameMap[j].text_obj;
                    break;
                }
            }
            // Eliminate dummy/redirected ingredient rows lacking any DR.Items.ItemDataID mapping.
            if (!hasItemMapping) continue;
            if (!textId || !textId[0]) {
                textObj = daveReadPtr(val, daveLiveItems.ingNameId);
                textId = daveReadIl2CppString(textObj, textArena, sizeof(textArena), &arenaPos);
            }
            const char *nameEn = "", *nameZh = "";
            daveResolveBilingualNames(textTable, textClassCache, &textClassCount, 64,
                                      textId, textArena, sizeof(textArena), &arenaPos,
                                      &nameEn, &nameZh);
            // If DR.Items text ID had no localized text, fall back to DR.Ingredients.NameID.
            if (!nameEn[0] && !nameZh[0]) {
                void *ingNameObj = daveReadPtr(val, daveLiveItems.ingNameId);
                const char *ingTextId = daveReadIl2CppString(ingNameObj, textArena, sizeof(textArena), &arenaPos);
                if (ingTextId[0] && (!textId || strcmp(ingTextId, textId) != 0)) {
                    daveResolveBilingualNames(textTable, textClassCache, &textClassCount, 64,
                                              ingTextId, textArena, sizeof(textArena), &arenaPos,
                                              &nameEn, &nameZh);
                    if (nameEn[0] || nameZh[0]) textId = ingTextId;
                }
            }
            // Skip unnamed internal/placeholder rows with no text ID or localized name.
            if (!nameEn[0] && !nameZh[0] && (!textId || !textId[0])) continue;
            const char *grp = daveIngredientGroup(itype, isDlc, hasCrop, textId);
            if (groupFilter && strcmp(grp, groupFilter) != 0) continue;
            if (searchFilter && !daveCaseContains(nameEn, searchFilter) &&
                !daveCaseContains(nameZh, searchFilter) && !daveCaseContains(textId, searchFilter)) {
                char idBuf[24];
                snprintf(idBuf, sizeof(idBuf), "%d", (int)tid);
                if (!strstr(idBuf, searchFilter)) continue;
            }
            int32_t liveCount = 0;
            Object *storageEntry = storage ? daveFindStorageIngredientEntry(storage, tid) : NULL;
            if (storageEntry && daveInvokeIngDataGetCount(storageEntry, daveLiveItems.placeMain, &liveCount)) {
                // Live Main Store inventory count from IngredientsStorage.
            } else {
                Object *ingEntry = daveFindIngredientEntry(save, tid);
                if (ingEntry && daveLiveItems.ingGetCount) {
                    integerProperty(ingEntry, daveLiveItems.ingGetCount, &liveCount);
                }
            }
            out[written++] = (DaveItemEntry){
                .item_id = tid,
                .kind = DAVE_ITEM_KIND_INGREDIENT,
                .group = grp,
                .text_id = textId ? textId : "",
                .name_en = nameEn,
                .name_zh = nameZh,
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
            const char *textId = daveReadIl2CppString(textObj, textArena, sizeof(textArena), &arenaPos);
            const char *nameEn = "", *nameZh = "";
            daveResolveBilingualNames(textTable, textClassCache, &textClassCount, 64,
                                      textId, textArena, sizeof(textArena), &arenaPos,
                                      &nameEn, &nameZh);
            // Skip unnamed internal/placeholder rows with no text ID or localized name.
            if (!nameEn[0] && !nameZh[0] && (!textId || !textId[0])) continue;
            if (searchFilter && !daveCaseContains(nameEn, searchFilter) &&
                !daveCaseContains(nameZh, searchFilter) && !daveCaseContains(textId, searchFilter)) {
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
                .name_en = nameEn,
                .name_zh = nameZh,
                .count = liveCount,
                .max_count = maxStack > 0 ? maxStack : 9999,
                .is_use = true
            };
        }
    }
    free(textTable);
    return written;
}

static bool daveInvokeMVGetCount(Object *mvStorage, int32_t itemId, int32_t *out) {
    if (!mvStorage || !daveLiveItems.mvGetCount || !out) return false;
    void *args[] = {&itemId};
    Exception *ex = NULL;
    Object *box = engine.runtime_invoke(daveLiveItems.mvGetCount, mvStorage, args, &ex);
    void *raw = (!ex && box) ? engine.object_unbox(box) : NULL;
    if (!raw) return false;
    memcpy(out, raw, sizeof(*out));
    return true;
}

static int daveLiveSetIngredientCountForPlace(Object *save, int32_t itemId, int32_t place,
                                              int32_t targetCount, int32_t *previousOut, int32_t *newOut) {
    Object *storage = daveIngredientsStorageInstance();
    if (storage && daveLiveItems.storageDicOff &&
        daveLiveItems.ingDataGetCount && daveLiveItems.ingDataSetCount) {
        Object *ingData = daveFindStorageIngredientEntry(storage, itemId);
        int32_t prev = 0, applied = 0;
        if (!ingData) {
            if (targetCount == 0) {
                *previousOut = 0;
                *newOut = 0;
                return 0;
            }
            if (!daveLiveItems.storageAdd) return -1;
            int32_t parentId = 0, rank = 1, grade = 0, zero = 0;
            void *addArgs[] = {&itemId, &parentId, &rank, &grade, &zero, &place};
            Exception *ex = NULL;
            engine.runtime_invoke(daveLiveItems.storageAdd, storage, addArgs, &ex);
            if (ex) return -1;
            ingData = daveFindStorageIngredientEntry(storage, itemId);
            if (!ingData) return 1; // Rejected by game (e.g. IsUse != 1 or unknown TID).
        }
        if (!daveInvokeIngDataGetCount(ingData, place, &prev)) return -1;
        if (!daveInvokeIngDataSetCount(ingData, place, targetCount)) return -1;
        if (targetCount > 0 && daveLiveItems.ingDataMaskOff) {
            int32_t mask = daveReadI32(ingData, daveLiveItems.ingDataMaskOff);
            mask |= (1 << place);
            memcpy((uint8_t *)ingData + daveLiveItems.ingDataMaskOff, &mask, sizeof(mask));
        }
        if (daveLiveItems.ingDataUpdateSave) {
            (void)call(daveLiveItems.ingDataUpdateSave, ingData, NULL);
        }
        if (daveLiveItems.storageSendNewNotif) {
            (void)call(daveLiveItems.storageSendNewNotif, storage, NULL);
        }
        if (!daveInvokeIngDataGetCount(ingData, place, &applied)) return -1;
        *previousOut = prev;
        *newOut = applied;
        return 0;
    }
    // Fallback only if IngredientsStorage singleton is unavailable.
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

static int daveLiveSetItemCount(int32_t itemId, DaveItemKind kind, int32_t targetCount,
                                int32_t *previousOut, int32_t *newOut) {
    if (!daveLiveItems.bound || !pthread_main_np() || !engine.thread_current()) return -1;
    Object *save = daveLiveSaveData();
    if (!save) return -1;

    int rc = 1;
    bool prevGuard = daveInEditorWrite;
    daveInEditorWrite = true;

    if (kind == DAVE_ITEM_KIND_INGREDIENT) {
        rc = daveLiveSetIngredientCountForPlace(save, itemId, daveLiveItems.placeMain, targetCount, previousOut, newOut);
    } else if (kind == DAVE_ITEM_KIND_ITEM) {
        Object *mv = daveMVStorageInstance();
        int32_t mvPrev = 0;
        if (mv && daveInvokeMVGetCount(mv, itemId, &mvPrev) && mvPrev > 0) {
            int32_t delta = targetCount - mvPrev;
            Exception *ex = NULL;
            if (delta > 0 && daveLiveItems.mvUpsert) {
                void *args[] = {&itemId, &delta};
                engine.runtime_invoke(daveLiveItems.mvUpsert, mv, args, &ex);
            } else if (delta < 0 && daveLiveItems.mvRemove) {
                int32_t rem = -delta;
                void *args[] = {&itemId, &rem};
                engine.runtime_invoke(daveLiveItems.mvRemove, mv, args, &ex);
            } else {
                ex = NULL;
            }
            int32_t mvApplied = 0;
            if (!ex && daveInvokeMVGetCount(mv, itemId, &mvApplied)) {
                *previousOut = mvPrev;
                *newOut = mvApplied;
                rc = 0;
            } else {
                rc = -1;
            }
        } else if (!daveLiveItems.saveInvCount) {
            rc = -1;
        } else {
            int32_t prev = 0, applied = 0;
            void *readArgs[] = {&itemId};
            Exception *ex = NULL;
            Object *box = engine.runtime_invoke(daveLiveItems.saveInvCount, save, readArgs, &ex);
            void *raw = (!ex && box) ? engine.object_unbox(box) : NULL;
            if (!raw) {
                rc = -1;
            } else {
                memcpy(&prev, raw, sizeof(prev));
                if (targetCount > prev) {
                    if (!daveLiveItems.saveInvAdd || daveLiveItems.saveInvAddArg2IsByref) {
                        rc = -1;
                    } else {
                        int32_t delta = targetCount - prev;
                        void *addArgs[] = {&itemId, &delta, NULL};
                        ex = NULL;
                        engine.runtime_invoke(daveLiveItems.saveInvAdd, save, addArgs, &ex);
                        rc = ex ? -1 : 0;
                    }
                } else if (targetCount < prev) {
                    if (!daveLiveItems.saveInvRemove) {
                        rc = -1;
                    } else {
                        int32_t delta = prev - targetCount;
                        void *remArgs[] = {&itemId, &delta};
                        ex = NULL;
                        engine.runtime_invoke(daveLiveItems.saveInvRemove, save, remArgs, &ex);
                        rc = ex ? -1 : 0;
                    }
                } else {
                    rc = 0;
                }
                if (rc == 0) {
                    ex = NULL;
                    box = engine.runtime_invoke(daveLiveItems.saveInvCount, save, readArgs, &ex);
                    raw = (!ex && box) ? engine.object_unbox(box) : NULL;
                    if (!raw) {
                        rc = -1;
                    } else {
                        memcpy(&applied, raw, sizeof(applied));
                        *previousOut = prev;
                        *newOut = applied;
                    }
                }
            }
        }
    }

    daveInEditorWrite = prevGuard;
    return rc;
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
    if (daveLiveItems.saveInvAdd && engine.type_is_byref && engine.method_get_param) {
        const Type *p2 = engine.method_get_param(daveLiveItems.saveInvAdd, 2);
        daveLiveItems.saveInvAddArg2IsByref = p2 && engine.type_is_byref(p2);
    }
    daveLiveItems.saveInvRemove = daveFindMethodByNameAndArity(saveCls, "RemoveInventoryItemSaveData", false, 2, intClass);
    daveLiveItems.ingGetCount = daveFindMethodByNameAndArity(ingSaveCls, "get_Count", false, 0, NULL);
    daveLiveItems.ingSetCount = daveFindMethodByNameAndArity(ingSaveCls, "set_Count", false, 1, gameAPI.balance);
    (void)daveFieldOffset(daveLiveItems.dataManager, "<TextDataDic>k__BackingField", &daveLiveItems.dmTextDic);
    (void)daveFieldOffset(daveLiveItems.dataManager, "<PreTextDataDic>k__BackingField", &daveLiveItems.dmPreTextDic);

    daveLiveItems.ingStorage = engine.class_from_name(game, "", "IngredientsStorage");
    daveLiveItems.jungleIngStorage = engine.class_from_name(game, "JDLC", "JungleIngredientStorage");
    if (daveLiveItems.jungleIngStorage) {
        // Internal dictionary field on JDLC.JungleIngredientStorage is "storage" (NOT "m_Dic").
        (void)daveFieldOffset(daveLiveItems.jungleIngStorage, "storage", &daveLiveItems.jungleStorageDicOff);
        daveLiveItems.jungleStorageAdd = daveFindMethodByNameAndArity(daveLiveItems.jungleIngStorage, "Add", false, 2, intClass);
    }
    daveLiveItems.ingData = engine.class_from_name(game, "", "IngredientsData");
    daveLiveItems.placeMain = 0;
    daveLiveItems.placeBranch = 1;
    if (gameAPI.place) {
        int32_t mainVal = 0, branchVal = 1;
        if (enumValue(gameAPI.place, "Main", &mainVal)) daveLiveItems.placeMain = mainVal;
        if (enumValue(gameAPI.place, "Branch", &branchVal)) daveLiveItems.placeBranch = branchVal;
    }
    if (daveLiveItems.ingStorage) {
        if (!daveFieldOffset(daveLiveItems.ingStorage, "m_Dic", &daveLiveItems.storageDicOff) &&
            !daveFieldOffset(daveLiveItems.ingStorage, "m_Ingredients", &daveLiveItems.storageDicOff)) {
            daveLiveItems.storageDicOff = 0x10; // Verified from v1.0.6.790.mac disassembly.
        }
        daveLiveItems.storageAdd = daveFindMethodByNameAndArity(daveLiveItems.ingStorage, "Add", false, 6, intClass);
        daveLiveItems.storageSendNewNotif = daveFindMethodByNameAndArity(daveLiveItems.ingStorage, "SendNewNotifications", false, 0, NULL);
    }
    daveLiveItems.mvStorage = engine.class_from_name(game, "", "MVInventoryItemStorage");
    if (daveLiveItems.mvStorage) {
        daveLiveItems.mvGetCount = daveFindMethodByNameAndArity(daveLiveItems.mvStorage, "GetMVItemCount", false, 1, intClass);
        daveLiveItems.mvUpsert = daveFindMethodByNameAndArity(daveLiveItems.mvStorage, "Upsert", false, 2, intClass);
        daveLiveItems.mvRemove = daveFindMethodByNameAndArity(daveLiveItems.mvStorage, "Remove", false, 2, intClass);
    }
    if (daveLiveItems.ingData) {
        if (!daveFieldOffset(daveLiveItems.ingData, "PlaceTagMask", &daveLiveItems.ingDataMaskOff) &&
            !daveFieldOffset(daveLiveItems.ingData, "m_PlaceTagMask", &daveLiveItems.ingDataMaskOff)) {
            daveLiveItems.ingDataMaskOff = 0x48; // Verified from MoveBranch (0x21bb644).
        }
        daveLiveItems.ingDataGetCount = daveFindMethodByNameAndArity(daveLiveItems.ingData, "GetCount", false, 1, NULL);
        daveLiveItems.ingDataSetCount = daveFindMethodByNameAndArity(daveLiveItems.ingData, "SetCount", false, 2, NULL);
        daveLiveItems.ingDataUpdateSave = daveFindMethodByNameAndArity(daveLiveItems.ingData, "UpdateSaveData", false, 0, NULL);
    }

    daveLiveItems.bound = true;
    daveItemRuntime.listItems = daveLiveListItems;
    daveItemRuntime.setItemCount = daveLiveSetItemCount;
}

#endif
