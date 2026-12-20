// Two caller sets reproduce the player-level contract, including overlapping
// protection from scripted movement, harpoon QTEs, and an existing Cheat.
static Class playerType, reasonType, reasonSet;
static Field airReasons = {&reasonSet}, hitReasons = {&reasonSet}, cheatReason = {&reasonType};
static Method guardMethods[] = {
    {&playerType, "SetBreathInvincible", &empty, 2, {&reasonType, &boolean}, false},
    {&playerType, "SetDamageInvincible", &empty, 2, {&reasonType, &boolean}, false},
    {&reasonSet, "Contains", &boolean, 1, {&reasonType}, false},
};
static Method lookupPlayer, breathGauge, depleting, immune;
static Object oxygenSet = {.type = &reasonSet}, damageSet = {.type = &reasonSet}, gauge = {.number = 8};
static bool playerGone;
static int guardChanges;

static Class *guardClass(const Image *image, const char *ns, const char *key) {
    (void)image;
    assert(!*ns && !strcmp(key, "InvincibleCallerType"));
    return &reasonType;
}
static Field *guardField(Class *type, const char *key) {
    if (type == &reasonType && !strcmp(key, "Cheat")) return &cheatReason;
    if (type == &playerType && !strcmp(key, "m_BreathInvincibleCaller")) return &airReasons;
    if (type == &playerType && !strcmp(key, "m_InvincibleCallers")) return &hitReasons;
    return NULL;
}
static const Method *guardMethod(Class *type, void **cursor) {
    size_t i = (uintptr_t)*cursor;
    while (i < sizeof(guardMethods) / sizeof(*guardMethods)) {
        Method *m = &guardMethods[i++];
        *cursor = (void *)i;
        if (m->owner == type) return m;
    }
    return NULL;
}
static Object *guardMember(Field *field, Object *target) {
    assert(target == &player && (field == &airReasons || field == &hitReasons));
    return field == &airReasons ? &oxygenSet : &damageSet;
}
static Object *guardDispatch(const Method *m, void *target, void **args, Exception **error) {
    (void)error;
    if (m == &lookupPlayer) {
        assert(*(int32_t *)args[0] == player.number);
        return playerGone ? NULL : &player;
    }
    if (m == &identify) return target;
    if (m == &breathGauge) return &gauge;
    if (m == &depleting) return number(&boolean, !oxygenSet.number);
    if (m == &immune) return number(&boolean, !!damageSet.number);
    assert(*(int32_t *)args[0] == reasonType.enumValue);
    if (m == &guardMethods[2]) return number(&boolean, ((Object *)target)->number & 1);
    assert(target == &player && (m == guardMethods || m == &guardMethods[1]));
    Object *set = m == guardMethods ? &oxygenSet : &damageSet;
    if (*(bool *)args[1]) set->number |= 1;
    else set->number &= ~1;
    ++guardChanges;
    return NULL;
}

static DaveFrame guardFrame(DaveFlags locks) {
    (void)locks;
    if (playerGone) return (DaveFrame){0};
    DaveFrame f = {.region = DIVING, .profile = 1, .actor = ((uint64_t)player.number << 32) | (uint32_t)gauge.number,
                   .value = {[AIR] = 65, [CAPACITY] = 100}};
    if (oxygenSet.number) f.protected |= DAVE_OXYGEN;
    if (damageSet.number) f.protected |= DAVE_DAMAGE;
    readGuards(&player, &f);
    return f;
}

static void guardBindings(void) {
    player = (Object){.type = &playerType, .number = 19};
    reasonType.enumValue = 134;
    engine.class_from_name = guardClass;
    engine.class_get_field_from_name = guardField;
    engine.class_get_methods = guardMethod;
    engine.field_get_value_object = guardMember;
    engine.field_static_get_value = enumConstant;
    engine.runtime_invoke = guardDispatch;
    dive = (Dive){.player = &playerType, .instance = &lookupPlayer, .identity = &identify,
                  .breath = &breathGauge, .depleting = &depleting, .immune = &immune};
    bindProtection(NULL);
    runtime = (DaveRuntime){.read = guardFrame, .protect = protectDive};
    oxygenSet.number = damageSet.number = 2; // First dive safety.
    requested = PROTECTION;
    assert(maintain() && !active && !guardChanges);
    oxygenSet.number = damageSet.number = 0;
    assert(maintain() && active == PROTECTION && guardChanges == 2);
    oxygenSet.number |= 2;
    damageSet.number |= 2;
    assert(maintain() && active == PROTECTION && guardChanges == 2);
    oxygenSet.number &= ~2;
    damageSet.number &= ~2;
    assert(maintain() && active == PROTECTION && guardChanges == 2);
    oxygenSet.number |= 2;
    damageSet.number |= 2;
    requested = DAVE_DAMAGE;
    assert(applyPlan(guardFrame(0)) && oxygenSet.number == 2 && damageSet.number == 3);
    assert(reset() && oxygenSet.number == 2 && damageSet.number == 2 && guardChanges == 4);
    oxygenSet.number = 1;
    damageSet.number = 0;
    requested = PROTECTION;
    assert(maintain() && active == DAVE_DAMAGE && reset() && oxygenSet.number == 1 && guardChanges == 6);
    oxygenSet.number = 0;
    requested = PROTECTION;
    assert(maintain() && active == PROTECTION);
    playerGone = true;
    assert(maintain() && !active && reset() && guardChanges == 8);
}
