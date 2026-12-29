#define _DEFAULT_SOURCE 1
#include <assert.h>
#include <stddef.h>
#include <stdio.h>
#include "MailboxProtocol.h"
#include "MahjongInventory.h"
#include "MahjongInventoryMutations.h"
#include "MahjongSpiritProgress.h"
#include "MahjongOfferingGuardOwner.h"
#include "MahjongMatchMutations.h"

struct Il2CppClass { int id; };
struct Il2CppObject {
    Class *klass;
    int32_t unityID;
    Object *refs[5];
    int32_t ints[4];
    uint8_t flag;
    Object *decimals[2];
};
struct FieldInfo { size_t offset, size; };
struct MethodInfo { int id; };

static Class unityClass = {1}, intClass = {2}, boolClass = {3}, decimalClass = {4}, matchListClass = {6};
static Method isAlive = {1}, instanceID = {2}, addDraws = {3}, addScore = {4}, setScore = {5}, fromInt64 = {6}, subtract = {7}, changeWinSlots = {8}, destroySpirit = {9}, forceWin = {10}, compareDecimal = {11};
static int forcedWins;
static Method getProgress={12},setProgress={13},getProgressBuffList={14},applyProgressGrowth={15};
static bool retireProgressCallback;
static int progressInvokes;
static int mutations, inventoryMutations;
static Object *destroyFixtureList;
static Object **destroyFixtureItems;
static bool raiseAfterDestroy;
static bool raiseAfterDraw, replaceAfterDraw;
static Field staticRoot, staticSaveRoot;
static Object *currentRoot, *currentSaveRoot;
static Object savedSlot, saver, manager;
static Field playerField = {offsetof(Object, refs[0]), sizeof(Object *)};
static Field statsField = {offsetof(Object, refs[1]), sizeof(Object *)};
static Field boardField = {offsetof(Object, refs[2]), sizeof(Object *)};
static Field flagField = {offsetof(Object, flag), sizeof(uint8_t)};
static Field int0 = {offsetof(Object, ints[0]), sizeof(int32_t)};
static Field int1 = {offsetof(Object, ints[1]), sizeof(int32_t)};
static Field int2 = {offsetof(Object, ints[2]), sizeof(int32_t)};
static Field int3 = {offsetof(Object, ints[3]), sizeof(int32_t)};
static Field soulField = {offsetof(Object, refs[1]), sizeof(Object *)};
static Field handField = {offsetof(Object, refs[2]), sizeof(Object *)};
static Field swapField = {offsetof(Object, refs[3]), sizeof(Object *)};
static Field huField = {offsetof(Object, refs[4]), sizeof(Object *)};
static Field decimal0 = {offsetof(Object, decimals[0]), sizeof(Object *)};
static Field decimal1 = {offsetof(Object, decimals[1]), sizeof(Object *)};

static Field *changeRootOnRead, *replaceReferenceOnRead;
static Object **referenceToReplace, *replacementReference, *replaceReferenceOwner;
static Object boxedBool = {.klass = &boolClass}, boxedInt = {.klass = &intClass};
static Object *weakTargets[512];
static uintptr_t nextWeak = 1;
static uintptr_t weakRef(Object *object, bool resurrection) {
    assert(object && !resurrection && nextWeak < sizeof(weakTargets)/sizeof(*weakTargets));
    uintptr_t ref = nextWeak++;
    weakTargets[ref] = object;
    return ref;
}
static Object *weakTarget(uintptr_t ref) { return weakTargets[ref]; }
static void freeWeak(uintptr_t ref) { assert(ref < nextWeak); weakTargets[ref] = NULL; }
static bool initialized(Class *c) { return c != NULL; }
static Class *objectClass(Object *object) { return object->klass; }
static bool assignable(Class *expected, Class *observed) { return expected == observed; }
static void *threadCurrent(void) { return &staticRoot; }
static void readStatic(Field *f, void *out) { assert(f == &staticRoot || f == &staticSaveRoot); *(Object **)out = f==&staticRoot?currentRoot:currentSaveRoot; }
static void readField(Object *owner, Field *field, void *out) {
    assert(owner && field);
    memcpy(out, (char *)owner + field->offset, field->size);
    if (field == changeRootOnRead) currentRoot = NULL;
    if (field == replaceReferenceOnRead && owner == replaceReferenceOwner) *referenceToReplace = replacementReference;
}
static void writeField(Object *owner, Field *field, void *value) {
    assert(owner&&field);
    memcpy((unsigned char*)owner+field->offset,value,field->size);
}
static Object *boxedField(Field *field, Object *owner) {
    Object *value;
    readField(owner, field, &value);
    return value;
}
static Object decimalTarget = {.klass = &decimalClass}, decimalDelta = {.klass = &decimalClass};
static __int128 fakeDecimal(const int32_t *fields) {
    assert(((uint32_t)fields[0] & 0xff0000) == 0);
    unsigned __int128 value = ((unsigned __int128)(uint32_t)fields[1] << 64) |
        ((uint64_t)(uint32_t)fields[3] << 32) | (uint32_t)fields[2];
    return (uint32_t)fields[0] >> 31 ? -(__int128)value : (__int128)value;
}
static void setFakeDecimal(Object *box, __int128 value) {
    unsigned __int128 magnitude = value < 0 ? -value : value;
    box->ints[0] = value < 0 ? (int32_t)UINT32_C(0x80000000) : 0;
    box->ints[1] = (int32_t)(magnitude >> 64);
    box->ints[2] = (int32_t)magnitude;
    box->ints[3] = (int32_t)(magnitude >> 32);
}
static Object *invoke(const Method *method, void *owner, void **args, Exception **exception) {
    *exception = NULL;
    if (method->id == 1) {
        Object *candidate = args[0];
        boxedBool.flag = candidate->unityID != 0;
        return &boxedBool;
    }
    if (method->id == 3) {
        assert(owner && args && !*(uint8_t *)args[1]);
        ++mutations;
        ((Object *)owner)->ints[0] += *(int32_t *)args[0];
        if (raiseAfterDraw) *exception = (Exception *)owner;
        if (replaceAfterDraw) currentRoot = NULL;
        return NULL;
    }
    if (method->id == 4 || method->id == 5) {
        assert(owner && args);
        Object *board = owner, *box = board->decimals[method->id == 4 ? 0 : 1];
        __int128 value = fakeDecimal(args[0]);
        if (method->id == 4) value += fakeDecimal(box->ints);
        setFakeDecimal(box, value);
        return NULL;
    }
    if (method->id == 6) {
        assert(!owner);
        setFakeDecimal(&decimalTarget, *(int64_t *)args[0]);
        return &decimalTarget;
    }
    if (method->id == 7) {
        assert(!owner);
        setFakeDecimal(&decimalDelta, fakeDecimal(args[0]) - fakeDecimal(args[1]));
        return &decimalDelta;
    }
    if (method->id == 8) {
        assert(owner && args);
        Object *hu = owner;
        hu->refs[0]->ints[0] += *(int32_t *)args[0];
        return NULL;
    }
    if (method->id == 9) {
        assert(owner && args && destroyFixtureList && destroyFixtureItems);
        Object *target = args[0];
        int32_t count = destroyFixtureList->ints[0], index = -1;
        for (int32_t i = 0; i < count; ++i)
            if (destroyFixtureItems[i] == target) index = i;
        assert(index >= 0);
        ++inventoryMutations;
        memmove(destroyFixtureItems + index, destroyFixtureItems + index + 1,
                (size_t)(count - index - 1) * sizeof(Object *));
        destroyFixtureItems[count - 1] = NULL;
        --destroyFixtureList->ints[0];
        ++destroyFixtureList->ints[1];
        target->unityID = 0;
        if (raiseAfterDestroy) *exception = (Exception *)owner;
        return NULL;
    }
    if (method->id == 10) {
        assert(owner);
        ++forcedWins;
        Object *scene = owner, *board = scene->refs[2];
        // Exact stock DebugForceWin first neutralizes AI. AddPlayerScore
        // catches positive overflow and constructs Decimal.MaxValue.
        setFakeDecimal(board->decimals[1],0);
        __int128 value=fakeDecimal(board->decimals[0]->ints),max=(((__int128)1)<<96)-1;
        setFakeDecimal(board->decimals[0],value<max?value+1:max);
        scene->flag=1;return NULL;
    }
    if (method->id == 11) {
        __int128 a=fakeDecimal(args[0]),b=fakeDecimal(args[1]);
        boxedInt.ints[0]=a>b?1:a<b?-1:0;
        return &boxedInt;
    }
    if(method->id==12) {boxedInt.ints[0]=((Object*)owner)->ints[0];return &boxedInt;}
    if(method->id==13) {++progressInvokes;((Object*)owner)->ints[0]=*(int32_t*)args[0];return NULL;}
    if(method->id==14) return ((Object*)owner)->refs[2];
    if(method->id==15) {
        ++progressInvokes;Object *display=owner,*buff=display->refs[3];float current;
        memcpy(&current,&buff->ints[0],sizeof(current));current+=*(float*)args[1];
        memcpy(&buff->ints[0],&current,sizeof(current));
        if(retireProgressCallback)currentRoot=NULL;
        return NULL;
    }
    assert(method->id == 2 && owner);
    boxedInt.ints[0] = ((Object *)owner)->unityID;
    return &boxedInt;
}
static void *unbox(Object *box) {
    if (box->klass == &boolClass) return &box->flag;
    if (box->klass == &decimalClass) return box->ints;
    assert(box->klass == &intClass);
    return box->ints;
}

