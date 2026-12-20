// The game's attack buffs compose by multiplying and removing a per-attack
// factor. Only player's direct attacks are eligible, never enemy or QTE damage.
enum { ATTACK_KINDS = 4 };
typedef struct { bool present; float value; } DamageEntry;
typedef struct {
    uint64_t actor;
    uint32_t profile, table;
    float rate;
    DamageEntry base[ATTACK_KINDS], set[ATTACK_KINDS];
} DamageChange;
static DamageChange damage;
static struct {
    Class *table;
    const Method *handler, *components, *contains, *get, *set, *remove;
    Field *values;
    int32_t keys[ATTACK_KINDS];
    bool ready;
} attacks;

static void bindDamage(const Image *game) {
    Class *handler = engine.class_from_name(game, "", "BuffHandler");
    Class *data = engine.class_from_name(game, "", "BuffDataContainer");
    Class *attack = engine.class_from_name(game, "", "AttackType");
    const char *keys[ATTACK_KINDS] = {"Player_Gun", "Player_Harpoon", "Player_Melee", "Player_SubHelper"};
    for (unsigned i = 0; i < ATTACK_KINDS; ++i) {
        if (!enumValue(attack, keys[i], &attacks.keys[i])) return;
        for (unsigned j = 0; j < i; ++j) if (attacks.keys[i] == attacks.keys[j]) return;
    }
    attacks.handler = method(dive.player, "get_GetBuffHandler", false, handler, NULL);
    attacks.components = method(handler, "get_GetBuffComponents", false, data, NULL);
    attacks.values = data ? engine.class_get_field_from_name(data, "AddAttackDamageDict") : NULL;
    if (!attacks.values) return;
    Class *table = engine.class_from_type(engine.field_get_type(attacks.values));
    attacks.table = table;
    attacks.contains = method(table, "ContainsKey", false, gameAPI.boolean, attack);
    attacks.get = method(table, "get_Item", false, gameAPI.single, attack);
    attacks.set = signature(table, "set_Item", false, gameAPI.empty, 2, (Class *[]){attack, gameAPI.single});
    attacks.remove = method(table, "Remove", false, gameAPI.boolean, attack);
    attacks.ready = attacks.handler && attacks.components && attacks.contains && attacks.get &&
                    attacks.set && attacks.remove && gameAPI.hash;
}

static bool readAttack(Object *table, unsigned i, DamageEntry *out) {
    void *args[] = {&attacks.keys[i]};
    if (!unpack(call(attacks.contains, table, args), gameAPI.boolean, &out->present, sizeof(out->present)))
        return false;
    out->value = 1;
    return !out->present || (unpack(call(attacks.get, table, args), gameAPI.single, &out->value, sizeof(out->value)) &&
                             isfinite(out->value) && out->value > 0);
}

static bool sameAttack(DamageEntry a, DamageEntry b) {
    return a.present == b.present && a.value == b.value;
}

static bool writeAttack(Object *table, unsigned i, DamageEntry value) {
    void *args[] = {&attacks.keys[i], &value.value};
    if (!invoke(value.present ? attacks.set : attacks.remove, table, args)) return false;
    DamageEntry observed;
    return readAttack(table, i, &observed) && sameAttack(observed, value);
}

static bool ownsDamage(DaveFrame f) {
    return f.buffs && damage.table == f.buffs && damage.actor == f.actor && damage.profile == f.profile;
}

static void readPower(Scene *s, DaveFrame *f) {
    if (!attacks.ready) return;
    Object *handler = call(attacks.handler, s->player, NULL);
    Object *data = handler ? call(attacks.components, handler, NULL) : NULL;
    Object *table = data ? engine.field_get_value_object(attacks.values, data) : NULL;
    if (!table || engine.object_get_class(table) != attacks.table ||
        !unpack(call(gameAPI.hash, NULL, (void *[]){table}), gameAPI.integer, &f->buffs, sizeof(f->buffs)) ||
        !f->buffs) return;
    float rate = ownsDamage(*f) ? damage.rate : 1;
    for (unsigned i = 0; i < ATTACK_KINDS; ++i) {
        DamageEntry current;
        if (!readAttack(table, i, &current)) return;
        if (!current.present) rate = 1;
    }
    s->owner[POWER] = table;
    daveRecord(f, POWER, rate);
}

static bool changePower(Scene *s, DaveFrame f, float rate) {
    Object *table = s->owner[POWER];
    if (!table || !f.buffs || !(rate >= 0.1f && rate <= 100)) return false;
    bool owned = ownsDamage(f);
    if (!owned && rate == 1) return true;
    DamageChange next = {.actor = f.actor, .profile = f.profile, .table = f.buffs, .rate = rate};
    DamageEntry before[ATTACK_KINDS];
    for (unsigned i = 0; i < ATTACK_KINDS; ++i) {
        if (!readAttack(table, i, &before[i])) return false;
        DamageEntry base = before[i];
        if (owned && base.present) {
            // Preserve exact originals on unchanged entries. Other game buffs
            // join and leave by multiplication/division while the lock is on.
            if (sameAttack(base, damage.set[i])) base = damage.base[i];
            else {
                base.value /= damage.rate;
                if (fabsf(base.value - 1) <= 0.000001f) base = (DamageEntry){false, 1};
            }
        }
        next.base[i] = base;
        next.set[i] = rate == 1 ? base : (DamageEntry){true, base.value * rate};
        if (!(next.set[i].value > 0) || !isfinite(next.set[i].value)) return false;
    }
    for (unsigned i = 0; i < ATTACK_KINDS; ++i) {
        if (sameAttack(before[i], next.set[i]) || writeAttack(table, i, next.set[i])) continue;
        // A setter can fail after changing its entry. Restore only our writes.
        for (unsigned j = 0; j <= i; ++j) {
            DamageEntry current;
            if (!sameAttack(before[j], next.set[j]) && readAttack(table, j, &current) &&
                sameAttack(current, next.set[j])) (void)writeAttack(table, j, before[j]);
        }
        return false;
    }
    damage = rate == 1 ? (DamageChange){0} : next;
    return true;
}
