// A loaded save laid out like the supported build: dictionaries, arrays and
// lists that the adapter reads in place. Bind by name and signature first.
#include <stddef.h>
#include "../../native/DaveItems.h"
#include "../../native/DaveFarm.h"

typedef struct { Class *type; void *monitor, *bounds; uint64_t length; TableEntry entries[6]; } Entries;
typedef struct { Class *type; void *monitor, *buckets; Entries *entries; int32_t count; } Dictionary;
typedef struct { Class *type; void *monitor, *bounds; uint64_t length; int32_t at[2]; } Places;
typedef struct { Class *type; void *monitor; int32_t count, id; Places *counts; } Row;
typedef struct { Class *type; void *monitor; Dictionary *table; uint8_t loaded; } Storage;
typedef struct { Class *type; void *monitor; Dictionary *ingredients, *items; } Village;
typedef struct { Class *type; void *monitor; int32_t crop, level; uint8_t water, ripe, damaged; } Cell;
typedef struct { Class *type; void *monitor; int32_t kind; Dictionary *cells; } Plot;
typedef struct { Class *type; void *monitor, *bounds; uint64_t length; Plot *at[2]; } Plots;
typedef struct { Class *type; void *monitor; Plots *items; int32_t count; } PlotList;
typedef struct { Class *type; void *monitor; PlotList *fields; } Farm;
typedef struct { Class *type; void *monitor; Dictionary *areas; } Tanks;
typedef struct { Class *type; void *monitor; Dictionary *slots; Village *village; Tanks *tanks; } Save;
_Static_assert(offsetof(Entries, entries) == 0x20 && offsetof(Dictionary, entries) == 0x18 &&
               offsetof(Dictionary, count) == 0x20 && offsetof(PlotList, items) == 0x10 &&
               offsetof(PlotList, count) == 0x18, "fixture layout differs from the game's");

static Class saveType, slotRow, placesRow, seaRow, villageType, jungleRow, itemRow, reference, text, action;
static Class farmType, plotType, plotKind, cellType, mapType, tankType, areaType, listType;
enum { SYSTEM, MAIN_STORE, SEA_STORE, JUNGLE_STORE, FARM_CORE, SINGLETONS };
static Class single[SINGLETONS], singleParent[SINGLETONS];
static bool present[SINGLETONS] = {true, true, true, true, false};

static Row rows[STORE_COUNT][3];
static Places places[3];
static Entries entries[STORE_COUNT + 3];
static Dictionary tables[STORE_COUNT + 3];
static Cell cells[2][4];
static Plot plots[2];
static Plots plotArray;
static PlotList plotList;
static Farm fields;
static Tanks tanks;
static Village village;
static Save saved;
static Storage mainStore, seaStore, jungleStore, systemObject, farmObject, mapObject;

#define FIELD(owner, name, type, holder, member) {&owner, name, {&type}, offsetof(holder, member)}
static struct { Class *owner; const char *name; Field field; size_t offset; } saveFields[] = {
    FIELD(single[MAIN_STORE], "m_IsLoaded", boolean, Storage, loaded),
    FIELD(single[MAIN_STORE], "m_Storage", reference, Storage, table),
    FIELD(single[SEA_STORE], "mvInvenStorage", reference, Storage, table),
    FIELD(placesRow, "counts", reference, Row, counts),
    FIELD(seaRow, "count", integer, Row, count),
    FIELD(jungleRow, "count", integer, Row, count),
    FIELD(itemRow, "count", integer, Row, count),
    FIELD(saveType, "m_InventoryItemSlotData", reference, Save, slots),
    FIELD(saveType, "m_JDLCContents", reference, Save, village),
    FIELD(saveType, "m_FishFarmSaveData", reference, Save, tanks),
    FIELD(villageType, "jungleIngredientsSave", reference, Village, ingredients),
    FIELD(villageType, "m_JungleVilInvenData", reference, Village, items),
    FIELD(tankType, "m_FishFarmAreaSaveData", reference, Tanks, areas),
    FIELD(farmType, "FarmFields", reference, Farm, fields),
    FIELD(plotType, "<FieldType>k__BackingField", plotKind, Plot, kind),
    FIELD(plotType, "m_CellModels", reference, Plot, cells),
    FIELD(cellType, "m_CropID", integer, Cell, crop), FIELD(cellType, "m_Level", integer, Cell, level),
    FIELD(cellType, "m_HasWater", boolean, Cell, water), FIELD(cellType, "m_IsHarvestable", boolean, Cell, ripe),
    FIELD(cellType, "m_IsDamaged", boolean, Cell, damaged),
};
#undef FIELD
static Field *saveField(Class *owner, const char *key) {
    for (size_t i = 0; i < sizeof(saveFields) / sizeof(*saveFields); ++i)
        if (saveFields[i].owner == owner && !strcmp(saveFields[i].name, key)) return &saveFields[i].field;
    return NULL;
}
static size_t saveOffset(Field *field) {
    return *(size_t *)(void *)((uint8_t *)field + sizeof(*field));
}
static Object *saveMember(Field *field, Object *owner) {
    const uint8_t *at = (const uint8_t *)owner + saveOffset(field);
    if (field->type == &boolean) return number(&boolean, *at);
    return *(Object *const *)(const void *)at;
}

