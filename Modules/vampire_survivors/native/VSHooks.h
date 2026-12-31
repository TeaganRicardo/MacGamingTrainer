#ifndef MGT_VS_HOOKS_H
#define MGT_VS_HOOKS_H
#include "VSSpeed.h"
#include "VSState.h"
#include "VSManaged.h"
#include "MailboxPinnedEntry.h"

/* Verified GameAssembly.dylib (arm64) hooks for Vampire Survivors 1.17.129
 * (Steam build 27500607, UUID 28A8C66B-AC0A-3C80-A3CF-02D163A9A851) and
 * UnityPlayer.dylib (UUID 3A61919F-A994-3A1D-B4DC-B1628BDE658F).
 *
 * Every hook is installed lazily on demand via safe thread-suspended 16-byte
 * entry patching (or data-slot swap for UnityEngine.Time), verified against
 * exact stock bytes, and passes straight through whenever disabled or when
 * the authenticated producer lease is lost. */

static bool vsEffectLeaseCurrent(void);
static int mgtRdvReadImageUuid(uintptr_t base, uint8_t out_uuid[16]);

static uintptr_t vsAssemblyBase;
static VSEffectState vsEffects = {
    .multipliers = {100, 100, 100, 100, 100}
};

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
        vsGameSpeedSetForLease(&vsSpeedState, stock, neutral || vsEffectLeaseCurrent());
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

/* ---------- Verified ARM64 Pinned-Entry Trampolines ---------- */

#if defined(__arm64__) || defined(__aarch64__)

#define VS_DEFINE_TRAMPOLINE(name, ret, params, w0, w1, w2, w3) \
    __attribute__((used)) static uintptr_t vs_resume_##name; \
    static bool vs_installed_##name; \
    static const uint32_t vs_orig_words_##name[4] = { w0, w1, w2, w3 }; \
    __attribute__((used, naked, noinline)) static ret vs_orig_##name params { \
        __asm__ volatile( \
            ".long " #w0 "\n.long " #w1 "\n.long " #w2 "\n.long " #w3 "\n" \
            "adrp x16,_vs_resume_" #name "@PAGE\n" \
            "ldr x16,[x16,_vs_resume_" #name "@PAGEOFF]\n" \
            "br x16\n" \
        ); \
    }

static bool vsEnsureHook(uintptr_t rva, const uint32_t origWords[4], uintptr_t wrapper,
                         uintptr_t *resume, bool *installed) {
    if (!vsAssemblyBase) return false;
    if (*installed) return true;
    uint8_t orig[16];
    memcpy(orig, origWords, 16);
    uint64_t now = mgt_mailbox_monotonic_ns();
    if (!now) return false;
    if (mgtInstallPinnedArm64Entry(vsAssemblyBase + rva, orig, wrapper, resume,
                                   now + UINT64_C(1000000000)) != 0) {
        return false;
    }
    *installed = true;
    return true;
}

/* 1. CharacterController::GetDamaged(float) @ 0x82cf028 */
VS_DEFINE_TRAMPOLINE(char_get_damaged, void, (Object *self, float dmg, const Method *m),
    0xd10183ff, 0x6d0223e9, 0xa90357f6, 0xa9044ff4)
__attribute__((used, noinline)) static void vs_hook_char_get_damaged(Object *self, float dmg, const Method *m) {
    if (pthread_main_np() && vsShouldBlockPlayerHit(&vsEffects, vsEffectLeaseCurrent())) return;
    vs_orig_char_get_damaged(self, dmg, m);
}

/* 2. CharacterController::TakeDamage(float) @ 0x82cf55c */
VS_DEFINE_TRAMPOLINE(char_take_damage, void, (Object *self, float dmg, const Method *m),
    0xd10143ff, 0x6d0123e9, 0xa90257f6, 0xa9034ff4)
__attribute__((used, noinline)) static void vs_hook_char_take_damage(Object *self, float dmg, const Method *m) {
    if (pthread_main_np() && vsShouldBlockHealthLoss(&vsEffects, vsEffectLeaseCurrent())) return;
    vs_orig_char_take_damage(self, dmg, m);
}

