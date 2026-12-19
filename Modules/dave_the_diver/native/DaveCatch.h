// A stack is keyed by item, grade and transport. The results screen derives
// FinalGrade again from Grade, so changing just a displayed star count is lost.
typedef struct { int32_t item, grade, lift, count; } CatchStack;
enum { BEST_GRADE = 3, MAX_STACKS = 512 };
static CatchStack priorCatch[MAX_STACKS];
static int32_t priorCount;

static void bindCatch(const Image *game) {
    Activity *a = &gameAPI;
    Class *save = engine.class_from_name(game, "", "SaveData");
    a->slot = engine.class_from_name(game, "", "LootBoxSlot");
    a->lift = engine.class_from_name(game, "", "AutoLiftedType");
    a->boxType = engine.class_from_name(game, "", "LootBoxType");
    a->data = engine.class_from_name(game, "", "DataManager");
    a->fish = method(a->data, "GetFishDataByWholeItemID", false,
                     engine.class_from_name(game, "DR", "FishInfoData"), a->integer);
    a->slots = signature(a->loot, "GetAllLootBoxSlots", false, NULL, 0, NULL);
    a->lookup = method(a->loot, "GetLootBoxSlotInfo", false, a->slot, a->text);
    a->makeKey = signature(a->slot, "GetKey", true, a->text, 3, (Class *[]){a->integer, a->integer, a->lift});
    a->add = signature(save, "AddLootBox", false, a->empty, 3, (Class *[]){a->boxType, a->text, a->slot});
    a->remove = signature(save, "RemoveLootBox", false, a->empty, 2, (Class *[]){a->boxType, a->text});
    a->getID = method(a->slot, "get_ItemID", false, a->balance, NULL);
    a->getLift = method(a->slot, "get_AutoLiftedType", false, a->lift, NULL);
    a->getGrade = method(a->slot, "get_Grade", false, a->balance, NULL);
    a->setGrade = method(a->slot, "set_Grade", false, a->empty, a->balance);
    a->getCount = method(a->slot, "get_TotalCount", false, a->balance, NULL);
    a->setCount = method(a->slot, "set_TotalCount", false, a->empty, a->balance);
    a->getTimes = signature(a->slot, "get_GetTimes", false, NULL, 0, NULL);
    if (a->getTimes) a->setTimes = method(a->slot, "set_GetTimes", false, a->empty,
                                         engine.class_from_type(engine.method_get_return_type(a->getTimes)));
    a->initSlot = method(a->slot, ".ctor", false, a->empty, NULL);
    a->copy = method(a->slot, "CopyFrom", false, a->empty, a->slot);
    a->catches = a->fish && a->slots && a->lookup && a->makeKey && a->add && a->remove &&
        a->getID && a->getLift && a->getGrade && a->setGrade && a->getCount && a->setCount &&
        a->getTimes && a->setTimes && a->initSlot && a->copy && enumValue(a->boxType, "ingame", &a->inGame);
}

static bool sameStack(CatchStack x, CatchStack y) {
    return x.item == y.item && x.grade == y.grade && x.lift == y.lift;
}

static bool readStack(Object *slot, CatchStack *c) {
    const Activity *a = &gameAPI;
    return slot && engine.object_get_class(slot) == a->slot && integerProperty(slot, a->getID, &c->item) &&
        integerProperty(slot, a->getGrade, &c->grade) && integerProperty(slot, a->getCount, &c->count) &&
        readValue(a->getLift, slot, &c->lift, sizeof(c->lift));
}

static Object *keyFor(CatchStack c) {
    return call(gameAPI.makeKey, NULL, (void *[]){&c.item, &c.grade, &c.lift});
}

static bool lookupStack(Scene *s, Object *key, Object **result) {
    if (!key) return false;
    Exception *error = NULL;
    *result = engine.runtime_invoke(gameAPI.lookup, s->loot, (void *[]){key}, &error);
    return !error;
}

static bool getTimes(Object *slot, Object **times) {
    Exception *error = NULL;
    *times = engine.runtime_invoke(gameAPI.getTimes, slot, NULL, &error);
    return !error;
}

static bool listSize(Object *list, int32_t *size) {
    if (!list) return false;
    const Method *get = method(engine.object_get_class(list), "get_Count", false, gameAPI.integer, NULL);
    return readValue(get, list, size, sizeof(*size)) && *size >= 0;
}

// Work on detached copies before publishing either entry. In particular,
// CopyFrom shares the acquisition time list and must never be edited in place.
static Object *copyStack(Object *slot, CatchStack target, Object *times) {
    const Activity *a = &gameAPI;
    Object *copy = engine.object_new(a->slot);
    CatchStack actual;
    Object *checked;
    if (!copy || !invoke(a->initSlot, copy, NULL) || !invoke(a->copy, copy, (void *[]){slot}) ||
        !setInteger(copy, a->setGrade, target.grade) || !setInteger(copy, a->setCount, target.count) ||
        !setValue(a->setTimes, copy, times) || !readStack(copy, &actual) ||
        !sameStack(actual, target) || actual.count != target.count || !getTimes(copy, &checked) || checked != times) return NULL;
    return copy;
}

static Object *timeSlice(Object *list, int32_t start, int32_t count) {
    Class *type = engine.object_get_class(list);
    const Method *range = signature(type, "GetRange", false, type, 2, (Class *[]){gameAPI.integer, gameAPI.integer});
    return call(range, list, (void *[]){&start, &count});
}