#define SINGLE(i) {&singleParent[i], "get_hasInstance", &boolean, 0, {}, true}, \
                  {&singleParent[i], "get_Instance", &single[i], 0, {}, true}
static Method saveMethods[] = {
    SINGLE(SYSTEM), SINGLE(MAIN_STORE), SINGLE(SEA_STORE), SINGLE(JUNGLE_STORE), SINGLE(FARM_CORE),
    {&slotRow, "get_ItemID", &balance, 0, {}, false}, {&slotRow, "get_TotalCount", &balance, 0, {}, false},
    {&single[JUNGLE_STORE], "GetIngredientsCount", &integer, 1, {&integer}, false},
    {&single[MAIN_STORE], "AddIngredients", &empty, 3, {&integer, &integer, &placeType}, false},
    {&single[MAIN_STORE], "Decrease", &integer, 3, {&integer, &integer, &boolean}, false}, // Another overload.
    {&single[MAIN_STORE], "Decrease", &integer, 4, {&integer, &placeType, &integer, &boolean}, false},
    {&saveType, "AddInventoryItemSaveData", &text, 3, {&integer, &integer, &action}, false},
    {&saveType, "RemoveInventoryItemSaveData", &integer, 2, {&reference, &integer}, false}, // Another overload.
    {&saveType, "RemoveInventoryItemSaveData", &integer, 2, {&integer, &integer}, false},
    {&single[SEA_STORE], "Upsert", &empty, 2, {&integer, &integer}, false},
    {&single[SEA_STORE], "Remove", &empty, 2, {&integer, &integer}, false},
    {&single[JUNGLE_STORE], "AddIngredients", &empty, 2, {&integer, &integer}, false},
    {&single[JUNGLE_STORE], "Decrease", &integer, 4, {&integer, &integer, &boolean, &boolean}, false},
    {&villageType, "AddJungleVilItemSaveData", &empty, 6,
        {&integer, &integer, &text, &boolean, &boolean, &boolean}, false},
    {&villageType, "RemoveJungleVilItemSaveData", &integer, 3, {&integer, &integer, &boolean}, false},
    {&saveType, "GetFarmSave", &farmType, 0, {}, false},
    {&single[FARM_CORE], "get_Map", &mapType, 0, {}, false},
    {&mapType, "WaterAllCellAndRefresh", &empty, 0, {}, false},
    {&single[FARM_CORE], "WateringCellAll", &empty, 0, {}, true},
    {&cellType, "set_Level", &empty, 1, {&integer}, false},
    {&cellType, "set_IsHarvestable", &empty, 1, {&boolean}, false},
    {&areaType, "get_TotalFishCount", &integer, 0, {}, false},
    {&saveType, "UpdateAreaDate", &empty, 1, {&boolean}, false},
};
#undef SINGLE
static const Method *saveMethod(Class *type, void **cursor) {
    size_t i = (uintptr_t)*cursor;
    while (i < sizeof(saveMethods) / sizeof(*saveMethods)) {
        const Method *m = &saveMethods[i++];
        *cursor = (void *)i;
        if (m->owner == type) return m;
    }
    return NULL;
}
static Class *saveParent(Class *type) {
    return type >= single && type < single + SINGLETONS ? &singleParent[type - single] : NULL;
}
static Class *saveClass(const Image *image, const char *ns, const char *key) {
    (void)image;
    static const struct { const char *ns, *name; Class *type; } classes[] = {
        {"System", "String", &text}, {"System", "Action", &action},
        {"", "SaveData", &saveType}, {"", "InventoryItemSlotSave", &slotRow}, {"", "IngredientsData", &placesRow},
        {"", "MVInventoryItemData", &seaRow}, {"JDLC", "SaveDataJungle", &villageType},
        {"", "IngredientsStorage", &single[MAIN_STORE]}, {"", "MVInventoryItemStorage", &single[SEA_STORE]},
        {"JDLC", "JungleIngredientStorage", &single[JUNGLE_STORE]}, {"JDLC", "JungleIngredientsSave", &jungleRow},
        {"JDLC", "JungleInventorySlotSave", &itemRow}, {"Farm", "FarmFarmableCellModel", &cellType},
        {"Farm", "FarmMap", &mapType}, {"Farm", "FieldType", &plotKind}, {"Farm", "FarmCore", &single[FARM_CORE]},
    };
    for (size_t i = 0; i < sizeof(classes) / sizeof(*classes); i++)
        if (!strcmp(classes[i].ns, ns) && !strcmp(classes[i].name, key)) return classes[i].type;
    return NULL;
}
static Class *saveNested(Class *owner, void **cursor) {
    size_t i = (uintptr_t)*cursor;
    *cursor = (void *)(i + 1);
    if (owner == &saveType && i < 2) return i ? &areaType : &farmType;
    return owner == &farmType && !i ? &plotType : NULL;
}
static const char *saveNestedName(Class *type) {
    return type == &farmType ? "FarmSave" : type == &areaType ? "FishFarmAreaSave" : "FarmableFieldModel";
}

