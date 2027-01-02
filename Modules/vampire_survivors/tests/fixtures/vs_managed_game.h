/* A small stand-in for the game's managed runtime, enough to run the player
 * commands. Each game method does its work only while `gameWorks` is set, so
 * a test can tell a call that returned from an effect. */

typedef union { Object *object; float single; int32_t whole; uint8_t flag; } Cell;
struct Il2CppObject { Class *type; Cell cells[48]; };
struct Il2CppType { Class *owner; bool byref; };
struct FieldInfo { const char *name; const Type *type; int cell; size_t size; uint32_t flags; Cell fixed; };
struct MethodInfo {
    const char *name;
    const Type *returns;
    const Type *parameters[2];
    Object *(*body)(Object *owner, void **arguments);
};
struct Il2CppClass {
    const char *name;
    Class *parent, *element;
    int stride;
    Field *fields;
    const Method *methods;
    Type type;
};

static bool gameWorks, gameThrows;

enum { ARRAY_LENGTH = 0, ARRAY_ITEMS = 1, LIST_SIZE = 0, LIST_ITEMS = 1 };
#define CLASS(variable, text, ...) static Class variable = {.name = text, .type = {&variable, false}, __VA_ARGS__}
#define FIELD(text, kind, index, member) {text, &(kind).type, index, sizeof(((Cell *)0)->member), 0, {0}}
#define NAMED(text, value) {text, NULL, 0, 4, VS_FIELD_LITERAL, {.whole = value}}

CLASS(voidType, "Void");
CLASS(boolType, "Boolean");
CLASS(intType, "Int32");
CLASS(floatType, "Single");
CLASS(nullableType, "Nullable`1");
CLASS(unityType, "Object");
CLASS(plainType, "Plain");
CLASS(pickupType, "Pickup", .parent = &unityType);
CLASS(enemyType, "EnemyController", .parent = &unityType);
CLASS(equipmentType, "Equipment", .parent = &unityType);
CLASS(weaponEnum, "WeaponType", .fields = (Field[]){NAMED("WHIP", 1), NAMED("ROSARY", 2), NAMED("SHARED", 3), {0}});
CLASS(itemEnum, "ItemType", .fields = (Field[]){NAMED("ROAST", 1), NAMED("SHARED", 7), {0}});
CLASS(characterEnum, "CharacterType", .fields = (Field[]){NAMED("ANTONIO", 1), {0}});
CLASS(prizeEnum, "PrizeType", .fields = (Field[]){NAMED("EXISTING_ANY", 1), NAMED("EVOLUTION", 2), {0}});
CLASS(anyArray, "Object[]", .element = &plainType, .stride = 8);
CLASS(enemyArray, "EnemyController[]", .element = &enemyType, .stride = 8);
CLASS(equipmentArray, "Equipment[]", .element = &equipmentType, .stride = 8);
CLASS(weaponArray, "WeaponType[]", .element = &weaponEnum, .stride = 4);
CLASS(itemArray, "ItemType[]", .element = &itemEnum, .stride = 4);
CLASS(slotArray, "Slot[]", .element = &plainType, .stride = 16);

static Object gameHeap[64];
static int gameHeapUsed;

static Object *gameObject(Class *type) {
    assert(gameHeapUsed < 64);
    Object *object = &gameHeap[gameHeapUsed++];
    object->type = type;
    return object;
}

static Object *listAdd(Object *list, void **arguments) {
    Object *items = list->cells[LIST_ITEMS].object;
    if (items->type->stride == 4)
        ((int32_t *)&items->cells[ARRAY_ITEMS])[list->cells[LIST_SIZE].whole++] = *(int32_t *)arguments[0];
    return NULL;
}
static Object *nothing(Object *owner, void **arguments) { (void)owner; (void)arguments; return NULL; }

static const Method listMethods[] = {
    {".ctor", &voidType.type, {0}, nothing},
    {"Add", &voidType.type, {&floatType.type}, nothing},
    {"Add", &voidType.type, {&nullableType.type}, nothing},
    {"Add", &voidType.type, {&weaponEnum.type}, listAdd},
    {0},
};
CLASS(listType, "List`1", .methods = listMethods,
      .fields = (Field[]){FIELD("_size", intType, LIST_SIZE, whole), FIELD("_items", anyArray, LIST_ITEMS, object), {0}});
