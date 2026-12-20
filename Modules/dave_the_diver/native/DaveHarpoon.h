// Normal fights and the electric variant have different state-machine fields.
// The command challenge has a separate completion callback.
typedef struct {
    Class *type;
    Field *score, *threshold, *ended;
    const Method *check;
} Fight;
static struct {
    Class *handler, *projectile, *fish, *command, *poison, *shake;
    const Method *state, *hooked, *forceLose, *target, *finish, *reason;
    Field *callback, *weapon, *line;
    Fight regular, electric;
    int32_t fighting, recalling, guard;
    bool states, protection, ready;
} harpoon;

static void bindFight(Fight *fight, Class *type) {
    fight->type = type;
    fight->score = typedField(type, "m_ClickScore", gameAPI.single);
    fight->threshold = typedField(type, "m_SafeThreshold", gameAPI.single);
    fight->ended = typedField(type, "m_IsEndFight", gameAPI.boolean);
    fight->check = method(type, "CheckWinAndLose", false, gameAPI.empty, NULL);
}

static bool supportsScore(Fight fight) {
    return engine.field_set_value && fight.score && fight.threshold && fight.ended && fight.check;
}

static void bindHarpoon(const Image *game, const Image *core) {
    Class *handler = engine.class_from_name(game, "", "HarpoonWeaponHandler");
    Class *projectile = engine.class_from_name(game, "", "HarpoonProjectile");
    Class *inventory = engine.class_from_name(game, "", "InstanceItemInventory");
    Class *target = engine.class_from_name(game, "", "CatchableObject");
    Class *reason = engine.class_from_name(game, "", "InvincibleCallerType");
    harpoon.fish = engine.class_from_name(game, "DR.AI", "FishAISystem");
    harpoon.handler = handler;
    harpoon.projectile = projectile;
    harpoon.weapon = typedField(inventory, "harpoonHandler", handler);
    harpoon.line = typedField(handler, "harpoonProjectile", projectile);
    // HarpoonActionState is nested. Use the actual enum of the getter.
    harpoon.state = signature(handler, "get_GetActionState", false, NULL, 0, NULL);
    Class *state = harpoon.state ? engine.class_from_type(engine.method_get_return_type(harpoon.state)) : NULL;
    harpoon.states = dive.inventory && harpoon.weapon && enumValue(state, "Fight", &harpoon.fighting) &&
                     enumValue(state, "Recall", &harpoon.recalling) && harpoon.fighting != harpoon.recalling;
    harpoon.reason = method(dive.player, "ContainInvincibleReason", false, gameAPI.boolean, reason);
    harpoon.protection = harpoon.states && harpoon.reason && enumValue(reason, "HarpoonFight", &harpoon.guard);
    harpoon.hooked = method(projectile, "get_GetHookedObject", false, target, NULL);
    harpoon.forceLose = method(handler, "get_IsHookedForceLoseFish", false, gameAPI.boolean, NULL);
    Class *action = engine.class_from_name(core, "System", "Action");
    Class *delegate = engine.class_from_name(core, "System", "Delegate");
    harpoon.callback = typedField(dive.player, "RangeActionClickCallback", action);
    harpoon.target = method(delegate, "get_Target", false, gameAPI.object, NULL);
    bindFight(&harpoon.regular, engine.class_from_name(game, "", "PlayerRangeAttackFightSMB"));
    bindFight(&harpoon.electric, engine.class_from_name(game, "", "PlayerRangeElectricFightSMB"));
    harpoon.poison = engine.class_from_name(game, "", "PlayerRangePoisonFightSMB");
    harpoon.shake = engine.class_from_name(game, "", "PlayerRangeShakeFightSMB");
    harpoon.command = engine.class_from_name(game, "", "PlayerRangeCommandFightSMB");
    harpoon.finish = method(harpoon.command, "OnFinishQTE", false, gameAPI.empty, gameAPI.boolean);
    harpoon.ready = harpoon.protection && harpoon.fish && harpoon.line && harpoon.hooked &&
                    harpoon.forceLose && harpoon.callback && harpoon.target && supportsScore(harpoon.regular);
}