static void mockBindings(void) {
    managed.thread_current = threadCurrent;
    managed.object_get_class = objectClass;
    managed.class_is_assignable_from = assignable;
    managed.class_is_inited = initialized;
    managed.field_static_get_value = readStatic;
    managed.field_get_value = readField;
    managed.field_set_value = writeField;
    managed.field_get_value_object = boxedField;
    managed.runtime_invoke = invoke;
    managed.object_unbox = unbox;
    managed.gchandle_new_weakref = weakRef;
    managed.gchandle_get_target = weakTarget;
    managed.gchandle_free = freeWeak;
    api.unityObject = &unityClass;
    api.boolean = &boolClass;
    api.integer = &intClass;
    api.identity = &instanceID;
    api.isAlive = &isAlive;
    api.manager=api.saver=api.gameSaver=&unityClass;
    api.managerInstance=&staticSaveRoot;api.managerSaver=&playerField;api.managerGameSaver=&soulField;
    api.gameSaverSlot=&int0;
    savedSlot=(Object){.klass=&unityClass,.unityID=101,.ints={0}};
    saver=(Object){.klass=&unityClass,.unityID=102};
    manager=(Object){.klass=&unityClass,.unityID=103,.refs={&saver,&savedSlot}};
    currentSaveRoot=&manager;
    matchAPI.ready = true;
    matchAPI.scene = matchAPI.player = matchAPI.stats = matchAPI.scoreboard =
        matchAPI.hp = matchAPI.soul = matchAPI.hand = matchAPI.swap = matchAPI.draws = matchAPI.hu = &unityClass;
    matchAPI.decimal = &decimalClass;
    matchAPI.instance = &staticRoot;
    matchAPI.scenePlayer = &playerField;
    matchAPI.sceneStats = &statsField;
    matchAPI.sceneBoard = &boardField;
    matchAPI.roundEnded = &flagField;
    matchAPI.battleSeed = &int3;
    matchAPI.addDraws = &addDraws;
    matchAPI.addPlayerScore = &addScore;
    matchAPI.setOpponentScore = &setScore;
    matchAPI.decimalFromInt64 = &fromInt64;
    matchAPI.decimalSubtract = &subtract;
    matchAPI.playerHP = &playerField;
    matchAPI.playerSoul = &soulField;
    matchAPI.playerHand = &handField;
    matchAPI.playerSwap = &swapField;
    matchAPI.playerHu = &huField;
    matchAPI.hpValue = matchAPI.soulValue = &int0;
    matchAPI.hpMax = matchAPI.soulMax = &int1;
    matchAPI.turnCount = &int0;
    matchAPI.statsPlayer = matchAPI.boardPlayer = &decimal0;
    matchAPI.statsOpponent = matchAPI.boardOpponent = &decimal1;
    matchAPI.initSwaps = &int0;
    matchAPI.drawOwner = matchAPI.swapDrawOwner = &playerField;
    matchAPI.drawsLeft = &int0;
    matchAPI.drawsTotal = &int1;
    matchAPI.fetchNumber = &int0;
    matchAPI.huCursor = &int0;
    matchAPI.swapHu = &soulField;
    matchAPI.huList = &playerField;
    matchAPI.huListType = &matchListClass;
    matchAPI.huListSize = &int0;
    matchAPI.changeWinSlots = &changeWinSlots;
    matchAPI.forceWin = &forceWin;
    matchAPI.decimalCompare = &compareDecimal;
    matchAPI.decimalFlags = &int0;
    matchAPI.decimalHigh = &int1;
    matchAPI.decimalLow = &int2;
    matchAPI.decimalMiddle = &int3;
}