/* 3. CharacterController::Revive(float, bool) @ 0x82c9928 */
VS_DEFINE_TRAMPOLINE(char_revive, void, (Object *self, float pct, uint8_t instant, const Method *m),
    0x6dbc23e9, 0xa90157f6, 0xa9024ff4, 0xa9037bfd)
__attribute__((used, noinline)) static void vs_hook_char_revive(Object *self, float pct, uint8_t instant, const Method *m) {
    bool keep = pthread_main_np() && vsEffects.toggles[VS_TOGGLE_KEEP_REVIVALS] && vsEffectLeaseCurrent();
    Object *stats = NULL;
    float before = 0.0f;
    bool had = keep && self && vsObjectField(self, vsApi.ccPlayerStats, vsApi.playerModifierStats, &stats) &&
               stats && vsReadEggFloat(stats, vsApi.statRevivals, &before, NULL);
    vs_orig_char_revive(self, pct, instant, m);
    if (had) {
        float after = 0.0f;
        if (vsReadEggFloat(stats, vsApi.statRevivals, &after, NULL)) {
            float restored = vsRestoreKeptCounter(before, after, true, true);
            if (restored != after) (void)vsWriteEggFloatVal(stats, vsApi.statRevivals, restored);
        }
    }
}

/* 4. CharacterController::AddXp(float, int) @ 0x82ca7a0 */
VS_DEFINE_TRAMPOLINE(char_add_xp, void, (Object *self, float value, int32_t mode, const Method *m),
    0x6dbc23e9, 0xa90157f6, 0xa9024ff4, 0xa9037bfd)
__attribute__((used, noinline)) static void vs_hook_char_add_xp(Object *self, float value, int32_t mode, const Method *m) {
    if (pthread_main_np()) {
        value = vsScalePositiveGain(value, vsEffects.multipliers[VS_MUL_XP], vsEffectLeaseCurrent());
    }
    vs_orig_char_add_xp(self, value, mode, m);
}

/* 5. EnemyController::GetDamaged(float, bool, float, int, bool) @ 0x738a210 */
VS_DEFINE_TRAMPOLINE(enemy_get_damaged, void,
    (Object *self, float value, uint8_t showVfx, float kb, int32_t dmgType, uint8_t hasKb, const Method *m),
    0x6db933ed, 0x6d012beb, 0x6d0223e9, 0xa9035ff8)
__attribute__((used, noinline)) static void vs_hook_enemy_get_damaged(
    Object *self, float value, uint8_t showVfx, float kb, int32_t dmgType, uint8_t hasKb, const Method *m) {
    if (pthread_main_np() && self && vsEffectLeaseCurrent()) {
        float hp = 0.0f;
        Field *hpField = vsField(vsApi.enemyController, "_hp");
        Field *immuneField = vsField(vsApi.enemyController, "_isImmuneToModification");
        uint8_t immune = 0;
        if (hpField) vsManaged.field_get_value(self, hpField, &hp);
        if (immuneField) vsManaged.field_get_value(self, immuneField, &immune);
        value = vsComputeEnemyDamage(&vsEffects, true, value, hp, immune != 0);
    }
    vs_orig_enemy_get_damaged(self, value, showVfx, kb, dmgType, hasKb, m);
}

/* 6. EnemyController::SetVelocityFromRotation(float, float) @ 0x738ece0 */
VS_DEFINE_TRAMPOLINE(enemy_set_vel, void, (Object *self, float rot, float speed, const Method *m),
    0x6dbd23e9, 0xa9014ff4, 0xa9027bfd, 0x910083fd)
__attribute__((used, noinline)) static void vs_hook_enemy_set_vel(Object *self, float rot, float speed, const Method *m) {
    if (pthread_main_np()) {
        speed = vsComputeEnemySpeed(&vsEffects, vsEffectLeaseCurrent(), speed);
    }
    vs_orig_enemy_set_vel(self, rot, speed, m);
}

/* 7. Weapon::PIntervalCore() @ 0x829bc40 */
VS_DEFINE_TRAMPOLINE(weapon_interval, float, (Object *self, const Method *m),
    0x6dbd23e9, 0xa9014ff4, 0xa9027bfd, 0x910083fd)
__attribute__((used, noinline)) static float vs_hook_weapon_interval(Object *self, const Method *m) {
    float stock = vs_orig_weapon_interval(self, m);
    if (pthread_main_np()) {
        return vsComputeWeaponInterval(&vsEffects, vsEffectLeaseCurrent(), stock);
    }
    return stock;
}

