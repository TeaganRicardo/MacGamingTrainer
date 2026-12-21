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
        int n = snprintf(reply, capacity, "{\"ok\":true,\"action\":\"farm_instant_ripe\",\"count\":%d}", (int)ripened);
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
        const char *p = strstr(req, "\"enabled\"");
        if (!p) return daveSlice3Error(reply, capacity, outLength, "invalid_request");
        p = strchr(p + 9, ':');
        if (!p) return daveSlice3Error(reply, capacity, outLength, "invalid_request");
        ++p;
        while (*p == ' ' || *p == '\t') ++p;
        if (!strncmp(p, "true", 4)) enabled = true;
        else if (!strncmp(p, "false", 5)) enabled = false;
        else return daveSlice3Error(reply, capacity, outLength, "invalid_request");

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
    bool bound;
    Class *farmCoreCls, *farmCellCls;
    const Method *farmWaterAll, *farmGetMap;
    const Method *cellGetHasCrop, *cellSetHarvestable, *cellSetHasWater;
    const Method *cellSetTurn, *cellSetDay;
    const Method *saveBreed, *saveUpdateAreaDate;
    void (*fnWateringCellAll)(void *self, const void *method);
    void (*fnBreed)(void *self, const void *method);
    void (*fnUpdateAreaDate)(void *self, const void *method);
} daveSlice3;

static int daveSlice3LiveFarmWaterAll(void) {
    if (!daveSlice3.bound || !pthread_main_np() || !engine.thread_current()) return -1;
    Object *core = daveSingletonInstance(daveSlice3.farmCoreCls);
    if (!core) return -1;
    if (daveSlice3.farmWaterAll)
        return invoke(daveSlice3.farmWaterAll, core, NULL) ? 0 : -1;
    if (daveSlice3.fnWateringCellAll) {
        daveSlice3.fnWateringCellAll(core, NULL);
        return 0;
    }
    return -1;
}

static void daveSlice3RipenCell(Object *cell) {
    bool yes = true;
    int32_t ripeVal = 99;
    if (daveSlice3.cellSetHasWater) (void)invoke(daveSlice3.cellSetHasWater, cell, (void *[]){&yes});
    if (daveSlice3.cellSetTurn) (void)invoke(daveSlice3.cellSetTurn, cell, (void *[]){&ripeVal});
    if (daveSlice3.cellSetDay) (void)invoke(daveSlice3.cellSetDay, cell, (void *[]){&ripeVal});
    if (daveSlice3.cellSetHarvestable) (void)invoke(daveSlice3.cellSetHarvestable, cell, (void *[]){&yes});
}

static int daveSlice3LiveFarmInstantRipe(int32_t *ripenedOut) {
    if (!daveSlice3.bound || !pthread_main_np() || !engine.thread_current()) return -1;
    Object *core = daveSingletonInstance(daveSlice3.farmCoreCls);
    if (!core || !daveSlice3.farmGetMap) return -1;
    Object *mapObj = call(daveSlice3.farmGetMap, core, NULL);
    if (!mapObj) return -1;

    Class *mapCls = engine.object_get_class(mapObj);
    static const char *const cellFieldNames[] = {"m_FarmableCells", "m_Cells", "cells", "Cells", NULL};
    void *container = NULL;
    for (int i = 0; cellFieldNames[i] && !container; ++i) {
        Field *f = engine.class_get_field_from_name(mapCls, cellFieldNames[i]);
        if (f) container = daveReadPtr(mapObj, engine.field_get_offset(f));
    }
    if (!container) return -1;

    int32_t count = 0;
    const uint8_t *base = NULL;
    int32_t arrLen = 0, total = 0;
    if (!daveDictLayoutCapped(container, &base, &arrLen, &total, 4096, 8192)) {
        void *items = daveReadPtr(container, 0x10);
        int32_t sz = daveReadI32(container, 0x18);
        if (!items || sz < 0 || sz > 4096) return -1;
        for (int32_t i = 0; i < sz; ++i) {
            Object *cell = (Object *)daveReadPtr(items, 0x20 + (size_t)i * sizeof(void *));
            if (!cell || (daveSlice3.farmCellCls && engine.object_get_class(cell) != daveSlice3.farmCellCls)) continue;
            bool hasCrop = true;
            if (daveSlice3.cellGetHasCrop) (void)readValue(daveSlice3.cellGetHasCrop, cell, &hasCrop, sizeof(hasCrop));
            if (!hasCrop) continue;
            daveSlice3RipenCell(cell);
            ++count;
        }
        *ripenedOut = count;
        return 0;
    }

    int seen = 0;
    for (int32_t i = 0; i < arrLen && seen < total; ++i) {
        const uint8_t *e = base + (size_t)i * 24;
        if (daveReadI32(e, 0) < 0) continue;
        Object *cell = (Object *)daveReadPtr(e, 16);
        if (!cell) continue;
        ++seen;
        if (daveSlice3.farmCellCls && engine.object_get_class(cell) != daveSlice3.farmCellCls) continue;
        bool hasCrop = true;
        if (daveSlice3.cellGetHasCrop) (void)readValue(daveSlice3.cellGetHasCrop, cell, &hasCrop, sizeof(hasCrop));
        if (!hasCrop) continue;
        daveSlice3RipenCell(cell);
        ++count;
    }
    *ripenedOut = count;
    return 0;
}

