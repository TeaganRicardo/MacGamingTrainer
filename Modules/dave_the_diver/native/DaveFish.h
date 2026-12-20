// A global fish stop also prevents some damage and buff updates. Use a single
// overlapping movement flag per eligible fish and release only our own entry.
enum { MAX_FISH = 2048 };
static struct {
    Class *type;
    const Method *initialized, *enabled, *dead, *captured, *hooked, *sequence, *special, *size;
    const Method *has, *add, *remove, *immobile, *flags, *count, *movable, *swim;
    int32_t small, medium, big, stop, qte, exempt;
    bool ready;
} fishAPI;
typedef struct { uint32_t instance, flags; } FrozenFish;
static FrozenFish frozen[MAX_FISH];
static size_t frozenCount;
static uint32_t removedStops;

static void bindFish(const Image *game) {
    Class *base = engine.class_from_name(game, "DR.AI", "SABaseFishSystem");
    Class *fish = engine.class_from_name(game, "DR.AI", "FishAISystem");
    Class *size = engine.class_from_name(game, "DR.AI", "EnumFishSizeType");
    Class *boolean = gameAPI.boolean;
    fishAPI.type = base;
    fishAPI.initialized = method(fish, "get_IsInitInStartFinished", false, boolean, NULL);
    fishAPI.enabled = method(fish, "get_IsFishEnable", false, boolean, NULL);
    fishAPI.dead = method(fish, "IsDead", false, boolean, NULL);
    fishAPI.captured = method(fish, "get_IsFishCaptured", false, boolean, NULL);
    fishAPI.hooked = method(fish, "get_IsFishHooked", false, boolean, NULL);
    fishAPI.sequence = method(fish, "get_IsFishHookedSequence", false, boolean, NULL);
    fishAPI.special = method(fish, "get_IsFishMon", false, boolean, NULL);
    fishAPI.size = method(fish, "get_FishSize", false, size, NULL);
    // Several types declare a nested FlagState. Only this getter identifies
    // the movement flags and distinguishes the two HasFlag overloads.
    const Method *previous = signature(base, "get_BeforeFlagState", false, NULL, 0, NULL);
    if (!previous) return;
    Class *state = engine.class_from_type(engine.method_get_return_type(previous));
    fishAPI.has = method(base, "HasFlag", false, boolean, state);
    Class *args[] = {state, boolean};
    fishAPI.add = signature(base, "AddStateFlag", false, boolean, 2, args);
    fishAPI.remove = signature(base, "RemoveStateFlag", false, gameAPI.empty, 2, args);
    fishAPI.immobile = method(base, "get_CanNotMove", false, boolean, NULL);
    fishAPI.movable = method(base, "get_IsMoveable", false, boolean, NULL);
    fishAPI.swim = method(base, "RefreshSwimSpeed", false, gameAPI.empty, NULL);
    fishAPI.flags = signature(base, "get_OverlappedFlags", false, NULL, 0, NULL);
    if (fishAPI.flags) {
        // OverlappedFlag<FlagState> counts each state separately. A global
        // collection count would not establish ownership of DisableMove.
        Class *flags = engine.class_from_type(engine.method_get_return_type(fishAPI.flags));
        if (state) fishAPI.count = method(flags, "GetCount", false, gameAPI.integer, state);
    }
    fishAPI.ready = dive.instance && gameAPI.hash && fishAPI.movable && fishAPI.swim &&
        gameAPI.findAll && gameAPI.at && gameAPI.length && fishAPI.count &&
        fishAPI.initialized && fishAPI.enabled && fishAPI.dead && fishAPI.captured && fishAPI.hooked &&
        fishAPI.sequence && fishAPI.special && fishAPI.size && fishAPI.has && fishAPI.add &&
        fishAPI.remove && fishAPI.immobile && enumValue(state, "DisableMove", &fishAPI.stop) &&
        enumValue(state, "InQTEState", &fishAPI.qte) && enumValue(state, "NoStopMove", &fishAPI.exempt) &&
        enumValue(size, "Small", &fishAPI.small) && enumValue(size, "Medium", &fishAPI.medium) &&
        enumValue(size, "Big", &fishAPI.big);
}

static bool fishFlag(Object *fish, int32_t state, bool *result) {
    return unpack(call(fishAPI.has, fish, (void *[]){&state}), gameAPI.boolean, result, sizeof(*result));
}

