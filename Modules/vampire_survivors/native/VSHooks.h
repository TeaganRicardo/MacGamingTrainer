#ifndef MGT_VS_HOOKS_H
#define MGT_VS_HOOKS_H
#include "VSSpeed.h"
#include "VSState.h"
#include "VSManaged.h"
#include "MailboxPinnedEntry.h"

/* Hooks for GameAssembly.dylib 1.17.129 (Steam build 27500607, UUID
 * 28A8C66B-AC0A-3C80-A3CF-02D163A9A851) and UnityPlayer.dylib (UUID
 * 3A61919F-A994-3A1D-B4DC-B1628BDE658F).
 *
 * A hook is installed the first time an effect needs it, over exact stock
 * bytes, and runs the game's own code whenever its effect is off, the lease is
 * gone, or the player is in an online session. */

static bool vsEffectLeaseCurrent(void);
static int mgtRdvReadImageUuid(uintptr_t base, uint8_t out_uuid[16]);

static uintptr_t vsAssemblyBase;
static VSEffects vsEffects = {.points = {100, 100, 100, 100, 100}};

/* Asks the game about online play at most four times a second. */
static bool vsEffectsActive(void) {
    static uint64_t checkedAt;
    static bool offline;
    if (!pthread_main_np() || !vsEffectLeaseCurrent()) return false;
    const uint64_t now = mgt_mailbox_monotonic_ns();
    if (!checkedAt || now - checkedAt > UINT64_C(250000000)) {
        int32_t id = 0;
        offline = vsReadOnline(vsManager(&id)) == VS_ONLINE_NO;
        checkedAt = now;
    }
    return offline;
}

/* ---------- Game Speed (icall data-slot swap, zero code patch) ---------- */
static VSSpeed vsSpeedState = {.points = 100};
static _Atomic uintptr_t *vsSpeedGetSlot, *vsSpeedSetSlot;
static bool vsSpeedInstalled;

static float vsHookedSpeedGet(void) {
    return pthread_main_np() ? vsGameSpeedGet(&vsSpeedState) : vsSpeedState.get();
}

static void vsHookedSpeedSet(float stock) {
    if (pthread_main_np()) {
        bool neutral = (vsSpeedState.points == 100 && !vsSpeedState.owned && !vsSpeedState.resetPending);
        vsGameSpeedSetForLease(&vsSpeedState, stock, neutral || vsEffectsActive());
    } else {
        vsSpeedState.set(stock);
    }
}

static bool vsSameSpeedEngine(void *getter, void *setter) {
    static const uint8_t expected[16] = {
        0x3a,0x61,0x91,0x9f,0xa9,0x94,0x3a,0x1d,0xb4,0xdc,0xb1,0x62,0x8b,0xde,0x65,0x8f
    };
    Dl_info g, s;
    uint8_t uuid[16];
    return getter && setter && dladdr(getter, &g) && dladdr(setter, &s) &&
           g.dli_fbase == s.dli_fbase &&
           mgtRdvReadImageUuid((uintptr_t)g.dli_fbase, uuid) &&
           !memcmp(uuid, expected, sizeof(uuid));
}

static bool vsSpeedSlotsCurrent(void) {
    if (!vsSpeedGetSlot || !vsSpeedSetSlot) return false;
    uintptr_t g = atomic_load_explicit(vsSpeedGetSlot, memory_order_acquire);
    uintptr_t s = atomic_load_explicit(vsSpeedSetSlot, memory_order_acquire);
    return vsSpeedInstalled
        ? (g == (uintptr_t)vsHookedSpeedGet && s == (uintptr_t)vsHookedSpeedSet)
        : ((!g || g == (uintptr_t)vsSpeedState.get) && (!s || s == (uintptr_t)vsSpeedState.set));
}