static bool replaceStack(Scene *s, Object *key, Object *before, Object *after) {
    Object *actual = NULL;
    int32_t box = gameAPI.inGame;
    if (!lookupStack(s, key, &actual) || actual != before) return false;
    if (before) {
        invoke(gameAPI.remove, s->save, (void *[]){&box, key});
        if (!lookupStack(s, key, &actual) || actual) return false;
    }
    if (!after) return true;
    invoke(gameAPI.add, s->save, (void *[]){&box, key, after});
    if (!lookupStack(s, key, &actual)) return false;
    if (actual == after) return true;
    if (before && !actual) invoke(gameAPI.add, s->save, (void *[]){&box, key, before});
    return false;
}

static bool promoteCatch(Scene *s, Object *slot, CatchStack stack, int32_t keep) {
    if (keep < 0 || keep >= stack.count || stack.grade < 1 || stack.grade >= BEST_GRADE) return true;
    CatchStack target = stack;
    target.grade = BEST_GRADE;
    target.count -= keep;
    Object *oldKey = keyFor(stack), *newKey = keyFor(target), *other = NULL, *original = NULL;
    if (!lookupStack(s, oldKey, &original) || original != slot || !lookupStack(s, newKey, &other)) return true;
    Object *times;
    if (!getTimes(slot, &times)) return true;
    Object *newTimes = times, *remaining = NULL;
    int32_t size = 0;
    if (times && (!listSize(times, &size) || (size != 0 && size != stack.count))) return true;
    if (keep) {
        Object *first = times ? timeSlice(times, 0, size ? keep : 0) : NULL;
        newTimes = times ? timeSlice(times, size ? keep : 0, size ? target.count : 0) : NULL;
        if (times && (!first || !newTimes)) return true;
        stack.count = keep;
        remaining = copyStack(slot, stack, first);
        if (!remaining) return true;
    }
    if (other) {
        CatchStack existing;
        if (!readStack(other, &existing) || !sameStack(existing, target) || existing.count < 1 ||
            existing.count > INT32_MAX - target.count) return true;
        Object *previous;
        if (!getTimes(other, &previous)) return true;
        int32_t oldSize = 0;
        if (previous && !listSize(previous, &oldSize)) return true;
        if (size || oldSize) {
            if (!size || oldSize != existing.count) return true;
            Object *merged = timeSlice(previous, 0, oldSize);
            if (!merged) return true;
            Class *type = engine.object_get_class(merged);
            const Method *append = NULL;
            // AddRange takes IEnumerable<T>, while the two lists are List<T>.
            void *cursor = NULL;
            const Method *candidate;
            while ((candidate = engine.class_get_methods(type, &cursor))) {
                if (!strcmp(engine.method_get_name(candidate), "AddRange") &&
                    engine.method_get_param_count(candidate) == 1 &&
                    engine.class_is_assignable_from(engine.class_from_type(engine.method_get_param(candidate, 0)),
                                                    engine.object_get_class(newTimes))) {
                    append = candidate;
                    break;
                }
            }
            int32_t mergedCount;
            if (!append || !invoke(append, merged, (void *[]){newTimes}) ||
                !listSize(merged, &mergedCount) || mergedCount != target.count + oldSize) return true;
            newTimes = merged;
        } else newTimes = previous;
        target.count += existing.count;
    }
    Object *promoted = copyStack(other ? other : slot, target, newTimes);
    if (!promoted) return true;
    if (!replaceStack(s, newKey, other, promoted)) return false;
    if (!replaceStack(s, oldKey, slot, remaining)) {
        // Undo the new key only if the original stack is still present.
        // If a read failed after a mutation, never guess or replay the write.
        if (lookupStack(s, oldKey, &original) && original == slot)
            replaceStack(s, newKey, promoted, other);
        return false;
    }
    return true;
}

static int32_t keptCount(CatchStack current, const CatchStack *baseline, int32_t count) {
    for (int32_t i = 0; i < count; i++)
        if (sameStack(current, baseline[i])) return baseline[i].count < current.count ? baseline[i].count : current.count;
    return 0;
}

static bool gradeCatches(Scene *s, bool first) {
    const Activity *a = &gameAPI;
    Object *data = existing(a->data), *slots = call(a->slots, s->loot, NULL);
    int32_t length;
    if (!data || !listSize(slots, &length) || length > MAX_STACKS) return false;
    const Method *get = method(engine.object_get_class(slots), "get_Item", false, a->slot, a->integer);
    if (!get) return false;
    CatchStack next[MAX_STACKS];
    int32_t count = 0;
    for (int32_t i = 0; i < length; i++) {
        Object *slot = call(get, slots, (void *[]){&i});
        CatchStack item;
        if (!readStack(slot, &item)) return false;
        if (item.count < 1 || item.grade < 1 || item.grade >= BEST_GRADE) continue;
        int32_t keep = first ? item.count : keptCount(item, priorCatch, priorCount);
        if (keep < item.count && call(a->fish, data, (void *[]){&item.item})) {
            if (!promoteCatch(s, slot, item, keep)) return false;
            // A skipped stack (unfamiliar metadata) becomes the baseline too.
            Object *current = NULL;
            if (!lookupStack(s, keyFor(item), &current)) return false;
            if (!current) continue;
            if (!readStack(current, &item)) return false;
        }
        next[count++] = item;
    }
    memcpy(priorCatch, next, count * sizeof(*next));
    priorCount = count;
    return true;
}