CLASS(setType, "HashSet`1",
      .fields = (Field[]){FIELD("_lastIndex", intType, 0, whole), FIELD("_slots", slotArray, 1, object), {0}});

static Object *gameList(Class *array) {
    Object *list = gameObject(&listType), *items = gameObject(array);
    items->cells[ARRAY_LENGTH].whole = 40;
    list->cells[LIST_ITEMS].object = items;
    return list;
}
static void put(Object *list, Object *value) {
    list->cells[LIST_ITEMS].object->cells[ARRAY_ITEMS + list->cells[LIST_SIZE].whole++].object = value;
}

/* ---------- The runtime's own functions ---------- */

static const char *className(Class *type) { return type->name; }
static Class *classFromType(const Type *type) { return type->owner; }
static Class *objectClass(Object *object) { return object->type; }
static bool classInited(Class *type) { return type != NULL; }
static bool classAssignable(Class *base, Class *type) {
    while (type && type != base) type = type->parent;
    return type != NULL;
}
static uint32_t classRank(const Class *type) { return type->stride ? 1 : 0; }
static Class *classElement(Class *type) { return type->element; }
static Field *nextField(Class *type, void **cursor) {
    Field *field = type->fields ? type->fields + (uintptr_t)*cursor : NULL;
    if (!field || !field->name) return NULL;
    *cursor = (void *)((uintptr_t)*cursor + 1);
    return field;
}
static Field *fieldNamed(Class *type, const char *name) {
    void *cursor = NULL;
    Field *field;
    while ((field = nextField(type, &cursor))) if (!strcmp(field->name, name)) return field;
    return NULL;
}
static const Method *nextMethod(Class *type, void **cursor) {
    const Method *method = type->methods ? type->methods + (uintptr_t)*cursor : NULL;
    if (!method || !method->name) return NULL;
    *cursor = (void *)((uintptr_t)*cursor + 1);
    return method;
}
static const char *methodName(const Method *method) { return method->name; }
static uint32_t methodFlags(const Method *method, uint32_t *implementation) {
    (void)method;
    *implementation = 0;
    return 0;
}
static bool methodGeneric(const Method *method) { (void)method; return false; }
static uint32_t methodCount(const Method *method) { return !method->parameters[0] ? 0 : !method->parameters[1] ? 1 : 2; }
static const Type *methodParameter(const Method *method, uint32_t index) { return method->parameters[index]; }
static const Type *methodReturns(const Method *method) { return method->returns; }
static bool typeByref(const Type *type) { return type->byref; }
static const char *fieldName(Field *field) { return field->name; }
static const Type *fieldType(Field *field) { return field->type; }
static uint32_t fieldFlags(Field *field) { return field->flags; }
static void fieldGet(Object *owner, Field *field, void *out) { memcpy(out, &owner->cells[field->cell], field->size); }
static void fieldSet(Object *owner, Field *field, void *value) {
    memcpy(&owner->cells[field->cell], field->size == 8 ? (void *)&value : value, field->size);
}
static void fieldStatic(Field *field, void *out) { memcpy(out, &field->fixed, field->size); }
static Object *invoke(const Method *method, void *owner, void **arguments, Exception **thrown) {
    if (!gameThrows) return method->body(owner, arguments);
    *thrown = (Exception *)owner;
    return NULL;
}
static void *unbox(Object *object) { return object->cells; }
static uint32_t arrayLength(Object *array) { return (uint32_t)array->cells[ARRAY_LENGTH].whole; }
static uint32_t arrayHeader(void) { return offsetof(Object, cells[ARRAY_ITEMS]); }
static int32_t arrayStride(const Class *type) { return type->stride; }
static Class *classNamed(const Image *image, const char *space, const char *name) {
    (void)image; (void)space;
    Class *const known[] = {&prizeEnum, &weaponEnum, &itemEnum};
    for (size_t i = 0; i < sizeof(known) / sizeof(*known); ++i) if (!strcmp(known[i]->name, name)) return known[i];
    return NULL;
}