static bool saveReady = true, keepCount, throwAfter;
static int32_t workingCopy, spawn;
static unsigned gameCalls, mapWaters;
static Cell *stubborn;
static Method saveGetter, loadedGetter;

// Amounts live in the first row of their item. Inventory stacks stop at 99.
static void changeCount(DaveStore store, int32_t id, int32_t change, Exception **error) {
    static int fault;
    ++gameCalls;
    for (unsigned i = 0; i < 3 && !keepCount; ++i) {
        if (rows[store][i].id != id) continue;
        int32_t *count = store == STORE_INGREDIENTS ? &places[i].at[gameAPI.main] : &rows[store][i].count;
        *count += change;
        if (store == STORE_INVENTORY && *count > 99) *count = 99;
        break;
    }
    if (throwAfter) *error = (Exception *)(void *)&fault;
}
static void waterEverything(void) {
    for (unsigned i = 0; i < 8; ++i) if (cells[i / 4][i % 4].crop) cells[i / 4][i % 4].water = 1;
}

static Object *saveDispatch(const Method *m, void *target, void **args, Exception **error) {
    if (m == &saveGetter) return (Object *)&saved;
    if (m == &loadedGetter) return number(&boolean, saveReady);
    if (m == gameAPI.toInt) return number(&integer, *(int32_t *)args[0]);
    if (m->owner >= singleParent && m->owner < singleParent + SINGLETONS) {
        static Storage *const objects[] = {&systemObject, &mainStore, &seaStore, &jungleStore, &farmObject};
        size_t i = (size_t)(m->owner - singleParent);
        return m->result == &boolean ? number(&boolean, present[i]) : (Object *)objects[i];
    }
    if (m->owner == &slotRow)
        return number(&balance, !strcmp(m->name, "get_ItemID") ? ((Row *)target)->id : ((Row *)target)->count);
    if (!strcmp(m->name, "GetIngredientsCount")) return number(&integer, workingCopy);
    if (m->owner == &cellType) {
        Cell *cell = target;
        if (cell == stubborn) return NULL;
        if (!strcmp(m->name, "set_Level")) cell->level = *(int32_t *)args[0];
        else cell->ripe = *(bool *)args[0];
        return NULL;
    }
    if (m->result == &farmType) return (Object *)&fields;
    if (m->result == &mapType) { assert(target == &farmObject); return (Object *)&mapObject; }
    if (!strcmp(m->name, "WaterAllCellAndRefresh")) { assert(target == &mapObject); ++mapWaters; waterEverything(); return NULL; }
    if (!strcmp(m->name, "WateringCellAll")) { assert(!target); waterEverything(); return NULL; }
    if (m->owner == &areaType) return number(&integer, ((Row *)target)->count);
    if (!strcmp(m->name, "UpdateAreaDate")) {
        assert(target == &saved && !*(bool *)args[0]);
        rows[STORE_SEA_PEOPLE][2].count += spawn;
        return NULL;
    }
    int32_t id = *(int32_t *)args[0], count = *(int32_t *)args[1];
    if (m->owner == &single[MAIN_STORE]) {
        bool add = m->arity == 3;
        assert(target == &mainStore && *(int32_t *)args[add ? 2 : 1] == gameAPI.main);
        if (!add) { count = -*(int32_t *)args[2]; assert(*(bool *)args[3]); }
        changeCount(STORE_INGREDIENTS, id, count, error);
    } else if (m->owner == &saveType) {
        assert(target == &saved && (m->arity == 2 || !args[2]));
        changeCount(STORE_INVENTORY, id, m->arity == 2 ? -count : count, error);
    } else if (m->owner == &single[SEA_STORE]) {
        assert(target == &seaStore);
        changeCount(STORE_SEA_PEOPLE, id, !strcmp(m->name, "Remove") ? -count : count, error);
    } else if (m->owner == &single[JUNGLE_STORE]) {
        assert(target == &jungleStore && (m->arity == 2 || (*(bool *)args[2] && !*(bool *)args[3])));
        changeCount(STORE_JUNGLE_INGREDIENTS, id, m->arity == 2 ? count : -count, error);
    } else {
        assert(m->owner == &villageType && target == &village);
        assert(m->arity == 3 ? !*(bool *)args[2] : !args[2] && !*(bool *)args[3] && !*(bool *)args[4] && !*(bool *)args[5]);
        changeCount(STORE_JUNGLE_ITEMS, id, m->arity == 3 ? -count : count, error);
    }
    return NULL;
}