/* 8. PlayerOptions::AddCoins(float, CharacterController*, bool) @ 0x7c388c8 */
VS_DEFINE_TRAMPOLINE(po_add_coins, void, (Object *self, float value, Object *player, uint8_t ignoreHalt, const Method *m),
    0x6dbb23e9, 0xa9015ff8, 0xa90257f6, 0xa9034ff4)
__attribute__((used, noinline)) static void vs_hook_po_add_coins(Object *self, float value, Object *player, uint8_t ignoreHalt, const Method *m) {
    if (pthread_main_np()) {
        value = vsScalePositiveGain(value, vsEffects.multipliers[VS_MUL_COIN], vsEffectLeaseCurrent());
    }
    vs_orig_po_add_coins(self, value, player, ignoreHalt, m);
}

/* 9-12. PlayerOptions::RemoveCoins* (3 overloads) + RemoveCoinsFlat */
VS_DEFINE_TRAMPOLINE(po_remove_coins3, void, (Object *self, int32_t value, uint8_t remLife, Object *cfg, const Method *m),
    0xa9bc5ff8, 0xa90157f6, 0xa9024ff4, 0xa9037bfd)
__attribute__((used, noinline)) static void vs_hook_po_remove_coins3(Object *self, int32_t value, uint8_t remLife, Object *cfg, const Method *m) {
    if (pthread_main_np() && vsShouldBlockCoinSpend(&vsEffects, vsEffectLeaseCurrent())) return;
    vs_orig_po_remove_coins3(self, value, remLife, cfg, m);
}

VS_DEFINE_TRAMPOLINE(po_remove_coins2a, void, (Object *self, int32_t value, uint8_t remLife, const Method *m),
    0xa9bd57f6, 0xa9014ff4, 0xa9027bfd, 0x910083fd)
__attribute__((used, noinline)) static void vs_hook_po_remove_coins2a(Object *self, int32_t value, uint8_t remLife, const Method *m) {
    if (pthread_main_np() && vsShouldBlockCoinSpend(&vsEffects, vsEffectLeaseCurrent())) return;
    vs_orig_po_remove_coins2a(self, value, remLife, m);
}

VS_DEFINE_TRAMPOLINE(po_remove_coins2b, void, (Object *self, float value, uint8_t remLife, const Method *m),
    0x6dbc23e9, 0xa90157f6, 0xa9024ff4, 0xa9037bfd)
__attribute__((used, noinline)) static void vs_hook_po_remove_coins2b(Object *self, float value, uint8_t remLife, const Method *m) {
    if (pthread_main_np() && vsShouldBlockCoinSpend(&vsEffects, vsEffectLeaseCurrent())) return;
    vs_orig_po_remove_coins2b(self, value, remLife, m);
}

VS_DEFINE_TRAMPOLINE(po_remove_coins_flat, void, (Object *self, float value, uint8_t isSpend, const Method *m),
    0x6dbc23e9, 0xa90157f6, 0xa9024ff4, 0xa9037bfd)
__attribute__((used, noinline)) static void vs_hook_po_remove_coins_flat(Object *self, float value, uint8_t isSpend, const Method *m) {
    if (pthread_main_np() && vsShouldBlockCoinSpend(&vsEffects, vsEffectLeaseCurrent())) return;
    vs_orig_po_remove_coins_flat(self, value, isSpend, m);
}

/* 13. Stage::RollTreasureLevel(Treasure*) @ 0x7c4f448 */
VS_DEFINE_TRAMPOLINE(stage_roll_treasure, int32_t, (Object *self, Object *treasure, const Method *m),
    0x6dbb2beb, 0x6d0123e9, 0xa90257f6, 0xa9034ff4)
__attribute__((used, noinline)) static int32_t vs_hook_stage_roll_treasure(Object *self, Object *treasure, const Method *m) {
    int32_t rolled = vs_orig_stage_roll_treasure(self, treasure, m);
    if (pthread_main_np()) {
        int32_t out = vsComputeTreasureLevel(&vsEffects, vsEffectLeaseCurrent(), rolled);
        if (out != rolled && treasure) {
            *(int32_t *)((uint8_t *)treasure + 0x18) = out;
        }
        return out;
    }
    return rolled;
}