static int daveSlice3LiveFishFarmBreedHatch(void) {
    if (!daveSlice3.bound || !pthread_main_np() || !engine.thread_current()) return -1;
    Object *save = daveLiveSaveData();
    if (!save) return -1;
    bool ok = false;
    if (daveSlice3.saveUpdateAreaDate && engine.method_get_param_count(daveSlice3.saveUpdateAreaDate) == 0)
        ok = invoke(daveSlice3.saveUpdateAreaDate, save, NULL);
    else if (daveSlice3.fnUpdateAreaDate) {
        daveSlice3.fnUpdateAreaDate(save, NULL);
        ok = true;
    }
    if (daveSlice3.saveBreed && engine.method_get_param_count(daveSlice3.saveBreed) == 0)
        ok = invoke(daveSlice3.saveBreed, save, NULL) || ok;
    else if (daveSlice3.fnBreed) {
        daveSlice3.fnBreed(save, NULL);
        ok = true;
    }
    return ok ? 0 : -1;
}

static int daveSlice3LiveFishFarmSetIgnoreDensity(bool enabled) {
    atomic_store_explicit(&daveFishFarmIgnoreDensity, enabled, memory_order_release);
    return 0;
}

static void bindSlice3(const Image *game, const Image *core) {
    memset(&daveSlice3, 0, sizeof(daveSlice3));
    atomic_store_explicit(&daveFishFarmIgnoreDensity, false, memory_order_release);
    Class *saveCls = engine.class_from_name(game, "", "SaveData");
    Class *intClass = engine.class_from_name(core, "System", "Int32");
    Class *boolClass = engine.class_from_name(core, "System", "Boolean");
    daveSlice3.farmCoreCls = engine.class_from_name(game, "Farm", "FarmCore");
    daveSlice3.farmCellCls = engine.class_from_name(game, "Farm", "FarmFarmableCellModel");

    if (saveCls) {
        daveSlice3.saveBreed = daveFindMethodByNameAndArity(saveCls, "Breed", false, 0, NULL);
        daveSlice3.saveUpdateAreaDate = daveFindMethodByNameAndArity(saveCls, "UpdateAreaDate", false, 0, NULL);
    }
    if (daveSlice3.farmCoreCls) {
        daveSlice3.farmWaterAll = daveFindMethodByNameAndArity(daveSlice3.farmCoreCls, "WateringCellAll", false, 0, NULL);
        daveSlice3.farmGetMap = daveFindMethodByNameAndArity(daveSlice3.farmCoreCls, "get_Map", false, 0, NULL);
    }
    if (daveSlice3.farmCellCls && intClass && boolClass) {
        daveSlice3.cellGetHasCrop = daveFindMethodByNameAndArity(daveSlice3.farmCellCls, "get_HasCrop", false, 0, NULL);
        daveSlice3.cellSetHarvestable = daveFindMethodByNameAndArity(daveSlice3.farmCellCls, "set_IsHarvestable", false, 1, boolClass);
        daveSlice3.cellSetHasWater = daveFindMethodByNameAndArity(daveSlice3.farmCellCls, "set_HasWater", false, 1, boolClass);
        daveSlice3.cellSetTurn = daveFindMethodByNameAndArity(daveSlice3.farmCellCls, "set_AccumulatedTurn", false, 1, intClass);
        daveSlice3.cellSetDay = daveFindMethodByNameAndArity(daveSlice3.farmCellCls, "set_AccumulatedDay", false, 1, intClass);
    }

    const struct mach_header_64 *h = findVerifiedGameAssembly();
    if (h) {
        uintptr_t base = (uintptr_t)h;
        daveSlice3.fnWateringCellAll = (void (*)(void *, const void *))(base + 0x00f9f6c4u);
        daveSlice3.fnBreed = (void (*)(void *, const void *))(base + 0x018725c8u);
        daveSlice3.fnUpdateAreaDate = (void (*)(void *, const void *))(base + 0x01871fdcu);
    }

    daveSlice3.bound = true;
    daveSlice3Runtime.farmWaterAll = daveSlice3LiveFarmWaterAll;
    daveSlice3Runtime.farmInstantRipe = daveSlice3LiveFarmInstantRipe;
    daveSlice3Runtime.fishFarmBreedHatch = daveSlice3LiveFishFarmBreedHatch;
    daveSlice3Runtime.fishFarmSetIgnoreDensity = daveSlice3LiveFishFarmSetIgnoreDensity;
}

#endif // MGT_DAVE_SLICE3_LIVE && __APPLE__ && __aarch64__