static Object *boxed(Cell value) {
    static Object box;
    box = (Object){.type = &plainType, .cells = {value}};
    return &box;
}
static Object *yes(Object *owner, void **arguments) { (void)owner; (void)arguments; return boxed((Cell){.whole = 1}); }

/* ---------- The game ---------- */

static struct {
    Object *manager, *stage, *events, *finger, *fever, *data, *options, *config, *character, *weapons, *facade, *eggs;
    Object *screens, *coins, *pickups, *lights, *enemies, *gem;
    Object *stats, *bonus, *zone, *radius, *body;
    float eggCount, eggGain;
    bool dropsCoins, replaceMagnetBody;
} game;

static Object *openScreen(Object *owner, void **arguments) {
    (void)owner; (void)arguments;
    if (gameWorks) put(game.screens, gameObject(&plainType));
    return NULL;
}
static Object *pullGems(Object *owner, void **arguments) {
    (void)owner; (void)arguments;
    if (gameWorks) game.gem->cells[0].flag = 1;
    return NULL;
}
static Object *hurtEnemies(Object *owner, void **arguments) {
    (void)owner; (void)arguments;
    if (gameWorks) game.enemies->cells[LIST_ITEMS].object->cells[ARRAY_ITEMS].object->cells[0].single -= 5;
    return NULL;
}
static Object *startFever(Object *owner, void **arguments) {
    (void)owner; (void)arguments;
    if (gameWorks) { game.fever->cells[0].flag = 1; game.fever->cells[1].single = 0; game.fever->cells[2].single = 10000; }
    return NULL;
}
static Object *startFinger(Object *owner, void **arguments) {
    (void)owner; (void)arguments;
    if (gameWorks) { game.manager->cells[6].flag = 1; game.finger->cells[0].single = 0; }
    return NULL;
}
static Object *makePickup(Object *owner, void **arguments) {
    (void)owner; (void)arguments;
    if (!gameWorks) return NULL;
    /* Full health turns food into coins, and the method then returns nothing. */
    if (game.dropsCoins) { put(game.coins, gameObject(&plainType)); return NULL; }
    Object *made = gameObject(&pickupType);
    put(game.pickups, made);
    return made;
}
static Object *eventPickup(Object *owner, void **arguments) { (void)makePickup(owner, arguments); return NULL; }
static Object *eventLights(Object *owner, void **arguments) {
    (void)owner; (void)arguments;
    if (gameWorks) put(game.lights, gameObject(&plainType));
    return NULL;
}
static Object *eventWave(Object *owner, void **arguments) {
    (void)owner; (void)arguments;
    if (gameWorks) game.stage->cells[2].whole = 4;
    return NULL;
}
static Object *activeLights(Object *owner, void **arguments) { (void)owner; (void)arguments; return game.lights; }
static Object *standAt(Object *owner, void **arguments) {
    (void)owner; (void)arguments;
    return boxed((Cell){.whole = 0});
}
/* By type, as the game does: the first match goes. */
static Object *dropWeapon(Object *owner, void **arguments) {
    (void)owner;
    Object *list = game.weapons->cells[0].object;
    Cell *items = &list->cells[LIST_ITEMS].object->cells[ARRAY_ITEMS];
    for (int i = 0; gameWorks && i < list->cells[LIST_SIZE].whole; ++i) {
        if (items[i].object->cells[0].whole != *(int32_t *)arguments[0]) continue;
        memmove(items + i, items + i + 1, sizeof(Cell) * (size_t)(--list->cells[LIST_SIZE].whole - i));
        break;
    }
    return NULL;
}
static Object *lightEgg(Object *owner, void **arguments) {
    (void)owner;
    game.eggCount += *(float *)arguments[1] * game.eggGain;
    return NULL;
}
static Object *readEggs(Object *owner, void **arguments) {
    (void)owner;
    *(float *)arguments[1] = game.eggCount;
    return boxed((Cell){.whole = game.eggCount != 0});
}
static Object *unlockItem(Object *owner, void **arguments) {
    (void)owner;
    return gameWorks ? listAdd(game.config->cells[1].object, arguments) : NULL;
}