/* 14. GameManager::CanPlayQuickTreasureAnim(Object*) @ 0x74bf1fc */
VS_DEFINE_TRAMPOLINE(gm_quick_treasure, uint8_t, (Object *self, Object *prizes, const Method *m),
    0xa9be4ff4, 0xa9017bfd, 0x910043fd, 0xaa0003f4)
__attribute__((used, noinline)) static uint8_t vs_hook_gm_quick_treasure(Object *self, Object *prizes, const Method *m) {
    if (pthread_main_np() && vsEffects.toggles[VS_TOGGLE_QUICK_TREASURE_ANIM] && vsEffectLeaseCurrent()) {
        return 1;
    }
    return vs_orig_gm_quick_treasure(self, prizes, m);
}

/* 15. GameManager::AddTickToTimer() @ 0x749ca28 */
VS_DEFINE_TRAMPOLINE(gm_add_tick, void, (Object *self, const Method *m),
    0xbd41bc00, 0xbd41c401, 0x1e212800, 0xbd01bc00)
__attribute__((used, noinline)) static void vs_hook_gm_add_tick(Object *self, const Method *m) {
    if (pthread_main_np() && self && vsEffectLeaseCurrent()) {
        if (vsEffects.toggles[VS_TOGGLE_FREEZE_STAGE_TIMER] ||
            vsEffects.multipliers[VS_MUL_STAGE_TIMER] != 100) {
            float cur = *(float *)((uint8_t *)self + 0x1bc);
            float step = *(float *)((uint8_t *)self + 0x1c4);
            float delta = vsComputeTimerTickDelta(&vsEffects, true, step);
            *(float *)((uint8_t *)self + 0x1bc) = cur + delta;
            return;
        }
    }
    vs_orig_gm_add_tick(self, m);
}

/* Helper to guard Reroll/Skip/Banish counter deduction without refilling 0. */
static bool vsSnapshotStatCounter(Field *statField, Object **outStats, float *outBefore) {
    VSLiveContext ctx;
    if (!vsObserveLiveContext(&ctx) || !ctx.inRun || !ctx.stats) return false;
    *outStats = ctx.stats;
    return vsReadEggFloat(ctx.stats, statField, outBefore, NULL);
}

static void vsRestoreStatCounter(Object *stats, Field *statField, float before) {
    float after = 0.0f;
    if (stats && vsReadEggFloat(stats, statField, &after, NULL)) {
        float next = vsRestoreKeptCounter(before, after, true, true);
        if (next != after) (void)vsWriteEggFloatVal(stats, statField, next);
    }
}

/* 16-18. Reroll spenders */
VS_DEFINE_TRAMPOLINE(gm_reroll, void, (Object *self, const Method *m),
    0xd10103ff, 0xa90157f6, 0xa9024ff4, 0xa9037bfd)
__attribute__((used, noinline)) static void vs_hook_gm_reroll(Object *self, const Method *m) {
    Object *stats = NULL; float before = 0.0f;
    bool guard = pthread_main_np() && vsEffects.toggles[VS_TOGGLE_KEEP_REROLLS] && vsEffectLeaseCurrent() &&
                 vsSnapshotStatCounter(vsApi.statReRolls, &stats, &before);
    vs_orig_gm_reroll(self, m);
    if (guard) vsRestoreStatCounter(stats, vsApi.statReRolls, before);
}

VS_DEFINE_TRAMPOLINE(arcana_reroll, void, (Object *self, const Method *m),
    0xd10443ff, 0x6d0a23e9, 0xa90b6ffc, 0xa90c67fa)
__attribute__((used, noinline)) static void vs_hook_arcana_reroll(Object *self, const Method *m) {
    Object *stats = NULL; float before = 0.0f;
    bool guard = pthread_main_np() && vsEffects.toggles[VS_TOGGLE_KEEP_REROLLS] && vsEffectLeaseCurrent() &&
                 vsSnapshotStatCounter(vsApi.statReRolls, &stats, &before);
    vs_orig_arcana_reroll(self, m);
    if (guard) vsRestoreStatCounter(stats, vsApi.statReRolls, before);
}