static void testExactDecimals(void) {
    char text[40];
    assert(matchDecimalText(0, UINT32_MAX, UINT32_MAX, UINT32_MAX, text));
    assert(!strcmp(text, "79228162514264337593543950335"));
    assert(matchDecimalText(UINT32_C(0x801c0000), 0, 1, 0, text));
    assert(!strcmp(text, "-0.0000000000000000000000000001"));
    assert(matchDecimalText(UINT32_C(0x00020000), 0, 12345, 0, text));
    assert(!strcmp(text, "123.45"));
    assert(!matchDecimalText(UINT32_C(0x001d0000), 0, 1, 0, text));
    assert(!matchDecimalText(1, 0, 1, 0, text));
}

typedef struct {
    Object base;
    Object *items[3];
} MockInventoryArray;

static uint32_t mockInventoryArrayLength(Object *array) { return (uint32_t)array->ints[0]; }
static uint32_t mockInventoryArrayBytes(Object *array) { return mockInventoryArrayLength(array) * sizeof(Object *); }
static uint32_t mockInventoryArrayHeader(void) { return offsetof(MockInventoryArray, items); }

static void testInventoryItems(void) {
    Class listClass = {5}, arrayClass = {6};
    managed.array_length = mockInventoryArrayLength;
    managed.array_get_byte_length = mockInventoryArrayBytes;
    managed.array_object_header_size = mockInventoryArrayHeader;
    InventoryList listBinding = {.type = &listClass, .reference = &soulField, .size = &int0,
        .version = &int1, .items = &handField, .array = &arrayClass, .element = &unityClass};
    InventoryDisplay displayBinding = {.type = &unityClass, .id = &int0, .level = &int1};
    Object first = {.klass = &unityClass, .unityID = 35, .ints = {111, 2}};
    Object second = {.klass = &unityClass, .unityID = 36, .ints = {111, 3}};
    MockInventoryArray array = {.base = {.klass = &arrayClass, .ints = {3}}, .items = {&first, &second, NULL}};
    MockInventoryArray replacement = {.base = {.klass = &arrayClass, .ints = {3}}, .items = {&second, &first, NULL}};
    Object list = {.klass = &listClass, .refs = {NULL, NULL, &array.base}, .ints = {2, 7}};
    Object container = {.klass = &unityClass, .unityID = 37, .refs = {NULL, &list}};
    changeRootOnRead = NULL;

    InventoryItems items = readInventoryItems(&list, listBinding, displayBinding, &container, &unityClass, (MatchInt){true,2});
    assert(items.present && items.version == 7 && items.count == 2);
    assert(items.items[0].instance == 35 && items.items[1].instance == 36);
    assert(items.items[0].id == 111 && items.items[1].id == 111 && items.items[1].level.value == 3);
    char json[256], small[20];
    assert(formatInventoryItems(items,json,sizeof(json)) > 0 && strstr(json,"\"instance\":35") && strstr(json,"\"instance\":36"));
    assert(formatInventoryItems(items,small,sizeof(small)) == 4 && !strcmp(small,"null"));
    disposeInventoryItems(&items);
    assert(!items.present && !items.items);

    // The same catalog ID may appear on distinct physical objects, but the
    // same physical Unity instance appearing twice is not a complete list.
    array.items[1] = &first;
    items = readInventoryItems(&list, listBinding, displayBinding, &container, &unityClass, (MatchInt){true,2});
    assert(!items.present);
    array.items[1] = &second;
    items = readInventoryItems(&list, listBinding, displayBinding, &container, &unityClass, (MatchInt){true,4});
    assert(!items.present); // logical count exceeds array length
    replaceReferenceOnRead = &int0;
    replaceReferenceOwner = &list;
    referenceToReplace = &list.refs[2];
    replacementReference = &replacement.base;
    items = readInventoryItems(&list, listBinding, displayBinding, &container, &unityClass, (MatchInt){true,2});
    assert(!items.present); // changed backing array during read
    replaceReferenceOnRead = NULL;

    list.ints[0] = 0;
    items = readInventoryItems(&list, listBinding, displayBinding, &container, &unityClass, (MatchInt){true,0});
    assert(items.present && !items.count);
    assert(formatInventoryItems(items,json,sizeof(json)) > 0 && strstr(json,"\"items\":[]"));
    disposeInventoryItems(&items);
    puts("demonic_mahjong_owned_inventory_items_ok");
}

