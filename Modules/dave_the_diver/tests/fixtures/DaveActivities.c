// Exercise the production Unity adapter with in-memory game objects. This
// executable never starts a worker, opens a mailbox or loads Unity.
#define _DEFAULT_SOURCE
#include <assert.h>
#include "../../native/DaveControls.h"
#include "../../native/DaveManaged.h"
#if defined(__APPLE__) && defined(__aarch64__)
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <stdatomic.h>
enum { INSTALL_FAILURE = -1, INSTALL_RESTART_REQUIRED = -2 };
static atomic_int process_tainted;
#include "MailboxPatch.h"
static const struct mach_header_64 *gameAssembly(void) { return NULL; }
static void *published;
static bool refuseSeal;
static int protectSlot(const MGTPatchPages *pages, vm_prot_t protection) {
    if (refuseSeal && (protection & VM_PROT_EXECUTE)) return 0;
    // Use Mach's real page extents without requesting executable data in
    // the signed fixture. A published slot must never be made writable.
    if (published) {
        MGTPatchPages live;
        assert(mgtPatchPages((uintptr_t)published, 32, &live));
        assert(!(protection & VM_PROT_WRITE) || live.start + live.size <= pages->start ||
               pages->start + pages->size <= live.start);
    }
    return 1;
}
// Only exercise the library's own page transitions. Never patch a target.
#define mgtProtectPages protectSlot
#define mgtPatchCode(address, code, original, size) (0)
#endif
#define DAVE_RULE_FIXTURE
#include "../../native/DaveActivities.h"
#undef mgtPatchCode
#undef mgtProtectPages

struct Il2CppClass { int enumValue; };
struct FieldInfo { Class *type; };
struct MethodInfo { Class *owner; const char *name; Class *result; unsigned arity; Class *parameters[6]; bool global; };
struct Il2CppObject {
    Class *type;
    union { int32_t number; float decimal; double seconds; };
    float rate;
    bool food, drink;
    int32_t place;
    int32_t movement, fishSize;
    bool hooked;
};