VS_DEFINE_TRAMPOLINE(survarot_reroll, void, (Object *self, const Method *m),
    0xd10383ff, 0x6d062beb, 0x6d0723e9, 0xa9086ffc)
__attribute__((used, noinline)) static void vs_hook_survarot_reroll(Object *self, const Method *m) {
    Object *stats = NULL; float before = 0.0f;
    bool guard = pthread_main_np() && vsEffects.toggles[VS_TOGGLE_KEEP_REROLLS] && vsEffectLeaseCurrent() &&
                 vsSnapshotStatCounter(vsApi.statReRolls, &stats, &before);
    vs_orig_survarot_reroll(self, m);
    if (guard) vsRestoreStatCounter(stats, vsApi.statReRolls, before);
}

/* 19-20. Skip spenders */
VS_DEFINE_TRAMPOLINE(levelup_skip, void, (Object *self, const Method *m),
    0xd10143ff, 0xa9015ff8, 0xa90257f6, 0xa9034ff4)
__attribute__((used, noinline)) static void vs_hook_levelup_skip(Object *self, const Method *m) {
    Object *stats = NULL; float before = 0.0f;
    bool guard = pthread_main_np() && vsEffects.toggles[VS_TOGGLE_KEEP_SKIPS] && vsEffectLeaseCurrent() &&
                 vsSnapshotStatCounter(vsApi.statSkips, &stats, &before);
    vs_orig_levelup_skip(self, m);
    if (guard) vsRestoreStatCounter(stats, vsApi.statSkips, before);
}

VS_DEFINE_TRAMPOLINE(survarot_skip, void, (Object *self, const Method *m),
    0xa9bd57f6, 0xa9014ff4, 0xa9027bfd, 0x910083fd)
__attribute__((used, noinline)) static void vs_hook_survarot_skip(Object *self, const Method *m) {
    Object *stats = NULL; float before = 0.0f;
    bool guard = pthread_main_np() && vsEffects.toggles[VS_TOGGLE_KEEP_SKIPS] && vsEffectLeaseCurrent() &&
                 vsSnapshotStatCounter(vsApi.statSkips, &stats, &before);
    vs_orig_survarot_skip(self, m);
    if (guard) vsRestoreStatCounter(stats, vsApi.statSkips, before);
}

/* 21. GameManager::OnLevelUpBanish() @ 0x74aea1c */
VS_DEFINE_TRAMPOLINE(gm_banish, void, (Object *self, const Method *m),
    0xa9be4ff4, 0xa9017bfd, 0x910043fd, 0xf9407008)
__attribute__((used, noinline)) static void vs_hook_gm_banish(Object *self, const Method *m) {
    Object *stats = NULL; float before = 0.0f;
    bool guard = pthread_main_np() && vsEffects.toggles[VS_TOGGLE_KEEP_BANISHES] && vsEffectLeaseCurrent() &&
                 vsSnapshotStatCounter(vsApi.statBanish, &stats, &before);
    vs_orig_gm_banish(self, m);
    if (guard) vsRestoreStatCounter(stats, vsApi.statBanish, before);
}

/* 22. WhiteHandManager::OnUpdate() @ 0x7516954 */
VS_DEFINE_TRAMPOLINE(white_hand_update, void, (Object *self, const Method *m),
    0xd10143ff, 0xa9034ff4, 0xa9047bfd, 0x910103fd)
__attribute__((used, noinline)) static void vs_hook_white_hand_update(Object *self, const Method *m) {
    if (pthread_main_np() && vsEffects.toggles[VS_TOGGLE_PREVENT_WHITE_HAND] && vsEffectLeaseCurrent()) return;
    vs_orig_white_hand_update(self, m);
}

/* 23. LevelUpFactory::IsAvailableAsLevelUpOption(WeaponType) @ 0x74d9244 */
VS_DEFINE_TRAMPOLINE(luf_available, uint8_t, (Object *self, int32_t weaponType, const Method *m),
    0xa9bd57f6, 0xa9014ff4, 0xa9027bfd, 0x910083fd)
