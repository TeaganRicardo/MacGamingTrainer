static Class clockType, clockEntryType, clockKey, clockMap, doubleType;
static Field entryField = {&clockMap}, scaleField = {&singleType}, keyField = {&clockKey};
static Method clockMethods[] = {
    {&clockMap, "TryGetValue", &boolean, 2, {&clockKey, &clockEntryType}, false},
    {&manager, "SetTimeScale", &empty, 2, {&clockKey, &singleType}, true},
    {&manager, "RemoveTimeScale", &empty, 1, {&clockKey}, true},
    {&manager, "get_IsStopped", &boolean, 0, {}, false},
    {&manager, "get_Lock", &sender, 0, {}, false},
    {&clockType, "get_timeAsDouble", &doubleType, 0, {}, true},
    {&clockType, "get_timeScale", &singleType, 0, {}, true},
};
static Object controller = {.type = &clockEntryType, .number = 132, .rate = 1};
static Object controllerMap = {.type = &clockMap}, gameSeconds = {.type = &doubleType};
static float storyScale = 1;
static int clockWrites;
static bool paused, clockLocked, registeredScale;
static Class *clockClass(const Image *image, const char *ns, const char *key) {
    (void)image;
    if (!strcmp(ns, "UnityEngine") && !strcmp(key, "Time")) return &clockType;
    if (!strcmp(ns, "System") && !strcmp(key, "Double")) return &doubleType;
    if (!*ns && !strcmp(key, "TimeManager")) return &manager;
    if (!*ns && !strcmp(key, "TimeScaleController")) return &clockEntryType;
    return NULL;
}
static Field *clockField(Class *type, const char *key) {
    if (type == &clockKey && !strcmp(key, "Cheat")) return &keyField;
    if (type == &manager && !strcmp(key, "timeScaleControllers")) return &entryField;
    if (type == &clockEntryType && !strcmp(key, "scale")) return &scaleField;
    return NULL;
}
static Object *clockMember(Field *field, Object *target) {
    if (field == &entryField) return &controllerMap;
    assert(target == &controller && field == &scaleField);
    Object *box = decimal(target->rate);
    box->type = &singleType;
    return box;
}
static Class *clockNested(Class *type, void **cursor) {
    if (type != &clockEntryType || *cursor) return NULL;
    *cursor = &clockKey;
    return &clockKey;
}
static const char *clockName(Class *type) { assert(type == &clockKey); return "Type"; }
static bool clockRef(const Type *type) { return type == typeOf(&clockEntryType); }
static const Method *clockMethod(Class *type, void **cursor) {
    if (type == &singleton) return methods(type, cursor);
    size_t i = (uintptr_t)*cursor;
    while (i < sizeof(clockMethods) / sizeof(*clockMethods)) {
        Method *m = &clockMethods[i++];
        *cursor = (void *)i;
        if (m->owner == type) return m;
    }
    return NULL;
}
static Object *clockDispatch(const Method *m, void *target, void **args, Exception **error) {
    if (m == timeAPI.now) return &gameSeconds;
    if (m == timeAPI.rate) return decimal(paused ? 0 : controller.rate * storyScale);
    if (m == timeAPI.paused) return number(&boolean, paused);
    if (m == timeAPI.lock) return clockLocked ? &controllerMap : NULL;
    if (m == timeAPI.lookup || m == timeAPI.set || m == timeAPI.remove) {
        assert(*(int32_t *)args[0] == clockKey.enumValue);
        if (m == timeAPI.lookup) {
            assert(target == &controllerMap);
            *(Object **)args[1] = registeredScale ? &controller : NULL;
            return number(&boolean, registeredScale);
        }
        assert(!clockLocked && !target);
        registeredScale = m == timeAPI.set;
        controller.rate = registeredScale ? *(float *)args[1] : 1;
        ++clockWrites;
        return NULL;
    }
    if (m == gameAPI.hash) return number(&integer, ((Object *)args[0])->number);
    return dispatch(m, target, args, error);
}
static DaveFrame clockFrame(DaveFlags locks) {
    (void)locks;
    DaveFrame f = {.region = BOAT, .profile = 11, .actor = 11};
    daveRecord(&f, GOLD, 598);
    readGameTime(&f);
    return f;
}
static void expectClockReply(uint32_t action, float rate, bool pending) {
    uint8_t request[DAVE_PACKET_BYTES] = {DAVE_PACKET_TAG};
    const uint32_t gain = action & DAVE_PLAN ? bits(1) : 0, words[] = {action, bits(rate), gain, gain};
    memcpy(request + 4, words, sizeof(words));
    char reply[DAVE_REPLY_BYTES] = {0};
    size_t written;
    assert(!daveCommand(request, sizeof(request), reply, &written) && written < sizeof(reply));
    unsigned supported, reported, fields;
    assert(sscanf(reply, "[%*u,%*u,%*u,%*u,%*u,%*u,1,%u,%u,%*u,%u", &supported, &reported, &fields) == 3);
    assert(supported == (pending ? 0 : DAVE_SPEED));
    assert(reported == (pending ? 0 : active));
    assert(fields == ((1u << GOLD) | (pending ? 0 : (1u << SPEED))));
}
static void clockBindings(void) {
    engine.class_from_name = clockClass;
    engine.class_get_field_from_name = clockField;
    engine.field_get_value_object = clockMember;
    engine.class_get_methods = clockMethod;
    engine.class_get_nested_types = clockNested;
    engine.class_get_name = clockName;
    engine.type_is_byref = clockRef;
    engine.runtime_invoke = clockDispatch;
    clockKey.enumValue = 57;
    bindGameTime(NULL, NULL, NULL);
    assert(timeAPI.ready);
    runtime = (DaveRuntime){.read = clockFrame, .scale = scaleDive};
    requestedRate = 2;
    paused = true;
    assert(maintain() && !active && !clockWrites);
    paused = false;
    assert(maintain() && active == DAVE_SPEED && clockWrites == 1 && controller.rate == 2);
    storyScale = 0.25f;
    gameSeconds.seconds = 2;
    assert(maintain() && clockWrites == 1 && clockFrame(0).value[SPEED] == 2);
    gameSeconds.seconds = 3.1;
    assert(maintain() && clockWrites == 2);
    paused = true;
    assert(maintain() && clockWrites == 2 && active == DAVE_SPEED);
    paused = false;
    assert(maintain() && clockWrites == 3);
    clockLocked = true;
    expectClockReply(DAVE_PLAN, 2, false);
    expectClockReply(DAVE_PLAN, 1, true);
    expectClockReply(DAVE_PLAN, 3, true);
    expectClockReply(0, 0, true);
    assert(requestedRate == 3 && active == DAVE_SPEED);
    assert(maintain() && clockWrites == 3 && controller.rate == 2);
    clockLocked = false;
    assert(maintain() && clockWrites == 4 && controller.rate == 3);
    expectClockReply(0, 0, false);
    assert(reset() && clockWrites == 5 && !registeredScale && storyScale == 0.25f);
    requestedRate = 2;
    assert(maintain() && !active && clockWrites == 5);
    storyScale = 1;
    assert(maintain() && active == DAVE_SPEED && clockWrites == 6);
    ++controller.number;  // A different owner acquired the same key and rate.
    assert(maintain() && !active && reset() && registeredScale && clockWrites == 6);
    registeredScale = false;
    controller.rate = 1;
    expectClockReply(DAVE_PLAN, 2, false);
    clockLocked = true;
    expectClockReply(DAVE_RESET, 0, true);
    assert(!active && requestedRate == 1 && deferredSpeedRelease && clockWrites == 7);
    assert(reset() && maintain() && deferredSpeedRelease && clockWrites == 7);
    clockLocked = false;
    assert(maintain() && !hasSettings() && !registeredScale && clockWrites == 8);
    expectClockReply(0, 0, false);

    expectClockReply(DAVE_PLAN, 2, false);
    clockLocked = true;
    assert(reset() && deferredSpeedRelease);
    ++controller.number;
    clockLocked = false;
    assert(maintain() && !hasSettings() && registeredScale && clockWrites == 9);
}
