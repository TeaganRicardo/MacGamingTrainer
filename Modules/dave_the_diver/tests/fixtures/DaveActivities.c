// Exercise the production Unity adapter with in-memory game objects. This
// executable never starts a worker, opens a mailbox or loads Unity.
#include <assert.h>
#include "../../native/DaveControls.h"
#include "../../native/DaveManaged.h"
#include "../../native/DaveActivities.h"

struct Il2CppClass { int enumValue; };
struct FieldInfo { Class *type; };
struct MethodInfo { Class *owner; const char *name; Class *result; unsigned arity; Class *parameters[3]; bool global; };
struct Il2CppObject {
    Class *type;
    union { int32_t number; float decimal; double seconds; };
    CatchStack stack;
    Object *times;
    int32_t stamps[12];
    float rate;
    bool food, drink;
    int32_t place;
    int32_t movement, fishSize;
    bool hooked;
};

static Class integer, boolean, empty, balance, slotType, list, timeList, manager, singleton, signalType, sender, propertyType;
static Method reflected[] = {
    {&list, "get_Count", &integer, 0, {}, false},
    {&list, "get_Item", &slotType, 1, {&integer}, false},
    {&timeList, "get_Count", &integer, 0, {}, false},
    {&timeList, "GetRange", &timeList, 2, {&integer, &integer}, false},
    {&timeList, "AddRange", &empty, 1, {&timeList}, false},
    {&singleton, "get_hasInstance", &boolean, 0, {}, true},
    {&singleton, "get_Instance", &manager, 0, {}, true},
    {&signalType, "GetSignalRP", &propertyType, 1, {&signalType}, false},
    {&signalType, "SendSignal_BySender", &empty, 2, {&signalType, &sender}, false},
    {&signalType, "RemoveSingal_BySender", &empty, 2, {&signalType, &sender}, false},
    {&propertyType, "get_Value", &boolean, 0, {}, false},
};
static const Method *methods(Class *type, void **cursor) {
    size_t i = (uintptr_t)*cursor;
    while (i < sizeof(reflected) / sizeof(*reflected)) {
        Method *m = &reflected[i++];
        *cursor = (void *)i;
        if (m->owner == type) return m;
    }
    return NULL;
}
static Class *parent(Class *type) { return type == &manager ? &singleton : NULL; }
static Class *objectClass(Object *obj) { return obj->type; }
static Class *classFromType(const Type *type) { return (Class *)type; }
static const Type *typeOf(Class *c) { return (const Type *)c; }
static const Type *result(const Method *m) { return typeOf(m->result); }
static const Type *parameter(const Method *m, uint32_t i) { return typeOf(m->parameters[i]); }
static bool compatible(Class *a, Class *b) { return a == b; }
static uint32_t arity(const Method *m) { return m->arity; }
static const char *name(const Method *m) { return m->name; }
static bool generic(const Method *m) { (void)m; return false; }
static uint32_t flags(const Method *m, uint32_t *impl) { *impl = 0; return m->global ? 16 : 0; }
static void *unbox(Object *value) { return &value->number; }
static Object pool[2048];
static Object *allocate(Class *type) {
    static unsigned count;
    assert(count < sizeof(pool) / sizeof(*pool));
    Object *value = &pool[count++];
    value->type = type;
    return value;
}
static Object *boxedType(const Type *type) { return allocate(classFromType(type)); }
static Object *number(Class *type, int32_t value) {
    Object *box = allocate(type);
    box->number = value;
    return box;
}
static Object *decimal(float value) {
    Object *box = allocate(NULL);
    box->decimal = value;
    return box;
}

