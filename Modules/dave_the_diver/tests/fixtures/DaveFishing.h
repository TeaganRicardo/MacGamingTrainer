// Exercise binding before behavior. Supplying pre-bound methods would hide
// both the nested-type lookup failure and the wrong OverlappedFlag overload.
static Class lootType, saveType, liftType, boxType, textType, fishData;
static Class contextType, operationType, graterType, placeType;
static Class staffType, snsType, snsSingleton, cookStar, cookStarEntity;
static Class fishBase, fishAI, fishSize, flagType, flagBag;
static Method fishingMethods[] = {
    {&manager, "GetFishDataByWholeItemID", &fishData, 1, {&integer}, false},
    {&lootType, "GetAllLootBoxSlots", &list, 0, {}, false},
    {&lootType, "GetLootBoxSlotInfo", &slotType, 1, {&textType}, false},
    {&slotType, "GetKey", &textType, 3, {&integer, &integer, &liftType}, true},
    {&saveType, "AddLootBox", &empty, 3, {&boxType, &textType, &slotType}, false},
    {&saveType, "RemoveLootBox", &empty, 2, {&boxType, &textType}, false},
    {&slotType, "get_ItemID", &balance, 0, {}, false},
    {&slotType, "get_AutoLiftedType", &liftType, 0, {}, false},
    {&slotType, "get_Grade", &balance, 0, {}, false},
    {&slotType, "set_Grade", &empty, 1, {&balance}, false},
    {&slotType, "get_TotalCount", &balance, 0, {}, false},
    {&slotType, "set_TotalCount", &empty, 1, {&balance}, false},
    {&slotType, "get_GetTimes", &timeList, 0, {}, false},
    {&slotType, "set_GetTimes", &empty, 1, {&timeList}, false},
    {&slotType, ".ctor", &empty, 0, {}, false},
    {&slotType, "CopyFrom", &empty, 1, {&slotType}, false},
    {&contextType, "get_Operation", &operationType, 0, {}, true},
    {&operationType, "get_IsOpen", &boolean, 0, {}, false},
    {&operationType, "WasabiGraters", &graterType, 1, {&placeType}, false},
    {&graterType, "get_NowCount", &integer, 0, {}, false},
    {&graterType, "UpdateWasabiCount", &boolean, 2, {&placeType, &integer}, false},
    {&staffType, "get_PlaceTag", &placeType, 0, {}, false},
    {&snsSingleton, "get_hasInstance", &boolean, 0, {}, true},
    {&snsSingleton, "get_Instance", &snsType, 0, {}, true},
    {&snsType, "get_NowCookStar", &cookStarEntity, 0, {}, false},
    {&cookStar, "get_WasabiAmount", &integer, 0, {}, false},
    {&cookStar, "get_MaxWasibiCount", &integer, 0, {}, false},
    {&fishAI, "get_IsInitInStartFinished", &boolean, 0, {}, false},
    {&fishAI, "get_IsFishEnable", &boolean, 0, {}, false},
    {&fishAI, "IsDead", &boolean, 0, {}, false},
    {&fishAI, "get_IsFishCaptured", &boolean, 0, {}, false},
    {&fishAI, "get_IsFishHooked", &boolean, 0, {}, false},
    {&fishAI, "get_IsFishHookedSequence", &boolean, 0, {}, false},
    {&fishAI, "get_IsFishMon", &boolean, 0, {}, false},
    {&fishAI, "get_FishSize", &fishSize, 0, {}, false},
    {&fishBase, "get_BeforeFlagState", &flagType, 0, {}, false},
    {&fishBase, "HasFlag", &boolean, 1, {&flagType}, false},
    {&fishBase, "AddStateFlag", &boolean, 2, {&flagType, &boolean}, false},
    {&fishBase, "RemoveStateFlag", &empty, 2, {&flagType, &boolean}, false},
    {&fishBase, "get_CanNotMove", &boolean, 0, {}, false},
    {&fishBase, "get_IsMoveable", &boolean, 0, {}, false},
    {&fishBase, "RefreshSwimSpeed", &empty, 0, {}, false},
    {&fishBase, "get_OverlappedFlags", &flagBag, 0, {}, false},
    {&flagBag, "GetCount", &integer, 1, {&flagType}, false},
};

static const Method *fishingMethod(Class *type, void **cursor) {
    size_t i = (uintptr_t)*cursor;
    while (i < sizeof(fishingMethods) / sizeof(*fishingMethods)) {
        const Method *m = &fishingMethods[i++];
        *cursor = (void *)i;
        if (m->owner == type) return m;
    }
    return NULL;
}