static void vsBindSpeed(void *assembly, uintptr_t base) {
    void *(*resolve)(const char *) = dlsym(assembly, "il2cpp_resolve_icall");
    if (!base || !resolve ||
        !prefixMatches(base + 0x6e55434, "f44fbea9fd7b01a9fd430091d39301b0") ||
        !prefixMatches(base + 0x6e55444, "60a642f9800000b4fd7b41a9f44fc2a8") ||
        !prefixMatches(base + 0x6e55474, "e923bd6df44f01a9fd7b02a9fd830091") ||
        !prefixMatches(base + 0x6e55484, "d39301b060aa42f9a00000b4fd7b42a9")) {
        return;
    }
    void *getter = resolve("UnityEngine.Time::get_timeScale()");
    void *setter = resolve("UnityEngine.Time::set_timeScale(System.Single)");
    if (!vsSameSpeedEngine(getter, setter)) return;
    MGTPatchPages pages;
    uintptr_t slot = base + 0xa0ce548;
    if (!mgtPatchPages(slot, 2 * sizeof(uintptr_t), &pages) ||
        pages.protection != (VM_PROT_READ | VM_PROT_WRITE)) return;
    vsSpeedState.get = (float (*)(void))getter;
    vsSpeedState.set = (void (*)(float))setter;
    vsSpeedGetSlot = (_Atomic uintptr_t *)slot;
    vsSpeedSetSlot = vsSpeedGetSlot + 1;
}

static bool vsInstallSpeedHooks(void) {
    if (!vsSpeedSlotsCurrent()) return false;
    if (vsSpeedInstalled) return true;
    uintptr_t g = atomic_load_explicit(vsSpeedGetSlot, memory_order_acquire);
    uintptr_t s = atomic_load_explicit(vsSpeedSetSlot, memory_order_acquire);
    if (mgtPatchDataSlot((uintptr_t)vsSpeedGetSlot, g, (uintptr_t)vsHookedSpeedGet)) return false;
    if (mgtPatchDataSlot((uintptr_t)vsSpeedSetSlot, s, (uintptr_t)vsHookedSpeedSet)) {
        (void)mgtPatchDataSlot((uintptr_t)vsSpeedGetSlot, (uintptr_t)vsHookedSpeedGet, (uintptr_t)vsSpeedState.get);
        return false;
    }
    vsSpeedInstalled = true;
    return true;
}

static VSSpeedOutcome vsExecuteSpeed(int32_t points, int32_t *actual, bool *hasActual) {
    *hasActual = false;
    if (!vsSpeedState.get || !vsSpeedState.set || !vsSpeedSlotsCurrent()) return VS_SPEED_NOT_STARTED;
    if (points != 100) {
        float stock = vsGameSpeedGet(&vsSpeedState);
        if (!vsValidSpeedStock(stock) || stock == 0.0f || !vsInstallSpeedHooks()) return VS_SPEED_NOT_STARTED;
    }
    return vsChangeSpeed(&vsSpeedState, points, actual, hasActual);
}

static bool vsClearSpeed(void) {
    if (vsSpeedState.get && vsSpeedState.set &&
        (vsSpeedState.points != 100 || vsSpeedState.owned || vsSpeedState.resetPending)) {
        return vsNeutralSpeed(&vsSpeedState);
    }
    return true;
}

static void vsFormatSpeed(bool *available, char value[24]) {
    int32_t points = 100;
    *available = vsSpeedSlotsCurrent() && vsValidSpeedStock(vsSpeedState.get());
    memcpy(value, "null", 5);
    if (*available && vsActualSpeed(&vsSpeedState, &points)) {
        snprintf(value, 24, "%d.%02d", points / 100, points % 100);
    }
}

/* ---------- Pinned arm64 entries ---------- */

typedef struct {
    uintptr_t address;
    const uint32_t *stock;
    void (*wrapper)(void);
    uintptr_t *resume;
    bool installed;
} VSHook;

#define VS_RESUME(name) \
    "adrp x16,_vs_resume_" #name "@PAGE\n" \
    "ldr x16,[x16,_vs_resume_" #name "@PAGEOFF]\n" \
    "br x16\n"

/* Runs the replaced entry words, then the rest of the game's function. */
#define VS_STOCK(name, result, params, w0, w1, w2, w3, code) \
    __attribute__((used)) static uintptr_t vs_resume_##name; \
    static const uint32_t vs_words_##name[4] = {w0, w1, w2, w3}; \
    __attribute__((used, naked, noinline)) static result vs_stock_##name params { __asm__ volatile(code); }