static Class toolType, toolSlot, singleType;
static Field lowBonus = {&integer}, highBonus = {&integer};
static int32_t low = 1, high = 2, bonusWrites;
static bool refuseBonus;
static int bonusFlags(Field *field) { return field == &lowBonus || field == &highBonus ? 0x36 : 0; }
static void readBonus(Field *field, void *out) {
    assert(field == &lowBonus || field == &highBonus);
    *(int32_t *)out = field == &lowBonus ? low : high;
}
static void writeBonus(Field *field, void *in) {
    assert(field == &lowBonus);
    ++bonusWrites;
    if (!refuseBonus) low = *(int32_t *)in;
}
static Field currentTool = {&toolType}, seconds = {&singleType};
static Object tool = {.type = &toolType, .number = 23}, selected = {.type = &toolSlot, .decimal = 36};
static Field *lookupField(Class *c, const char *key) {
    assert(c == &toolSlot && !strcmp(key, "subHelper"));
    return &currentTool;
}
static const Type *fieldType(Field *field) { return typeOf(field->type); }
static Object *readField(Field *field, Object *target) {
    assert(target == &selected);
    if (field == &currentTool) return &tool;
    assert(field == &seconds);
    Object *box = decimal(selected.decimal);
    box->type = &singleType;
    return box;
}
static void writeField(Object *target, Field *field, void *input) {
    assert(target == &selected && field == &seconds);
    selected.decimal = *(float *)input;
}

static Object *stacks[4], *visible[4], customers[4], player, signalManager;
static float limit = 185, weightOffset = 5, threshold, energy;
static int tips = 700, sales = 210, portions = 9, refreshes, additions, removals, rejectGrade, rejected;
static bool hidden, rejectSignal, skipRefresh;
static Method getLimit, setMaximum, getGold, setGold, setEnergy, identify;
static Method guestByID, guestEnabled;
static int hiddenGuest;

