static struct {
    uint64_t actor;
    DaveFlags mask;
    uint32_t profile;
} effects;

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
    if ((!s->locks || (s->locks & DAVE_WEIGHT)) && a->refresh &&
        readFloat(box, a->threshold, &threshold) && threshold >= 0 &&
        readFloat(box, a->get[LOAD_LIMIT], &value) && value > 0) {
        if (a->set[LOAD_LIMIT] && a->setOffset && readFloat(box, a->limitOffset, &offset))
            daveRecord(f, LOAD_LIMIT, value);
        bool overweight;
        if (ruleReady(DAVE_WEIGHT) && readValue(a->overweight, box, &overweight, sizeof(overweight)) &&
            (!owned || !(effects.mask & DAVE_WEIGHT) || !overweight)) f->supported |= DAVE_WEIGHT;
    }
    if (!s->locks || (s->locks & DAVE_CATCH)) {
        if (ruleReady(DAVE_CATCH)) f->supported |= DAVE_CATCH;
    }
    if (s->locks) return;
    for (DaveMetric key = LOOT_PRICE; key <= CARGO_PRICE; key++) {
        if (a->set[key] && readFloat(box, a->get[key], &value)) daveRecord(f, key, value);
    }
}

// The slot and tool are separate owners. A stack is not a battery,
// and an empty or replaced stack must never be recreated by maintenance.
static void readAccessory(Scene *s, DaveFrame *f) {
    const Activity *a = &gameAPI;
    if (!engine.field_set_value || !a->usesBattery) return;
    Object *slot = call(a->focusedTool, s->player, NULL);
    if (!slot || engine.object_get_class(slot) != a->toolSlot) return;
    Object *spec = member(slot, "subHelper", a->tool);
    bool battery;
    if (!spec || !readValue(a->usesBattery, spec, &battery, sizeof(battery))) return;
    uint32_t tool = identity(spec), index;
    if (!tool || !unpack(call(a->hash, NULL, (void *[]){slot}), a->integer, &index, sizeof(index)) || !index) return;
    s->tools = call(a->inventory, s->player, NULL);
    if (!s->tools || call(a->currentTool, s->tools, NULL) != slot) return;
    if (battery) {
        float remaining;
        if (!a->remaining || !readFloat(spec, a->duration, &s->batteryDuration) || s->batteryDuration <= 0 ||
            !unpack(engine.field_get_value_object(a->remaining, slot), a->single, &remaining, sizeof(remaining)) ||
            !(remaining >= 0 && remaining <= s->batteryDuration)) return;
        s->owner[BATTERY] = slot;
        daveRecord(f, BATTERY, (remaining / s->batteryDuration) * 100);
    } else {
        int32_t kind, uses;
        if (!a->uses || !a->refreshTools || !readValue(a->toolType, spec, &kind, sizeof(kind))) return;
        unsigned i = 0;
        while (i < a->consumableCount && a->consumables[i] != kind) ++i;
        if (i == a->consumableCount) return;
        if (!unpack(engine.field_get_value_object(a->uses, slot), a->integer, &uses, sizeof(uses)) ||
            uses < 1 || uses > 99) return;
        s->owner[ITEMS] = slot;
        daveRecord(f, ITEMS, uses);
    }
    f->accessory = ((uint64_t)tool << 32) | index;
    if (ruleReady(DAVE_TOOLS)) f->supported |= DAVE_TOOLS;
}

static bool changeUses(Scene *s, int32_t count) {
    const Activity *a = &gameAPI;
    Object *slot = s->owner[ITEMS];
    if (!slot || !s->tools || !a->uses || !a->refreshTools || !engine.field_set_value ||
        count < 1 || count > 99 || call(a->currentTool, s->tools, NULL) != slot) return false;
    int32_t current;
    if (!unpack(engine.field_get_value_object(a->uses, slot), a->integer, &current, sizeof(current)) || current < 1)
        return false;
    engine.field_set_value(slot, a->uses, &count);
    int32_t after;
    if (!unpack(engine.field_get_value_object(a->uses, slot), a->integer, &after, sizeof(after)) || after != count)
        return false;
    if (invoke(a->refreshTools, s->tools, NULL)) return true;
    if (call(a->currentTool, s->tools, NULL) == slot &&
        unpack(engine.field_get_value_object(a->uses, slot), a->integer, &after, sizeof(after)) && after == count)
        engine.field_set_value(slot, a->uses, &current);
    return false;
}

