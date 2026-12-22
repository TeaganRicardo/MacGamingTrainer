// Owned items on the loaded save. Changes go through the game's own methods.
// Counts are read in place: a full inventory is hundreds of entries, too many
// managed calls for one frame. The in-memory layout belongs to this build, so
// nothing here runs unless the loaded GameAssembly is the verified one.
static struct {
    Class *ingredients, *seaPeople, *jungleIngredients;
    Field *ingredientsLoaded;
    size_t placeCounts, seaPeopleCount, jungleIngredientCount, jungleItemCount;
    const Method *slotItem, *slotCount, *jungleTotal;
    const Method *add[STORE_COUNT], *take[STORE_COUNT];
} items;

// Dictionary<int or reference, reference>. A free entry has a negative hash.
typedef struct { int32_t hash, next, id, high; Object *value; } TableEntry;
_Static_assert(sizeof(TableEntry) == 24, "dictionary entry layout changed");
typedef struct { const TableEntry *entries; int32_t count; } Table;

static void peek(const void *base, size_t offset, void *out, size_t size) {
    memcpy(out, (const uint8_t *)base + offset, size);
}

// Array length is at 0x18 and its first element at 0x20.
static bool arrayFits(const void *array, int32_t count) {
    uint64_t length;
    peek(array, 0x18, &length, sizeof(length));
    return count >= 0 && (uint64_t)count <= length;
}

static bool openTable(Object *dictionary, Table *table) {
    if (!dictionary) return false;
    const uint8_t *entries;
    peek(dictionary, 0x18, &entries, sizeof(entries));
    peek(dictionary, 0x20, &table->count, sizeof(table->count));
    table->entries = NULL;
    if (!entries) return table->count == 0;
    if (!arrayFits(entries, table->count)) return false;
    table->entries = (const TableEntry *)(const void *)(entries + 0x20);
    return true;
}

static bool usedEntry(const Table *table, int32_t index) {
    return table->entries[index].hash >= 0 && table->entries[index].value;
}

static size_t offsetOf(Class *owner, const char *name, Class *type) {
    Field *field = engine.field_get_offset ? typedField(owner, name, type) : NULL;
    return field ? engine.field_get_offset(field) : 0;
}

// The save object exists on the title screen too. Only a loaded one counts.
static Object *loadedSave(void) {
    const Activity *a = &gameAPI;
    Object *system = existing(a->saveSystem);
    return system && flag(system, a->gameLoaded, true) ? call(a->save, NULL, NULL) : NULL;
}

static Object *storeTable(DaveStore store, Object *save) {
    switch (store) {
        case STORE_INGREDIENTS: {
            Object *storage = existing(items.ingredients);
            uint8_t loaded = 0;
            if (!storage || !items.ingredientsLoaded || !items.placeCounts ||
                !unpack(engine.field_get_value_object(items.ingredientsLoaded, storage), gameAPI.boolean, &loaded, 1) ||
                !loaded) return NULL;
            return member(storage, "m_Storage", NULL);
        }
        case STORE_INVENTORY:
            return items.slotItem && items.slotCount ? member(save, "m_InventoryItemSlotData", NULL) : NULL;
        case STORE_SEA_PEOPLE:
            return items.seaPeopleCount ? member(existing(items.seaPeople), "mvInvenStorage", NULL) : NULL;
        case STORE_JUNGLE_INGREDIENTS:
            // The restaurant's working copy appears with the first jungle visit.
            return items.jungleIngredientCount && existing(items.jungleIngredients)
                ? member(member(save, "m_JDLCContents", NULL), "jungleIngredientsSave", NULL) : NULL;
        case STORE_JUNGLE_ITEMS:
            return items.jungleItemCount
                ? member(member(save, "m_JDLCContents", NULL), "m_JungleVilInvenData", NULL) : NULL;
        default: return NULL;
    }
}

static bool readEntry(DaveStore store, const TableEntry *entry, int32_t *id, int32_t *count) {
    *id = entry->id;
    if (store == STORE_INVENTORY)
        return integerProperty(entry->value, items.slotItem, id) && integerProperty(entry->value, items.slotCount, count);
    if (store == STORE_INGREDIENTS) {
        // One count for each restaurant. Main is the storage the player sees.
        const void *counts;
        peek(entry->value, items.placeCounts, &counts, sizeof(counts));
        if (!counts || gameAPI.main < 0 || !arrayFits(counts, gameAPI.main + 1)) return false;
        peek(counts, 0x20 + 4 * (size_t)gameAPI.main, count, sizeof(*count));
        return true;
    }
    peek(entry->value, store == STORE_SEA_PEOPLE ? items.seaPeopleCount :
         store == STORE_JUNGLE_INGREDIENTS ? items.jungleIngredientCount : items.jungleItemCount, count, sizeof(*count));
    return true;
}