__attribute__((used, noinline)) static uint8_t vs_hook_luf_available(Object *self, int32_t weaponType, const Method *m) {
    if (pthread_main_np() && vsEffectLeaseCurrent() &&
        (vsEffects.toggles[VS_TOGGLE_ALLOW_DUPLICATE_WEAPONS] ||
         vsEffects.toggles[VS_TOGGLE_ALLOW_DUPLICATE_PASSIVES])) {
        return 1;
    }
    return vs_orig_luf_available(self, weaponType, m);
}

/* 24. LevelUpFactory::GetLevelUpOptions() @ 0x74d4010 */
VS_DEFINE_TRAMPOLINE(luf_get_options, Object *, (Object *self, const Method *m),
    0x6dbd23e9, 0xa9014ff4, 0xa9027bfd, 0x910083fd)
__attribute__((used, noinline)) static Object *vs_hook_luf_get_options(Object *self, const Method *m) {
    Object *list = vs_orig_luf_get_options(self, m);
    if (pthread_main_np() && list && vsEffects.forcedLevelUpItem[0] && vsEffectLeaseCurrent()) {
        Field *enumField = vsManaged.class_get_field_from_name(vsApi.weaponTypeEnum, vsEffects.forcedLevelUpItem);
        if (enumField) {
            int32_t wt = 0;
            vsManaged.field_static_get_value(enumField, &wt);
            Class *listCls = vsManaged.object_get_class(list);
            Field *itemsF = vsField(listCls, "_items");
            Field *sizeF = vsField(listCls, "_size");
            if (itemsF && sizeF) {
                int32_t sz = 0;
                vsManaged.field_get_value(list, sizeF, &sz);
                Object *arr = NULL;
                vsManaged.field_get_value(list, itemsF, &arr);
                if (sz > 0 && arr && vsManaged.array_length(arr) > 0) {
                    int32_t *elems = (int32_t *)((uint8_t *)arr + 32);
                    elems[0] = wt;
                    vsEffects.forcedLevelUpItem[0] = 0;
                    vsEffects.forcedLevelUpOwner[0] = 0;
                }
            }
        }
    }
    return list;
}

static bool vsInstallForceLevelUpHook(void) {
    return vsEnsureHook(0x74d4010, vs_orig_words_luf_get_options, (uintptr_t)vs_hook_luf_get_options,
                        &vs_resume_luf_get_options, &vs_installed_luf_get_options);
}