#define VS_ENTRY(name, result, params, w0, w1, w2, w3) \
    VS_STOCK(name, result, params, w0, w1, w2, w3, \
        ".long " #w0 "\n.long " #w1 "\n.long " #w2 "\n.long " #w3 "\n" VS_RESUME(name))

/* CharacterController.GetDamaged(float): whether the hit landed. */
VS_ENTRY(get_damaged, bool, (Object *self, float damage, const Method *method),
         0xd10183ff, 0x6d0223e9, 0xa90357f6, 0xa9044ff4)
static bool vs_hook_get_damaged(Object *self, float damage, const Method *method) {
    if (vsEffectsActive() && vsEffects.toggles[VS_INVINCIBILITY]) return false;
    return vs_stock_get_damaged(self, damage, method);
}

/* CharacterController.TakeDamage(float) */
VS_ENTRY(take_damage, void, (Object *self, float damage, const Method *method),
         0xd10143ff, 0x6d0123e9, 0xa90257f6, 0xa9034ff4)
static void vs_hook_take_damage(Object *self, float damage, const Method *method) {
    if (vsEffectsActive() && (vsEffects.toggles[VS_KEEP_HEALTH] || vsEffects.toggles[VS_INVINCIBILITY])) return;
    vs_stock_take_damage(self, damage, method);
}

/* CharacterController.AddXp(float, XPMultiplierMode) */
VS_ENTRY(add_xp, void, (Object *self, float amount, int32_t mode, const Method *method),
         0x6dbc23e9, 0xa90157f6, 0xa9024ff4, 0xa9037bfd)
static void vs_hook_add_xp(Object *self, float amount, int32_t mode, const Method *method) {
    if (vsEffectsActive()) amount = vsScaleGain(amount, vsEffects.points[VS_XP]);
    vs_stock_add_xp(self, amount, mode, method);
}

/* EnemyController.DealDamage(float, WeaponType). Its first four words are two
 * early returns, so the stock copy carries its own return. */
VS_STOCK(deal_damage, void, (Object *self, float damage, int32_t weapon, const Method *method),
         0x39468008, 0x37000168, 0x394b6008, 0x37000128,
         ".long 0x39468008\ntbnz w8,#0,1f\n.long 0x394b6008\ntbnz w8,#0,1f\n"
         VS_RESUME(deal_damage) "1:\nret\n")
static void vs_hook_deal_damage(Object *self, float damage, int32_t weapon, const Method *method) {
    float health = 0.0f;
    if (vsEffectsActive() && vsGet(self, vsField.enemyHealth, &health))
        damage = vsEnemyDamage(&vsEffects, damage, health);
    vs_stock_deal_damage(self, damage, weapon, method);
}

/* static GameManager.get_EnemySpeed(). The fourth word is an adrp, so the stock
 * copy loads the page it names from a value set at installation. */
__attribute__((used)) static uintptr_t vs_enemy_speed_page;
VS_STOCK(enemy_speed, float, (const Method *method),
         0xa9be4ff4, 0xa9017bfd, 0x910043fd, 0x900161f4,
         ".long 0xa9be4ff4\n.long 0xa9017bfd\n.long 0x910043fd\n"
         "adrp x20,_vs_enemy_speed_page@PAGE\n"
         "ldr x20,[x20,_vs_enemy_speed_page@PAGEOFF]\n" VS_RESUME(enemy_speed))
static float vs_hook_enemy_speed(const Method *method) {
    const float speed = vs_stock_enemy_speed(method);
    return vsEffectsActive() ? vsEnemySpeed(&vsEffects, speed) : speed;
}

/* Weapon.PIntervalCore(): milliseconds. */
VS_ENTRY(weapon_interval, float, (Object *self, const Method *method),
         0x6dbd23e9, 0xa9014ff4, 0xa9027bfd, 0x910083fd)
static float vs_hook_weapon_interval(Object *self, const Method *method) {
    const float interval = vs_stock_weapon_interval(self, method);
    return vsEffectsActive() ? vsWeaponInterval(&vsEffects, interval) : interval;
}

/* PlayerOptions.AddCoins(float, CharacterController, bool): coins added. */
VS_ENTRY(add_coins, float, (Object *self, float amount, Object *player, bool flag, const Method *method),
         0x6dbb23e9, 0xa9015ff8, 0xa90257f6, 0xa9034ff4)
static float vs_hook_add_coins(Object *self, float amount, Object *player, bool flag, const Method *method) {
    if (vsEffectsActive()) amount = vsScaleGain(amount, vsEffects.points[VS_COINS]);
    return vs_stock_add_coins(self, amount, player, flag, method);
}

static bool vsKeepsCoins(void) { return vsEffectsActive() && vsEffects.toggles[VS_INFINITE_GOLD]; }

/* PlayerOptions.RemoveCoins, its three forms. */
VS_ENTRY(remove_coins_config, void, (Object *self, int32_t amount, bool lifetime, Object *config, const Method *method),
         0xa9bc5ff8, 0xa90157f6, 0xa9024ff4, 0xa9037bfd)
static void vs_hook_remove_coins_config(Object *self, int32_t amount, bool lifetime, Object *config,
                                        const Method *method) {
    if (!vsKeepsCoins()) vs_stock_remove_coins_config(self, amount, lifetime, config, method);
}
VS_ENTRY(remove_coins_int, void, (Object *self, int32_t amount, bool lifetime, const Method *method),
         0xa9bd57f6, 0xa9014ff4, 0xa9027bfd, 0x910083fd)
static void vs_hook_remove_coins_int(Object *self, int32_t amount, bool lifetime, const Method *method) {
    if (!vsKeepsCoins()) vs_stock_remove_coins_int(self, amount, lifetime, method);
}
VS_ENTRY(remove_coins_float, void, (Object *self, float amount, bool lifetime, const Method *method),
         0x6dbc23e9, 0xa90157f6, 0xa9024ff4, 0xa9037bfd)
static void vs_hook_remove_coins_float(Object *self, float amount, bool lifetime, const Method *method) {
    if (!vsKeepsCoins()) vs_stock_remove_coins_float(self, amount, lifetime, method);
}

/* PlayerOptions.RemoveCoinsFlat(float, bool): coins taken. A purchase is told it
 * was paid; a drain is told nothing was left to take. */
VS_ENTRY(remove_coins_flat, float, (Object *self, float amount, bool spending, const Method *method),
         0x6dbc23e9, 0xa90157f6, 0xa9024ff4, 0xa9037bfd)
static float vs_hook_remove_coins_flat(Object *self, float amount, bool spending, const Method *method) {
    if (vsKeepsCoins()) return spending ? amount : 0.0f;
    return vs_stock_remove_coins_flat(self, amount, spending, method);
}

/* Stage.RollTreasureLevel(Treasure): 0 to 3, also stored on the treasure. */
VS_ENTRY(roll_treasure, int32_t, (Object *self, Object *treasure, const Method *method),
         0x6dbb2beb, 0x6d0123e9, 0xa90257f6, 0xa9034ff4)
static int32_t vs_hook_roll_treasure(Object *self, Object *treasure, const Method *method) {
    int32_t level = vs_stock_roll_treasure(self, treasure, method), best = 3;
    if (!vsEffectsActive() || !vsEffects.toggles[VS_BEST_TREASURE]) return level;
    return vsSet(treasure, vsField.treasureLevel, &best) ? best : level;
}

/* GameManager.CanPlayQuickTreasureAnim(List) */
VS_ENTRY(quick_treasure, bool, (Object *self, Object *prizes, const Method *method),
         0xa9be4ff4, 0xa9017bfd, 0x910043fd, 0xaa0003f4)
static bool vs_hook_quick_treasure(Object *self, Object *prizes, const Method *method) {
    if (vsEffectsActive() && vsEffects.toggles[VS_QUICK_TREASURE]) return true;
    return vs_stock_quick_treasure(self, prizes, method);
}

/* GameManager.OnTickerCallback(): one stage second, with its minute events. */
VS_ENTRY(stage_tick, void, (Object *self, const Method *method),
         0xd10183ff, 0x6d0323e9, 0xa9044ff4, 0xa9057bfd)
static void vs_hook_stage_tick(Object *self, const Method *method) {
    for (int ticks = vsEffectsActive() ? vsStageTicks(&vsEffects) : 1; ticks > 0; --ticks)
        vs_stock_stage_tick(self, method);
}

/* WhiteHandManager.OnUpdate() */
VS_ENTRY(white_hand, void, (Object *self, const Method *method),
         0xd10143ff, 0xa9034ff4, 0xa9047bfd, 0x910103fd)
static void vs_hook_white_hand(Object *self, const Method *method) {
    if (vsEffectsActive() && vsEffects.toggles[VS_PREVENT_WHITE_HAND]) return;
    vs_stock_white_hand(self, method);
}

/* The game spends every reroll, skip, banish and revival through the operators
 * below, on the counter object that a player's stats hold. */
static bool vsKeepsCounter(Object *counter) {
    const struct { VSToggle toggle; Field *field; } counters[] = {
        {VS_KEEP_REROLLS, vsField.statRerolls}, {VS_KEEP_SKIPS, vsField.statSkips},
        {VS_KEEP_BANISHES, vsField.statBanishes}, {VS_KEEP_REVIVALS, vsField.statRevivals},
    };
    int32_t id = 0;
    VSList players;
    if (!counter || !vsEffectsActive() ||
        !vsOpenList(vsManager(&id), vsField.gmCharacters, vsClass.character, sizeof(Object *), &players)) return false;
    for (int32_t i = 0; i < players.count; ++i) {
        Object *stats = vsGetObject(vsListObject(&players, i), vsField.characterStats, vsClass.playerStats);
        for (size_t j = 0; stats && j < sizeof(counters) / sizeof(*counters); ++j) {
            Object *held = NULL;
            if (vsEffects.toggles[counters[j].toggle] && vsGet(stats, counters[j].field, &held) && held == counter)
                return true;
        }
    }
    return false;
}

/* EggFloat and EggDouble operator --. Both open with a null check that leaves
 * the replaced words, so the stock copy keeps that branch. */
VS_STOCK(float_decrement, Object *, (Object *value, const Method *method),
         0xb4000200, 0xbd401000, 0x1e3e1001, 0x1e212800,
         "cbz x0,1f\n.long 0xbd401000\n.long 0x1e3e1001\n.long 0x1e212800\n" VS_RESUME(float_decrement)
         "1:\nadrp x16,_vs_resume_float_decrement@PAGE\n"
         "ldr x16,[x16,_vs_resume_float_decrement@PAGEOFF]\nadd x16,x16,#0x30\nbr x16\n")
static Object *vs_hook_float_decrement(Object *value, const Method *method) {
    return vsKeepsCounter(value) ? value : vs_stock_float_decrement(value, method);
}
VS_STOCK(double_decrement, Object *, (Object *value, const Method *method),
         0xb40002c0, 0xfd400800, 0x1e7e1001, 0x1e612800,
         "cbz x0,1f\n.long 0xfd400800\n.long 0x1e7e1001\n.long 0x1e612800\n" VS_RESUME(double_decrement)
         "1:\nadrp x16,_vs_resume_double_decrement@PAGE\n"
         "ldr x16,[x16,_vs_resume_double_decrement@PAGEOFF]\nadd x16,x16,#0x48\nbr x16\n")
static Object *vs_hook_double_decrement(Object *value, const Method *method) {
    return vsKeepsCounter(value) ? value : vs_stock_double_decrement(value, method);
}
/* EggDouble operator -(EggDouble, double) */
VS_ENTRY(double_subtract, Object *, (Object *value, double amount, const Method *method),
         0xd10103ff, 0x6d0123e9, 0xa9024ff4, 0xa9037bfd)
static Object *vs_hook_double_subtract(Object *value, double amount, const Method *method) {
    return vsKeepsCounter(value) ? value : vs_stock_double_subtract(value, amount, method);
}

/* X(name, address in GameAssembly) */
#define VS_HOOKS(X) \
    X(get_damaged, 0x82cf028) X(take_damage, 0x82cf55c) X(add_xp, 0x82ca7a0) \
    X(deal_damage, 0x738c8a0) X(enemy_speed, 0x749947c) X(weapon_interval, 0x829bc40) \
    X(add_coins, 0x7c388c8) X(remove_coins_config, 0x7c38d60) X(remove_coins_int, 0x7c38f84) \
    X(remove_coins_float, 0x7c3925c) X(remove_coins_flat, 0x7c18150) X(roll_treasure, 0x7c4f448) \
    X(quick_treasure, 0x74bf1fc) X(stage_tick, 0x749d1f4) X(white_hand, 0x7516954) \
    X(float_decrement, 0x79d10c8) X(double_decrement, 0x79d09b8) X(double_subtract, 0x79d08e8)

enum {
#define X(name, address) VS_HOOK_##name,
    VS_HOOKS(X)
#undef X
    VS_HOOK_COUNT
};

static VSHook vsHooks[VS_HOOK_COUNT] = {
#define X(name, address) \
    [VS_HOOK_##name] = {address, vs_words_##name, (void (*)(void))vs_hook_##name, &vs_resume_##name, false},
    VS_HOOKS(X)
#undef X
};

#define VS_BIT(name) (UINT32_C(1) << VS_HOOK_##name)
static const uint32_t kVSToggleHooks[VS_TOGGLE_COUNT] = {
    [VS_INVINCIBILITY] = VS_BIT(get_damaged) | VS_BIT(take_damage),
    [VS_KEEP_HEALTH] = VS_BIT(take_damage),
    [VS_INFINITE_GOLD] = VS_BIT(remove_coins_config) | VS_BIT(remove_coins_int) |
                         VS_BIT(remove_coins_float) | VS_BIT(remove_coins_flat),
    [VS_NO_WEAPON_COOLDOWN] = VS_BIT(weapon_interval),
    [VS_ONE_HIT_KILL] = VS_BIT(deal_damage),
    [VS_FREEZE_ENEMIES] = VS_BIT(enemy_speed),
    [VS_KEEP_REVIVALS] = VS_BIT(double_decrement) | VS_BIT(double_subtract),
    [VS_FREEZE_STAGE_TIMER] = VS_BIT(stage_tick),
    [VS_BEST_TREASURE] = VS_BIT(roll_treasure),
    [VS_QUICK_TREASURE] = VS_BIT(quick_treasure),
    [VS_KEEP_REROLLS] = VS_BIT(float_decrement),
    [VS_KEEP_SKIPS] = VS_BIT(float_decrement),
    [VS_KEEP_BANISHES] = VS_BIT(float_decrement),
    [VS_PREVENT_WHITE_HAND] = VS_BIT(white_hand),
};
static const uint32_t kVSMultiplierHooks[VS_MULTIPLIER_COUNT] = {
    [VS_DAMAGE] = VS_BIT(deal_damage), [VS_XP] = VS_BIT(add_xp), [VS_COINS] = VS_BIT(add_coins),
    [VS_ENEMY_SPEED] = VS_BIT(enemy_speed), [VS_STAGE_TIMER] = VS_BIT(stage_tick),
};
#undef VS_BIT

static bool vsInstallHooks(uint32_t needed) {
    for (int i = 0; i < VS_HOOK_COUNT; ++i) {
        VSHook *hook = &vsHooks[i];
        if (!(needed & (UINT32_C(1) << i)) || hook->installed) continue;
        const uint64_t now = mgt_mailbox_monotonic_ns();
        uint8_t stock[16];
        memcpy(stock, hook->stock, sizeof(stock));
        if (!vsAssemblyBase || !now) return false;
        if (i == VS_HOOK_enemy_speed) vs_enemy_speed_page = vsAssemblyBase + 0xa0d5000;
        if (mgtInstallPinnedArm64Entry(vsAssemblyBase + hook->address, stock, (uintptr_t)hook->wrapper,
                                       hook->resume, now + UINT64_C(1000000000))) return false;
        hook->installed = true;
    }
    return true;
}

static bool vsClearAllEffects(void) {
    vsResetEffects(&vsEffects);
    return vsClearSpeed();
}

#endif