static void testInventory(void) {
    // Different classes distinguish the ordinary list from Unity's scene objects.
    Class listClass = {5};
    inventoryAPI.ready = true;
    inventoryAPI.spirit = inventoryAPI.relic = inventoryAPI.offering = &unityClass;
    inventoryAPI.playerSpirit = &playerField;
    inventoryAPI.sceneRelic = &statsField;
    inventoryAPI.sceneOffering = &boardField;
    inventoryAPI.playerOffering = &soulField;
    inventoryAPI.relicSpirit = inventoryAPI.offeringPlayer = &playerField;
    inventoryAPI.spiritSlotCount = &int1;
    inventoryAPI.spiritDisplays = inventoryAPI.relicDisplays = inventoryAPI.offeringDisplays =
        (InventoryList){ .reference = &soulField, .size = &int0, .type = &listClass };

    Object spiritList = {.klass = &listClass, .ints = {2}};
    Object relicList = {.klass = &listClass, .ints = {3}};
    Object offeringList = {.klass = &listClass, .ints = {1}};
    Object changedList = {.klass = &listClass, .ints = {7}};
    Object spirit = {.klass = &unityClass, .unityID = 21, .refs = {NULL, &spiritList}, .ints = {0, 4}};
    Object relic = {.klass = &unityClass, .unityID = 22, .refs = {&spirit, &relicList}};
    Object offering = {.klass = &unityClass, .unityID = 23, .refs = {NULL, &offeringList}};
    Object player = {.klass = &unityClass, .unityID = 24, .refs = {&spirit, &offering}};
    offering.refs[0] = &player;
    Object scene = {.klass = &unityClass, .unityID = 25, .refs = {&player, &relic, &offering}};

    changeRootOnRead = NULL;
    currentRoot = NULL;
    MahjongInventoryObservation r;
    assert(observeInventory(&r, true) && r.owner == OWNER_ABSENT && !r.spiritSlots.present);
    currentRoot = &scene;
    assert(observeInventory(&r, true) && r.owner == OWNER_PRESENT && r.sceneInstance == 25);
    assert(r.playerInstance.value == 24 && r.spiritContainerInstance.value == 21 && r.relicContainerInstance.value == 22 && r.offeringContainerInstance.value == 23);
    assert(r.spiritSlots.present && r.spiritSlots.value == 4 && r.spiritCount.present && r.spiritCount.value == 2);
    assert(r.relicCount.present && r.relicCount.value == 3 && r.offeringCount.present && r.offeringCount.value == 1);
    char json[512];
    assert(formatInventory(&r, json, sizeof(json)) > 0 && strstr(json, "\"spiritSlots\":4"));

    relic.refs[0] = &offering; // An old or other-player relic container cannot confer ownership.
    assert(observeInventory(&r, true) && !r.relicContainerInstance.present && !r.relicCount.present && r.spiritSlots.present && r.offeringCount.present);
    relic.refs[0] = &spirit;
    offering.refs[0] = &relic;
    assert(observeInventory(&r, true) && !r.offeringContainerInstance.present && !r.offeringCount.present && r.relicCount.present);
    offering.refs[0] = &player;

    spirit.unityID = 0;
    assert(observeInventory(&r, true) && !r.spiritSlots.present && !r.spiritCount.present && !r.relicCount.present && r.offeringCount.present);
    spirit.unityID = 21;
    spiritList.ints[0] = -1;
    assert(observeInventory(&r, true) && r.spiritSlots.present && !r.spiritCount.present && r.offeringCount.present);
    spiritList.ints[0] = 2;

    scene.flag = 1;
    assert(observeInventory(&r, true) && r.owner == OWNER_PRESENT && !r.spiritSlots.present && !r.offeringCount.present);
    scene.flag = 0;
    replaceReferenceOnRead = &int0;
    replaceReferenceOwner = &spiritList;
    referenceToReplace = &spirit.refs[1];
    replacementReference = &changedList;
    assert(observeInventory(&r, true) && r.spiritSlots.present && !r.spiritCount.present && r.relicCount.present && r.offeringCount.present);
    replaceReferenceOnRead = NULL;
    assert(observeInventory(&r, true) && r.spiritCount.present && r.spiritCount.value == 7);

    changeRootOnRead = &int1;
    assert(observeInventory(&r, true) && r.owner == OWNER_UNKNOWN && !r.spiritSlots.present && !r.relicCount.present && !r.offeringCount.present);
    assert(formatInventory(&r, json, sizeof(json)) > 0 && strstr(json, "\"ownerObservation\":\"unknown\"") && strstr(json, "\"spiritSlots\":null"));
    changeRootOnRead = NULL;
    puts("demonic_mahjong_inventory_observation_ok");
}

static void testOfferingGuard(void) {
    Class listClass={51},arrayClass={52};
    managed.array_length=mockInventoryArrayLength;
    managed.array_get_byte_length=mockInventoryArrayBytes;
    managed.array_object_header_size=mockInventoryArrayHeader;
    inventoryAPI.offeringDisplays=(InventoryList){.type=&listClass,.reference=&soulField,.size=&int0,
        .version=&int1,.items=&handField,.array=&arrayClass,.element=&unityClass};
    inventoryAPI.offeringItem.type=&unityClass;
    Object a={.klass=&unityClass,.unityID=51},b={.klass=&unityClass,.unityID=52};
    MockInventoryArray array={.base={.klass=&arrayClass,.ints={3}},.items={&a,&b,NULL}};
    Object list={.klass=&listClass,.ints={2,7},.refs={NULL,NULL,&array.base}};
    Object offering={.klass=&unityClass,.unityID=53,.refs={NULL,&list}};
    Object player={.klass=&unityClass,.unityID=54,.refs={NULL,&offering}};
    offering.refs[0]=&player;
    Object scene={.klass=&unityClass,.unityID=55,.refs={&player,NULL,&offering},.ints={0,0,0,321}};
    currentRoot=&scene;
    currentSaveRoot=&manager;savedSlot.ints[0]=0;
    MatchOwner owner,guardSave;
    assert(readOfferingGuardOwner(&owner,true));
    assert(guardCurrentSave(&guardSave)&&bindMatchOwner(&offeringGuardSave,guardSave)&&offeringGuardSameSave());
    assert(offeringGuardContains(owner,&a)&&offeringGuardContains(owner,&b));
    Object foreign=a;assert(!offeringGuardContains(owner,&foreign));
    array.items[1]=&a;assert(!offeringGuardContains(owner,&a));
    array.items[1]=&b;
    b.unityID=0;assert(!offeringGuardContains(owner,&b));b.unityID=52;
    savedSlot.ints[0]=1;
    assert(!offeringGuardContains(owner,&a)&&!offeringGuardSameSave()&&!offeringGuardSave.token[0]);
    savedSlot.ints[0]=0;
    clearOfferingGuard();clearOfferingGuardBinding();currentRoot=NULL;
    puts("demonic_mahjong_offering_guard_owner_ok");
}

static const uint16_t mockTerm[] = {
    'L','i','n','g','Y','o','n','g','/','I','n','d','i','v','i','d','u','a','l','/','1','0','0','_','t','e','s','t','/','N','a','m','e'
};
static int32_t mockStringLength(Object *value) { (void)value; return sizeof(mockTerm)/sizeof(*mockTerm); }
static const uint16_t *mockStringChars(Object *value) { (void)value; return mockTerm; }
static void testInventoryNameTerm(void) {
    Class localized = {41}, string = {42};
    inventoryAPI.localizedString = &localized;
    inventoryAPI.string = &string;
    inventoryAPI.termValue = &playerField;
    managed.string_length = mockStringLength;
    managed.string_chars = mockStringChars;
    Object term = {.klass = &string};
    Object localizedBox = {.klass = &localized, .refs = {&term}};
    Object payload = {.klass = &unityClass, .refs = {&localizedBox}};
    char output[96] = {0};
    inventoryNameTerm(&payload,&playerField,output);
    assert(!strcmp(output,"LingYong/Individual/100_test/Name"));
    payload.refs[0] = &term; output[0] = 0;
    inventoryNameTerm(&payload,&playerField,output);
    assert(!output[0]); // a different field type cannot confer a label
    puts("demonic_mahjong_inventory_name_term_ok");
}

