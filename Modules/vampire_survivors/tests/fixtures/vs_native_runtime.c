#include "VSSpeed.h"
#include "VSState.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

static float g_mock_time_scale = 1.0f;
static bool g_reject_writes = false;

static float mock_get_time_scale(void) { return g_mock_time_scale; }
static void mock_set_time_scale(float v) {
    if (!g_reject_writes) g_mock_time_scale = v;
}

static bool approx(float a, float b) { return fabsf(a - b) < 1e-4f; }

static void test_speed_state_machine(void) {
    g_mock_time_scale = 1.0f;
    g_reject_writes = false;
    VSSpeed sp = { .get = mock_get_time_scale, .set = mock_set_time_scale, .points = 100 };

    int32_t actual = 0;
    bool hasActual = false;

    /* Stock neutral state reads 100%. */
    assert(vsActualSpeed(&sp, &actual) && actual == 100);
    assert(approx(vsGameSpeedGet(&sp), 1.0f));

    /* Set 150% over stock 1.0x -> raw 1.5x, game still sees stock 1.0x. */
    assert(vsChangeSpeed(&sp, 150, &actual, &hasActual) == VS_SPEED_CONFIRMED);
    assert(hasActual && actual == 150);
    assert(approx(g_mock_time_scale, 1.5f));
    assert(approx(vsGameSpeedGet(&sp), 1.0f));

    /* Native SpeedupManager switches stock to 2.0x -> effective becomes 3.0x,
     * while game's own get_timeScale still reads stock 2.0x. */
    vsGameSpeedSetForLease(&sp, 2.0f, true);
    assert(approx(g_mock_time_scale, 3.0f));
    assert(approx(vsGameSpeedGet(&sp), 2.0f));
    assert(vsActualSpeed(&sp, &actual) && actual == 150);

    /* Game pauses (stock = 0.0f) -> raw becomes 0.0f, speed reports unavailable
     * while paused, never unpauses the game. */
    vsGameSpeedSetForLease(&sp, 0.0f, true);
    assert(approx(g_mock_time_scale, 0.0f));
    assert(!vsActualSpeed(&sp, &actual));
    /* Changing speed while paused refuses without mutating pause state. */
    assert(vsChangeSpeed(&sp, 200, &actual, &hasActual) == VS_SPEED_NOT_STARTED);
    assert(approx(g_mock_time_scale, 0.0f));

    /* Game unpauses back to 2.0x -> 150% automatically resumes at 3.0x. */
    vsGameSpeedSetForLease(&sp, 2.0f, true);
    assert(approx(g_mock_time_scale, 3.0f));
    assert(vsActualSpeed(&sp, &actual) && actual == 150);

    /* Lease loss while game sets stock 2.0x -> neutral release back to 2.0x. */
    vsGameSpeedSetForLease(&sp, 2.0f, false);
    assert(approx(g_mock_time_scale, 2.0f));
    assert(sp.points == 100 && !sp.owned);

    /* Re-apply 500% (max bound) and 10% (min bound), reject out of bounds. */
    assert(vsChangeSpeed(&sp, 500, &actual, &hasActual) == VS_SPEED_CONFIRMED && actual == 500);
    assert(approx(g_mock_time_scale, 10.0f));
    assert(vsChangeSpeed(&sp, 10, &actual, &hasActual) == VS_SPEED_CONFIRMED && actual == 10);
    assert(approx(g_mock_time_scale, 0.2f));
    assert(vsChangeSpeed(&sp, 9, &actual, &hasActual) == VS_SPEED_NOT_STARTED);
    assert(vsChangeSpeed(&sp, 501, &actual, &hasActual) == VS_SPEED_NOT_STARTED);

    /* Neutral release restores exact stock 2.0x. */
    assert(vsChangeSpeed(&sp, 100, &actual, &hasActual) == VS_SPEED_CONFIRMED && actual == 100);
    assert(approx(g_mock_time_scale, 2.0f));
    assert(!sp.owned);

    /* Packet parser bounds. */
    int32_t parsed = 0;
    assert(vsParseSpeedPacket((const unsigned char *)"speed:10", 8, &parsed) && parsed == 10);
    assert(vsParseSpeedPacket((const unsigned char *)"speed:500", 9, &parsed) && parsed == 500);
    assert(!vsParseSpeedPacket((const unsigned char *)"speed:9", 7, &parsed));
    assert(!vsParseSpeedPacket((const unsigned char *)"speed:501", 9, &parsed));
    assert(!vsParseSpeedPacket((const unsigned char *)"speed:abc", 9, &parsed));
}

