static struct {
    uint64_t actor;
    uint16_t mask;
    float originalLimit, originalOffset, appliedOffset;
    uint32_t profile;
} effects;
static const float highCapacity = 9999;

static bool readFloat(Object *target, const Method *getter, float *out) {
    return target && readValue(getter, target, out, sizeof(*out)) && isfinite(*out);
}

// Changing only WeightParameter leaves the cached capacity untouched. The
// setter takes a base capacity and adds the offset. The overload check uses a
// separate threshold recomputed by RefreshOverweight.
static bool changeLimit(Object *box, float limit, float offset) {
    const Activity *a = &gameAPI;
    float base = limit - offset, current, threshold;
    return box && isfinite(base) && isfinite(offset) &&
        setValue(a->setOffset, box, &offset) && setValue(a->set[LOAD_LIMIT], box, &base) &&
        invoke(a->refresh, box, NULL) && readFloat(box, a->get[LOAD_LIMIT], &current) &&
        matches(LOAD_LIMIT, current, limit) && readFloat(box, a->threshold, &threshold) && threshold >= 0;
}

static bool setLimit(Object *box, float current, float target) {
    float original, before, after;
    if (!readFloat(box, gameAPI.limitOffset, &original) || !readFloat(box, gameAPI.threshold, &before)) return false;
    float next = original + (target - current);
    if (changeLimit(box, target, next) && readFloat(box, gameAPI.threshold, &after) &&
        (before <= 0 ? after > 0 : matches(LOAD_LIMIT, after, before + (target - current)))) return true;
    changeLimit(box, current, original);
    return false;
}

static const Method *camouflageMethod(Object *signal, bool enable) {
    Class *params[] = {gameAPI.signal, gameAPI.object};
    // The game spells its removal API "Singal".
    return signature(engine.object_get_class(signal), enable ? "SendSignal_BySender" : "RemoveSingal_BySender",
                     false, gameAPI.empty, 2, params);
}

static bool camouflageState(Object *signal, bool *on) {
    if (!signal) return false;
    const Method *rp = signature(engine.object_get_class(signal), "GetSignalRP", false, NULL, 1, &gameAPI.signal);
    Object *property = call(rp, signal, (void *[]){&gameAPI.camouflage});
    if (!property) return false;
    for (Class *c = engine.object_get_class(property); c; c = engine.class_get_parent(c)) {
        const Method *getter = method(c, "get_Value", false, gameAPI.boolean, NULL);
        if (getter) return readValue(getter, property, on, sizeof(*on));
    }
    return false;
}

static void readCargo(Scene *s, DaveFrame *f) {
    const Activity *a = &gameAPI;
    bool owned = effects.actor == f->actor && effects.profile == f->profile;
    bool checkSignal = !s->locks || (s->locks & DAVE_STEALTH);
    Object *manager = a->hasSignal && checkSignal ? existing(a->manager) : NULL;
    if (manager && call(a->player, manager, NULL) == s->player) {
        s->signal = member(manager, "signalManager", NULL);
        bool concealed;
        if (camouflageState(s->signal, &concealed) && camouflageMethod(s->signal, true) &&
            camouflageMethod(s->signal, false) && concealed == (owned && (effects.mask & DAVE_STEALTH))) {
            f->supported |= DAVE_STEALTH;
        }
    }
    if (s->locks && !(s->locks & (DAVE_CATCH | DAVE_WEIGHT))) return;
    Object *box = existing(a->loot);
    if (!box) return;
    s->loot = box;
    float value, offset, threshold;
    if ((!s->locks || (s->locks & DAVE_WEIGHT)) && a->set[LOAD_LIMIT] && a->setOffset && a->refresh && a->threshold &&
        readFloat(box, a->threshold, &threshold) && threshold >= 0 && readFloat(box, a->limitOffset, &offset) &&
        readFloat(box, a->get[LOAD_LIMIT], &value) && value > 0) {
        daveRecord(f, LOAD_LIMIT, value);
        bool locked = owned && (effects.mask & DAVE_WEIGHT);
        if (locked ? matches(LOAD_LIMIT, value, highCapacity) && offset == effects.appliedOffset
                   : value < highCapacity) f->supported |= DAVE_WEIGHT;
    }
    if (!s->locks || (s->locks & DAVE_CATCH)) {
        if (a->catches && s->save && existing(a->data)) f->supported |= DAVE_CATCH;
    }
    if (s->locks) return;
    for (DaveMetric key = LOOT_PRICE; key <= CARGO_PRICE; key++) {
        if (a->set[key] && readFloat(box, a->get[key], &value)) daveRecord(f, key, value);
    }
}