/* Pickups follow the zone's own radius. The stat of the same name only adds up
 * the bonuses collected, and the game reads no radius from it. */
static Object *resizeZone(Object *owner, void **arguments) {
    (void)owner; (void)arguments;
    if (gameWorks) {
        if (game.replaceMagnetBody) {
            game.body = gameObject(game.body->type);
            game.zone->cells[1].object = game.body;
        }
        game.body->cells[0].flag = 1;
        game.body->cells[1].single = (game.radius->cells[0].single + game.radius->cells[1].single) * 0.01f;
    }
    return NULL;
}

static Object *readPhaserRadius(Object *owner, void **arguments) {
    (void)arguments;
    return boxed((Cell){.single = owner->cells[1].single / 0.01f});
}

CLASS(stageType, "Stage", .parent = &unityType);
CLASS(managerType, "GameManager", .parent = &unityType);
CLASS(eggFloatType, "EggFloat", .fields = (Field[]){
    FIELD("_val", floatType, 0, single), FIELD("_eggVal", floatType, 1, single), {0}});
CLASS(statsType, "PlayerModifierStats", .fields = (Field[]){
    FIELD("<Magnet>k__BackingField", eggFloatType, 0, object), FIELD("<Power>k__BackingField", eggFloatType, 1, object), {0}});
CLASS(bodyType, "BaseBody");
CLASS(phaserType, "PhaserGameObject", .parent = &unityType);
CLASS(zoneType, "MagnetZone", .parent = &phaserType, .fields = (Field[]){FIELD("Radius", eggFloatType, 0, object), {0}});
CLASS(characterType, "CharacterController", .parent = &unityType);
CLASS(eventsType, "StageEventManager", .methods = (const Method[]){
    {"fnCandybox", &voidType.type, {0}, eventPickup}, {"fnGoldFever", &voidType.type, {0}, startFever},
    {"fnLights", &voidType.type, {0}, eventLights}, {"fnMinuteOfPanic", &voidType.type, {0}, eventWave}, {0}});
CLASS(optionsType, "PlayerOptions", .methods = (const Method[]){
    {"UnlockItem", &voidType.type, {&itemEnum.type}, unlockItem}, {0}});
static const Type floatReference = {&floatType, true};
CLASS(dictionaryType, "Dictionary`2", .methods = (const Method[]){
    {"ContainsKey", &boolType.type, {&weaponEnum.type}, yes}, {"ContainsKey", &boolType.type, {&itemEnum.type}, yes},
    {"TryGetValue", &boolType.type, {&characterEnum.type, &floatReference}, readEggs}, {0}});
CLASS(dataType, "DataManager", .fields = (Field[]){
    FIELD("<AllWeaponData>k__BackingField", dictionaryType, 0, object),
    FIELD("<AllItems>k__BackingField", dictionaryType, 0, object), {0}});
CLASS(configType, "PlayerOptionsData", .fields = (Field[]){
    FIELD("<CollectedWeapons>k__BackingField", listType, 0, object),
    FIELD("<CollectedItems>k__BackingField", listType, 1, object),
    FIELD("<RunEnemies>k__BackingField", intType, 3, whole), {0}});