static Dictionary *fill(unsigned index, void *const values[], const int32_t keys[], unsigned count) {
    entries[index].length = 6;
    for (unsigned i = 0; i < count; ++i)
        entries[index].entries[i] = (TableEntry){.hash = values[i] ? keys[i] : -1, .id = keys[i], .value = values[i]};
    tables[index] = (Dictionary){.type = &reference, .entries = &entries[index], .count = (int32_t)count};
    return &tables[index];
}

static void loadSave(void) {
    static Class *const rowTypes[] = {&placesRow, &slotRow, &seaRow, &jungleRow, &itemRow};
    static const int32_t ids[STORE_COUNT][3] = {
        {1023001, 1023003, 1023004}, {1015001, 1015001, 1015002}, {41015001, 41015002, 0},
        {410220110, 410220111, 0}, {410310001, 410310002, 0}
    };
    static const int32_t amounts[STORE_COUNT][3] = {{12, 0, 4}, {99, 5, 1}, {3, 0, 8}, {7, 1, 0}, {2, 1, 0}};
    for (unsigned s = 0; s < STORE_COUNT; ++s) {
        void *values[3];
        int32_t keys[3];
        for (unsigned i = 0; i < 3; ++i) {
            rows[s][i] = (Row){.type = rowTypes[s], .count = amounts[s][i], .id = ids[s][i], .counts = &places[i]};
            // Inventory rows are keyed by slot. The last row of the other stores is a free entry.
            values[i] = s <= STORE_INVENTORY || i < 2 ? &rows[s][i] : NULL;
            keys[i] = s == STORE_INVENTORY ? (int32_t)i + 1 : ids[s][i];
            if (s == STORE_INGREDIENTS) places[i] = (Places){.type = &reference, .length = 2, .at = {-1, amounts[s][i]}};
        }
        fill(s, values, keys, 3);
    }
    systemObject.type = &single[SYSTEM];
    mainStore = (Storage){.type = &single[MAIN_STORE], .table = &tables[STORE_INGREDIENTS], .loaded = 1};
    seaStore = (Storage){.type = &single[SEA_STORE], .table = &tables[STORE_SEA_PEOPLE]};
    jungleStore.type = &single[JUNGLE_STORE];
    farmObject.type = &single[FARM_CORE];
    mapObject.type = &mapType;
    village = (Village){.type = &villageType, .ingredients = &tables[STORE_JUNGLE_INGREDIENTS],
                        .items = &tables[STORE_JUNGLE_ITEMS]};
    // Dry soil: a dry crop, a damaged one, a weed and an empty cell. Paddy: a
    // growing crop without its own water, and a ripe one.
    static const Cell planted[2][4] = {
        {{.crop = 11010001, .level = 1}, {.crop = 11010001, .level = 1, .damaged = 1}, {.crop = 11010011, .level = 1}, {.crop = 0}},
        {{.crop = 11010005, .level = 2}, {.crop = 11010005, .level = 3, .ripe = 1}, {.crop = 11010001, .level = 2, .water = 1}, {.crop = 0}},
    };
    plotArray = (Plots){.type = &reference, .length = 2, .at = {&plots[0], &plots[1]}};
    for (unsigned p = 0; p < 2; ++p) {
        void *values[4];
        const int32_t keys[] = {1, 2, 3, 4};
        for (unsigned i = 0; i < 4; ++i) {
            cells[p][i] = planted[p][i];
            cells[p][i].type = &cellType;
            values[i] = &cells[p][i];
        }
        plots[p] = (Plot){.type = &plotType, .kind = p ? 3 : DRY_FIELD, .cells = fill(STORE_COUNT + p, values, keys, 4)};
    }
    plotList = (PlotList){.type = &listType, .items = &plotArray, .count = 2};
    fields = (Farm){.type = &farmType, .fields = &plotList};
    rows[STORE_SEA_PEOPLE][2].type = &areaType; // The free entry doubles as an open tank with 8 fish.
    tanks = (Tanks){.type = &tankType,
                    .areas = fill(STORE_COUNT + 2, (void *[]){&rows[STORE_SEA_PEOPLE][2]}, (int32_t[]){1}, 1)};
    saved = (Save){.type = &saveType, .slots = &tables[STORE_INVENTORY], .village = &village, .tanks = &tanks};
    workingCopy = 7;
}