static bool editActivity(Scene *s, DaveFrame f, DaveMetric key, float value) {
    const Activity *a = &gameAPI;
    switch (key) {
        case GOLD:
            if ((f.readOnly & (1u << GOLD)) || !s->owner[GOLD] ||
                !setInteger(s->owner[GOLD], a->set[GOLD], (int32_t)value)) return false;
            if (s->goldPanel && a->refreshGold && flag(s->goldPanel, dive.enabled, true))
                (void)invoke(a->refreshGold, s->goldPanel, NULL);
            return true;
        case BEI: case FLAME: case FOLLOWERS: case RESEARCH: case TRUST: case LIKES:
            return setInteger(s->owner[key], a->set[key], (int32_t)value);
        case LOAD_LIMIT: return setLimit(s->loot, f.value[LOAD_LIMIT], value);
        case LOOT_PRICE: case CARGO_PRICE: return setValue(a->set[key], s->loot, &value);
        case SERVING: return setValue(a->set[key], s->owner[key], &value);
        case ITEMS: return changeUses(s, (int32_t)value);
        case POWER: return changePower(s, f, value);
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

static bool applyEffects(Scene *s, DaveFrame f, DaveFlags mask) {
    bool changedOwner = effects.actor != f.actor || effects.profile != f.profile;
    // Release every scene rule before any cleanup that might fail.
    bool released = true;
    if (changedOwner || !(mask & DAVE_TOOLS)) released &= setRule(DAVE_TOOLS, false);
    if (changedOwner || !(mask & DAVE_CATCH)) released &= setRule(DAVE_CATCH, false);
    if (changedOwner || !(mask & DAVE_MENU)) released &= setRule(DAVE_MENU, false);
    if (changedOwner || !(mask & DAVE_WASABI)) released &= setRule(DAVE_WASABI, false);
    if (changedOwner || !(mask & DAVE_AMMO)) released &= setRule(DAVE_AMMO, false);
    if (changedOwner || !(mask & DAVE_DRONES)) released &= setRule(DAVE_DRONES, false);
    if (changedOwner || !(mask & DAVE_TRAPS)) released &= setRule(DAVE_TRAPS, false);
    if (changedOwner || !(mask & DAVE_STAMINA)) released &= setRule(DAVE_STAMINA, false);
    if (changedOwner || !(mask & DAVE_PERFECT_SERVICE)) released &= setPerfectService(false);
    if (changedOwner || !(mask & DAVE_WEIGHT)) {
        bool restored = setRule(DAVE_WEIGHT, false);
        // Re-evaluate the actual load only for the same diver. The next
        // scene owns its own load and must never get a stale refresh.
        if (restored && !changedOwner && (effects.mask & DAVE_WEIGHT) && s->loot)
            restored = invoke(gameAPI.refresh, s->loot, NULL);
        released &= restored;
    }
    if (!released) return false;
    if (frozenCount && (changedOwner || !(mask & DAVE_FREEZE)) && !freezeFish(false)) return false;
    if (waitingCount && (changedOwner || !(mask & DAVE_PATIENCE)) && !patientGuests(false)) return false;
    if (changedOwner) {
        removedStops = 0;
        effects.mask = 0;
        effects.actor = f.actor;
        effects.profile = f.profile;
    }
    DaveFlags changed = effects.mask ^ mask;
    if (changed & mask & DAVE_FREEZE) removedStops = 0;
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
    if ((mask & DAVE_FREEZE) && !freezeFish(true)) {
        if (changed & mask & DAVE_FREEZE) (void)freezeFish(false);
        return false;
    }
    if ((mask & DAVE_PATIENCE) && !patientGuests(true)) {
        if (changed & mask & DAVE_PATIENCE) patientGuests(false);
        return false;
    }
    if (changed & mask & DAVE_WEIGHT) {
        if (!s->loot || !setRule(DAVE_WEIGHT, true)) return false;
        bool overweight;
        if (!invoke(gameAPI.refresh, s->loot, NULL) ||
            !readValue(gameAPI.overweight, s->loot, &overweight, sizeof(overweight)) || overweight) {
            (void)setRule(DAVE_WEIGHT, false);
            return false;
        }
    }
    if ((changed & mask & DAVE_TOOLS) && !setRule(DAVE_TOOLS, true)) return false;
    // Completing a fight can award the first catch synchronously.
    if ((changed & mask & DAVE_CATCH) && !setRule(DAVE_CATCH, true)) return false;
    if ((changed & mask & DAVE_MENU) && !setRule(DAVE_MENU, true)) return false;
    if ((changed & mask & DAVE_WASABI) && !setRule(DAVE_WASABI, true)) return false;
    if ((changed & mask & DAVE_AMMO) && !setRule(DAVE_AMMO, true)) return false;
    if ((changed & mask & DAVE_DRONES) && !setRule(DAVE_DRONES, true)) return false;
    if ((changed & mask & DAVE_TRAPS) && !setRule(DAVE_TRAPS, true)) return false;
    if ((changed & mask & DAVE_STAMINA) && !setRule(DAVE_STAMINA, true)) return false;
    if ((changed & mask & DAVE_PERFECT_SERVICE) && !setPerfectService(true)) return false;
    if ((mask & DAVE_HARPOON) && f.harpoonFight && !finishHarpoon(s->player)) {
        if (changed & mask & DAVE_CATCH) (void)setRule(DAVE_CATCH, false);
        return false;
    }
    effects.mask = mask;
    return true;
}
