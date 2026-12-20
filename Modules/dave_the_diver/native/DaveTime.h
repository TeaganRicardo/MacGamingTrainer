// The game composes named time scales and owns the effective Unity clock.
// Its controller entries expire after five seconds of scaled game time.
static struct {
    Class *manager, *controller;
    Field *entries, *scale;
    const Method *lookup, *set, *remove, *paused, *lock, *now, *rate;
    int32_t key;
    bool ready;
} timeAPI;

typedef struct {
    uint32_t id;
    float rate, effective;
    double now;
    bool paused, locked;
} GameTime;
static GameTime ownedTime;

static void bindGameTime(const Image *game, const Image *core, const Image *unity) {
    const Activity *a = &gameAPI;
    Class *clock = engine.class_from_name(unity, "UnityEngine", "Time");
    Class *number = engine.class_from_name(core, "System", "Double");
    Class *manager = engine.class_from_name(game, "", "TimeManager");
    Class *controller = engine.class_from_name(game, "", "TimeScaleController");
    Class *key = nestedClass(controller, "Type");
    timeAPI.manager = manager;
    timeAPI.controller = controller;
    timeAPI.entries = manager ? engine.class_get_field_from_name(manager, "timeScaleControllers") : NULL;
    if (!timeAPI.entries || !enumValue(key, "Cheat", &timeAPI.key)) return;
    Class *map = engine.class_from_type(engine.field_get_type(timeAPI.entries));
    timeAPI.scale = typedField(controller, "scale", a->single);
    timeAPI.lookup = signature(map, "TryGetValue", false, a->boolean, 2, (Class *[]){key, controller});
    timeAPI.set = signature(manager, "SetTimeScale", true, a->empty, 2, (Class *[]){key, a->single});
    timeAPI.remove = method(manager, "RemoveTimeScale", true, a->empty, key);
    timeAPI.paused = method(manager, "get_IsStopped", false, a->boolean, NULL);
    timeAPI.lock = method(manager, "get_Lock", false, a->object, NULL);
    timeAPI.now = method(clock, "get_timeAsDouble", true, number, NULL);
    timeAPI.rate = method(clock, "get_timeScale", true, a->single, NULL);
    timeAPI.ready = a->hash && timeAPI.scale && timeAPI.lookup && engine.type_is_byref &&
        engine.type_is_byref(engine.method_get_param(timeAPI.lookup, 1)) && timeAPI.set && timeAPI.remove &&
        timeAPI.paused && timeAPI.lock && timeAPI.now && timeAPI.rate;
}

static bool gameTime(GameTime *time) {
    Object *manager = timeAPI.ready ? existing(timeAPI.manager) : NULL;
    if (!manager) return false;
    Object *map = engine.field_get_value_object(timeAPI.entries, manager), *entry = NULL;
    Exception *error = NULL;
    time->locked = engine.runtime_invoke(timeAPI.lock, manager, NULL, &error) != NULL;
    bool present;
    if (error || !map || !readValue(timeAPI.paused, manager, &time->paused, sizeof(time->paused)) ||
        !readValue(timeAPI.rate, NULL, &time->effective, sizeof(time->effective)) || !isfinite(time->effective) ||
        !readValue(timeAPI.now, NULL, &time->now, sizeof(time->now)) || !isfinite(time->now) ||
        !unpack(call(timeAPI.lookup, map, (void *[]){&timeAPI.key, &entry}), gameAPI.boolean,
                &present, sizeof(present))) return false;
    time->rate = 1;
    time->id = 0;
    if (!present) return !entry;
    return entry && engine.object_get_class(entry) == timeAPI.controller &&
           unpack(call(gameAPI.hash, NULL, (void *[]){entry}), gameAPI.integer, &time->id, sizeof(time->id)) &&
           time->id && unpack(engine.field_get_value_object(timeAPI.scale, entry), gameAPI.single,
                              &time->rate, sizeof(time->rate)) && time->rate >= 0.1f && time->rate <= 5;
}

static bool ownsTime(GameTime time) {
    return time.id && time.id == ownedTime.id && time.rate == ownedTime.rate;
}

static void readGameTime(DaveFrame *f) {
    GameTime time;
    if (!gameTime(&time)) return;
    if (!ownsTime(time)) {
        ownedTime = (GameTime){0};
        if (time.id || time.locked || time.paused || time.effective != 1) return;
    }
    f->speedBlocked = time.locked;
    if (time.paused) ownedTime.paused = true;
    f->renewSpeed = time.id && !time.paused && !time.locked &&
                    (ownedTime.paused || time.now < ownedTime.now || time.now - ownedTime.now >= 3);
    daveRecord(f, SPEED, time.rate);
}

static bool scaleDive(float rate) {
    GameTime before, after;
    if (!gameTime(&before) || before.locked || (before.id && !ownsTime(before))) return false;
    if (rate == 1) {
        if (before.id && (!invoke(timeAPI.remove, NULL, (void *[]){&timeAPI.key}) ||
                          !gameTime(&after) || after.id)) return false;
        ownedTime = (GameTime){0};
        return true;
    }
    if (!before.id && (before.paused || before.effective != 1)) return false;
    if (!invoke(timeAPI.set, NULL, (void *[]){&timeAPI.key, &rate}) ||
        !gameTime(&after) || !after.id || after.rate != rate ||
        (before.id && before.id != after.id)) return false;
    ownedTime = after;
    return true;
}