static int setOne(DaveStore store, int32_t id, int32_t wanted, int32_t kept) {
    int32_t before, after = -1;
    int result = setStock((DaveStock){(uint32_t)store, id, wanted}, &before, &after);
    if (!result) assert(after == kept);
    return result;
}

static void ownedItems(void) {
    static DaveStock found[9];
    unsigned count;
    loadSave();
    // Two stacks of one item are one entry. Empty and free entries are left out.
    assert(readCounts(found, 9, &count) == 31 && count == 9);
    assert(found[0].id == 1023001 && found[0].count == 12 && found[1].id == 1023004 && found[1].count == 4);
    assert(found[2].store == STORE_INVENTORY && found[2].id == 1015001 && found[2].count == 104 && found[3].count == 1);
    assert(found[4].store == STORE_SEA_PEOPLE && found[4].id == 41015001 && found[4].count == 3);
    // A store that does not fit is left out whole, never cut short.
    assert(readCounts(found, 8, &count) == 15 && count == 7);
    mainStore.loaded = 0;
    present[JUNGLE_STORE] = false;
    assert(readCounts(found, 9, &count) == (31 & ~(1 << STORE_INGREDIENTS | 1 << STORE_JUNGLE_INGREDIENTS)));
    assert(setOne(STORE_INGREDIENTS, 1023001, 5, 5) == 1 && setOne(STORE_JUNGLE_INGREDIENTS, 410220110, 5, 5) == 1);
    mainStore.loaded = 1;
    present[JUNGLE_STORE] = true;
    tables[STORE_JUNGLE_ITEMS].count = 7; // More entries than the array holds.
    assert(readCounts(found, 9, &count) == (31 & ~(1 << STORE_JUNGLE_ITEMS)));
    tables[STORE_JUNGLE_ITEMS].count = 3;
    saveReady = false;
    assert(!readCounts(found, 9, &count) && !count && setOne(STORE_INVENTORY, 1015002, 5, 5) == 1);
    saveReady = true;
    verifiedAssembly = false;
    assert(!readCounts(found, 9, &count) && setOne(STORE_INVENTORY, 1015002, 5, 5) == 1 && !gameCalls);
    verifiedAssembly = true;

    static const int32_t ids[] = {1023001, 1015002, 41015001, 410220110, 410310001};
    for (DaveStore store = 0; store < STORE_COUNT; ++store) {
        assert(!setOne(store, ids[store], 40, 40));
        workingCopy = 40;
        assert(!setOne(store, ids[store], 40, 40) && !setOne(store, ids[store], 0, 0));
        workingCopy = 7;
    }
    assert(gameCalls == 2 * STORE_COUNT && places[0].at[0] == -1); // The branch keeps its own stock.
    assert(!setOne(STORE_INVENTORY, 1015002, 5000, 99));
    unsigned calls = gameCalls;
    loadSave();
    workingCopy = 6; // The restaurant's copy is behind the save.
    assert(setOne(STORE_JUNGLE_INGREDIENTS, 410220110, 9, 9) == 1 && gameCalls == calls);
    keepCount = true;
    assert(setOne(STORE_SEA_PEOPLE, 41015001, 9, 9) == 1 && gameCalls == calls + 1);
    keepCount = false;
    throwAfter = true;
    assert(setOne(STORE_SEA_PEOPLE, 41015001, 9, 9) == -1);
    throwAfter = false;
}