static bool vsInstallHooksForToggle(VSToggleKind kind) {
    switch (kind) {
    case VS_TOGGLE_INVINCIBILITY:
        return vsEnsureHook(0x82cf028, vs_orig_words_char_get_damaged, (uintptr_t)vs_hook_char_get_damaged,
                            &vs_resume_char_get_damaged, &vs_installed_char_get_damaged);
    case VS_TOGGLE_KEEP_HEALTH:
        return vsEnsureHook(0x82cf55c, vs_orig_words_char_take_damage, (uintptr_t)vs_hook_char_take_damage,
                            &vs_resume_char_take_damage, &vs_installed_char_take_damage);
    case VS_TOGGLE_INFINITE_GOLD:
        return vsEnsureHook(0x7c38d60, vs_orig_words_po_remove_coins3, (uintptr_t)vs_hook_po_remove_coins3,
                            &vs_resume_po_remove_coins3, &vs_installed_po_remove_coins3) &&
               vsEnsureHook(0x7c38f84, vs_orig_words_po_remove_coins2a, (uintptr_t)vs_hook_po_remove_coins2a,
                            &vs_resume_po_remove_coins2a, &vs_installed_po_remove_coins2a) &&
               vsEnsureHook(0x7c3925c, vs_orig_words_po_remove_coins2b, (uintptr_t)vs_hook_po_remove_coins2b,
                            &vs_resume_po_remove_coins2b, &vs_installed_po_remove_coins2b) &&
               vsEnsureHook(0x7c18150, vs_orig_words_po_remove_coins_flat, (uintptr_t)vs_hook_po_remove_coins_flat,
                            &vs_resume_po_remove_coins_flat, &vs_installed_po_remove_coins_flat);
    case VS_TOGGLE_NO_WEAPON_COOLDOWN:
        return vsEnsureHook(0x829bc40, vs_orig_words_weapon_interval, (uintptr_t)vs_hook_weapon_interval,
                            &vs_resume_weapon_interval, &vs_installed_weapon_interval);
    case VS_TOGGLE_ONE_HIT_KILL:
        return vsEnsureHook(0x738a210, vs_orig_words_enemy_get_damaged, (uintptr_t)vs_hook_enemy_get_damaged,
                            &vs_resume_enemy_get_damaged, &vs_installed_enemy_get_damaged);
    case VS_TOGGLE_FREEZE_ENEMIES:
        return vsEnsureHook(0x738ece0, vs_orig_words_enemy_set_vel, (uintptr_t)vs_hook_enemy_set_vel,
                            &vs_resume_enemy_set_vel, &vs_installed_enemy_set_vel);
    case VS_TOGGLE_KEEP_REVIVALS:
        return vsEnsureHook(0x82c9928, vs_orig_words_char_revive, (uintptr_t)vs_hook_char_revive,
                            &vs_resume_char_revive, &vs_installed_char_revive);
    case VS_TOGGLE_FREEZE_STAGE_TIMER:
        return vsEnsureHook(0x749ca28, vs_orig_words_gm_add_tick, (uintptr_t)vs_hook_gm_add_tick,
                            &vs_resume_gm_add_tick, &vs_installed_gm_add_tick);
    case VS_TOGGLE_BEST_TREASURE:
        return vsEnsureHook(0x7c4f448, vs_orig_words_stage_roll_treasure, (uintptr_t)vs_hook_stage_roll_treasure,
                            &vs_resume_stage_roll_treasure, &vs_installed_stage_roll_treasure);
    case VS_TOGGLE_QUICK_TREASURE_ANIM:
        return vsEnsureHook(0x74bf1fc, vs_orig_words_gm_quick_treasure, (uintptr_t)vs_hook_gm_quick_treasure,
                            &vs_resume_gm_quick_treasure, &vs_installed_gm_quick_treasure);
    case VS_TOGGLE_KEEP_REROLLS:
        return vsEnsureHook(0x74ae8c4, vs_orig_words_gm_reroll, (uintptr_t)vs_hook_gm_reroll,
                            &vs_resume_gm_reroll, &vs_installed_gm_reroll) &&
               vsEnsureHook(0x7509cc0, vs_orig_words_arcana_reroll, (uintptr_t)vs_hook_arcana_reroll,
                            &vs_resume_arcana_reroll, &vs_installed_arcana_reroll) &&
               vsEnsureHook(0x7bd8e08, vs_orig_words_survarot_reroll, (uintptr_t)vs_hook_survarot_reroll,
                            &vs_resume_survarot_reroll, &vs_installed_survarot_reroll);
    case VS_TOGGLE_KEEP_SKIPS:
        return vsEnsureHook(0x7b0dd24, vs_orig_words_levelup_skip, (uintptr_t)vs_hook_levelup_skip,
                            &vs_resume_levelup_skip, &vs_installed_levelup_skip) &&
               vsEnsureHook(0x7bd7414, vs_orig_words_survarot_skip, (uintptr_t)vs_hook_survarot_skip,
                            &vs_resume_survarot_skip, &vs_installed_survarot_skip);
    case VS_TOGGLE_KEEP_BANISHES:
        return vsEnsureHook(0x74aea1c, vs_orig_words_gm_banish, (uintptr_t)vs_hook_gm_banish,
                            &vs_resume_gm_banish, &vs_installed_gm_banish);
    case VS_TOGGLE_PREVENT_WHITE_HAND:
        return vsEnsureHook(0x7516954, vs_orig_words_white_hand_update, (uintptr_t)vs_hook_white_hand_update,
                            &vs_resume_white_hand_update, &vs_installed_white_hand_update);
    case VS_TOGGLE_ALLOW_DUPLICATE_WEAPONS:
    case VS_TOGGLE_ALLOW_DUPLICATE_PASSIVES:
        return vsEnsureHook(0x74d9244, vs_orig_words_luf_available, (uintptr_t)vs_hook_luf_available,
                            &vs_resume_luf_available, &vs_installed_luf_available);
    case VS_TOGGLE_IGNORE_WALLS:
    case VS_TOGGLE_UNLIMITED_ARCANAS:
        return true; /* Managed field updates synced directly on the main thread. */
    default:
        return false;
    }
}