// The current accessory slot holds remaining seconds. Bind both the slot
// and the tool so replacing a device in the same slot also releases a lock.
static void readBattery(Scene *s, DaveFrame *f) {
    const Activity *a = &gameAPI;
    if (!a->remaining || !engine.field_set_value || !a->usesBattery || !a->duration) return;
    Object *slot = call(a->focusedTool, s->player, NULL);
    if (!slot || engine.object_get_class(slot) != a->toolSlot) return;
    Object *spec = member(slot, "subHelper", a->tool);
    if (!spec || !flag(spec, a->usesBattery, true)) return;
    uint32_t tool = identity(spec), index;
    float remaining;
    if (!tool || !unpack(call(a->hash, NULL, (void *[]){slot}), a->integer, &index, sizeof(index)) || !index ||
        !readFloat(spec, a->duration, &s->batteryDuration) || s->batteryDuration <= 0 ||
        !unpack(engine.field_get_value_object(a->remaining, slot), a->single, &remaining, sizeof(remaining)) ||
        !(remaining >= 0 && remaining <= s->batteryDuration)) return;
    f->accessory = ((uint64_t)tool << 32) | index;
    s->owner[BATTERY] = slot;
    daveRecord(f, BATTERY, (remaining / s->batteryDuration) * 100);
}

static bool editActivity(Scene *s, DaveFrame f, DaveMetric key, float value) {
    const Activity *a = &gameAPI;
    switch (key) {
        case GOLD: case BEI: case FLAME: case FOLLOWERS: case RESEARCH: case TRUST: case LIKES:
            return setInteger(s->owner[key], a->set[key], (int32_t)value);
        case LOAD_LIMIT: return setLimit(s->loot, f.value[LOAD_LIMIT], value);
        case LOOT_PRICE: case CARGO_PRICE: return setValue(a->set[key], s->loot, &value);
        case SERVING: return setValue(a->set[key], s->owner[key], &value);
        case BATTERY: {
            float seconds = (value / 100) * s->batteryDuration;
            if (!s->owner[key] || !a->remaining || !engine.field_set_value || s->batteryDuration <= 0 ||
                !(seconds >= 0 && seconds <= s->batteryDuration)) return false;
            engine.field_set_value(s->owner[key], a->remaining, &seconds);
            return true;
        }
        case CHARM: {
            int32_t points = (int32_t)value;
            return setValue(a->set[key], s->owner[key], &points);
        }
        case TIPS: case OTHER_SALES: case WASABI: {
            int32_t place = a->main;
            int32_t delta = (int32_t)value - (int32_t)f.value[key];
            void *args[] = {&place, &delta};
            if (key == WASABI) return invoke(a->update, s->grater, args);
            return invoke(a->set[key], s->owner[key], args);
        }
        case STAMINA: {
            float absolute = value * s->staminaMax;
            return setValue(a->set[key], s->movement, &absolute);
        }
        default: return false;
    }
}

static bool applyEffects(Scene *s, DaveFrame f, uint16_t mask) {
    if (effects.actor != f.actor || effects.profile != f.profile) {
        waitingCount = 0;
        priorCount = 0;
        effects.mask = 0;
        effects.actor = f.actor;
        effects.profile = f.profile;
    }
    uint16_t changed = effects.mask ^ mask;
    if (changed & DAVE_WEIGHT) {
        float current = f.value[LOAD_LIMIT], offset;
        if (mask & DAVE_WEIGHT) {
            if (!readFloat(s->loot, gameAPI.limitOffset, &offset)) return false;
            effects.originalLimit = current;
            effects.originalOffset = offset;
            effects.appliedOffset = offset + (highCapacity - current);
            if (!setLimit(s->loot, current, highCapacity)) return false;
        } else if (matches(LOAD_LIMIT, current, highCapacity) && s->loot) {
            if (!readFloat(s->loot, gameAPI.limitOffset, &offset)) return false;
            if (offset == effects.appliedOffset &&
                !changeLimit(s->loot, effects.originalLimit, effects.originalOffset)) return false;
        }
        effects.mask ^= DAVE_WEIGHT;
    }
    if (changed & DAVE_STEALTH) {
        bool enabling = (mask & DAVE_STEALTH) != 0;
        if (!s->signal || !s->player) return false;
        void *args[] = {&gameAPI.camouflage, s->player};
        bool concealed;
        if (!invoke(camouflageMethod(s->signal, enabling), s->signal, args) ||
            (enabling && (!camouflageState(s->signal, &concealed) || !concealed))) {
            if (enabling) invoke(camouflageMethod(s->signal, false), s->signal, args);
            return false;
        }
        effects.mask ^= DAVE_STEALTH;
    }
    if ((mask & DAVE_CATCH) && !gradeCatches(s, changed & DAVE_CATCH)) return false;
    if (((mask | changed) & DAVE_PATIENCE) && !patientGuests(mask & DAVE_PATIENCE)) {
        if (changed & mask & DAVE_PATIENCE) patientGuests(false);
        return false;
    }
    effects.mask = mask;
    return true;
}