static void farmWork(void) {
    uint32_t changed;
    DaveFrame f = {0};
    loadSave();
    readActions(&f);
    assert(f.actions == (DAVE_STORAGE | DAVE_CROPS | DAVE_BREEDING));
    assert(!runFarm(WATER_CROPS, &changed) && changed == 1 && cells[0][0].water && !mapWaters);
    assert(!runFarm(WATER_CROPS, &changed) && !changed && !mapWaters);
    loadSave();
    present[FARM_CORE] = true; // Standing on the farm refreshes the visible soil as well.
    assert(!runFarm(WATER_CROPS, &changed) && changed == 1 && mapWaters == 1);
    assert(!runFarm(RIPEN_CROPS, &changed) && changed == 3);
    assert(cells[0][0].ripe && cells[0][0].level == RIPE_LEVEL && cells[1][0].ripe && cells[1][2].ripe);
    assert(!cells[0][1].ripe && !cells[0][2].ripe && !cells[0][3].ripe && cells[0][1].level == 1);
    assert(!runFarm(RIPEN_CROPS, &changed) && !changed);
    loadSave();
    stubborn = &cells[1][0]; // The first plot has already ripened.
    assert(runFarm(RIPEN_CROPS, &changed) == -1 && cells[0][0].ripe);
    stubborn = NULL;
    loadSave();
    int32_t planted = plotList.count;
    plotList.count = -1; // An unreadable farm is refused before any crop changes.
    assert(runFarm(RIPEN_CROPS, &changed) == 1 && !changed && !cells[0][0].ripe);
    plotList.count = planted;
    spawn = 5;
    assert(!runFarm(BREED_FISH, &changed) && changed == 5);
    tables[STORE_COUNT + 2].count = 0;
    spawn = 1;
    assert(runFarm(BREED_FISH, &changed) == 1 && rows[STORE_SEA_PEOPLE][2].count == 13);
    plotList.count = 0;
    f.actions = 0;
    readActions(&f);
    assert(f.actions == DAVE_STORAGE);
    saveReady = false;
    f.actions = 0;
    readActions(&f);
    assert(!f.actions && runFarm(RIPEN_CROPS, &changed) == 1);
    saveReady = true;
}

