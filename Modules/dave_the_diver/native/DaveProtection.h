// The player owns two independent sets of invincibility reasons. Only the
// first addition and the final removal change the breath handler. Using that
// handler directly would let a QTE cancel the lock, or vice versa.
typedef struct {
    Field *callers;
    const Method *set, *contains;
} PlayerGuard;
static PlayerGuard oxygenGuard, damageGuard;
static int32_t guardReason;

static PlayerGuard bindGuard(Class *reason, const char *field, const char *setter) {
    PlayerGuard guard = {0};
    guard.callers = engine.class_get_field_from_name(dive.player, field);
    if (!guard.callers) return guard;
    Class *set = engine.class_from_type(engine.field_get_type(guard.callers));
    guard.contains = method(set, "Contains", false, gameAPI.boolean, reason);
    guard.set = signature(dive.player, setter, false, gameAPI.empty, 2, (Class *[]){reason, gameAPI.boolean});
    return guard;
}

static void bindProtection(const Image *game) {
    Class *reason = engine.class_from_name(game, "", "InvincibleCallerType");
    if (!dive.instance || !enumValue(reason, "Cheat", &guardReason)) return;
    oxygenGuard = bindGuard(reason, "m_BreathInvincibleCaller", "SetBreathInvincible");
    damageGuard = bindGuard(reason, "m_InvincibleCallers", "SetDamageInvincible");
}

static bool hasGuard(Object *player, PlayerGuard guard, bool *present) {
    if (!guard.set || !guard.contains) return false;
    Object *reasons = engine.field_get_value_object(guard.callers, player);
    return reasons && unpack(call(guard.contains, reasons, (void *[]){&guardReason}),
                             gameAPI.boolean, present, sizeof(*present));
}

static void readGuards(Object *player, DaveFrame *f) {
    DaveFlags ours = actor == f->actor ? active & PROTECTION : 0;
    bool present;
    if (!hasGuard(player, oxygenGuard, &present) || present != ((ours & DAVE_OXYGEN) != 0))
        f->blockedProtection |= DAVE_OXYGEN;
    if (!hasGuard(player, damageGuard, &present) || present != ((ours & DAVE_DAMAGE) != 0))
        f->blockedProtection |= DAVE_DAMAGE;
}

static bool protectDive(uint64_t diver, DaveFlags bit, bool enable) {
    Object *player;
    if (!recordedInstance((uint32_t)(diver >> 32), dive.player, &player)) return false;
    if (!player) return !enable;
    Object *breath = call(dive.breath, player, NULL);
    if (!breath || identity(breath) != (uint32_t)diver) return !enable;
    PlayerGuard guard = bit == DAVE_OXYGEN ? oxygenGuard : damageGuard;
    bool present;
    if (!hasGuard(player, guard, &present)) return false;
    if (present == enable) return !enable;
    if (!invoke(guard.set, player, (void *[]){&guardReason, &enable}) ||
        !hasGuard(player, guard, &present) || present != enable) return false;
    // Another reason can legitimately keep protection on after removal.
    if (!enable) return true;
    return bit == DAVE_OXYGEN ? flag(breath, dive.depleting, false) : flag(breath, dive.immune, true);
}