static VSLive startGame(void) {
#define API(member, function) vsManaged.member = function
    API(class_get_name, className); API(class_from_type, classFromType); API(object_get_class, objectClass);
    API(class_is_inited, classInited); API(class_is_assignable_from, classAssignable); API(class_get_rank, classRank);
    API(class_get_element_class, classElement); API(class_get_fields, nextField);
    API(class_get_field_from_name, fieldNamed); API(class_get_methods, nextMethod); API(method_get_name, methodName);
    API(method_get_flags, methodFlags); API(method_is_generic, methodGeneric);
    API(method_get_param_count, methodCount); API(method_get_param, methodParameter);
    API(method_get_return_type, methodReturns); API(type_is_byref, typeByref); API(field_get_name, fieldName);
    API(field_get_type, fieldType); API(field_get_flags, fieldFlags); API(field_get_value, fieldGet);
    API(field_set_value, fieldSet); API(field_static_get_value, fieldStatic); API(runtime_invoke, invoke);
    API(object_unbox, unbox); API(object_new, gameObject); API(array_length, arrayLength);
    API(array_element_size, arrayStride); API(array_object_header_size, arrayHeader);
    API(class_from_name, classNamed);
#undef API
    memset(&game, 0, sizeof(game));
    memset(gameHeap, 0, sizeof(gameHeap));
    gameHeapUsed = 0;
    gameWorks = gameThrows = false;
    game.manager = gameObject(&managerType);
    game.stage = gameObject(&stageType);
    game.events = gameObject(&eventsType);
    game.finger = gameObject(&plainType);
    game.fever = gameObject(&plainType);
    game.data = gameObject(&dataType);
    game.options = gameObject(&optionsType);
    game.config = gameObject(&configType);
    game.character = gameObject(&characterType);
    game.weapons = gameObject(&plainType);
    game.facade = gameObject(&plainType);
    game.eggs = gameObject(&plainType);
    game.screens = gameList(&anyArray);
    game.coins = gameList(&anyArray);
    game.pickups = gameList(&anyArray);
    game.lights = gameList(&anyArray);
    game.enemies = gameList(&enemyArray);
    game.gem = gameObject(&pickupType);
    game.eggGain = 1;
    game.stats = gameObject(&statsType);
    game.stats->cells[0].object = game.bonus = gameObject(&eggFloatType);
    game.stats->cells[1].object = gameObject(&eggFloatType);
    game.zone = gameObject(&zoneType);
    game.zone->cells[0].object = game.radius = gameObject(&eggFloatType);
    game.zone->cells[1].object = game.body = gameObject(&bodyType);

    Object *enemy = gameObject(&enemyType), *gems = gameObject(&setType), *slots = gameObject(&slotArray);
    enemy->cells[0].single = 20;
    put(game.enemies, enemy);
    /* A freed slot before the gem, as the game leaves one. */
    slots->cells[ARRAY_LENGTH].whole = 2;
    slots->cells[ARRAY_ITEMS].whole = -1;
    slots->cells[ARRAY_ITEMS + 3].object = game.gem;
    gems->cells[0].whole = 2;
    gems->cells[1].object = slots;

    Object *held = gameList(&equipmentArray);
    for (int i = 0; i < 2; ++i) {
        Object *whip = gameObject(&equipmentType);
        whip->cells[0].whole = 1;
        whip->cells[1].whole = whip->cells[2].whole = 8;
        put(held, whip);
    }
    game.weapons->cells[0].object = held;
    game.data->cells[0].object = gameObject(&dictionaryType);
    game.config->cells[0].object = gameList(&weaponArray);
    game.config->cells[1].object = gameList(&itemArray);
    game.config->cells[2].object = gameObject(&dictionaryType);

    memset(&vsClass, 0, sizeof(vsClass));
    memset(&vsField, 0, sizeof(vsField));
    memset(&vsMethod, 0, sizeof(vsMethod));
    vsClass.unityObject = &unityType; vsClass.stage = &stageType; vsClass.stageEventManager = &eventsType;
    vsClass.goldFingerManager = vsClass.goldFeverController = vsClass.equipmentManager = vsClass.weaponsFacade =
        vsClass.eggManager = vsClass.pickupManager = vsClass.treasure = &plainType;
    vsClass.enemy = &enemyType; vsClass.pickup = &pickupType; vsClass.equipment = &equipmentType;
    vsClass.weaponType = &weaponEnum; vsClass.itemType = &itemEnum; vsClass.characterType = &characterEnum;
    vsClass.character = &characterType; vsClass.playerStats = &statsType; vsClass.magnetZone = &zoneType;
    vsClass.eggFloat = &eggFloatType;
    vsClass.baseBody = &bodyType; vsClass.phaserGameObject = &phaserType;
    vsClass.dataManager = &dataType; vsClass.playerOptions = &optionsType; vsClass.config = &configType;

    static Field fields[42];
    int field = 0;
#define BIND(member, kind, index, part) \
    (fields[field] = (Field)FIELD(#member, kind, index, part), vsField.member = &fields[field++])
#define HOLD(member, index, value) (BIND(member, plainType, index, object), game.manager->cells[index].object = value)
    HOLD(gmStage, 0, game.stage); HOLD(gmScreens, 1, game.screens); HOLD(gmCoinDrops, 2, game.coins);
    HOLD(gmGems, 3, gems); HOLD(gmBloodGems, 4, gameObject(&setType)); HOLD(gmGoldFinger, 5, game.finger);
    HOLD(gmData, 7, game.data); HOLD(gmWeapons, 8, game.facade); HOLD(gmEggs, 9, game.eggs);
#undef HOLD
    BIND(gmFingerActive, boolType, 6, flag); BIND(fingerElapsed, floatType, 0, single);
    BIND(feverActive, boolType, 0, flag); BIND(feverElapsed, floatType, 1, single);
    BIND(feverDuration, floatType, 2, single); BIND(pickupHoming, boolType, 0, flag);
    BIND(enemyHealth, floatType, 0, single); BIND(stageEnemies, listType, 0, object);
    BIND(stageEvents, eventsType, 1, object); BIND(stageSpawnType, intType, 2, whole);
    BIND(stageEnemyTypes, listType, 3, object); BIND(characterWeapons, plainType, 0, object);
    BIND(activeEquipment, listType, 0, object); BIND(equipmentType, intType, 0, whole);
    BIND(equipmentLevel, intType, 1, whole); BIND(equipmentLevels, intType, 2, whole);
    BIND(characterMagnet, zoneType, 1, object); BIND(floatValue, floatType, 0, single);
    BIND(floatEggs, floatType, 1, single);
    BIND(phaserBody, bodyType, 1, object); BIND(bodyIsCircle, boolType, 0, flag);
    BIND(eggCount, dictionaryType, 2, object); BIND(treasureChances, listType, 0, object);
    BIND(treasurePrizes, listType, 1, object);
    BIND(feverCurrent, plainType, 0, object)->fixed.object = game.fever;
    BIND(pickupItems, listType, 0, object)->fixed.object = game.pickups;
#undef BIND
    assert(field <= (int)(sizeof(fields) / sizeof(*fields)));
    game.stage->cells[0].object = game.enemies;
    game.stage->cells[1].object = game.events;
    game.stage->cells[3].object = gameList(&anyArray);
    game.character->cells[0].object = game.weapons;
    game.character->cells[1].object = game.zone;

    static const Method alive = {.body = yes}, screen = {.body = openScreen}, vacuum = {.body = pullGems},
        rosary = {.body = hurtEnemies}, fever = {.body = startFever}, finger = {.body = startFinger},
        pickup = {.body = makePickup}, lights = {.body = activeLights}, position = {.body = standAt},
        drop = {.body = dropWeapon}, egg = {.body = lightEgg}, zone = {.body = resizeZone}, quiet = {.body = nothing},
        radius = {.body = readPhaserRadius};
    vsMethod.unityAlive = vsMethod.unityId = &alive;
    vsMethod.enterShop = vsMethod.openArcana = vsMethod.openSurvarots = &screen;
    vsMethod.vacuum = &vacuum; vsMethod.rosary = &rosary; vsMethod.goldFever = &fever; vsMethod.goldFinger = &finger;
    vsMethod.makePickup = vsMethod.makeTreasure = &pickup; vsMethod.activeDestructibles = &lights;
    vsMethod.position = &position; vsMethod.removeWeapon = &drop; vsMethod.lightEgg = &egg;
    vsMethod.updateMagnet = &zone;
    vsMethod.phaserRadius = &radius;
    vsMethod.save = vsMethod.treasureInit = vsMethod.treasureLevel = &quiet;
    return (VSLive){.manager = game.manager, .options = game.options, .config = game.config,
                    .character = game.character, .stats = game.stats, .online = VS_ONLINE_NO};
}