static Object *dispatch(const Method *m, void *instance, void **args, Exception **error) {
    Activity *a = &gameAPI;
    Object *o = instance;
    if (m == &guestByID) {
        int index = *(int32_t *)args[0] - 101;
        assert(index >= 0 && index < 4);
        return &customers[index];
    }
    if (m == &guestEnabled) return number(&boolean, o->number != hiddenGuest);
    (void)error;
    if (m == a->focusedTool) return &selected;
    if (m == a->duration) return decimal(48);
    if (m == a->usesBattery) return number(&boolean, 1);
    if (m == a->hash) { assert(args[0] == &selected); return number(&integer, 92); }
    if (m == a->toInt) return number(&integer, *(int32_t *)args[0]);
    if (m == a->fromInt) return number(&balance, *(int32_t *)args[0]);
    if (m == &getGold) return number(&balance, o->number);
    if (m == &setGold) o->number = *(int32_t *)args[0];
    else if (m == &getLimit) return decimal(limit);
    else if (m == &setMaximum) limit = *(float *)args[0] + weightOffset;
    else if (m == a->limitOffset) return decimal(weightOffset);
    else if (m == a->setOffset) weightOffset = *(float *)args[0];
    else if (m == a->refresh) { if (!skipRefresh) threshold = 200 + weightOffset; ++refreshes; }
    else if (m == a->threshold) return decimal(threshold);
    else if (m == a->set[TIPS] || m == a->set[OTHER_SALES]) {
        assert(*(int32_t *)args[0] == a->main && o);
        int *total = m == a->set[TIPS] ? &tips : &sales;
        *total += *(int32_t *)args[1];
    } else if (m == a->update) {
        assert(*(int32_t *)args[0] == a->main);
        portions += *(int32_t *)args[1];
        return number(&boolean, 1);
    } else if (m == &setEnergy) energy = *(float *)args[0];
    else if (m == a->findAll) return number(&list, 4);
    else if (m == a->length || m == &identify) return o;
    else if (m == a->at) return &customers[*(int *)args[0]];
    else if (m == a->customerPlace) return number(&integer, o->place);
    else if (m == a->waitFood) return number(&boolean, o->food);
    else if (m == a->waitDrink) return number(&boolean, o->drink);
    else if (m == a->waitSpeed) return decimal(o->rate);
    else if (m == a->setWaitSpeed) o->rate = *(float *)args[0];
    else if (m == a->slots) {
        int n = 0;
        for (int i = 1; i <= 3; ++i) if (stacks[i]) visible[n++] = stacks[i];
        return number(&list, n);
    } else if (m == a->getID) return number(&balance, o->stack.item);
    else if (m == a->getGrade) return number(&balance, o->stack.grade);
    else if (m == a->setGrade) o->stack.grade = *(int *)args[0];
    else if (m == a->getCount) return number(&balance, o->stack.count);
    else if (m == a->setCount) o->stack.count = *(int *)args[0];
    else if (m == a->getLift) return number(&integer, o->stack.lift);
    else if (m == a->getTimes) return o->times;
    else if (m == a->setTimes) o->times = args[0];
    else if (m == a->initSlot) return NULL;
    else if (m == a->copy) *o = *(Object *)args[0];
    else if (m == a->makeKey) {
        assert(*(int *)args[0] == 77 && *(int *)args[2] == 2);
        return number(&integer, *(int *)args[1]);
    } else if (m == a->lookup) return stacks[((Object *)args[0])->number];
    else if (m == a->add || m == a->remove) {
        int grade = ((Object *)args[1])->number;
        assert(*(int *)args[0] == a->inGame);
        if (m == a->remove) { stacks[grade] = NULL; removals++; }
        else if (grade == rejectGrade) { rejectGrade = 0; rejected++; }
        else { assert(!stacks[grade]); stacks[grade] = args[2]; additions++; }
    } else if (m == a->fish) return *(int *)args[0] == 77 ? o : NULL;
    else if (!strcmp(name(m), "get_Count") || !strcmp(name(m), "get_Value")) return o;
    else if (!strcmp(name(m), "get_Item")) return visible[*(int *)args[0]];
    else if (!strcmp(name(m), "get_hasInstance")) return number(&boolean, 1);
    else if (!strcmp(name(m), "get_Instance")) return allocate(&manager);
    else if (!strcmp(name(m), "GetRange")) {
        int start = *(int *)args[0], count = *(int *)args[1];
        assert(start >= 0 && count >= 0 && start + count <= o->number);
        Object *slice = number(&timeList, count);
        memcpy(slice->stamps, o->stamps + start, count * sizeof(int));
        return slice;
    } else if (!strcmp(name(m), "AddRange")) {
        Object *extra = args[0];
        assert(o->number + extra->number <= 12);
        memcpy(o->stamps + o->number, extra->stamps, extra->number * sizeof(int));
        o->number += extra->number;
    } else if (!strcmp(name(m), "GetSignalRP")) return number(&propertyType, hidden);
    else {
        assert(o == &signalManager && args[1] == &player && *(int *)args[0] == a->camouflage);
        if (!strcmp(name(m), "RemoveSingal_BySender")) hidden = false;
        else { assert(!strcmp(name(m), "SendSignal_BySender")); hidden = !rejectSignal; }
    }
    return NULL;
}