static Class integer, boolean, empty, balance, list, manager, singleton, signalType, sender, propertyType;
static Method reflected[] = {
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

static Class toolType, toolSlot, singleType, kindType;
static Field usesLeft = {&integer}, mine = {&kindType};
static int32_t uses, toolKind;
static bool battery = true;
static Object inventory;
static void enumMember(Field *field, void *out) {
    assert(field == &mine);
    *(int32_t *)out = 8;
}
static Field currentTool = {&toolType}, seconds = {&singleType};
static Object tool = {.type = &toolType, .number = 23}, selected = {.type = &toolSlot, .decimal = 36};
static Field *lookupField(Class *c, const char *key) {
    if (c == &kindType) return !strcmp(key, "InstallDevice") ? &mine : NULL;
    assert(c == &toolSlot && !strcmp(key, "subHelper"));
    return &currentTool;
}
static const Type *fieldType(Field *field) { return typeOf(field->type); }
static Object *readField(Field *field, Object *target) {
    assert(target == &selected);
    if (field == &currentTool) return &tool;
    if (field == &usesLeft) return number(&integer, uses);
    assert(field == &seconds);
    Object *box = decimal(selected.decimal);
    box->type = &singleType;
    return box;
}
static void writeField(Object *target, Field *field, void *input) {
    if (target == &selected && field == &usesLeft) { uses = *(int32_t *)input; return; }
    assert(target == &selected && field == &seconds);
    selected.decimal = *(float *)input;
}

static Object customers[4], player, signalManager;
static float limit = 185, weightOffset = 5, threshold, energy;
static int tips = 700, sales = 210, portions = 9, refreshes;
static bool hidden, rejectSignal, skipRefresh, stillOverweight;
static unsigned limitWrites;
static unsigned ruleIndex(uint32_t offset);
static int failGroup = -1, writes;
static Method getLimit, setMaximum, getGold, setGold, setEnergy, identify;
static Method getLoaded, getSave;
static uint8_t loadedState;
static unsigned saveReads;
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
    if (m == &getLoaded) return number(&boolean, loadedState);
    if (m == &getSave) { ++saveReads; return &selected; }
    if (m == a->focusedTool) return &selected;
    if (m == a->duration) return decimal(48);
    if (m == a->usesBattery) return number(&boolean, battery);
    if (m == a->toolType) return number(&kindType, toolKind);
    if (m == a->inventory) return &inventory;
    if (m == a->currentTool) return &selected;
    if (m == a->refreshTools) return NULL;
    if (m == a->hash) { assert(args[0] == &selected); return number(&integer, 92); }
    if (m == a->toInt) return number(&integer, *(int32_t *)args[0]);
    if (m == a->fromInt) return number(&balance, *(int32_t *)args[0]);
    if (m == &getGold) return number(&balance, o->number);
    if (m == &setGold) o->number = *(int32_t *)args[0];
    else if (m == &getLimit) return decimal(limit);
    else if (m == &setMaximum) { ++limitWrites; limit = *(float *)args[0] + weightOffset; }
    else if (m == a->limitOffset) return decimal(weightOffset);
    else if (m == a->setOffset) { ++limitWrites; weightOffset = *(float *)args[0]; }
    else if (m == a->refresh) { if (!skipRefresh) threshold = 200 + weightOffset; ++refreshes; }
    else if (m == a->overweight) return number(&boolean, stillOverweight);
    else if (m == a->threshold) return decimal(threshold);
    else if (m == metricSet[TIPS] || m == metricSet[OTHER_SALES]) {
        assert(*(int32_t *)args[0] == a->main && o);
        int *total = m == metricSet[TIPS] ? &tips : &sales;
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
    else if (!strcmp(name(m), "get_Count") || !strcmp(name(m), "get_Value")) return o;
    else if (!strcmp(name(m), "get_hasInstance")) return number(&boolean, 1);
    else if (!strcmp(name(m), "get_Instance")) return allocate(&manager);
    else if (!strcmp(name(m), "GetSignalRP")) return number(&propertyType, hidden);
    else {
        assert(o == &signalManager && args[1] == &player && *(int *)args[0] == a->camouflage);
        if (!strcmp(name(m), "RemoveSingal_BySender")) hidden = false;
        else { assert(!strcmp(name(m), "SendSignal_BySender")); hidden = !rejectSignal; }
    }
    return NULL;
}

static void prepare(void) {
    engine = (MGTManagedApi){.runtime_invoke = dispatch, .object_unbox = unbox,
        .object_get_class = objectClass, .class_from_type = classFromType, .class_get_type = typeOf,
        .type_get_object = boxedType, .class_get_methods = methods, .class_get_parent = parent,
        .method_get_param = parameter, .method_get_return_type = result, .method_get_param_count = arity,
        .method_is_generic = generic, .method_get_name = name, .method_get_flags = flags,
        .class_is_assignable_from = compatible, .field_static_get_value = enumMember,
        .field_set_value = writeField, .field_get_value_object = readField,
        .class_get_field_from_name = lookupField, .field_get_type = fieldType};
    gameAPI = (Activity){.balance = &balance, .integer = &integer, .boolean = &boolean, .empty = &empty,
        .tool = &toolType, .toolSlot = &toolSlot, .single = &singleType, .remaining = &seconds, .uses = &usesLeft,
        .customer = &manager, .main = 5,
        .object = &sender, .signal = &signalType, .camouflage = 8};
    metricGet[LOAD_LIMIT] = &getLimit;
    metricSet[LOAD_LIMIT] = &setMaximum;
    metricGet[GOLD] = &getGold;
    metricSet[GOLD] = &setGold;
    static Method addTips, addSales;
    metricSet[TIPS] = &addTips;
    metricSet[OTHER_SALES] = &addSales;
    metricSet[STAMINA] = &setEnergy;
    dive.identity = &identify;
    signalManager.type = &signalType;
#define STUB(field) static Method field; gameAPI.field = &field
    static Method kind, bag, equipped;
    gameAPI.toolType = &kind;
    gameAPI.inventory = &bag;
    gameAPI.currentTool = &equipped;
    STUB(refreshTools);
    STUB(focusedTool); STUB(duration); STUB(usesBattery); STUB(hash);
    STUB(toInt); STUB(fromInt); STUB(limitOffset); STUB(setOffset); STUB(refresh); STUB(threshold); STUB(overweight);
    STUB(update); STUB(findAll); STUB(length); STUB(at); STUB(customerPlace); STUB(waitFood);
    STUB(waitDrink); STUB(waitSpeed); STUB(setWaitSpeed);
#undef STUB
}

static void scalarOwners(void) {
    // One bound scalar reads and edits its actual object, not another owner.
    Scene scene = {0};
    DaveFrame frame = {0};
    Object first = {.number = 16777217}, second = {.number = 5};
    metricGet[BEI] = &getGold;
    metricSet[BEI] = &setGold;
    assert(!readScalar(&scene, &frame, BEI, &first, 0, 16777216));
    assert(!scene.owner[BEI] && !(frame.metrics & (1u << BEI)));
    first.number = 16777216;
    assert(readScalar(&scene, &frame, BEI, &first, 0, 16777216));
    assert(scene.owner[BEI] == &first && frame.value[BEI] == 16777216);
    assert(editActivity(&scene, frame, BEI, 15) && first.number == 15 && second.number == 5);
    assert(readScalar(&scene, &frame, BEI, &second, 0, 16777216));
    assert(editActivity(&scene, frame, BEI, 9) && second.number == 9 && first.number == 15);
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
    const unsigned edits = limitWrites;
    const int before = refreshes;
    assert(applyEffects(scene, f, DAVE_WEIGHT));
    if (limit != 250.5f || weightOffset != 70.5f || limitWrites != edits) {
        fprintf(stderr, "Ignore Weight changed capacity to %.1f, offset to %.1f\n", limit, weightOffset);
        exit(1);
    }
    unsigned pickup = ruleIndex(0x1f64330), debuff = ruleIndex(0x1f66c1c);
    assert(refreshes == before + 1 && threshold == 270.5f);
    assert(*ruleWords[pickup] == 0xbd404260 && *ruleWords[debuff] == 0xd503201f);
    assert(applyEffects(scene, f, DAVE_WEIGHT | DAVE_STEALTH) && hidden && refreshes == before + 1);
    assert(applyEffects(scene, f, DAVE_STEALTH) && hidden && limit == 250.5f && weightOffset == 70.5f);
    assert(refreshes == before + 2 && limitWrites == edits);
    assert(!ruleOwned[pickup] && !ruleOwned[debuff]);
    assert(applyEffects(scene, f, 0) && !hidden);
    rejectSignal = true;
    assert(!applyEffects(scene, f, DAVE_STEALTH) && !hidden && !effects.mask);
    f.value[LOAD_LIMIT] = limit;
    assert(applyEffects(scene, f, DAVE_WEIGHT));
    limit = f.value[LOAD_LIMIT] = 305;
    weightOffset = 10;
    assert(applyEffects(scene, f, 0) && limit == 305 && weightOffset == 10);
    stillOverweight = true;
    assert(!applyEffects(scene, f, DAVE_WEIGHT) && !ruleOwned[pickup] && !ruleOwned[debuff]);
    stillOverweight = false;
    assert(applyEffects(scene, f, DAVE_WEIGHT));
    int lastRefresh = refreshes;
    assert(applyEffects(scene, (DaveFrame){0}, 0) && refreshes == lastRefresh && limitWrites == edits);
    assert(!ruleOwned[pickup] && !ruleOwned[debuff]);
}

static void tools(Scene *scene) {
    const unsigned mineCost = ruleIndex(0x1be834c), drain = ruleIndex(0x1d9c010);
    // A failure at the battery site must undo all earlier handler changes.
    failGroup = (int)drain;
    assert(!setRule(DAVE_TOOLS, true));
    for (unsigned i = 0; i < RULE_COUNT; ++i)
        if (rules[i].feature == DAVE_TOOLS) assert(!ruleOwned[i] && *ruleWords[i] == rules[i].original);
    assert(!ruleReady(DAVE_TOOLS) && ruleReady(DAVE_CATCH));
    failGroup = -1;
    blockedRules = 0;
    bindConsumables(&kindType);
    battery = false;
    toolKind = 8;
    uses = 1;
    DaveFrame f = {.actor = 2, .profile = 1, .region = DIVING};
    readAccessory(scene, &f);
    assert(f.accessory && f.value[ITEMS] == 1 && !(f.metrics & (1u << BATTERY)));
    assert((f.supported & DAVE_TOOLS) && applyEffects(scene, f, DAVE_TOOLS));
    // Only the cost changes. Never pre-fill the stack, including its last use.
    assert(*ruleWords[mineCost] == 0x52800001 && uses == 1);
    assert(editActivity(scene, f, ITEMS, 3) && uses == 3);
    assert(editActivity(scene, f, ITEMS, 1) && uses == 1);
    DaveFrame emptySlot = {0};
    uses = 0;
    readAccessory(scene, &emptySlot);
    assert(!emptySlot.accessory && !(emptySlot.supported & DAVE_TOOLS));
    uses = 1;
    toolKind = 99;
    readAccessory(scene, &emptySlot);
    assert(!emptySlot.accessory && !(emptySlot.supported & DAVE_TOOLS));
    battery = true;
    DaveFrame replacement = {.actor = 2, .profile = 1, .region = DIVING};
    ++tool.number;
    readAccessory(scene, &replacement);
    assert(replacement.value[BATTERY] == 50 && !(replacement.metrics & (1u << ITEMS)));
    assert(!sameSource(ITEMS, f, replacement) && (replacement.supported & DAVE_TOOLS));
    assert(applyEffects(scene, replacement, DAVE_TOOLS) && *ruleWords[drain] == 0x1e204100);
    assert(applyEffects(scene, replacement, 0) && uses == 1 && selected.decimal == 24);
    assert(*ruleWords[mineCost] == 0x52800021 && *ruleWords[drain] == 0x1e203900);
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

#ifdef __APPLE__
// Exercise section lookup before the simulated rules supply their own words.
// Only compare addresses here. This synthetic image contains no game code.
static void ruleSections(void) {
    struct {
        struct mach_header_64 header;
        struct segment_command_64 text;
        struct section_64 sections[2];
    } image = {
        .header = {.magic = MH_MAGIC_64, .cputype = CPU_TYPE_ARM64, .filetype = MH_DYLIB,
                   .ncmds = 1, .sizeofcmds = sizeof(image.text) + sizeof(image.sections)},
        .text = {.cmd = LC_SEGMENT_64, .cmdsize = sizeof(image.text) + sizeof(image.sections),
                 .segname = "__TEXT", .vmsize = 0x8fd0000, .nsects = 2},
        .sections = {
            {.sectname = "__text", .segname = "__TEXT", .addr = 0x988, .size = 0x9f2dd8},
            {.sectname = "il2cpp", .segname = "__TEXT", .addr = 0x9f3760, .size = 4}
        }
    };
    bindRuleSection(&image.header);
    for (unsigned i = 0; i < RULE_COUNT; i++) assert(!ruleWords[i]);
    image.sections[1].size = 0x752d2b4;
    bindRuleSection(&image.header);
    for (unsigned i = 0; i < RULE_COUNT; i++) {
        assert((uintptr_t)ruleWords[i] == (uintptr_t)&image.header + rules[i].offset);
        ruleWords[i] = NULL;
    }
}
#endif

static uint32_t simulated[RULE_COUNT];

static bool commitRuleGroup(unsigned first, unsigned end, bool enable) {
    if ((int)first == failGroup) return false;
    for (unsigned i = first; i < end; ++i) {
        assert(ruleWords[i] == &simulated[i]);
        simulated[i] = enable ? rules[i].enabled : rules[i].original;
        writes++;
    }
    return true;
}

static unsigned ruleIndex(uint32_t offset) {
    for (unsigned i = 0; i < RULE_COUNT; ++i) if (rules[i].offset == offset) return i;
    fprintf(stderr, "Missing gameplay rule at %x\n", offset);
    exit(1);
}

static void menuPortions(Scene *scene) {
    unsigned first = ruleIndex(0x220c498), last = ruleIndex(0x220c4b0);
    DaveFrame service = {.actor = 52, .profile = 1, .region = RESTAURANT};
    assert(last == first + 6);
    simulated[last] = 0;
    assert(!ruleReady(DAVE_MENU) && ruleReady(DAVE_WASABI));
    assert(!applyEffects(scene, service, DAVE_MENU) && !ruleOwned[first]);
    simulated[last] = rules[last].original;
    assert(applyEffects(scene, service, DAVE_MENU | DAVE_WASABI));
    for (unsigned i = first; i <= last; ++i) assert(ruleOwned[i] && rules[i].feature == DAVE_MENU);
    assert(applyEffects(scene, service, DAVE_WASABI));
    for (unsigned i = first; i <= last; ++i) assert(!ruleOwned[i] && simulated[i] == rules[i].original);
    assert(ruleOwned[ruleIndex(0x21d7594)]);
    assert(applyEffects(scene, service, DAVE_MENU));
    assert(applyEffects(scene, (DaveFrame){0}, 0) && !ruleOwned[first] && !ruleOwned[last]);
}

static void catches(Scene *scene) {
    unsigned crab = ruleIndex(0x1d857a8);
    unsigned staff = ruleIndex(0x21d7594), kitchen = ruleIndex(0x21d765c);
    DaveFrame f = {.actor = 3, .profile = 1, .region = DIVING};
    writes = 0;
    assert(ruleReady(DAVE_CATCH) && ruleReady(DAVE_WASABI));
    simulated[0] = rules[0].enabled;
    assert(!ruleReady(DAVE_CATCH) && ruleReady(DAVE_WASABI));
    assert(!applyEffects(scene, f, DAVE_CATCH) && !writes);
    assert(applyEffects(scene, f, 0) && simulated[0] == rules[0].enabled);
    simulated[0] = rules[0].original;
    failGroup = 2;
    assert(!applyEffects(scene, f, DAVE_CATCH));
    for (unsigned i = 0; i < RULE_COUNT; ++i)
        assert(simulated[i] == rules[i].original && !ruleOwned[i]);
    assert(!ruleReady(DAVE_CATCH) && ruleReady(DAVE_WASABI));
    failGroup = -1;
    blockedRules = 0;
    assert(applyEffects(scene, f, DAVE_CATCH));
    int before = writes;
    assert(applyEffects(scene, f, DAVE_CATCH) && before == writes);
    // Both primary drops take the same perfect bonus for the slot and popup.
    // The separate drone record retains its bonus even after a reset.
    assert(simulated[0] == 0x52800053 && simulated[1] == simulated[0]);
    assert(simulated[2] == 0x52800049 && simulated[3] == 0xb9001689 && simulated[4] == 0x52800061);
    // CollectCrab has already rolled the species and grade. Only replace
    // its final grade selection with three, before the grouping key is made.
    assert(rules[crab].original == 0x1a800108 && simulated[crab] == 0x52800068);
    assert(simulated[staff] == rules[staff].original && simulated[kitchen] == rules[kitchen].original);
    assert(applyEffects(scene, (DaveFrame){0}, 0));
    for (unsigned i = 0; i < RULE_COUNT; ++i)
        assert(simulated[i] == rules[i].original && !ruleOwned[i]);
    f.region = RESTAURANT;
    f.actor++;
    assert(applyEffects(scene, f, DAVE_WASABI));
    assert(simulated[staff] == 0x4b0103e2 && simulated[kitchen] == simulated[staff]);
    simulated[staff] = 0;
    assert(!ruleReady(DAVE_WASABI));
    assert(applyEffects(scene, f, 0) && simulated[staff] == 0 && simulated[kitchen] == rules[kitchen].original);
    simulated[staff] = rules[staff].original;
    blockedRules = 0;
    assert(setRule(DAVE_CATCH, true));
    simulated[3] = 0;
    assert(!setRule(DAVE_CATCH, false) && !ruleReady(DAVE_CATCH));
    assert(simulated[3] == 0 && simulated[0] == rules[0].original && simulated[1] == rules[1].original);
    assert(ruleReady(DAVE_WASABI));
    // Verify native debit-interception rule groups for ammo, drones, traps, and stamina.
    unsigned ammo = ruleIndex(0x1bd82a0);
    unsigned drone0 = ruleIndex(0x1e6e0c0), drone3 = ruleIndex(0x216f480);
    unsigned trap = ruleIndex(0x1d87844);
    unsigned stamFirst = ruleIndex(0x1025d04), stamLast = ruleIndex(0x1025d18);
    assert(drone3 == drone0 + 3 && stamLast == stamFirst + 5);
    assert(ruleReady(DAVE_AMMO) && ruleReady(DAVE_DRONES) && ruleReady(DAVE_TRAPS) && ruleReady(DAVE_STAMINA));
    f.region = DIVING; f.actor++;
    assert(applyEffects(scene, f, DAVE_AMMO | DAVE_DRONES | DAVE_TRAPS));
    assert(simulated[ammo] == 0xd503201f && simulated[trap] == 0xd503201f);
    for (unsigned i = drone0; i <= drone3; ++i) assert(simulated[i] == 0xd503201f && ruleOwned[i]);
    f.region = RESTAURANT; f.actor++;
    assert(applyEffects(scene, f, DAVE_STAMINA));
    assert(simulated[ammo] == rules[ammo].original && simulated[trap] == rules[trap].original);
    for (unsigned i = stamFirst; i <= stamLast; ++i) assert(simulated[i] == rules[i].enabled && ruleOwned[i]);
    assert(applyEffects(scene, (DaveFrame){0}, 0));
    for (unsigned i = stamFirst; i <= stamLast; ++i) assert(simulated[i] == rules[i].original && !ruleOwned[i]);
}

#include "DaveFishing.h"
#include "DaveGuards.h"
#include "DaveClock.h"
#include "DaveStores.h"

static void saveIdentity(void) {
    Activity prior = gameAPI;
    Scene scene = {0};
    DaveFrame frame = {0};
    gameAPI.save = &getSave;
    gameAPI.saveSystem = NULL;
    assert(!readSaveIdentity(&scene, &frame) && !frame.saveUnloaded && !frame.profile && !saveReads);
    gameAPI.saveSystem = &manager;
    gameAPI.gameLoaded = NULL;
    assert(!readSaveIdentity(&scene, &frame) && !frame.saveUnloaded && !frame.profile && !saveReads);
    gameAPI.gameLoaded = &getLoaded;
    loadedState = 0;
    assert(!readSaveIdentity(&scene, &frame) && frame.saveUnloaded && !frame.profile && !saveReads);
    frame = (DaveFrame){0};
    loadedState = 1;
    assert(readSaveIdentity(&scene, &frame) && hasSave(frame) && frame.profile == 92);
    assert(scene.save == &selected && frame.saveObject == (uintptr_t)&selected && saveReads == 1);
    gameAPI = prior;
}

static void checkManagedMethodMetadata(void) {
    const MGTManagedMethodShape instance = {2, false}, classMethod = {0, true};
    assert(mgtManagedNameMatches("Read", "Read"));
    assert(!mgtManagedNameMatches("read", "Read") && !mgtManagedNameMatches(NULL, "Read"));
    assert(mgtManagedMethodKindMatches(instance, 0x0006) && !mgtManagedMethodKindMatches(instance, 0x0016));
    assert(mgtManagedParameterCountMatches(instance, 2) && !mgtManagedParameterCountMatches(instance, 1));
    assert(mgtManagedMethodKindMatches(classMethod, 0x0016) && mgtManagedParameterCountMatches(classMethod, 0));
}

#if defined(__APPLE__) && defined(__aarch64__)
static void checkPublishedSlots(void) {
    uint8_t text[48] = {0};
    gameBase = (uintptr_t)text;
    DaveHook hook = {.original = &published};
    assert(installHook(text, sizeof text, &hook) && published);
    void *second = NULL;
    hook.original = &second;
    hook.offset = 16;
    refuseSeal = true;
    assert(!installHook(text, sizeof text, &hook) && !second);
    refuseSeal = false;
    assert(installHook(text, sizeof text, &hook) && second && second != published);
    hook.words[0] = 1;
    assert(!installHook(text, sizeof text, &hook));
    gameBase = 0;
}
#endif

int main(void) {
#if defined(__APPLE__) && defined(__aarch64__)
    checkPublishedSlots();
#endif
    checkManagedMethodMetadata();
    prepare();
    saveIdentity();
    scalarOwners();
    Scene scene = {.loot = allocate(NULL), .save = allocate(NULL), .signal = &signalManager, .player = &player,
                   .movement = allocate(NULL), .grater = allocate(NULL), .staminaMax = 73};
    scene.owner[GOLD] = allocate(NULL);
#ifdef __APPLE__
    ruleSections();
#endif
    assert(!ruleReady(DAVE_CATCH));
    for (unsigned i = 0; i < RULE_COUNT; ++i) {
        simulated[i] = rules[i].original;
        ruleWords[i] = &simulated[i];
    }
    cargo(&scene);
    tools(&scene);
    restaurant(&scene);
    menuPortions(&scene);
    catches(&scene);
    fishingBindings();
    guardBindings();
    clockBindings();
    storeBindings();
    puts("dave_the_diver_activities_ok");
    return 0;
}