static Object *equippedHarpoon(Object *player) {
    if (!player || !harpoon.states) return NULL;
    Object *inventory = call(dive.inventory, player, NULL);
    Object *weapon = inventory ? engine.field_get_value_object(harpoon.weapon, inventory) : NULL;
    return weapon && engine.class_is_assignable_from(harpoon.handler, engine.object_get_class(weapon)) ? weapon : NULL;
}

static bool inHarpoonFight(Object *player) {
    if (!harpoon.protection) return false;
    bool protectedByFight;
    if (!unpack(call(harpoon.reason, player, (void *[]){&harpoon.guard}), gameAPI.boolean,
                &protectedByFight, sizeof(protectedByFight)) || !protectedByFight) return false;
    Object *weapon = equippedHarpoon(player);
    int32_t state;
    return weapon && readValue(harpoon.state, weapon, &state, sizeof(state)) &&
           (state == harpoon.fighting || state == harpoon.recalling);
}

static bool finishHarpoon(Object *player) {
    Object *weapon = equippedHarpoon(player);
    int32_t state;
    if (!weapon || !readValue(harpoon.state, weapon, &state, sizeof(state)) || state != harpoon.fighting) return true;
    Object *line = engine.field_get_value_object(harpoon.line, weapon);
    if (!line || !engine.class_is_assignable_from(harpoon.projectile, engine.object_get_class(line))) return true;
    Object *fish = call(harpoon.hooked, line, NULL);
    if (!fish || !engine.class_is_assignable_from(harpoon.fish, engine.object_get_class(fish)) ||
        !flag(weapon, harpoon.forceLose, false)) return true;

    // The callback exists only between entering a harpoon fight and leaving it.
    // Other QTE systems and scripted losses are deliberately left alone.
    Object *callback = engine.field_get_value_object(harpoon.callback, player);
    Object *target = callback ? call(harpoon.target, callback, NULL) : NULL;
    if (!target) return true;
    Class *type = engine.object_get_class(target);
    bool command = type == harpoon.command;
    Fight fight = type == harpoon.electric.type ? harpoon.electric : harpoon.regular;
    if (!command && type != harpoon.poison && type != harpoon.shake && type != fight.type) return true;
    if (!fight.ended || (command ? !harpoon.finish : !supportsScore(fight)) ||
        !engine.class_is_assignable_from(fight.type, type) || member(target, "m_MonoBehaviour", NULL) != player)
        return true;
    bool ended;
    if (!unpack(engine.field_get_value_object(fight.ended, target), gameAPI.boolean, &ended, sizeof(ended)) || ended)
        return true;
    if (command) {
        bool success = true;
        if (!setValue(harpoon.finish, target, &success)) return false;
    } else {
        float score, threshold;
        if (!unpack(engine.field_get_value_object(fight.threshold, target), gameAPI.single, &threshold, sizeof(threshold)) ||
            !isfinite(threshold) || threshold <= 0 ||
            !unpack(engine.field_get_value_object(fight.score, target), gameAPI.single, &score, sizeof(score)) ||
            !isfinite(score)) return true;
        if (score < threshold) {
            engine.field_set_value(target, fight.score, &threshold);
            if (!unpack(engine.field_get_value_object(fight.score, target), gameAPI.single, &score, sizeof(score)) ||
                score != threshold) return false;
        }
        if (!invoke(fight.check, target, NULL)) return false;
    }
    return unpack(engine.field_get_value_object(fight.ended, target), gameAPI.boolean, &ended, sizeof(ended)) &&
           ended && !engine.field_get_value_object(harpoon.callback, player) &&
           readValue(harpoon.state, weapon, &state, sizeof(state)) && state == harpoon.recalling;
}