// An item can fill several inventory slots. Report it once, with the total.
static bool readStore(DaveStore store, Object *save, DaveStock *out, unsigned capacity, unsigned *used) {
    Table table;
    if (!openTable(storeTable(store, save), &table)) return false;
    unsigned first = *used, next = first;
    for (int32_t i = 0; i < table.count; ++i) {
        int32_t id, count;
        if (!usedEntry(&table, i)) continue;
        if (!readEntry(store, &table.entries[i], &id, &count)) return false;
        if (count <= 0) continue;
        unsigned same = store == STORE_INVENTORY ? first : next;
        while (same < next && out[same].id != id) ++same;
        if (same < next) {
            out[same].count = count > INT32_MAX - out[same].count ? INT32_MAX : out[same].count + count;
        } else if (next < capacity) {
            out[next++] = (DaveStock){(uint32_t)store, id, count};
        } else return false;
    }
    *used = next;
    return true;
}

static bool owned(DaveStore store, Object *save, int32_t wanted, int32_t *total) {
    Table table;
    if (!openTable(storeTable(store, save), &table)) return false;
    *total = 0;
    for (int32_t i = 0; i < table.count; ++i) {
        int32_t id, count;
        if (!usedEntry(&table, i)) continue;
        if (store != STORE_INVENTORY && table.entries[i].id != wanted) continue;
        if (!readEntry(store, &table.entries[i], &id, &count)) return false;
        if (id == wanted && count > 0) *total = count > INT32_MAX - *total ? INT32_MAX : *total + count;
    }
    return true;
}

static uint32_t readCounts(DaveStock *out, unsigned capacity, unsigned *count) {
    *count = 0;
    Object *save = verifiedAssembly && currentRoom() != NONE ? loadedSave() : NULL;
    uint32_t stores = 0;
    for (DaveStore store = 0; save && store < STORE_COUNT; ++store)
        if (readStore(store, save, out, capacity, count)) stores |= 1u << store;
    return stores;
}

static bool addItems(DaveStore store, Object *save, int32_t id, int32_t count) {
    int32_t place = gameAPI.main;
    bool no = false;
    const Method *add = items.add[store];
    switch (store) {
        case STORE_INGREDIENTS: return invoke(add, existing(items.ingredients), (void *[]){&id, &count, &place});
        case STORE_INVENTORY: return invoke(add, save, (void *[]){&id, &count, NULL});
        case STORE_SEA_PEOPLE: return invoke(add, existing(items.seaPeople), (void *[]){&id, &count});
        case STORE_JUNGLE_INGREDIENTS: return invoke(add, existing(items.jungleIngredients), (void *[]){&id, &count});
        case STORE_JUNGLE_ITEMS:
            return invoke(add, member(save, "m_JDLCContents", NULL), (void *[]){&id, &count, NULL, &no, &no, &no});
        default: return false;
    }
}

static bool takeItems(DaveStore store, Object *save, int32_t id, int32_t count) {
    int32_t place = gameAPI.main;
    bool yes = true, no = false;
    const Method *take = items.take[store];
    switch (store) {
        case STORE_INGREDIENTS: return invoke(take, existing(items.ingredients), (void *[]){&id, &place, &count, &yes});
        case STORE_INVENTORY: return invoke(take, save, (void *[]){&id, &count});
        case STORE_SEA_PEOPLE: return invoke(take, existing(items.seaPeople), (void *[]){&id, &count});
        case STORE_JUNGLE_INGREDIENTS:
            return invoke(take, existing(items.jungleIngredients), (void *[]){&id, &count, &yes, &no});
        case STORE_JUNGLE_ITEMS:
            return invoke(take, member(save, "m_JDLCContents", NULL), (void *[]){&id, &count, &no});
        default: return false;
    }
}