static bool ordinaryFish(Object *fish) {
    int32_t size;
    bool qte, exempt;
    return flag(fish, fishAPI.initialized, true) && flag(fish, fishAPI.enabled, true) &&
           flag(fish, fishAPI.dead, false) && flag(fish, fishAPI.captured, false) &&
           flag(fish, fishAPI.hooked, false) && flag(fish, fishAPI.sequence, false) &&
           flag(fish, fishAPI.special, false) && readValue(fishAPI.size, fish, &size, sizeof(size)) &&
           (size == fishAPI.small || size == fishAPI.medium || size == fishAPI.big) &&
           fishFlag(fish, fishAPI.qte, &qte) && !qte && fishFlag(fish, fishAPI.exempt, &exempt) && !exempt;
}

static bool movementCount(Object *flags, int32_t *count) {
    Object *result = call(fishAPI.count, flags, (void *[]){&fishAPI.stop});
    return unpack(result, gameAPI.integer, count, sizeof(*count)) && *count >= 0;
}

static bool fishFlags(Object *fish, Object **flags, uint32_t *id, int32_t *count) {
    *flags = call(fishAPI.flags, fish, NULL);
    return *flags && unpack(call(gameAPI.hash, NULL, (void *[]){*flags}), gameAPI.integer, id, sizeof(*id)) &&
           *id && movementCount(*flags, count);
}

// The ordinary Unity search only returns active fish. Resolve every stop we
// acquired independently, even when the player or the scene has disappeared.
// A pooled component can return with a different flag collection.
static bool releaseFish(FrozenFish entry, bool enable, bool *keep) {
    Object *fish, *flags;
    *keep = false;
    if (!recordedInstance(entry.instance, fishAPI.type, &fish)) return false;
    if (!fish) return true;
    uint32_t id;
    int32_t before, after;
    if (!fishFlags(fish, &flags, &id, &before)) return false;
    if (id != entry.flags || !before) return true;
    bool live = flag(fish, dive.enabled, true) && ordinaryFish(fish);
    if (enable && live) {
        *keep = true;
        return true;
    }
    bool overlap = true, stopped;
    if (!invoke(fishAPI.remove, fish, (void *[]){&fishAPI.stop, &overlap}) ||
        !movementCount(flags, &after) || after != before - 1 ||
        !fishFlag(fish, fishAPI.stop, &stopped) || stopped != (after != 0)) return false;
    ++removedStops;
    // Let an independent stop, a hook or a script decide when to swim again.
    // For a free swimmer, ask its AI to recompute speed for its current path.
    if (after || !live || !flag(fish, fishAPI.movable, true)) return true;
    return flag(fish, fishAPI.immobile, false) && invoke(fishAPI.swim, fish, NULL);
}

static bool freezeFish(bool enable) {
    size_t retained = 0;
    bool ok = true;
    for (size_t i = 0; i < frozenCount; ++i) {
        bool keep;
        if (!releaseFish(frozen[i], enable, &keep)) ok = false;
        if (keep) frozen[retained++] = frozen[i];
    }
    frozenCount = retained;
    if (!enable || !ok) return ok;
    Object *type = engine.type_get_object(engine.class_get_type(fishAPI.type));
    Object *all = type ? call(gameAPI.findAll, NULL, (void *[]){type}) : NULL;
    int32_t count;
    if (!all || !readValue(gameAPI.length, all, &count, sizeof(count)) || count < 0 || count > MAX_FISH)
        return false;
    for (int32_t i = 0; i < count && frozenCount < MAX_FISH; ++i) {
        Object *fish = call(gameAPI.at, all, (void *[]){&i});
        bool stopped;
        if (!fish || !engine.class_is_assignable_from(fishAPI.type, engine.object_get_class(fish)) ||
            !fishFlag(fish, fishAPI.stop, &stopped) || stopped || !flag(fish, dive.enabled, true) ||
            !ordinaryFish(fish) || !flag(fish, fishAPI.movable, true) || !flag(fish, fishAPI.immobile, false)) continue;
        FrozenFish entry = {.instance = identity(fish)};
        Object *flags;
        int32_t before, after;
        if (!entry.instance || !fishFlags(fish, &flags, &entry.flags, &before) || before != 0) continue;
        bool overlap = true, added;
        Object *result = call(fishAPI.add, fish, (void *[]){&fishAPI.stop, &overlap});
        if (!movementCount(flags, &after) || !unpack(result, gameAPI.boolean, &added, sizeof(added))) return false;
        if (!added && !after) continue;
        if (!added || after != 1) return false;
        frozen[frozenCount++] = entry;
        if (!flag(fish, fishAPI.immobile, true)) return false;
    }
    return true;
}
