#ifndef MGT_DAVE_SLICE3_H
#define MGT_DAVE_SLICE3_H

// Slice 3 live runtime helpers & JSON command dispatcher (v1.0.6.790.mac,
// GameAssembly.dylib ARM64 LC_UUID 4A8F685D-78ED-3F9F-9D02-CA6F9823A2AC).
//
// Dispatched ahead of daveItemCommand() when request->source[0] == '{' and
// cmd is one of the 4 approved controls:
//   - farm_water_all
//   - farm_instant_ripe
//   - fishfarm_breed_hatch
//   - fishfarm_ignore_density

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef struct {
    int (*farmWaterAll)(void);
    int (*farmInstantRipe)(int32_t *ripenedOut);
    int (*fishFarmBreedHatch)(void);
    int (*fishFarmSetIgnoreDensity)(bool enabled);
} DaveSlice3Runtime;

static DaveSlice3Runtime daveSlice3Runtime;

static bool daveSlice3ReadBool(const char *json, size_t len, const char *key, bool *out) {
    if (!json || !key || !out) return false;
    size_t keyLen = strlen(key);
    const char *end = json + len;
    const char *p = json;
    while (p < end) {
        if (*p == '"') {
            const char *ks = ++p;
            while (p < end && *p != '"') {
                if (*p == '\\' && p + 1 < end) p += 2;
                else ++p;
            }
            if (p >= end) return false;
            size_t foundLen = (size_t)(p - ks);
            ++p; // closing quote
            while (p < end && (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n')) ++p;
            if (p < end && *p == ':') {
                ++p;
                while (p < end && (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n')) ++p;
                if (foundLen == keyLen && memcmp(ks, key, keyLen) == 0) {
                    if ((size_t)(end - p) >= 4 && memcmp(p, "true", 4) == 0) {
                        char next = (p + 4 < end) ? p[4] : '\0';
                        if (next == ',' || next == '}' || next == ' ' || next == '\t' || next == '\r' || next == '\n' || next == '\0') {
                            *out = true;
                            return true;
                        }
                        return false;
                    }
                    if ((size_t)(end - p) >= 5 && memcmp(p, "false", 5) == 0) {
                        char next = (p + 5 < end) ? p[5] : '\0';
                        if (next == ',' || next == '}' || next == ' ' || next == '\t' || next == '\r' || next == '\n' || next == '\0') {
                            *out = false;
                            return true;
                        }
                        return false;
                    }
                    return false;
                }
            }
            continue;
        }
        ++p;
    }
    return false;
}

static int daveSlice3Error(char *reply, size_t cap, size_t *outLen, const char *code) {
    int n = snprintf(reply, cap, "{\"ok\":false,\"error\":\"%s\"}", code);
    if (n < 0 || (size_t)n >= cap) return -1;
    *outLen = (size_t)n;
    return 0;
}

// Returns 0 if handled, 1 if not a Slice 3 command, or -1 on framing failure.
static int daveSlice3Command(const uint8_t *source, size_t length, char *reply, size_t capacity, size_t *outLength) {
    if (!source || !reply || !outLength || capacity < 64 || length == 0 || length > 4096)
        return -1;
    char req[4097];
    memcpy(req, source, length);
    req[length] = '\0';

    char cmd[48] = {0};
    if (!daveJsonReadString(req, length, "cmd", cmd, sizeof(cmd)))
        return 1;

    if (!strcmp(cmd, "farm_water_all")) {
        if (!daveSlice3Runtime.farmWaterAll)
            return daveSlice3Error(reply, capacity, outLength, "not_ready");
        if (daveSlice3Runtime.farmWaterAll() != 0)
            return daveSlice3Error(reply, capacity, outLength, "not_ready");
        int n = snprintf(reply, capacity, "{\"ok\":true,\"action\":\"farm_water_all\"}");
        if (n < 0 || (size_t)n >= capacity) return -1;
        *outLength = (size_t)n;
        return 0;
    }

    if (!strcmp(cmd, "farm_instant_ripe")) {
        if (!daveSlice3Runtime.farmInstantRipe)
            return daveSlice3Error(reply, capacity, outLength, "not_ready");
        int32_t ripened = 0;
        if (daveSlice3Runtime.farmInstantRipe(&ripened) != 0)
            return daveSlice3Error(reply, capacity, outLength, "not_ready");
        int n = snprintf(reply, capacity, "{\"ok\":true,\"action\":\"farm_instant_ripe\",\"ripened\":%d}", (int)ripened);
        if (n < 0 || (size_t)n >= capacity) return -1;
        *outLength = (size_t)n;
        return 0;
    }

    if (!strcmp(cmd, "fishfarm_breed_hatch")) {
        if (!daveSlice3Runtime.fishFarmBreedHatch)
            return daveSlice3Error(reply, capacity, outLength, "not_ready");
        if (daveSlice3Runtime.fishFarmBreedHatch() != 0)
            return daveSlice3Error(reply, capacity, outLength, "not_ready");
        int n = snprintf(reply, capacity, "{\"ok\":true,\"action\":\"fishfarm_breed_hatch\"}");
        if (n < 0 || (size_t)n >= capacity) return -1;
        *outLength = (size_t)n;
        return 0;
    }

    if (!strcmp(cmd, "fishfarm_ignore_density")) {
        bool enabled = false;
        if (!daveSlice3ReadBool(req, length, "enabled", &enabled))
            return daveSlice3Error(reply, capacity, outLength, "invalid_request");

        if (!daveSlice3Runtime.fishFarmSetIgnoreDensity)
            return daveSlice3Error(reply, capacity, outLength, "not_ready");
        if (daveSlice3Runtime.fishFarmSetIgnoreDensity(enabled) != 0)
            return daveSlice3Error(reply, capacity, outLength, "not_ready");
        int n = snprintf(reply, capacity,
                         "{\"ok\":true,\"action\":\"fishfarm_ignore_density\",\"enabled\":%s}",
                         enabled ? "true" : "false");
        if (n < 0 || (size_t)n >= capacity) return -1;
        *outLength = (size_t)n;
        return 0;
    }

    return 1;
}

#endif // MGT_DAVE_SLICE3_H

#if defined(MGT_DAVE_SLICE3_LIVE) && defined(__APPLE__) && defined(__aarch64__) && !defined(DAVE_RULE_FIXTURE) && !defined(MGT_MAILBOX_PORTABLE_TEST) && !defined(MGT_MAILBOX_RUNTIME_TEST)

static struct {
    Class *farmCoreCls, *farmCellCls;
    size_t cellMapOff;
    size_t fishFarmSaveOff;
    size_t fishFarmAreaSaveOff;
    const Method *farmWaterAll, *farmGetMap;
    const Method *cellGetHasCrop, *cellSetHarvestable, *cellSetHasWater;
    const Method *saveUpdateAreaDate;
} daveSlice3;

static int daveSlice3LiveFarmWaterAll(void) {
    if (!daveSlice3.farmWaterAll || !daveSlice3.farmCoreCls ||
        !pthread_main_np() || !engine.thread_current()) return -1;
    if (!daveSingletonInstance(daveSlice3.farmCoreCls)) return -1;
    return invoke(daveSlice3.farmWaterAll, NULL, NULL) ? 0 : -1;
}

static void daveSlice3RipenCell(Object *cell) {
    bool yes = true;
    // Set HasWater and IsHarvestable directly instead of writing arbitrary Turn/Day counts.
    if (daveSlice3.cellSetHasWater) (void)invoke(daveSlice3.cellSetHasWater, cell, (void *[]){&yes});
    if (daveSlice3.cellSetHarvestable) (void)invoke(daveSlice3.cellSetHarvestable, cell, (void *[]){&yes});
}

static bool daveSlice3ClassStartsWith(void *obj, const char *prefix) {
    if (!obj || !engine.object_get_class || !engine.class_get_name) return false;
    Class *cls = engine.object_get_class((Object *)obj);
    const char *name = cls ? engine.class_get_name(cls) : NULL;
    return name && strncmp(name, prefix, strlen(prefix)) == 0;
}

static int daveSlice3LiveFarmInstantRipe(int32_t *ripenedOut) {
    if (!daveSlice3.farmCoreCls || !daveSlice3.farmCellCls ||
        !daveSlice3.farmGetMap || !daveSlice3.cellMapOff ||
        !daveSlice3.cellGetHasCrop || !daveSlice3.cellSetHarvestable ||
        !daveSlice3.cellSetHasWater || !pthread_main_np() || !engine.thread_current()) return -1;
    Object *core = daveSingletonInstance(daveSlice3.farmCoreCls);
    if (!core) return -1;
    Object *mapObj = call(daveSlice3.farmGetMap, core, NULL);
    if (!mapObj) return -1;

    void *container = daveReadPtr(mapObj, daveSlice3.cellMapOff);
    if (!container) return -1;

    int32_t count = 0;
    const uint8_t *base = NULL;
    int32_t arrLen = 0, total = 0;
    if (daveSlice3ClassStartsWith(container, "Dictionary`2") &&
        daveDictLayoutCapped(container, &base, &arrLen, &total, 4096, 8192)) {
        int seen = 0;
        for (int32_t i = 0; i < arrLen && seen < total; ++i) {
            const uint8_t *e = base + (size_t)i * 24;
            if (daveReadI32(e, 0) < 0) continue;
            Object *cell = (Object *)daveReadPtr(e, 16);
            if (!cell) continue;
            ++seen;
            if (engine.object_get_class(cell) != daveSlice3.farmCellCls) continue;
            bool hasCrop = false;
            if (daveSlice3.cellGetHasCrop) (void)readValue(daveSlice3.cellGetHasCrop, cell, &hasCrop, sizeof(hasCrop));
            if (!hasCrop) continue;
            daveSlice3RipenCell(cell);
            ++count;
        }
        *ripenedOut = count;
        return 0;
    }

    if (daveSlice3ClassStartsWith(container, "List`1")) {
        void *items = daveReadPtr(container, 0x10);
        int32_t sz = daveReadI32(container, 0x18);
        if (!items || sz < 0 || sz > 4096) return -1;
        for (int32_t i = 0; i < sz; ++i) {
            Object *cell = (Object *)daveReadPtr(items, 0x20 + (size_t)i * sizeof(void *));
            if (!cell || engine.object_get_class(cell) != daveSlice3.farmCellCls) continue;
            bool hasCrop = false;
            if (daveSlice3.cellGetHasCrop) (void)readValue(daveSlice3.cellGetHasCrop, cell, &hasCrop, sizeof(hasCrop));
            if (!hasCrop) continue;
            daveSlice3RipenCell(cell);
            ++count;
        }
        *ripenedOut = count;
        return 0;
    }

    return -1;
}

static int daveSlice3LiveFishFarmBreedHatch(void) {
    if (!daveSlice3.saveUpdateAreaDate || !daveSlice3.fishFarmSaveOff ||
        !daveSlice3.fishFarmAreaSaveOff || !pthread_main_np() || !engine.thread_current()) return -1;
    Object *save = daveLiveSaveData();
    if (!save) return -1;
    void *ffSave = daveReadPtr(save, daveSlice3.fishFarmSaveOff);
    if (!ffSave) return -1;
    void *areas = daveReadPtr(ffSave, daveSlice3.fishFarmAreaSaveOff);
    if (!areas) return -1;
    // Require initialized FishFarm area save entries before calling UpdateAreaDate(false).
    if (daveSlice3ClassStartsWith(areas, "List`1")) {
        if (daveReadI32(areas, 0x18) <= 0) return -1;
    } else if (daveSlice3ClassStartsWith(areas, "Dictionary`2")) {
        if (daveReadI32(areas, 0x20) <= 0) return -1;
    }
    bool isFirstUpdate = false;
    return invoke(daveSlice3.saveUpdateAreaDate, save, (void *[]){&isFirstUpdate}) ? 0 : -1;
}

static int daveSlice3LiveFishFarmSetIgnoreDensity(bool enabled) {
    if (!economy.fishFarmDensityHooked || !origFishFarmGetCurDensity)
        return -1;
    atomic_store_explicit(&economy.fishFarmIgnoreDensity, enabled, memory_order_release);
    return 0;
}

static void bindSlice3(const Image *game, const Image *core) {
    memset(&daveSlice3, 0, sizeof(daveSlice3));
    atomic_store_explicit(&economy.fishFarmIgnoreDensity, false, memory_order_release);
    Class *saveCls = engine.class_from_name(game, "", "SaveData");
    Class *boolClass = engine.class_from_name(core, "System", "Boolean");
    Class *farmMapCls = engine.class_from_name(game, "Farm", "FarmMap");
    daveSlice3.farmCoreCls = engine.class_from_name(game, "Farm", "FarmCore");
    daveSlice3.farmCellCls = engine.class_from_name(game, "Farm", "FarmFarmableCellModel");

    if (farmMapCls) {
        // Verified from global-metadata.dat: Farm.FarmMap field is "m_CellMap".
        (void)daveFieldOffset(farmMapCls, "m_CellMap", &daveSlice3.cellMapOff);
    }
    if (saveCls) {
        // Verified from il2cpp_index.jsonl.gz: SaveData.m_FishFarmSaveData (0xf0).
        (void)daveFieldOffset(saveCls, "m_FishFarmSaveData", &daveSlice3.fishFarmSaveOff);
    }
    Class *ffSaveCls = engine.class_from_name(game, "", "FishFarmSave");
    if (ffSaveCls) {
        // Verified from il2cpp_index.jsonl.gz: FishFarmSave.m_FishFarmAreaSaveData (0x40).
        (void)daveFieldOffset(ffSaveCls, "m_FishFarmAreaSaveData", &daveSlice3.fishFarmAreaSaveOff);
    }
    if (saveCls && boolClass) {
        // Verified from global-metadata.dat: SaveData.UpdateAreaDate(bool isFirstUpdate).
        daveSlice3.saveUpdateAreaDate = daveFindMethodByNameAndArity(saveCls, "UpdateAreaDate", false, 1, boolClass);
    }
    if (daveSlice3.farmCoreCls) {
        // Verified from global-metadata.dat: Farm.FarmCore.WateringCellAll() is static.
        daveSlice3.farmWaterAll = daveFindMethodByNameAndArity(daveSlice3.farmCoreCls, "WateringCellAll", true, 0, NULL);
        daveSlice3.farmGetMap = daveFindMethodByNameAndArity(daveSlice3.farmCoreCls, "get_Map", false, 0, NULL);
    }
    if (daveSlice3.farmCellCls && boolClass) {
        daveSlice3.cellGetHasCrop = daveFindMethodByNameAndArity(daveSlice3.farmCellCls, "get_HasCrop", false, 0, NULL);
        daveSlice3.cellSetHarvestable = daveFindMethodByNameAndArity(daveSlice3.farmCellCls, "set_IsHarvestable", false, 1, boolClass);
        daveSlice3.cellSetHasWater = daveFindMethodByNameAndArity(daveSlice3.farmCellCls, "set_HasWater", false, 1, boolClass);
    }

    daveSlice3Runtime.farmWaterAll = daveSlice3LiveFarmWaterAll;
    daveSlice3Runtime.farmInstantRipe = daveSlice3LiveFarmInstantRipe;
    daveSlice3Runtime.fishFarmBreedHatch = daveSlice3LiveFishFarmBreedHatch;
    daveSlice3Runtime.fishFarmSetIgnoreDensity = daveSlice3LiveFishFarmSetIgnoreDensity;
}

#endif // MGT_DAVE_SLICE3_LIVE && __APPLE__ && __aarch64__