static void test_keep_guards_and_combat_semantics(void) {
    VSEffectState st;
    vsResetEffects(&st);

    /* Keep counters (Revivals, Rerolls, Skips, Banishes):
     * - When ON and before > 0 and spend decrements -> restores before.
     * - When ON and before == 0 -> NEVER refills from 0.
     * - When ON and positive gain occurs -> keeps the higher value.
     * - When OFF or lease lost -> spend consumes normally. */
    assert(approx(vsRestoreKeptCounter(3.0f, 2.0f, true, true), 3.0f));
    assert(approx(vsRestoreKeptCounter(0.0f, 0.0f, true, true), 0.0f));
    assert(approx(vsRestoreKeptCounter(0.0f, -1.0f, true, true), -1.0f));
    assert(approx(vsRestoreKeptCounter(3.0f, 5.0f, true, true), 5.0f));
    assert(approx(vsRestoreKeptCounter(3.0f, 2.0f, false, true), 2.0f));
    assert(approx(vsRestoreKeptCounter(3.0f, 2.0f, true, false), 2.0f));

    /* Invincibility & Keep Health & Infinite Gold obey lease. */
    st.toggles[VS_TOGGLE_INVINCIBILITY] = true;
    assert(vsShouldBlockPlayerHit(&st, true));
    assert(vsShouldBlockHealthLoss(&st, true));
    assert(!vsShouldBlockPlayerHit(&st, false));
    assert(!vsShouldBlockHealthLoss(&st, false));

    st.toggles[VS_TOGGLE_INVINCIBILITY] = false;
    st.toggles[VS_TOGGLE_KEEP_HEALTH] = true;
    assert(!vsShouldBlockPlayerHit(&st, true));
    assert(vsShouldBlockHealthLoss(&st, true));
    st.toggles[VS_TOGGLE_KEEP_HEALTH] = false;
    assert(!vsShouldBlockHealthLoss(&st, true));

    st.toggles[VS_TOGGLE_INFINITE_GOLD] = true;
    assert(vsShouldBlockCoinSpend(&st, true));
    assert(!vsShouldBlockCoinSpend(&st, false));
    st.toggles[VS_TOGGLE_INFINITE_GOLD] = false;
    assert(!vsShouldBlockCoinSpend(&st, true));

    /* Damage multiplier & One-Hit Kill: skips invulnerable enemies & obeys lease. */
    st.multipliers[VS_MUL_DAMAGE] = 250;
    assert(approx(vsComputeEnemyDamage(&st, true, 10.0f, 500.0f, false), 25.0f));
    assert(approx(vsComputeEnemyDamage(&st, false, 10.0f, 500.0f, false), 10.0f));
    st.toggles[VS_TOGGLE_ONE_HIT_KILL] = true;
    assert(vsComputeEnemyDamage(&st, true, 10.0f, 500.0f, false) >= 2000.0f);
    /* Invulnerable enemy is NOT bypassed by One-Hit Kill; falls back to damage multiplier. */
    assert(approx(vsComputeEnemyDamage(&st, true, 10.0f, 500.0f, true), 25.0f));
    /* Lease loss restores stock damage. */
    assert(approx(vsComputeEnemyDamage(&st, false, 10.0f, 500.0f, false), 10.0f));

    /* Enemy speed multiplier & Freeze Enemies. */
    st.multipliers[VS_MUL_ENEMY_SPEED] = 50;
    assert(approx(vsComputeEnemySpeed(&st, true, 4.0f), 2.0f));
    st.toggles[VS_TOGGLE_FREEZE_ENEMIES] = true;
    assert(approx(vsComputeEnemySpeed(&st, true, 4.0f), 0.0f));
    assert(approx(vsComputeEnemySpeed(&st, false, 4.0f), 4.0f));

    /* Stage timer speed & Freeze Stage Timer (independent of Game Speed). */
    st.multipliers[VS_MUL_STAGE_TIMER] = 200;
    assert(approx(vsComputeTimerTickDelta(&st, true, 1.0f), 2.0f));
    st.multipliers[VS_MUL_STAGE_TIMER] = 0;
    assert(approx(vsComputeTimerTickDelta(&st, true, 1.0f), 0.0f));
    st.multipliers[VS_MUL_STAGE_TIMER] = 100;
    st.toggles[VS_TOGGLE_FREEZE_STAGE_TIMER] = true;
    assert(approx(vsComputeTimerTickDelta(&st, true, 1.0f), 0.0f));
    assert(approx(vsComputeTimerTickDelta(&st, false, 1.0f), 1.0f));

    /* No Weapon Cooldown & Best Treasure. */
    st.toggles[VS_TOGGLE_NO_WEAPON_COOLDOWN] = true;
    assert(approx(vsComputeWeaponInterval(&st, true, 1.8f), 0.05f));
    assert(approx(vsComputeWeaponInterval(&st, false, 1.8f), 1.8f));

    st.toggles[VS_TOGGLE_BEST_TREASURE] = true;
    assert(vsComputeTreasureLevel(&st, true, 1) == 3);
    assert(vsComputeTreasureLevel(&st, false, 1) == 1);

    /* Positive gain scaling never amplifies negative or zero values. */
    assert(approx(vsScalePositiveGain(100.0f, 300, true), 300.0f));
    assert(approx(vsScalePositiveGain(-50.0f, 300, true), -50.0f));
    assert(approx(vsScalePositiveGain(0.0f, 300, true), 0.0f));
    assert(approx(vsScalePositiveGain(100.0f, 300, false), 100.0f));

    /* Reset clears all 18 toggles and restores all 5 multipliers to 100. */
    vsResetEffects(&st);
    for (int i = 0; i < VS_TOGGLE_COUNT; ++i) assert(!st.toggles[i]);
    for (int i = 0; i < VS_MUL_COUNT; ++i) assert(st.multipliers[i] == 100);
    assert(vsFindToggle("preventWhiteHand") == VS_TOGGLE_PREVENT_WHITE_HAND);
    assert(vsFindToggle("unknownToggle") == -1);
    assert(vsFindMultiplier("stageTimerSpeed") == VS_MUL_STAGE_TIMER);
    assert(vsValidMultiplierPoints(VS_MUL_ENEMY_SPEED, 0));
    assert(!vsValidMultiplierPoints(VS_MUL_DAMAGE, 0));
}

int main(void) {
    test_speed_state_machine();
    test_keep_guards_and_combat_semantics();
    puts("vampire_survivors_native_runtime_ok");
    return 0;
}
