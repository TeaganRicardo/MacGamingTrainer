#ifndef MGT_VS_STATE_H
#define MGT_VS_STATE_H
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

/* Portable, stand-in testable gameplay effect state and arithmetic rules for
 * Vampire Survivors. Every toggle and multiplier defaults to neutral and is
 * automatically cleared on disconnect, Disable All, Quit, or lease loss. */

typedef enum {
    VS_TOGGLE_INVINCIBILITY = 0,
    VS_TOGGLE_KEEP_HEALTH,
    VS_TOGGLE_INFINITE_GOLD,
    VS_TOGGLE_NO_WEAPON_COOLDOWN,
    VS_TOGGLE_ONE_HIT_KILL,
    VS_TOGGLE_FREEZE_ENEMIES,
    VS_TOGGLE_KEEP_REVIVALS,
    VS_TOGGLE_FREEZE_STAGE_TIMER,
    VS_TOGGLE_BEST_TREASURE,
    VS_TOGGLE_QUICK_TREASURE_ANIM,
    VS_TOGGLE_KEEP_REROLLS,
    VS_TOGGLE_KEEP_SKIPS,
    VS_TOGGLE_KEEP_BANISHES,
    VS_TOGGLE_IGNORE_WALLS,
    VS_TOGGLE_PREVENT_WHITE_HAND,
    VS_TOGGLE_ALLOW_DUPLICATE_WEAPONS,
    VS_TOGGLE_ALLOW_DUPLICATE_PASSIVES,
    VS_TOGGLE_UNLIMITED_ARCANAS,
    VS_TOGGLE_COUNT
} VSToggleKind;

typedef enum {
    VS_MUL_DAMAGE = 0,
    VS_MUL_XP,
    VS_MUL_COIN,
    VS_MUL_ENEMY_SPEED,
    VS_MUL_STAGE_TIMER,
    VS_MUL_COUNT
} VSMultiplierKind;

static const char *const kVSToggleNames[VS_TOGGLE_COUNT] = {
    "invincibility",
    "keepHealth",
    "infiniteGold",
    "noWeaponCooldown",
    "oneHitKill",
    "freezeEnemies",
    "keepRevivals",
    "freezeStageTimer",
    "bestTreasure",
    "quickTreasureAnim",
    "keepRerolls",
    "keepSkips",
    "keepBanishes",
    "ignoreWalls",
    "preventWhiteHand",
    "allowDuplicateWeapons",
    "allowDuplicatePassives",
    "unlimitedArcanas"
};

static const char *const kVSMultiplierNames[VS_MUL_COUNT] = {
    "damageMultiplier",
    "xpMultiplier",
    "coinMultiplier",
    "enemySpeedMultiplier",
    "stageTimerSpeed"
};

typedef struct {
    int32_t minPoints;
    int32_t maxPoints;
} VSMultiplierBounds;

static const VSMultiplierBounds kVSMultiplierBounds[VS_MUL_COUNT] = {
    {10, 10000},
    {10, 10000},
    {10, 10000},
    {0, 500},
    {0, 1000}
};

typedef struct {
    bool toggles[VS_TOGGLE_COUNT];
    int32_t multipliers[VS_MUL_COUNT]; /* percentage points; 100 == 1.00x */
    char forcedLevelUpItem[64];
    char forcedLevelUpOwner[33];
    bool hasSavedMaxArcanas;
    int32_t savedMaxArcanas;
    bool hasSavedIgnoreWalls;
    bool savedIgnoreWalls;
} VSEffectState;

static inline void vsResetEffects(VSEffectState *state) {
    memset(state->toggles, 0, sizeof(state->toggles));
    for (int i = 0; i < VS_MUL_COUNT; ++i) state->multipliers[i] = 100;
    state->forcedLevelUpItem[0] = 0;
    state->forcedLevelUpOwner[0] = 0;
}

static inline int vsFindToggle(const char *name) {
    for (int i = 0; i < VS_TOGGLE_COUNT; ++i) {
        if (!strcmp(kVSToggleNames[i], name)) return i;
    }
    return -1;
}

static inline int vsFindMultiplier(const char *name) {
    for (int i = 0; i < VS_MUL_COUNT; ++i) {
        if (!strcmp(kVSMultiplierNames[i], name)) return i;
    }
    return -1;
}

