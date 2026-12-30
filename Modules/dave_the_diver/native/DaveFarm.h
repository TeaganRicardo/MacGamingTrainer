// One-shot work on the farm and the fish farm. Both live on the loaded save, so
// they work from anywhere the save is loaded, not only while standing there.
static struct {
    Class *farm;
    size_t fieldType, crop, water, level, ripe, damaged;
    const Method *save, *map, *waterMap, *waterAll, *setLevel, *setRipe;
    const Method *breed, *fishCount;
} farm;

// Constants of Farm.FieldType, FarmFarmableCellModel and FarmCore.
enum { DRY_FIELD = 2, RIPE_LEVEL = 3, WEED = 11010011 };

typedef bool (*CropVisitor)(Object *cell, int32_t field, uint32_t *changed);

// Every planted crop. Damaged crops and weeds need clearing, not growing.
static bool eachCrop(Object *save, CropVisitor visit, uint32_t *changed) {
    Object *fields = member(call(farm.save, save, NULL), "FarmFields", NULL);
    if (!fields) return false;
    const uint8_t *list;
    int32_t count;
    peek(fields, 0x10, &list, sizeof(list));
    peek(fields, 0x18, &count, sizeof(count));
    if (!list || !arrayFits(list, count)) return count == 0;
    for (int32_t i = 0; i < count; ++i) {
        Object *field;
        int32_t kind;
        Table cells;
        peek(list, 0x20 + 8 * (size_t)i, &field, sizeof(field));
        if (!field) continue;
        peek(field, farm.fieldType, &kind, sizeof(kind));
        if (!openTable(member(field, "m_CellModels", NULL), &cells)) return false;
        for (int32_t n = 0; n < cells.count; ++n) {
            if (!usedEntry(&cells, n)) continue;
            Object *cell = cells.entries[n].value;
            int32_t crop;
            uint8_t damaged;
            peek(cell, farm.crop, &crop, sizeof(crop));
            peek(cell, farm.damaged, &damaged, sizeof(damaged));
            if (crop > 0 && crop != WEED && !damaged && !visit(cell, kind, changed)) return false;
        }
    }
    return true;
}

static bool countDry(Object *cell, int32_t field, uint32_t *changed) {
    uint8_t water;
    peek(cell, farm.water, &water, sizeof(water));
    if (field == DRY_FIELD && !water) ++*changed;
    return true;
}

static bool countUnripe(Object *cell, int32_t field, uint32_t *changed) {
    (void)field;
    uint8_t ripe;
    peek(cell, farm.ripe, &ripe, sizeof(ripe));
    if (!ripe) ++*changed;
    return true;
}

static bool ripen(Object *cell, int32_t field, uint32_t *changed) {
    (void)field;
    uint8_t ripe;
    int32_t level = RIPE_LEVEL;
    bool yes = true;
    peek(cell, farm.ripe, &ripe, sizeof(ripe));
    if (ripe) return true;
    if (!setValue(farm.setLevel, cell, &level) || !setValue(farm.setRipe, cell, &yes)) return false;
    peek(cell, farm.level, &level, sizeof(level));
    peek(cell, farm.ripe, &ripe, sizeof(ripe));
    if (level != RIPE_LEVEL || !ripe) return false;
    ++*changed;
    return true;
}

static int waterCrops(Object *save, uint32_t *changed) {
    uint32_t before = 0, after = 0;
    if (!eachCrop(save, countDry, &before)) return 1;
    if (!before) return 0;
    // On the farm, the map waters the soil the player sees as well.
    Object *core = existing(farm.farm), *map = core ? call(farm.map, core, NULL) : NULL;
    bool done = map ? invoke(farm.waterMap, map, NULL) : invoke(farm.waterAll, NULL, NULL);
    if (!done || !eachCrop(save, countDry, &after) || after > before) return -1;
    *changed = before - after;
    return 0;
}

// Reading every crop first tells a refusal from a change that stopped halfway.
static int ripenCrops(Object *save, uint32_t *changed) {
    uint32_t unripe = 0;
    if (!eachCrop(save, countUnripe, &unripe)) return 1;
    return !unripe || eachCrop(save, ripen, changed) ? 0 : -1;
}