static void testRemoveSpirit(void) {
    Class listClass = {5}, arrayClass = {6};
    inventoryAPI.pipeline = &unityClass;
    inventoryAPI.scenePipeline = inventoryAPI.playerPipeline = &swapField;
    inventoryAPI.pipelinePlayer = &playerField;
    inventoryAPI.pipelineSpirit = &soulField;
    inventoryAPI.destroySpirit = &destroySpirit;
    inventoryAPI.spiritDisplays = (InventoryList){.type = &listClass, .reference = &soulField, .size = &int0,
        .version = &int1, .items = &handField, .array = &arrayClass, .element = &unityClass};
    inventoryAPI.spiritItem = (InventoryDisplay){.type = &unityClass, .id = &int0, .level = &int1};
    Object a = {.klass = &unityClass, .unityID = -31, .ints = {100, 2}};
    Object b = {.klass = &unityClass, .unityID = -32, .ints = {100, 1}};
    MockInventoryArray array = {.base = {.klass = &arrayClass, .ints = {3}}, .items = {&a, &b, NULL}};
    Object list = {.klass = &listClass, .refs = {NULL, NULL, &array.base}, .ints = {2, -7}};
    Object spirit = {.klass = &unityClass, .unityID = -12, .refs = {NULL, &list}, .ints = {0,4}};
    Object player = {.klass = &unityClass, .unityID = -22, .refs = {&spirit}};
    Object pipeline = {.klass = &unityClass, .unityID = -23, .refs = {&player, &spirit}};
    player.refs[3] = &pipeline;
    Object scene = {.klass = &unityClass, .unityID = -42, .refs = {&player, NULL, NULL, &pipeline}, .ints = {0,0,0,9}};
    currentRoot = &scene;
    destroyFixtureList = &list;
    destroyFixtureItems = array.items;
    MahjongInventoryObservation r;
    assert(observeInventory(&r,true) && r.spiritItems.present && strlen(r.spiritOwner) == 32);
    char wire[112];
    snprintf(wire,sizeof(wire),"remove_spirit:%s:-7:-31:100:2",r.spiritOwner);
    MGTMailboxRequest packet = {1,(const unsigned char *)wire,strlen(wire)};
    RemoveSpiritRequest request;
    assert(parseRemoveSpirit(&packet,&request) && request.instance == -31);
    disposeInventory(&r);
    RemoveSpiritRequest stale = request;
    stale.version++;
    assert(executeRemoveSpirit(stale) == INVENTORY_NOT_STARTED && inventoryMutations == 0);
    stale = request; stale.id++;
    assert(executeRemoveSpirit(stale) == INVENTORY_NOT_STARTED && inventoryMutations == 0);
    pipeline.refs[0] = &spirit;
    assert(executeRemoveSpirit(request) == INVENTORY_NOT_STARTED && inventoryMutations == 0);
    pipeline.refs[0] = &player;
    // The physical scene/list may linger across a profile switch. The
    // earlier owner token must reject even though those objects did not move.
    savedSlot.ints[0]++;
    assert(executeRemoveSpirit(request) == INVENTORY_NOT_STARTED && inventoryMutations == 0);
    savedSlot.ints[0]--;
    Object replacementSaver=saver;
    manager.refs[0]=&replacementSaver;
    assert(executeRemoveSpirit(request) == INVENTORY_NOT_STARTED && inventoryMutations == 0);
    manager.refs[0]=&saver;
    assert(executeRemoveSpirit(request) == INVENTORY_CONFIRMED && inventoryMutations == 1);
    assert(a.unityID == 0 && b.unityID == -32 && array.items[0] == &b && list.ints[0] == 1);
    assert(executeRemoveSpirit(request) == INVENTORY_NOT_STARTED && inventoryMutations == 1);
    assert(observeInventory(&r,true) && r.spiritItems.present && r.spiritItems.count == 1);
    snprintf(wire,sizeof(wire),"remove_spirit:%s:-6:-32:100:1",r.spiritOwner);
    packet.length = strlen(wire);
    assert(parseRemoveSpirit(&packet,&request));
    disposeInventory(&r);
    raiseAfterDestroy = true;
    assert(executeRemoveSpirit(request) == INVENTORY_UNCONFIRMED && inventoryMutations == 2);
    raiseAfterDestroy = false;
    clearInventoryBinding();
    puts("demonic_mahjong_remove_owned_spirit_ok");
}