static Class *fishingClass(const Image *image, const char *ns, const char *key) {
    (void)image;
    static const struct { const char *ns, *name; Class *type; } classes[] = {
        {"", "SaveData", &saveType}, {"", "LootBoxSlot", &slotType},
        {"", "DataManager", &manager}, {"DR", "FishInfoData", &fishData},
        {"", "SushiBarContext", &contextType}, {"SushiBar", "Place", &placeType},
        {"", "StaffDave", &staffType}, {"", "SNSInfoManager", &snsType},
        {"DR", "CookStar", &cookStar}, {"DR", "CookStarEntity", &cookStarEntity},
        {"DR.AI", "SABaseFishSystem", &fishBase}, {"DR.AI", "FishAISystem", &fishAI},
        {"DR.AI", "EnumFishSizeType", &fishSize},
    };
    for (size_t i = 0; i < sizeof(classes) / sizeof(*classes); i++)
        if (!strcmp(classes[i].ns, ns) && !strcmp(classes[i].name, key)) return classes[i].type;
    return NULL;
}

static Class *nestedType(Class *owner, void **cursor) {
    size_t index = (uintptr_t)*cursor;
    *cursor = (void *)(index + 1);
    if (owner == &lootType && !index) return &liftType;
    if (owner == &saveType && !index) return &boxType;
    if (owner == &contextType && index < 2) return index ? &operationType : &graterType;
    return NULL;
}

static const char *nestedName(Class *type) {
    if (type == &liftType) return "AutoLiftedType";
    if (type == &boxType) return "LootBoxType";
    return type == &operationType ? "OperationData" : "WasabiGratersData";
}

static Field *fishingField(Class *type, const char *key) {
    static Field field;
    static Field mainPlace = {&placeType};
    if (type == &placeType && !strcmp(key, "Main")) return &mainPlace;
    if (type == &lootType && !strcmp(key, "k_LowBonusGrade")) return &lowBonus;
    if (type == &lootType && !strcmp(key, "k_HighBonusGrade")) return &highBonus;
    const char *names[] = {"ingame", "Small", "Medium", "Big", "DisableMove", "InQTEState", "NoStopMove"};
    for (unsigned i = 0; i < sizeof(names) / sizeof(*names); i++) {
        if (strcmp(key, names[i]) || type != (!i ? &boxType : i < 4 ? &fishSize : &flagType)) continue;
        field.type = type;
        type->enumValue = (int)i;
        return &field;
    }
    return NULL;
}
static void enumConstant(Field *field, void *out) {
    if (field == &lowBonus || field == &highBonus) readBonus(field, out);
    else *(int32_t *)out = field->type->enumValue;
}

static Class *serviceParent(Class *type) { return type == &snsType ? &snsSingleton : parent(type); }

static Method findStaff, staffActive;
static Object *serviceDispatch(const Method *m, void *target, void **args, Exception **error) {
    if (m == gameAPI.operation) return allocate(&operationType);
    if (m == gameAPI.open || m == &staffActive) return number(&boolean, 1);
    if (m == &findStaff) return number(&staffType, 1);
    if (m == gameAPI.staffPlace) return number(&placeType, gameAPI.main);
    if (m == gameAPI.hash) return number(&integer, 2);
    if (m == gameAPI.grater) {
        assert(*(int *)args[0] == gameAPI.main);
        return allocate(&graterType);
    }
    if (m == gameAPI.get[WASABI]) return number(&integer, portions);
    if (m == gameAPI.nowRank) return allocate(&cookStarEntity);
    if (m->owner == &snsSingleton && !strcmp(m->name, "get_Instance")) return allocate(&snsType);
    if (m->owner == &cookStar && !strcmp(m->name, "get_WasabiAmount")) return number(&integer, 3);
    if (m->owner == &cookStar && !strcmp(m->name, "get_MaxWasibiCount")) return number(&integer, 20);
    return dispatch(m, target, args, error);
}

static void wasabiBindings(void) {
    Dive previous = dive;
    int saved = portions;
    dive.find = &findStaff;
    dive.enabled = &staffActive;
    engine.class_get_parent = serviceParent;
    engine.runtime_invoke = serviceDispatch;
    bindRestaurant(NULL, NULL, NULL);
    // A full grater, and any stock above a single grind, must remain usable.
    for (portions = 0; portions <= 21; ++portions) {
        Scene scene = {.locks = DAVE_WASABI};
        DaveFrame frame = {.region = RESTAURANT, .profile = 1};
        readRestaurant(&scene, &frame);
        assert(frame.actor);
        assert(!!(frame.metrics & (1u << WASABI)) == (portions <= 20));
        if (portions <= 20) assert(frame.max_wasabi == 20 && frame.value[WASABI] == portions);
        if (portions > 0 && portions <= 20) assert(available(frame) & DAVE_WASABI);
    }
    engine.class_get_parent = parent;
    engine.runtime_invoke = dispatch;
    dive = previous;
    portions = saved;
}