static bool vsInstallHooksForMultiplier(VSMultiplierKind kind) {
    switch (kind) {
    case VS_MUL_DAMAGE:
        return vsEnsureHook(0x738a210, vs_orig_words_enemy_get_damaged, (uintptr_t)vs_hook_enemy_get_damaged,
                            &vs_resume_enemy_get_damaged, &vs_installed_enemy_get_damaged);
    case VS_MUL_XP:
        return vsEnsureHook(0x82ca7a0, vs_orig_words_char_add_xp, (uintptr_t)vs_hook_char_add_xp,
                            &vs_resume_char_add_xp, &vs_installed_char_add_xp);
    case VS_MUL_COIN:
        return vsEnsureHook(0x7c388c8, vs_orig_words_po_add_coins, (uintptr_t)vs_hook_po_add_coins,
                            &vs_resume_po_add_coins, &vs_installed_po_add_coins);
    case VS_MUL_ENEMY_SPEED:
        return vsEnsureHook(0x738ece0, vs_orig_words_enemy_set_vel, (uintptr_t)vs_hook_enemy_set_vel,
                            &vs_resume_enemy_set_vel, &vs_installed_enemy_set_vel);
    case VS_MUL_STAGE_TIMER:
        return vsEnsureHook(0x749ca28, vs_orig_words_gm_add_tick, (uintptr_t)vs_hook_gm_add_tick,
                            &vs_resume_gm_add_tick, &vs_installed_gm_add_tick);
    default:
        return false;
    }
}

#endif

static void vsApplyDirectFieldToggles(const VSLiveContext *ctx) {
    if (!ctx || !ctx->inRun) return;
    if (ctx->character && vsApi.ccIgnoreWalls) {
        if (vsEffects.toggles[VS_TOGGLE_IGNORE_WALLS]) {
            if (!vsEffects.hasSavedIgnoreWalls) {
                uint8_t orig = 0;
                vsManaged.field_get_value(ctx->character, vsApi.ccIgnoreWalls, &orig);
                vsEffects.savedIgnoreWalls = orig != 0;
                vsEffects.hasSavedIgnoreWalls = true;
            }
            uint8_t on = 1;
            vsManaged.field_set_value(ctx->character, vsApi.ccIgnoreWalls, &on);
            if (vsApi.ccUpdateBoxCollider) (void)vsCallChecked(vsApi.ccUpdateBoxCollider, ctx->character, NULL, NULL);
        } else if (vsEffects.hasSavedIgnoreWalls) {
            uint8_t orig = vsEffects.savedIgnoreWalls ? 1 : 0;
            vsManaged.field_set_value(ctx->character, vsApi.ccIgnoreWalls, &orig);
            vsEffects.hasSavedIgnoreWalls = false;
            if (vsApi.ccUpdateBoxCollider) (void)vsCallChecked(vsApi.ccUpdateBoxCollider, ctx->character, NULL, NULL);
        }
    }
    if (ctx->gameManager && vsApi.gmArcanaManager && vsApi.arcanaMaxPerRun) {
        Object *am = NULL;
        if (vsObjectField(ctx->gameManager, vsApi.gmArcanaManager, vsApi.arcanaManager, &am) && am) {
            if (vsEffects.toggles[VS_TOGGLE_UNLIMITED_ARCANAS]) {
                if (!vsEffects.hasSavedMaxArcanas) {
                    int32_t orig = 3;
                    vsManaged.field_get_value(am, vsApi.arcanaMaxPerRun, &orig);
                    vsEffects.savedMaxArcanas = orig;
                    vsEffects.hasSavedMaxArcanas = true;
                }
                int32_t high = 999;
                vsManaged.field_set_value(am, vsApi.arcanaMaxPerRun, &high);
            } else if (vsEffects.hasSavedMaxArcanas) {
                int32_t orig = vsEffects.savedMaxArcanas;
                vsManaged.field_set_value(am, vsApi.arcanaMaxPerRun, &orig);
                vsEffects.hasSavedMaxArcanas = false;
            }
        }
    }
}

static void vsClearAllEffects(void) {
    VSLiveContext ctx;
    bool hasCtx = vsObserveLiveContext(&ctx);
    vsResetEffects(&vsEffects);
    if (hasCtx) vsApplyDirectFieldToggles(&ctx);
    (void)vsClearSpeed();
}

#endif
