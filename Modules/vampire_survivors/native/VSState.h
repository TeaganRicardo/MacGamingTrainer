#ifndef MGT_VS_STATE_H
#define MGT_VS_STATE_H
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

/* Held effects and their arithmetic, free of any game object so the native
 * test can run them. Every effect is neutral at rest and after a clear. */

enum { VS_SPEED_MIN_POINTS = 10, VS_SPEED_MAX_POINTS = 500 };

typedef enum {
    VS_INVINCIBILITY, VS_KEEP_HEALTH, VS_INFINITE_GOLD, VS_NO_WEAPON_COOLDOWN, VS_ONE_HIT_KILL,
    VS_FREEZE_ENEMIES, VS_KEEP_REVIVALS, VS_FREEZE_STAGE_TIMER, VS_BEST_TREASURE, VS_QUICK_TREASURE,
    VS_KEEP_REROLLS, VS_KEEP_SKIPS, VS_KEEP_BANISHES, VS_PREVENT_WHITE_HAND, VS_TOGGLE_COUNT
} VSToggle;

typedef enum {
    VS_DAMAGE, VS_XP, VS_COINS, VS_ENEMY_SPEED, VS_STAGE_TIMER, VS_MULTIPLIER_COUNT
} VSMultiplier;

static const char *const kVSToggleNames[VS_TOGGLE_COUNT] = {
    "invincibility", "keepHealth", "infiniteGold", "noWeaponCooldown", "oneHitKill",
    "freezeEnemies", "keepRevivals", "freezeStageTimer", "bestTreasure", "quickTreasureAnim",
    "keepRerolls", "keepSkips", "keepBanishes", "preventWhiteHand"
};

/* Points are percentages: 100 leaves the game's own value alone. */
static const struct { const char *name; int32_t minimum, maximum; } kVSMultipliers[VS_MULTIPLIER_COUNT] = {
    {"damageMultiplier", 10, 10000}, {"xpMultiplier", 10, 10000}, {"coinMultiplier", 10, 10000},
    {"enemySpeedMultiplier", 0, 500}, {"stageTimerSpeed", 0, 1000}
};

typedef struct {
    bool toggles[VS_TOGGLE_COUNT];
    int32_t points[VS_MULTIPLIER_COUNT];
    int32_t tickCarry; /* hundredths of a stage second not yet run */
} VSEffects;

static inline void vsResetEffects(VSEffects *effects) {
    memset(effects, 0, sizeof(*effects));
    for (int i = 0; i < VS_MULTIPLIER_COUNT; ++i) effects->points[i] = 100;
}

static inline int vsFindToggle(const char *name) {
    for (int i = 0; i < VS_TOGGLE_COUNT; ++i) if (!strcmp(kVSToggleNames[i], name)) return i;
    return -1;
}

static inline int vsFindMultiplier(const char *name) {
    for (int i = 0; i < VS_MULTIPLIER_COUNT; ++i) if (!strcmp(kVSMultipliers[i].name, name)) return i;
    return -1;
}

static inline bool vsValidPoints(int multiplier, long points) {
    return multiplier >= 0 && multiplier < VS_MULTIPLIER_COUNT &&
           points >= kVSMultipliers[multiplier].minimum && points <= kVSMultipliers[multiplier].maximum;
}

static inline void vsSetPoints(VSEffects *effects, int multiplier, int32_t points) {
    effects->points[multiplier] = points;
    if (multiplier == VS_STAGE_TIMER) effects->tickCarry = 0;
}

/* Losses keep the game's own value. */
static inline float vsScaleGain(float amount, int32_t points) {
    if (points == 100 || !isfinite(amount) || amount <= 0.0f) return amount;
    const float scaled = amount * ((float)points / 100.0f);
    return isfinite(scaled) ? scaled : amount;
}

static inline float vsEnemyDamage(const VSEffects *effects, float damage, float health) {
    if (!isfinite(damage) || damage <= 0.0f) return damage;
    if (effects->toggles[VS_ONE_HIT_KILL] && isfinite(health) && health > 0.0f)
        return fmaxf(damage, health * 2.0f + 1000.0f);
    return vsScaleGain(damage, effects->points[VS_DAMAGE]);
}

static inline float vsEnemySpeed(const VSEffects *effects, float speed) {
    if (effects->toggles[VS_FREEZE_ENEMIES]) return 0.0f;
    return vsScaleGain(speed, effects->points[VS_ENEMY_SPEED]);
}

/* Milliseconds between a weapon's attacks. */
static inline float vsWeaponInterval(const VSEffects *effects, float interval) {
    return effects->toggles[VS_NO_WEAPON_COOLDOWN] && isfinite(interval) ? fminf(interval, 50.0f) : interval;
}

/* How many of the game's one-second stage ticks to run for this one. */
static inline int vsStageTicks(VSEffects *effects) {
    if (effects->toggles[VS_FREEZE_STAGE_TIMER]) return 0;
    if (effects->points[VS_STAGE_TIMER] == 100) return 1;
    effects->tickCarry += effects->points[VS_STAGE_TIMER];
    const int ticks = effects->tickCarry / 100;
    effects->tickCarry %= 100;
    return ticks;
}

#endif