static void prepare(void) {
    engine = (Engine){.runtime_invoke = dispatch, .object_new = allocate, .object_unbox = unbox,
        .object_get_class = objectClass, .class_from_type = classFromType, .class_get_type = typeOf,
        .type_get_object = boxedType, .class_get_methods = methods, .class_get_parent = parent,
        .method_get_param = parameter, .method_get_return_type = result, .method_get_param_count = arity,
        .method_is_generic = generic, .method_get_name = name, .method_get_flags = flags,
        .class_is_assignable_from = compatible, .field_set_value = writeField, .field_get_value_object = readField,
        .class_get_field_from_name = lookupField, .field_get_type = fieldType,
        .field_get_flags = bonusFlags, .field_static_get_value = readBonus, .field_static_set_value = writeBonus};
    gameAPI = (Activity){.balance = &balance, .integer = &integer, .boolean = &boolean, .empty = &empty,
        .tool = &toolType, .toolSlot = &toolSlot, .single = &singleType, .remaining = &seconds,
        .data = &manager, .slot = &slotType, .customer = &manager, .main = 5, .inGame = 17,
        .harpoonBonus = &lowBonus, .netBonus = &highBonus, .catches = true,
        .object = &sender, .signal = &signalType, .camouflage = 8};
    gameAPI.get[LOAD_LIMIT] = &getLimit;
    gameAPI.set[LOAD_LIMIT] = &setMaximum;
    gameAPI.get[GOLD] = &getGold;
    gameAPI.set[GOLD] = &setGold;
    static Method addTips, addSales;
    gameAPI.set[TIPS] = &addTips;
    gameAPI.set[OTHER_SALES] = &addSales;
    gameAPI.set[STAMINA] = &setEnergy;
    dive.identity = &identify;
    signalManager.type = &signalType;
#define STUB(field) static Method field; gameAPI.field = &field
    STUB(focusedTool); STUB(duration); STUB(usesBattery); STUB(hash);
    STUB(toInt); STUB(fromInt); STUB(limitOffset); STUB(setOffset); STUB(refresh); STUB(threshold);
    STUB(update); STUB(findAll); STUB(length); STUB(at); STUB(customerPlace); STUB(waitFood);
    STUB(waitDrink); STUB(waitSpeed); STUB(setWaitSpeed); STUB(slots); STUB(getID); STUB(getGrade);
    STUB(setGrade); STUB(getCount); STUB(setCount); STUB(getLift); STUB(getTimes); STUB(setTimes);
    STUB(initSlot); STUB(copy); STUB(makeKey); STUB(lookup); STUB(add); STUB(remove); STUB(fish);
#undef STUB
}

static void cargo(Scene *scene) {
    DaveFrame f = {.actor = 1, .profile = 1, .region = DIVING, .value = {[LOAD_LIMIT] = 185}};
    readAccessory(scene, &f);
    assert(f.accessory && f.value[BATTERY] == 75);
    assert(editActivity(scene, f, BATTERY, 50) && selected.decimal == 24);
    assert(!editActivity(scene, f, BATTERY, 101) && selected.decimal == 24);
    DaveFrame next = {0};
    tool.number++;
    readAccessory(scene, &next);
    assert(next.value[BATTERY] == 50 && !sameSource(BATTERY, f, next));
    assert(editActivity(scene, f, LOAD_LIMIT, 250.5f));
    assert(limit == 250.5f && weightOffset == 70.5f && threshold == 270.5f && refreshes == 1);
    f.value[LOAD_LIMIT] = limit;
    skipRefresh = true;
    assert(!editActivity(scene, f, LOAD_LIMIT, 321) && limit == 250.5f && weightOffset == 70.5f);
    skipRefresh = false;
    assert(applyEffects(scene, f, DAVE_WEIGHT));
    assert(limit == highCapacity && threshold > limit);
    f.value[LOAD_LIMIT] = limit;
    assert(applyEffects(scene, f, DAVE_WEIGHT | DAVE_STEALTH) && hidden);
    assert(applyEffects(scene, f, DAVE_STEALTH) && hidden && limit == 250.5f && weightOffset == 70.5f);
    assert(applyEffects(scene, f, 0) && !hidden);
    rejectSignal = true;
    assert(!applyEffects(scene, f, DAVE_STEALTH) && !hidden && !effects.mask);
    f.value[LOAD_LIMIT] = limit;
    assert(applyEffects(scene, f, DAVE_WEIGHT));
    limit = f.value[LOAD_LIMIT] = 305;
    weightOffset = 10;
    assert(applyEffects(scene, f, 0) && limit == 305 && weightOffset == 10);
}