static bool countFish(Object *save, int32_t *areas, int32_t *fish) {
    Table table;
    *areas = *fish = 0;
    if (!openTable(member(member(save, "m_FishFarmSaveData", NULL), "m_FishFarmAreaSaveData", NULL), &table))
        return false;
    for (int32_t i = 0; i < table.count; ++i) {
        int32_t count;
        if (!usedEntry(&table, i)) continue;
        if (!readValue(farm.fishCount, table.entries[i].value, &count, sizeof(count))) return false;
        ++*areas;
        *fish += count;
    }
    return true;
}

// The game's own daily update of every open tank: fish breed, roe matures and
// hatches. The calendar does not move.
static int breedFish(Object *save, uint32_t *changed) {
    int32_t areas, before, after;
    bool first = false;
    if (!countFish(save, &areas, &before) || !areas) return 1;
    if (!invoke(farm.breed, save, (void *[]){&first}) || !countFish(save, &areas, &after) || after < before) return -1;
    *changed = (uint32_t)(after - before);
    return 0;
}

static bool cropsBound(void) {
    return verifiedAssembly && farm.save && farm.map && farm.waterMap && farm.waterAll && farm.setLevel && farm.setRipe &&
           farm.fieldType && farm.crop && farm.water && farm.level && farm.ripe && farm.damaged;
}

static int runFarm(DaveRun action, uint32_t *changed) {
    Object *save = currentRoom() != NONE ? loadedSave(NULL) : NULL;
    *changed = 0;
    if (!save) return 1;
    if (action == BREED_FISH) return verifiedAssembly && farm.breed ? breedFish(save, changed) : 1;
    if (!cropsBound()) return 1;
    if (action == WATER_CROPS) return waterCrops(save, changed);
    return action == RIPEN_CROPS ? ripenCrops(save, changed) : 1;
}

static void readActions(DaveFrame *f) {
    Object *save = verifiedAssembly ? loadedSave(NULL) : NULL;
    if (!save) return;
    f->actions |= DAVE_STORAGE;
    int32_t count = 0, fish;
    Object *fields = cropsBound() ? member(call(farm.save, save, NULL), "FarmFields", NULL) : NULL;
    if (fields) peek(fields, 0x18, &count, sizeof(count));
    if (count > 0) f->actions |= DAVE_CROPS;
    if (farm.breed && countFish(save, &count, &fish) && count > 0) f->actions |= DAVE_BREEDING;
}

static void bindFarm(const Image *game) {
    const Activity *a = &gameAPI;
    Class *save = engine.class_from_name(game, "", "SaveData");
    Class *farmSave = nestedClass(save, "FarmSave"), *field = nestedClass(farmSave, "FarmableFieldModel");
    Class *cell = engine.class_from_name(game, "Farm", "FarmFarmableCellModel");
    Class *map = engine.class_from_name(game, "Farm", "FarmMap");
    Class *kind = engine.class_from_name(game, "Farm", "FieldType");
    Class *area = nestedClass(save, "FishFarmAreaSave");
    farm.farm = engine.class_from_name(game, "Farm", "FarmCore");
    farm.save = method(save, "GetFarmSave", false, farmSave, NULL);
    farm.map = method(farm.farm, "get_Map", false, map, NULL);
    farm.waterMap = method(map, "WaterAllCellAndRefresh", false, a->empty, NULL);
    farm.waterAll = method(farm.farm, "WateringCellAll", true, a->empty, NULL);
    farm.setLevel = method(cell, "set_Level", false, a->empty, a->integer);
    farm.setRipe = method(cell, "set_IsHarvestable", false, a->empty, a->boolean);
    farm.fieldType = offsetOf(field, "<FieldType>k__BackingField", kind);
    farm.crop = offsetOf(cell, "m_CropID", a->integer);
    farm.water = offsetOf(cell, "m_HasWater", a->boolean);
    farm.level = offsetOf(cell, "m_Level", a->integer);
    farm.ripe = offsetOf(cell, "m_IsHarvestable", a->boolean);
    farm.damaged = offsetOf(cell, "m_IsDamaged", a->boolean);
    farm.fishCount = method(area, "get_TotalFishCount", false, a->integer, NULL);
    farm.breed = farm.fishCount ? method(save, "UpdateAreaDate", false, a->empty, a->boolean) : NULL;
}