static void gains(void) {
    assert(scaledGain(3, 1.5f) == 5 && scaledGain(0, 5) == 0 && scaledGain(-3, 5) == -3 && scaledGain(7, 1) == 7);
    assert(scaledGain(INT32_MAX, 100) == INT32_MAX && scaledGain(1, 1.1f) == 1);
    // The game's Items row: a material (6) is a supply. Unique boss meat, a key item,
    // an insect and jungle gold are not. A farm row is a seed (17) or a plot (16).
    struct { uint8_t head[0x38]; int32_t type; uint8_t rest[0x34]; int32_t most; } row = {0};
    static const int32_t kinds[][3] = {
        {6, 9999, true}, {4, 1, false}, {10, 9999, false}, {50, 9999, false}, {41, 9999, false}, {8, 9999, false},
    };
    for (size_t i = 0; i < sizeof(kinds) / sizeof(*kinds); ++i) {
        row.type = kinds[i][0], row.most = kinds[i][1];
        assert(ordinarySupply(&row, false) == kinds[i][2]);
    }
    row.type = 17;
    assert(ordinarySupply(&row, true));
    row.type = 16;
    assert(!ordinarySupply(&row, true));
    DaveFrame f = {0};
    economy.hooked = DAVE_MONEY_MULT | DAVE_ITEM_MULT | DAVE_PERFECT_SERVICE;
    shareRules(DAVE_MONEY_MULT | DAVE_NO_CONSUME | DAVE_DENSITY, 2, 3);
    readSharedRules(&f);
    assert(f.sharable == economy.hooked && f.shared == DAVE_MONEY_MULT && f.moneyRate == 2 && f.itemRate == 1);
    assert(!atomic_load(&economy.noConsume) && !atomic_load(&economy.ignoreDensity));
    shareRules(0, 5, 5);
    readSharedRules(&f);
    assert(!f.shared && f.moneyRate == 1 && f.itemRate == 1);
    blockedRules = 0;
    Scene scene = {0};
    f = (DaveFrame){.actor = 9, .profile = 1, .region = RESTAURANT};
    for (unsigned i = 0; i < RULE_COUNT; ++i) simulated[i] = rules[i].original;
    readPerfectService(&f);
    assert(f.supported & DAVE_PERFECT_SERVICE && applyEffects(&scene, f, DAVE_PERFECT_SERVICE));
    assert(atomic_load(&economy.perfectService) && simulated[RULE_COUNT - 1] == 0xd65f03c0);
    f.actor = 10; // Leaving the restaurant restores the rating and the extra like together.
    f.region = DIVING;
    assert(applyEffects(&scene, f, 0) && !atomic_load(&economy.perfectService));
    for (unsigned i = 0; i < RULE_COUNT; ++i) assert(simulated[i] == rules[i].original);
}

static void storeBindings(void) {
    prepare();
    engine.class_from_name = saveClass;
    engine.class_get_field_from_name = saveField;
    engine.field_get_offset = saveOffset;
    engine.field_get_value_object = saveMember;
    engine.class_get_methods = saveMethod;
    engine.class_get_parent = saveParent;
    engine.class_get_nested_types = saveNested;
    engine.class_get_name = saveNestedName;
    engine.runtime_invoke = saveDispatch;
    gameAPI.main = 1;
    gameAPI.places = true;
    gameAPI.place = &placeType;
    gameAPI.saveSystem = &single[SYSTEM];
    gameAPI.save = &saveGetter;
    gameAPI.gameLoaded = &loadedGetter;
    verifiedAssembly = true;
    bindItems(NULL, NULL);
    bindFarm(NULL);
    for (DaveStore store = 0; store < STORE_COUNT; ++store) assert(items.add[store] && items.take[store]);
    assert(items.take[STORE_INGREDIENTS]->arity == 4 && items.take[STORE_INVENTORY]->parameters[0] == &integer);
    assert(cropsBound() && farm.breed);
    ownedItems();
    farmWork();
    gains();
}