static inline bool vsValidMultiplierPoints(VSMultiplierKind kind, int32_t points) {
    if (kind < 0 || kind >= VS_MUL_COUNT) return false;
    return points >= kVSMultiplierBounds[kind].minPoints &&
           points <= kVSMultiplierBounds[kind].maxPoints;
}

/* Pure semantic helpers shared between hooks and C unit tests. */

static inline bool vsShouldBlockPlayerHit(const VSEffectState *state, bool leaseCurrent) {
    return leaseCurrent && state->toggles[VS_TOGGLE_INVINCIBILITY];
}

static inline bool vsShouldBlockHealthLoss(const VSEffectState *state, bool leaseCurrent) {
    return leaseCurrent && (state->toggles[VS_TOGGLE_KEEP_HEALTH] || state->toggles[VS_TOGGLE_INVINCIBILITY]);
}

static inline bool vsShouldBlockCoinSpend(const VSEffectState *state, bool leaseCurrent) {
    return leaseCurrent && state->toggles[VS_TOGGLE_INFINITE_GOLD];
}

static inline float vsScalePositiveGain(float amount, int32_t points, bool leaseCurrent) {
    if (!leaseCurrent || points == 100 || !isfinite(amount) || amount <= 0.0f) return amount;
    float scaled = amount * ((float)points / 100.0f);
    return isfinite(scaled) ? scaled : amount;
}

static inline float vsComputeEnemyDamage(const VSEffectState *state, bool leaseCurrent,
                                         float incomingDamage, float enemyCurrentHp,
                                         bool enemyInvulnerable) {
    if (!leaseCurrent || !isfinite(incomingDamage) || incomingDamage <= 0.0f) return incomingDamage;
    if (state->toggles[VS_TOGGLE_ONE_HIT_KILL] && !enemyInvulnerable &&
        isfinite(enemyCurrentHp) && enemyCurrentHp > 0.0f) {
        float lethal = enemyCurrentHp * 2.0f + 1000.0f;
        return incomingDamage > lethal ? incomingDamage : lethal;
    }
    return vsScalePositiveGain(incomingDamage, state->multipliers[VS_MUL_DAMAGE], true);
}

static inline float vsComputeEnemySpeed(const VSEffectState *state, bool leaseCurrent, float stockSpeed) {
    if (!leaseCurrent || !isfinite(stockSpeed)) return stockSpeed;
    if (state->toggles[VS_TOGGLE_FREEZE_ENEMIES]) return 0.0f;
    int32_t points = state->multipliers[VS_MUL_ENEMY_SPEED];
    if (points == 100) return stockSpeed;
    float scaled = stockSpeed * ((float)points / 100.0f);
    return isfinite(scaled) ? scaled : stockSpeed;
}

static inline float vsComputeTimerTickDelta(const VSEffectState *state, bool leaseCurrent, float stockStep) {
    if (!leaseCurrent || !isfinite(stockStep)) return stockStep;
    if (state->toggles[VS_TOGGLE_FREEZE_STAGE_TIMER]) return 0.0f;
    int32_t points = state->multipliers[VS_MUL_STAGE_TIMER];
    if (points == 100) return stockStep;
    float scaled = stockStep * ((float)points / 100.0f);
    return isfinite(scaled) ? scaled : stockStep;
}

static inline float vsComputeWeaponInterval(const VSEffectState *state, bool leaseCurrent, float stockInterval) {
    if (!leaseCurrent || !state->toggles[VS_TOGGLE_NO_WEAPON_COOLDOWN]) return stockInterval;
    return 0.05f;
}

static inline int32_t vsComputeTreasureLevel(const VSEffectState *state, bool leaseCurrent, int32_t rolledLevel) {
    if (!leaseCurrent || !state->toggles[VS_TOGGLE_BEST_TREASURE]) return rolledLevel;
    return 3;
}

/* "Keep" counter cost guard: if the counter decreased during a spend call and
 * was > 0 before the call, restore the prior count; never refills from 0 and
 * preserves any positive gain. */
static inline float vsRestoreKeptCounter(float before, float after, bool keepEnabled, bool leaseCurrent) {
    if (!leaseCurrent || !keepEnabled) return after;
    if (!isfinite(before) || !isfinite(after)) return after;
    if (before > 0.0f && after < before) return before;
    return after;
}

#endif