static void testSpiritProgress(void) {
    Class listType={5},arrayType={6},payloadType={7},savedType={8},buffType={9},buffListType={10};
    inventoryAPI.pipeline=&unityClass;
    inventoryAPI.scenePipeline=inventoryAPI.playerPipeline=&swapField;
    inventoryAPI.pipelinePlayer=&playerField;inventoryAPI.pipelineSpirit=&soulField;
    inventoryAPI.destroySpirit=&destroySpirit;
    inventoryAPI.spiritDisplays=(InventoryList){.type=&listType,.reference=&soulField,.size=&int0,
        .version=&int1,.items=&handField,.array=&arrayType,.element=&unityClass};
    inventoryAPI.spiritItem=(InventoryDisplay){.type=&unityClass,.payload=&payloadType,.payloadField=&statsField,
        .id=&int0,.level=&int1,.levelOnPayload=true};
    spiritProgressAPI.saved=&savedType;spiritProgressAPI.savedData=&handField;
    spiritProgressAPI.savedID=&int0;spiritProgressAPI.savedGrowth=spiritProgressAPI.savedCharge=&int1;
    spiritProgressAPI.cat=spiritProgressAPI.pixiu=&unityClass;spiritProgressAPI.catReady=spiritProgressAPI.growthReady=true;
    spiritProgressAPI.catThreshold=&int2;spiritProgressAPI.getCatCount=&getProgress;spiritProgressAPI.setCatCount=&setProgress;
    spiritProgressAPI.buff=&buffType;spiritProgressAPI.buffList=&buffListType;
    spiritProgressAPI.growthBuff=&swapField;spiritProgressAPI.buffValue=&int0;spiritProgressAPI.growthMulti=&int2;
    spiritProgressAPI.getBuffList=&getProgressBuffList;spiritProgressAPI.applyGrowth=&applyProgressGrowth;
    Object catPayload={.klass=&payloadType,.ints={140,1,5}},catSaved={.klass=&savedType,.ints={140,1}};
    Object pixiuPayload={.klass=&payloadType,.ints={112,1}},pixiuSaved={.klass=&savedType,.ints={112,0}};
    Object pixiuBuff={.klass=&buffType},buffList={.klass=&buffListType};
    float initial=10;
    memcpy(&pixiuBuff.ints[0],&initial,sizeof(initial));memcpy(&pixiuSaved.ints[1],&initial,sizeof(initial));
    Object cat={.klass=&unityClass,.unityID=-31,.refs={NULL,&catPayload,&catSaved},.ints={2}};
    Object pixiu={.klass=&unityClass,.unityID=-32,.refs={NULL,&pixiuPayload,&pixiuSaved,&pixiuBuff}};
    MockInventoryArray array={.base={.klass=&arrayType,.ints={2}},.items={&cat,&pixiu}};
    Object list={.klass=&listType,.refs={NULL,NULL,&array.base},.ints={2,7}};
    Object spirit={.klass=&unityClass,.unityID=-12,.refs={NULL,&list},.ints={0,4}};
    Object player={.klass=&unityClass,.unityID=-22,.refs={&spirit}};
    Object pipeline={.klass=&unityClass,.unityID=-23,.refs={&player,&spirit,&buffList}};
    player.refs[3]=&pipeline;
    Object scene={.klass=&unityClass,.unityID=-42,.refs={&player,NULL,NULL,&pipeline},.ints={0,0,0,9}};
    currentRoot=&scene;
    MahjongInventoryObservation obs;
    assert(observeInventory(&obs,true)&&obs.spiritItems.count==2&&obs.spiritOwner[0]);
    char wire[144],json[1024];
    assert(formatSpiritProgress(&obs,json,sizeof(json))>0&&strstr(json,"\"charge\":2,\"maximum\":4")&&strstr(json,"\"growthBits\":1092616192"));
    SpiritProgressRequest req;
    snprintf(wire,sizeof(wire),"spirit_progress:%s:7:-31:140:2:1:4",obs.spiritOwner);
    MGTMailboxRequest packet={1,(const unsigned char*)wire,strlen(wire)};
    assert(parseSpiritProgress(&packet,&req));uint32_t actual;bool has;
    assert(executeSpiritProgress(req,&actual,&has)==INVENTORY_CONFIRMED&&has&&actual==4&&cat.ints[0]==4&&catSaved.ints[1]==4);
    req.target=5;assert(executeSpiritProgress(req,&actual,&has)==INVENTORY_NOT_STARTED&&cat.ints[0]==4);
    snprintf(wire,sizeof(wire),"spirit_progress:%s:7:-32:112:2:0:1101004800",obs.spiritOwner);
    packet.length=strlen(wire);assert(parseSpiritProgress(&packet,&req));
    assert(executeSpiritProgress(req,&actual,&has)==INVENTORY_CONFIRMED&&has&&actual==1101004800U);
    assert((uint32_t)pixiuBuff.ints[0]==1101004800U&&(uint32_t)pixiuSaved.ints[1]==1101004800U&&cat.ints[0]==4);
    // A callback that actually changes the scene leaves the intermediate
    // outcome unknown; never perform a stale save-mirror write afterward.
    req.target=spiritGrowthBits(30.0f);retireProgressCallback=true;
    assert(executeSpiritProgress(req,&actual,&has)==INVENTORY_UNCONFIRMED&&!has&&
        (uint32_t)pixiuSaved.ints[1]==1101004800U);
    retireProgressCallback=false;disposeInventory(&obs);clearInventoryBinding();currentRoot=NULL;
    assert(progressInvokes==3);
    puts("demonic_mahjong_exact_spirit_progress_ok");
}