static void restaurant(Scene *scene) {
    DaveFrame f = {.actor = 2, .profile = 1, .region = RESTAURANT, .value = {[WASABI] = 9}};
    assert(editActivity(scene, f, GOLD, 9999999));
    int32_t gold;
    assert(integerProperty(scene->owner[GOLD], &getGold, &gold) && gold == 9999999);
    assert(!matches(GOLD, gold, gold - 1));
    scene->owner[TIPS] = scene->owner[OTHER_SALES] = allocate(NULL);
    f.value[TIPS] = tips;
    f.value[OTHER_SALES] = sales;
    assert(editActivity(scene, f, TIPS, 630) && tips == 630 && sales == 210);
    assert(editActivity(scene, f, OTHER_SALES, 500) && sales == 500 && tips == 630);
    assert(scene->owner[GOLD]->number == gold);
    assert(editActivity(scene, f, WASABI, 6) && portions == 6);
    f.value[WASABI] = portions;
    assert(editActivity(scene, f, WASABI, 10) && portions == 10);
    assert(editActivity(scene, f, STAMINA, 0.31f) && matches(STAMINA, energy / scene->staminaMax, 0.31f));
    customers[0] = (Object){.number = 101, .food = true, .place = 5, .rate = 1.25f};
    customers[1] = (Object){.number = 102, .drink = true, .place = 5, .rate = 2};
    customers[2] = (Object){.number = 103, .food = true, .place = 6, .rate = 1};
    customers[3] = (Object){.number = 104, .place = 5, .rate = 0.75f};
    dive.instance = &guestByID;
    dive.enabled = &guestEnabled;
    for (size_t i = 0; i < 4; ++i) customers[i].type = &manager;
    assert(applyEffects(scene, f, DAVE_PATIENCE) && waitingCount == 2);
    assert(!customers[0].rate && !customers[1].rate && customers[2].rate == 1 && customers[3].rate == 0.75f);
    customers[0].food = false;
    customers[1].rate = 3;
    customers[3].drink = true;
    assert(applyEffects(scene, f, DAVE_PATIENCE) && customers[0].rate == 1.25f && !customers[3].rate);
    assert(applyEffects(scene, f, DAVE_PATIENCE) && customers[1].rate == 3);
    assert(applyEffects(scene, f, 0) && !waitingCount && customers[1].rate == 3 && customers[3].rate == 0.75f);
    assert(applyEffects(scene, f, DAVE_PATIENCE) && waitingCount == 2);
    hiddenGuest = 104;
    assert(applyEffects(scene, f, DAVE_PATIENCE) && waitingCount == 1 && customers[3].rate == 0.75f);
    assert(applyEffects(scene, (DaveFrame){0}, 0) && !waitingCount && customers[1].rate == 3);
    assert(customers[2].rate == 1);
}

static Object *stack(int grade, int count, int start) {
    Object *s = allocate(&slotType);
    s->stack = (CatchStack){77, grade, 2, count};
    s->times = number(&timeList, count);
    for (int i = 0; i < count; i++) s->times->stamps[i] = start + i;
    return s;
}