// The game may stop short of the wanted count, for example at a stack limit.
// Report what it kept instead of retrying.
static int setStock(DaveStock wanted, int32_t *before, int32_t *after) {
    DaveStore store = (DaveStore)wanted.store;
    Object *save = verifiedAssembly && currentRoom() != NONE ? loadedSave() : NULL;
    if (!save || !items.add[store] || !items.take[store] || !owned(store, save, wanted.id, before)) return 1;
    *after = *before;
    if (wanted.count == *before) return 0;
    if (store == STORE_JUNGLE_INGREDIENTS) {
        // A working copy that is behind the save would overwrite it.
        int32_t working;
        Object *box = call(items.jungleTotal, existing(items.jungleIngredients), (void *[]){&wanted.id});
        if (!unpack(box, gameAPI.integer, &working, sizeof(working)) || working != *before) return 1;
    }
    bool done = wanted.count > *before ? addItems(store, save, wanted.id, wanted.count - *before)
                                       : takeItems(store, save, wanted.id, *before - wanted.count);
    if (loadedSave() != save || !owned(store, save, wanted.id, after) || !done) return -1;
    return *after == *before ? 1 : 0;
}

static void bindItems(const Image *game, const Image *core) {
    const Activity *a = &gameAPI;
    Class *text = engine.class_from_name(core, "System", "String");
    Class *action = engine.class_from_name(core, "System", "Action");
    Class *save = engine.class_from_name(game, "", "SaveData");
    Class *slot = engine.class_from_name(game, "", "InventoryItemSlotSave");
    Class *ingredient = engine.class_from_name(game, "", "IngredientsData");
    Class *seaPeople = engine.class_from_name(game, "", "MVInventoryItemData");
    Class *jungle = engine.class_from_name(game, "JDLC", "SaveDataJungle");
    Class *whole = a->integer, *check = a->boolean, *empty = a->empty;
    if (!whole || !check || !empty || !text || !action) return;
    items.ingredients = engine.class_from_name(game, "", "IngredientsStorage");
    items.seaPeople = engine.class_from_name(game, "", "MVInventoryItemStorage");
    items.jungleIngredients = engine.class_from_name(game, "JDLC", "JungleIngredientStorage");
    items.ingredientsLoaded = typedField(items.ingredients, "m_IsLoaded", check);
    Field *counts = ingredient ? engine.class_get_field_from_name(ingredient, "counts") : NULL;
    items.placeCounts = a->places && counts && engine.field_get_offset ? engine.field_get_offset(counts) : 0;
    items.seaPeopleCount = offsetOf(seaPeople, "count", whole);
    items.jungleIngredientCount = offsetOf(engine.class_from_name(game, "JDLC", "JungleIngredientsSave"), "count", whole);
    items.jungleItemCount = offsetOf(engine.class_from_name(game, "JDLC", "JungleInventorySlotSave"), "count", whole);
    items.slotItem = method(slot, "get_ItemID", false, a->balance, NULL);
    items.slotCount = method(slot, "get_TotalCount", false, a->balance, NULL);
    items.jungleTotal = method(items.jungleIngredients, "GetIngredientsCount", false, whole, whole);
#define FIND(owner, name, result, ...) \
    signature(owner, name, false, result, sizeof((Class *[]){__VA_ARGS__}) / sizeof(Class *), (Class *[]){__VA_ARGS__})
    items.add[STORE_INGREDIENTS] = FIND(items.ingredients, "AddIngredients", empty, whole, whole, a->place);
    items.take[STORE_INGREDIENTS] = FIND(items.ingredients, "Decrease", whole, whole, a->place, whole, check);
    items.add[STORE_INVENTORY] = FIND(save, "AddInventoryItemSaveData", text, whole, whole, action);
    items.take[STORE_INVENTORY] = FIND(save, "RemoveInventoryItemSaveData", whole, whole, whole);
    items.add[STORE_SEA_PEOPLE] = FIND(items.seaPeople, "Upsert", empty, whole, whole);
    items.take[STORE_SEA_PEOPLE] = FIND(items.seaPeople, "Remove", empty, whole, whole);
    items.add[STORE_JUNGLE_INGREDIENTS] = FIND(items.jungleIngredients, "AddIngredients", empty, whole, whole);
    items.take[STORE_JUNGLE_INGREDIENTS] = FIND(items.jungleIngredients, "Decrease", whole, whole, whole, check, check);
    items.add[STORE_JUNGLE_ITEMS] = FIND(jungle, "AddJungleVilItemSaveData", empty, whole, whole, text, check, check, check);
    items.take[STORE_JUNGLE_ITEMS] = FIND(jungle, "RemoveJungleVilItemSaveData", whole, whole, whole, check);
#undef FIND
}