int main(void) {
    mockBindings();
    testExactDecimals();
    MahjongMatchObservation r;
    assert(observeMatch(&r) && r.owner == OWNER_ABSENT && !r.playerScore.present);
    Object score = {.klass = &decimalClass, .ints = {0, 0, 1, 0x200000}}; // 2^53 + 1
    Object statScore = {.klass = &decimalClass, .ints = {0x10000, 0, 123, 0}};
    Object opposingScore = {.klass = &decimalClass, .ints = {0x10000, 0, 321, 0}};
    Object hp = {.klass = &unityClass, .unityID = 1, .ints = {4, 6}};
    Object soul = {.klass = &unityClass, .unityID = 2, .ints = {9, 10}};
    Object hand = {.klass = &unityClass, .unityID = 3, .ints = {2}};
    Object draws = {.klass = &unityClass, .unityID = 4, .ints = {7, 20}};
    Object otherDraws = {.klass = &unityClass, .unityID = 5, .ints = {1, 3}};
    Object huList = {.klass = &matchListClass, .ints = {4}};
    Object hu = {.klass = &unityClass, .unityID = 7, .refs = {&huList}, .ints = {1}};
    Object swap = {.klass = &unityClass, .unityID = 6, .refs = {&draws,&hu}, .ints = {3}};
    Object player = {.klass = &unityClass, .unityID = 8, .refs = {&hp, &soul, &hand, &swap, &hu}};
    Object stats = {.klass = &unityClass, .unityID = 9, .refs = {&draws}, .ints = {2}, .decimals = {&statScore, &statScore}};
    Object board = {.klass = &unityClass, .unityID = 10, .decimals = {&score, &opposingScore}};
    Object scene = {.klass = &unityClass, .unityID = 11, .refs = {&player, &stats, &board}, .ints = {0,0,0,123}};
    currentRoot = &scene;
    assert(observeMatch(&r) && r.owner == OWNER_PRESENT && r.sceneInstance == 11);
    assert(r.roundEndedKnown && !r.roundEnded && r.playerInstance.value == 8 && r.statisticsInstance.value == 9);
    assert(r.health.value == 4 && r.maxHealth.value == 6 && r.soul.value == 9 && r.maxSoul.value == 10);
    assert(r.openingSwapsLeft.value == 2 && r.drawsLeft.value == 7 && r.drawsTotal.value == 20);
    assert(r.fetchNumber.value == 3 && r.huSlotCursor.value == 1);
    assert(r.winSlots.present && r.winSlots.value == 4 && r.winsRemaining.value == 3);
    assert(strlen(r.winOwner) == 32);
    assert(!strcmp(r.playerScore.value, "9007199254740993"));
    assert(!strcmp(r.statisticsPlayerScore.value, "12.3"));
    assert(strlen(r.drawOwner) == 32);
    char oldDrawSave[33],oldScoreSave[33],oldWinSave[33];
    strcpy(oldDrawSave,r.drawOwner);strcpy(oldScoreSave,r.scoreOwner);strcpy(oldWinSave,r.winOwner);
    savedSlot.ints[0]++;
    MatchDrawRequest staleDraw={.requested=100};strcpy(staleDraw.owner,oldDrawSave);
    MatchScoreRequest staleScore={.player=true,.requested=100};strcpy(staleScore.owner,oldScoreSave);
    MatchWinRequest staleWin={.requested=100};strcpy(staleWin.owner,oldWinSave);
    int32_t staleActual;bool staleHas;MatchDecimal staleDecimal;
    assert(executeMatchDrawsLeft(staleDraw,&staleActual,&staleHas)==MATCH_NOT_STARTED);
    assert(executeMatchScore(staleScore,&staleDecimal)==MATCH_NOT_STARTED);
    assert(executeMatchWinSlots(staleWin,&staleActual,&staleHas)==MATCH_NOT_STARTED);
    assert(observeMatch(&r)&&strcmp(r.drawOwner,oldDrawSave)&&strcmp(r.scoreOwner,oldScoreSave)&&strcmp(r.winOwner,oldWinSave));
    // ClearSaverOnNewGame can reuse identical seed, scene and saved objects.
    // All displayed run-specific match capabilities must nevertheless rotate.
    strcpy(oldDrawSave,r.drawOwner);strcpy(oldScoreSave,r.scoreOwner);strcpy(oldWinSave,r.winOwner);
    noteNativeNewRun();
    MatchOwners epochOwners;MahjongMatchObservation epochReport;
    assert(observeMatchOwner(&epochReport,&epochOwners)&&!sameDrawBinding(epochOwners.draw)&&
           !sameScoreBinding(epochOwners.score)&&!sameWinBinding(epochOwners.win));
    assert(observeMatch(&r)&&strcmp(r.drawOwner,oldDrawSave)&&strcmp(r.scoreOwner,oldScoreSave)&&strcmp(r.winOwner,oldWinSave));
    char original[33];
    strcpy(original, r.drawOwner);
    assert(observeMatch(&r) && !strcmp(r.drawOwner, original));
    // The seed can change while persistent scene components are reused.
    scene.ints[3]++;
    assert(observeMatch(&r) && strlen(r.drawOwner) == 32 && strcmp(r.drawOwner, original));
    strcpy(original, r.drawOwner);
    // Same simulated address with an expired native weak ref is a new owner.
    weakTargets[drawBinding.refs[4]] = NULL;
    assert(observeMatch(&r) && strlen(r.drawOwner) == 32 && strcmp(r.drawOwner, original));
    scene.flag = 1;
    assert(observeMatch(&r) && r.roundEnded && !r.drawOwner[0]);
    scene.flag = 0;
    assert(observeMatch(&r) && strlen(r.drawOwner) == 32 && strcmp(r.drawOwner, original));
    char json[768];
    assert(formatMatch(&r, json, sizeof(json)) > 0);
    assert(strstr(json, "\"playerScore\":\"9007199254740993\""));
    assert(strstr(json, "\"statisticsPlayerScore\":\"12.3\""));
    char winWire[64]; MatchWinRequest winRequest;
    snprintf(winWire,sizeof(winWire),"match_win_slots:%s:6",r.winOwner);
    MGTMailboxRequest winPacket = {1,(const unsigned char *)winWire,strlen(winWire)};
    int32_t winActual; bool hasWin;
    assert(parseMatchWinSlots(&winPacket,&winRequest));
    assert(executeMatchWinSlots(winRequest,&winActual,&hasWin) == MATCH_CONFIRMED && hasWin && winActual == 6);
    assert(observeMatch(&r) && r.winSlots.value == 6 && r.winsRemaining.value == 5 && r.huSlotCursor.value == 1);
    winRequest.requested = 0; // would remove an already-used slot
    assert(executeMatchWinSlots(winRequest,&winActual,&hasWin) == MATCH_NOT_STARTED && !hasWin);
    assert(huList.ints[0] == 6);
    winRequest.requested = 1; // only unused slots may be removed
    assert(executeMatchWinSlots(winRequest,&winActual,&hasWin) == MATCH_CONFIRMED && hasWin && winActual == 1);
    assert(observeMatch(&r) && r.winsRemaining.value == 0 && r.huSlotCursor.value == 1);
    Object replacementSlots = huList;
    hu.refs[0] = &replacementSlots;
    winRequest.requested = 4;
    assert(executeMatchWinSlots(winRequest,&winActual,&hasWin) == MATCH_NOT_STARTED);
    hu.refs[0] = &huList;
    assert(observeMatch(&r));
    assert(strlen(r.scoreOwner) == 32 && strcmp(r.drawOwner,r.scoreOwner));
    char scoreWire[80]; MatchScoreRequest scoreRequest;
    snprintf(scoreWire, sizeof(scoreWire), "match_score:%s:player:123456789012345", r.scoreOwner);
    MGTMailboxRequest scorePacket = {1, (const unsigned char *)scoreWire, strlen(scoreWire)};
    MatchDecimal actualScore;
    assert(parseMatchScore(&scorePacket,&scoreRequest));
    assert(executeMatchScore(scoreRequest,&actualScore) == MATCH_CONFIRMED);
    assert(actualScore.present && !strcmp(actualScore.value,"123456789012345"));
    assert(observeMatch(&r) && !strcmp(r.statisticsPlayerScore.value,"12.3") &&
           !strcmp(r.opponentScore.value,"32.1"));
    snprintf(scoreWire, sizeof(scoreWire), "match_score:%s:opponent:123", r.scoreOwner);
    scorePacket.length = strlen(scoreWire);
    assert(parseMatchScore(&scorePacket,&scoreRequest));
    assert(executeMatchScore(scoreRequest,&actualScore) == MATCH_CONFIRMED);
    assert(actualScore.present && !strcmp(actualScore.value,"123"));
    assert(observeMatch(&r) && !strcmp(r.playerScore.value,"123456789012345"));
    char oldScoreOwner[33]; strcpy(oldScoreOwner,r.scoreOwner);
    Object replacementBoard = board; // same Unity ID but different managed object.
    scene.refs[2] = &replacementBoard;
    assert(executeMatchScore(scoreRequest,&actualScore) == MATCH_NOT_STARTED && !actualScore.present);
    assert(observeMatch(&r) && strcmp(r.scoreOwner,oldScoreOwner));
    scene.refs[2] = &board;
    assert(observeMatch(&r) && strcmp(r.scoreOwner,oldScoreOwner));
    char wire[64];
    MatchDrawRequest request;
    snprintf(wire, sizeof(wire), "match_draws_left:%s:8", r.drawOwner);
    MGTMailboxRequest packet = {1, (const unsigned char *)wire, strlen(wire)};
    assert(parseMatchDrawsLeft(&packet, &request));
    int32_t actual = -1;
    bool hasActual = false;
    assert(executeMatchDrawsLeft(request, &actual, &hasActual) == MATCH_CONFIRMED);
    assert(mutations == 1 && hasActual && actual == 8 && draws.ints[0] == 8 && draws.ints[1] == 20);
    assert(executeMatchDrawsLeft(request, &actual, &hasActual) == MATCH_CONFIRMED && mutations == 1);
    request.requested = 9;
    raiseAfterDraw = true;
    assert(executeMatchDrawsLeft(request, &actual, &hasActual) == MATCH_UNCONFIRMED);
    assert(mutations == 2 && hasActual && actual == 9);
    raiseAfterDraw = false;
    request.requested = 7;
    assert(executeMatchDrawsLeft(request, &actual, &hasActual) == MATCH_CONFIRMED && actual == 7);
    assert(mutations == 3);
    swap.refs[0] = &otherDraws;
    assert(executeMatchDrawsLeft(request, &actual, &hasActual) == MATCH_NOT_STARTED && mutations == 3 && !hasActual);
    swap.refs[0] = &draws;
    scene.ints[3]++;
    assert(executeMatchDrawsLeft(request, &actual, &hasActual) == MATCH_NOT_STARTED && mutations == 3);
    assert(observeMatch(&r) && strlen(r.drawOwner) == 32 && strcmp(r.drawOwner, request.owner));
    snprintf(wire, sizeof(wire), "match_draws_left:%s:2147483648", r.drawOwner);
    packet.length = strlen(wire);
    assert(!parseMatchDrawsLeft(&packet, &request));
    snprintf(wire, sizeof(wire), "match_draws_left:%s:8", r.drawOwner);
    packet.length = strlen(wire);
    assert(parseMatchDrawsLeft(&packet, &request));
    replaceAfterDraw = true;
    assert(executeMatchDrawsLeft(request, &actual, &hasActual) == MATCH_UNCONFIRMED && !hasActual);
    replaceAfterDraw = false;
    currentRoot = &scene;
    assert(observeMatch(&r) && r.drawsLeft.value == 8);
    swap.refs[0] = &otherDraws;
    assert(observeMatch(&r) && r.owner == OWNER_PRESENT && !r.drawsLeft.present && !r.drawsTotal.present && !r.drawOwner[0]);
    assert(r.health.present && r.fetchNumber.present && r.playerScore.present);
    swap.refs[0] = &draws;
    hp.unityID = 0; // Unity's destroyed-object state, not merely a retained reference.
    assert(observeMatch(&r) && !r.health.present && r.soul.present);
    hp.unityID = 1;
    // Stock AddPlayerScore catches positive Decimal overflow and saturates.
    // AutoWin must remain available at the real maximum and settle once.
    __int128 saturatedValue=(((__int128)1)<<96)-1;
    setFakeDecimal(&score,saturatedValue);setFakeDecimal(&opposingScore,37);
    assert(observeMatch(&r)&&r.canForceWin&&strlen(r.scoreOwner)==32);
    MatchForceWinRequest saturated;
    strcpy(saturated.owner,r.scoreOwner);
    assert(executeMatchForceWin(saturated,&actual,&hasActual)==MATCH_CONFIRMED&&hasActual&&actual==1&&
           forcedWins==1&&scene.flag&&fakeDecimal(score.ints)==saturatedValue&&fakeDecimal(opposingScore.ints)==0);
    assert(executeMatchForceWin(saturated,&actual,&hasActual)==MATCH_NOT_STARTED&&!hasActual&&forcedWins==1);
    scene.flag=0;scene.ints[3]++;
    setFakeDecimal(&score,-5);
    assert(observeMatch(&r) && r.canForceWin && strlen(r.scoreOwner)==32);
    MatchForceWinRequest forceRequest;
    snprintf(wire,sizeof(wire),"match_force_win:%s",r.scoreOwner);packet.length=strlen(wire);
    assert(parseMatchForceWin(&packet,&forceRequest));
    assert(executeMatchForceWin(forceRequest,&actual,&hasActual)==MATCH_CONFIRMED&&hasActual&&actual==1);
    assert(forcedWins==2&&scene.flag&&fakeDecimal(score.ints)==1&&fakeDecimal(opposingScore.ints)==0);
    assert(executeMatchForceWin(forceRequest,&actual,&hasActual)==MATCH_NOT_STARTED&&!hasActual&&forcedWins==2);
    assert(observeMatch(&r)&&r.roundEnded&&!r.canForceWin&&!r.scoreOwner[0]);
    scene.flag=0;scene.ints[3]++;
    changeRootOnRead = &int0;
    assert(observeMatch(&r) && r.owner == OWNER_UNKNOWN && !r.health.present && !r.playerScore.present);
    assert(formatMatch(&r, json, sizeof(json)) > 0);
    assert(strstr(json, "\"ownerObservation\":\"unknown\"") && strstr(json, "\"playerScore\":null"));
    SpiritProgressRequest progress;
    const char *badGrowth="spirit_progress:0123456789abcdef0123456789abcdef:1:2:112:1:0:2139095040";
    MGTMailboxRequest progressPacket={1,(const unsigned char*)badGrowth,strlen(badGrowth)};
    assert(!parseSpiritProgress(&progressPacket,&progress));
    const char *growth="spirit_progress:0123456789abcdef0123456789abcdef:1:2:112:1:0:1092616192";
    progressPacket=(MGTMailboxRequest){1,(const unsigned char*)growth,strlen(growth)};
    assert(parseSpiritProgress(&progressPacket,&progress)&&progress.mode==0&&progress.physical.instance==2);
    float amount;
    assert(spiritGrowthTarget(progress.target,&amount)&&amount==10.0f);
    uint32_t actualProgress;bool hasProgress;
    assert(executeSpiritProgress(progress,&actualProgress,&hasProgress)==INVENTORY_NOT_STARTED&&!hasProgress);
    const char *charge="spirit_progress:0123456789abcdef0123456789abcdef:1:2:259:1:1:3";
    progressPacket=(MGTMailboxRequest){1,(const unsigned char*)charge,strlen(charge)};
    assert(parseSpiritProgress(&progressPacket,&progress)&&progress.mode==1&&progress.target==3);
    puts("demonic_mahjong_match_observation_ok");
    testInventory();
    testInventoryItems();
    testOfferingGuard();
    testRemoveSpirit();
    testSpiritProgress();
    testInventoryNameTerm();
    return 0;
}