static void catches(Scene *scene) {
    DaveFrame f = {.actor = 3, .profile = 1, .region = DIVING};
    // The game snapshots the bonus for both outputs before another sample.
    // Arm even if it has not published a list of loot slots yet.
    Scene early = {.loot = scene->loot};
    assert(catchReady(false) && !catchReady(true));
    assert(applyEffects(&early, f, DAVE_CATCH) && catchReady(true) && bonusWrites == 1);
    int32_t popup = 1 + low;
    stacks[3] = stack(1 + low, 1, 0);
    assert(popup == 3 && stacks[3]->stack.grade == popup);
    assert(applyEffects(scene, f, DAVE_CATCH) && bonusWrites == 1 && !promotedFish);
    assert(applyEffects(scene, (DaveFrame){0}, 0) && low == 1 && high == 2 && bonusWrites == 2);
    assert(applyEffects(scene, f, 0) && bonusWrites == 2);
    low = high; // A pre-existing bonus must not be claimed on release.
    assert(applyEffects(scene, f, DAVE_CATCH) && applyEffects(scene, f, 0) && low == high && bonusWrites == 2);
    low = 1;
    assert(applyEffects(scene, f, DAVE_CATCH));
    low = 0;
    assert(!catchReady(true) && applyEffects(scene, f, 0) && low == 0);
    low = 1;
    high = 9;
    assert(!catchReady(false) && !setHarpoonBonus(true) && low == 1);
    high = 2;
    refuseBonus = true;
    assert(!setHarpoonBonus(true) && !ownsHarpoonBonus && low == 1);
    refuseBonus = false;
    stacks[1] = stack(1, 2, 10);
    stacks[3] = stack(3, 1, 5);
    assert(applyEffects(scene, f, DAVE_CATCH) && priorCount == 2 && !additions && !removals);
    assert(promotedFish == 0 && skippedFish == 0);
    Object *before = stacks[1] = stack(1, 4, 10);
    Object *original = stacks[3];
    assert(applyEffects(scene, f, DAVE_CATCH));
    assert(stacks[1]->stack.count == 2 && stacks[1]->times->number == 2 && stacks[1]->times->stamps[1] == 11);
    assert(stacks[3]->stack.count == 3 && stacks[3]->stack.lift == 2 && stacks[3]->times->number == 3);
    assert(stacks[3]->times->stamps[0] == 5 && stacks[3]->times->stamps[1] == 12 && stacks[3]->times->stamps[2] == 13);
    assert(original->times->number == 1 && before->times->number == 4);
    assert(applyEffects(scene, f, DAVE_CATCH) && additions == 2 && removals == 2);
    assert(promotedFish == 2 && skippedFish == 0 && !directThreeStarFish);
    stacks[2] = stack(2, 1, 30);
    assert(applyEffects(scene, f, DAVE_CATCH) && !stacks[2] && stacks[3]->stack.count == 4);
    assert(promotedFish == 3 && skippedFish == 0);
    assert(applyEffects(scene, f, 0) && low == 1);
    stacks[2] = stack(2, 3, 40);
    assert(applyEffects(scene, f, DAVE_CATCH) && stacks[2]->stack.count == 3);
    stacks[2]->stack.count++;
    assert(applyEffects(scene, f, DAVE_CATCH) && stacks[2]->stack.count == 4 && stacks[3]->stack.count == 4);
    assert(promotedFish == 0 && skippedFish == 1);
    // Simulate a rejected replacement of the source after the new key was published.
    before = stacks[1] = stack(1, 3, 10);
    original = stacks[3];
    rejectGrade = 1;
    assert(!applyEffects(scene, f, DAVE_CATCH) && rejected == 1);
    assert(promotedFish == 0 && skippedFish == 1);
    assert(stacks[1] == before && stacks[3] == original);
    assert(applyEffects(scene, f, 0));
    stacks[1] = stacks[2] = stacks[3] = NULL;
    assert(applyEffects(scene, f, DAVE_CATCH));
    stacks[1] = stack(1, 1, 60);
    assert(applyEffects(scene, f, DAVE_CATCH) && !stacks[1] && stacks[3]->stack.grade == 3);
    assert(!directThreeStarFish && promotedFish == 1);
    stacks[3] = stack(low + 1, 3, 60);
    assert(applyEffects(scene, f, DAVE_CATCH) && directThreeStarFish == 2 && promotedFish == 1);
    assert(applyEffects(scene, f, DAVE_CATCH) && directThreeStarFish == 2);
    stacks[1] = stack(1, 1, 61);
    stacks[1]->stack.item = 99;
    assert(applyEffects(scene, f, DAVE_CATCH) && stacks[1]->stack.grade == 1);
    assert(applyEffects(scene, f, 0));
}

#include "DaveFishing.h"
#include "DaveGuards.h"
#include "DaveClock.h"

int main(void) {
    prepare();
    Scene scene = {.loot = allocate(NULL), .save = allocate(NULL), .signal = &signalManager, .player = &player,
                   .movement = allocate(NULL), .grater = allocate(NULL), .staminaMax = 73};
    scene.owner[GOLD] = allocate(NULL);
    cargo(&scene);
    restaurant(&scene);
    catches(&scene);
    fishingBindings();
    guardBindings();
    clockBindings();
    puts("dave_the_diver_activities_ok");
    return 0;
}