static Object fishList[4];
static Method resolveFish, fishActive;
static bool hiddenFish[4], gone[4], netted[4];
static int swims[4], flagGeneration[4];
static Object *fishDispatch(const Method *m, void *target, void **args, Exception **error) {
    Object *fish = target;
    if (m == gameAPI.at || m == &resolveFish) {
        int index = *(int *)args[0] - (m == &resolveFish);
        assert(index >= 0 && index < 4);
        if (gone[index] || (m == gameAPI.at && hiddenFish[index])) return NULL;
        return &fishList[index];
    }
    if (m == &fishActive) return number(&boolean, !hiddenFish[fish->number - 1]);
    if (m == gameAPI.hash) {
        int index = ((Object *)args[0])->number - 1;
        return number(&integer, 101 + index + 10 * flagGeneration[index]);
    }
    if (m == fishAPI.movable) return number(&boolean, !fish->movement && !netted[fish->number - 1]);
    if (m == fishAPI.swim) {
        assert(!fish->movement && !fish->hooked && !hiddenFish[fish->number - 1] && !netted[fish->number - 1]);
        ++swims[fish->number - 1];
        return NULL;
    }
    if (m == fishAPI.flags) return fish;
    if (m == fishAPI.initialized || m == fishAPI.enabled) return number(&boolean, 1);
    if (m == fishAPI.captured || m == fishAPI.sequence || m == fishAPI.dead || m == fishAPI.special)
        return number(&boolean, 0);
    if (m == fishAPI.hooked) return number(&boolean, fish->hooked);
    if (m == fishAPI.size) return number(&fishSize, fish->fishSize);
    if (m == fishAPI.immobile) return number(&boolean, fish->movement > 0);
    if (m == fishAPI.has)
        return number(&boolean, *(int *)args[0] == fishAPI.stop && fish->movement > 0);
    if (m == fishAPI.count || m == fishAPI.add || m == fishAPI.remove) {
        assert(args && *(int *)args[0] == fishAPI.stop);
        if (m == fishAPI.count) return number(&integer, fish->movement);
        assert(*(bool *)args[1]);
        if (m == fishAPI.add) { ++fish->movement; return number(&boolean, 1); }
        assert(fish->movement > 0);
        --fish->movement;
        return NULL;
    }
    return dispatch(m, target, args, error);
}

static void fishingBindings(void) {
    Activity original = gameAPI;
    engine.class_from_name = fishingClass;
    engine.class_get_nested_types = nestedType;
    engine.class_get_name = nestedName;
    engine.class_get_methods = fishingMethod;
    engine.class_get_field_from_name = fishingField;
    engine.field_static_get_value = enumConstant;
    gameAPI.loot = &lootType;
    gameAPI.text = &textType;
    bindCatch(NULL);
    assert(gameAPI.catches && gameAPI.lift == &liftType && gameAPI.boxType == &boxType);
    assert(gameAPI.harpoonBonus == &lowBonus && gameAPI.netBonus == &highBonus && catchReady(false));
    assert(!nestedClass(&saveType, "AutoLiftedType"));
    wasabiBindings();
    gameAPI = original;
    dive.instance = &resolveFish;
    dive.enabled = &fishActive;
    bindFish(NULL);
    assert(fishAPI.ready && fishAPI.count && fishAPI.count->arity == 1);
    engine.runtime_invoke = fishDispatch;
    for (int i = 0; i < 4; ++i)
        fishList[i] = (Object){.type = &fishBase, .number = i + 1, .fishSize = i + 1};
    fishList[1].movement = 1; // The game stopped this fish before MGT.
    assert(freezeFish(true) && frozenCount == 2);
    assert(freezeFish(true) && frozenCount == 2);
    assert(fishList[0].movement == 1 && fishList[1].movement == 1 && fishList[3].movement == 0);
    fishList[2].hooked = true;
    assert(freezeFish(true) && frozenCount == 1 && !fishList[2].movement);
    ++fishList[0].movement; // The game acquired a second stop while MGT was active.
    assert(freezeFish(false) && frozenCount == 0 && freezeFish(false));
    assert(removedStops == 2);
    assert(fishList[0].movement == 1 && fishList[1].movement == 1);
    assert(!swims[0] && !swims[1] && !swims[2]);
    fishList[0].movement = 0;
    fishList[2].hooked = false;
    assert(freezeFish(true) && frozenCount == 2);
    hiddenFish[0] = true;
    assert(freezeFish(true) && frozenCount == 1 && !fishList[0].movement);
    assert(freezeFish(false) && !fishList[2].movement && swims[2] == 1 && !swims[0]);
    hiddenFish[0] = false;
    assert(freezeFish(true) && frozenCount == 2);
    hiddenFish[0] = true;  // Disappears between the last sample and switching off.
    netted[2] = true;
    assert(freezeFish(false) && !fishList[0].movement && !fishList[2].movement && swims[2] == 1);
    hiddenFish[0] = netted[2] = false;
    assert(freezeFish(true) && frozenCount == 2);
    ++flagGeneration[0];  // The same component now belongs to another fish.
    gone[2] = true;
    assert(freezeFish(false) && !frozenCount && fishList[0].movement == 1 && !swims[0]);
    fishList[0].movement = 0;
    Scene s = {0};
    assert(applyEffects(&s, (DaveFrame){.actor = 3, .profile = 3}, DAVE_FREEZE) && frozenCount == 1);
    assert(applyEffects(&s, (DaveFrame){0}, 0) && !frozenCount && !fishList[0].movement && swims[0] == 1);
    assert(applyEffects(&s, (DaveFrame){0}, 0) && swims[0] == 1);
}
