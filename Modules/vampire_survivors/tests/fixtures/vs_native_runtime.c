#if defined(__APPLE__) && defined(__arm64__)
#include "CommandMailbox.c"
#else
#include "UnityTimeScale.h"
#include "VSState.h"
#endif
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
    MGTUnitySpeed sp = { .get = mock_get_time_scale, .set = mock_set_time_scale, .points = 100 };

    int32_t actual = 0;
    bool hasActual = false;

    /* Stock neutral state reads 100%. */
    assert(mgtUnitySpeedActual(&sp, &actual) && actual == 100);
    assert(approx(mgtUnitySpeedGet(&sp), 1.0f));

    /* Set 150% over stock 1.0x -> raw 1.5x, game still sees stock 1.0x. */
    assert(mgtUnitySpeedChange(&sp, 150, VS_SPEED_MIN_POINTS, VS_SPEED_MAX_POINTS, &actual, &hasActual) == MGT_UNITY_SPEED_CONFIRMED);
    assert(hasActual && actual == 150);
    assert(approx(g_mock_time_scale, 1.5f));
    assert(approx(mgtUnitySpeedGet(&sp), 1.0f));

    /* Native SpeedupManager switches stock to 2.0x -> effective becomes 3.0x,
     * while game's own get_timeScale still reads stock 2.0x. */
    mgtUnitySpeedSetForLease(&sp, 2.0f, true);
    assert(approx(g_mock_time_scale, 3.0f));
    assert(approx(mgtUnitySpeedGet(&sp), 2.0f));
    assert(mgtUnitySpeedActual(&sp, &actual) && actual == 150);

    /* Game pauses (stock = 0.0f) -> raw becomes 0.0f, speed reports unavailable
     * while paused, never unpauses the game. */
    mgtUnitySpeedSetForLease(&sp, 0.0f, true);
    assert(approx(g_mock_time_scale, 0.0f));
    assert(!mgtUnitySpeedActual(&sp, &actual));
    /* Changing speed while paused refuses without mutating pause state. */
    assert(mgtUnitySpeedChange(&sp, 200, VS_SPEED_MIN_POINTS, VS_SPEED_MAX_POINTS, &actual, &hasActual) == MGT_UNITY_SPEED_NOT_STARTED);
    assert(approx(g_mock_time_scale, 0.0f));

    /* Game unpauses back to 2.0x -> 150% automatically resumes at 3.0x. */
    mgtUnitySpeedSetForLease(&sp, 2.0f, true);
    assert(approx(g_mock_time_scale, 3.0f));
    assert(mgtUnitySpeedActual(&sp, &actual) && actual == 150);

    /* Lease loss while game sets stock 2.0x -> neutral release back to 2.0x. */
    mgtUnitySpeedSetForLease(&sp, 2.0f, false);
    assert(approx(g_mock_time_scale, 2.0f));
    assert(sp.points == 100 && !sp.owned);

    /* Re-apply 500% (max bound) and 10% (min bound), reject out of bounds. */
    assert(mgtUnitySpeedChange(&sp, 500, VS_SPEED_MIN_POINTS, VS_SPEED_MAX_POINTS, &actual, &hasActual) == MGT_UNITY_SPEED_CONFIRMED && actual == 500);
    assert(approx(g_mock_time_scale, 10.0f));
    assert(mgtUnitySpeedChange(&sp, 10, VS_SPEED_MIN_POINTS, VS_SPEED_MAX_POINTS, &actual, &hasActual) == MGT_UNITY_SPEED_CONFIRMED && actual == 10);
    assert(approx(g_mock_time_scale, 0.2f));
    assert(mgtUnitySpeedChange(&sp, 9, VS_SPEED_MIN_POINTS, VS_SPEED_MAX_POINTS, &actual, &hasActual) == MGT_UNITY_SPEED_NOT_STARTED);
    assert(mgtUnitySpeedChange(&sp, 501, VS_SPEED_MIN_POINTS, VS_SPEED_MAX_POINTS, &actual, &hasActual) == MGT_UNITY_SPEED_NOT_STARTED);

    /* Neutral release restores exact stock 2.0x. */
    assert(mgtUnitySpeedChange(&sp, 100, VS_SPEED_MIN_POINTS, VS_SPEED_MAX_POINTS, &actual, &hasActual) == MGT_UNITY_SPEED_CONFIRMED && actual == 100);
    assert(approx(g_mock_time_scale, 2.0f));
    assert(!sp.owned);
}

static void test_effects(void) {
    VSEffects effects;
    vsResetEffects(&effects);

    /* Neutral effects leave every value of the game's alone. */
    assert(approx(vsEnemyDamage(&effects, 10.0f, 500.0f), 10.0f));
    assert(approx(vsEnemySpeed(&effects, 4.0f), 4.0f));
    assert(approx(vsWeaponInterval(&effects, 1800.0f), 1800.0f));
    assert(vsStageTicks(&effects) == 1);

    vsSetPoints(&effects, VS_DAMAGE, 250);
    assert(approx(vsEnemyDamage(&effects, 10.0f, 500.0f), 25.0f));
    effects.toggles[VS_ONE_HIT_KILL] = true;
    assert(vsEnemyDamage(&effects, 10.0f, 500.0f) >= 1000.0f);
    assert(approx(vsEnemyDamage(&effects, 0.0f, 500.0f), 0.0f));

    vsSetPoints(&effects, VS_ENEMY_SPEED, 50);
    assert(approx(vsEnemySpeed(&effects, 4.0f), 2.0f));
    effects.toggles[VS_FREEZE_ENEMIES] = true;
    assert(approx(vsEnemySpeed(&effects, 4.0f), 0.0f));

    /* The interval is in milliseconds, and a faster weapon keeps its own. */
    effects.toggles[VS_NO_WEAPON_COOLDOWN] = true;
    assert(approx(vsWeaponInterval(&effects, 1800.0f), 50.0f));
    assert(approx(vsWeaponInterval(&effects, 20.0f), 20.0f));

    /* Gains scale; losses and zero do not. */
    assert(approx(vsScaleGain(100.0f, 300), 300.0f));
    assert(approx(vsScaleGain(-50.0f, 300), -50.0f));

    vsResetEffects(&effects);
    for (int i = 0; i < VS_TOGGLE_COUNT; ++i) assert(!effects.toggles[i] && vsFindToggle(kVSToggleNames[i]) == i);
    for (int i = 0; i < VS_MULTIPLIER_COUNT; ++i)
        assert(effects.points[i] == 100 && vsFindMultiplier(kVSMultipliers[i].name) == i && vsValidPoints(i, 100));
    assert(vsFindToggle("unknown") < 0 && vsFindMultiplier("unknown") < 0);
    assert(vsValidPoints(VS_ENEMY_SPEED, 0) && !vsValidPoints(VS_DAMAGE, 0) && !vsValidPoints(-1, 100));
}

/* The stage clock runs whole game seconds, so no minute event is skipped or
 * run twice, and a fraction carries to the next second. */
static void test_stage_clock(void) {
    VSEffects effects;
    vsResetEffects(&effects);
    const struct { int32_t points; int seconds, expected; } cases[] = {
        {25, 8, 2}, {150, 4, 6}, {1000, 3, 30}, {0, 5, 0}, {33, 100, 33},
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(*cases); ++i) {
        int ticks = 0;
        vsSetPoints(&effects, VS_STAGE_TIMER, cases[i].points);
        for (int second = 0; second < cases[i].seconds; ++second) ticks += vsStageTicks(&effects);
        assert(ticks == cases[i].expected);
    }
    vsSetPoints(&effects, VS_STAGE_TIMER, 90);
    assert(vsStageTicks(&effects) == 0);
    vsSetPoints(&effects, VS_STAGE_TIMER, 100);
    assert(vsStageTicks(&effects) == 1 && effects.tickCarry == 0);
    effects.toggles[VS_FREEZE_STAGE_TIMER] = true;
    assert(vsStageTicks(&effects) == 0);
}

#if defined(__APPLE__) && defined(__arm64__)
static int run(const char *packet, bool *started) {
    char text[512], receipt[4096];
    snprintf(text, sizeof(text), "%s", packet);
    return vsExecute(text, receipt, sizeof(receipt), started);
}

static int restore(VSOnline online, const char *list, VSResult *result) {
    VSLive live = {.online = online};
    char text[512];
    snprintf(text, sizeof(text), "%s", list);
    memset(result, 0, sizeof(*result));
    return vsRunRestore(&live, (char *[]){text}, result);
}

/* There is no game here, so no hook can be installed. */
static void test_commands(void) {
    bool started = true;
    assert(run("unknown", &started) == VS_INVALID && !started);
    assert(run("set_effect:gameSpeed", &started) == VS_INVALID && !started);
    assert(run("run_value:owner:health:5:extra", &started) == VS_INVALID && !started);
    assert(run("run_value:owner:health:5", &started) == VS_REFUSED && !started);

    VSResult result;
    /* An effect that cannot start does not hold back the others. */
    assert(restore(VS_ONLINE_NO, "invincibility=1,keepHealth=0", &result) == VS_DONE);
    assert(result.started && result.confirmed && !vsEffects.toggles[VS_INVINCIBILITY]);
    assert(!strcmp(result.entries, "\"invincibility\":\"not_started\",\"keepHealth\":\"confirmed\""));
    assert(restore(VS_ONLINE_NO, "invincibility=1", &result) == VS_REFUSED && !result.started);

    /* One bad entry refuses the whole list before anything changes. */
    vsEffects.toggles[VS_KEEP_HEALTH] = true;
    assert(restore(VS_ONLINE_NO, "keepHealth=0,gameSpeed=501", &result) == VS_INVALID && vsEffects.toggles[VS_KEEP_HEALTH]);
    assert(restore(VS_ONLINE_NO, "keepHealth=0,keepHealth=0", &result) == VS_INVALID);
    assert(restore(VS_ONLINE_NO, "keepHealth=2", &result) == VS_INVALID);
    assert(restore(VS_ONLINE_NO, "damageMultiplier=9", &result) == VS_INVALID);

    /* Online play refuses effects but never holds one on. */
    assert(restore(VS_ONLINE_YES, "xpMultiplier=200", &result) == VS_REFUSED);
    assert(restore(VS_ONLINE_UNKNOWN, "gameSpeed=150", &result) == VS_REFUSED);
    assert(restore(VS_ONLINE_YES, "keepHealth=0", &result) == VS_DONE && !vsEffects.toggles[VS_KEEP_HEALTH]);

    /* Without the game's own names, no list of ranks or Arcana is accepted. */
    const VSLive live = {.online = VS_ONLINE_NO};
    char ranks[] = "POWER=5,ARMOR", arcana[] = "44", card[] = "4x";
    assert(vsRunPowerUps(&live, (char *[]){ranks}, &result) == VS_INVALID);
    assert(vsRunArcana(&live, (char *[]){arcana}, &result) == VS_INVALID);
    assert(vsRunArcana(&live, (char *[]){card}, &result) == VS_INVALID);

    /* Every effect at its longest still fits one packet. */
    size_t longest = strlen("restore_preferences:gameSpeed=500");
    for (int i = 0; i < VS_TOGGLE_COUNT; ++i) longest += strlen(kVSToggleNames[i]) + 3;
    for (int i = 0; i < VS_MULTIPLIER_COUNT; ++i) longest += strlen(kVSMultipliers[i].name) + 7;
    assert(longest < 512);

    /* Output that does not fit is a failure, never a cut-off reading. */
    char small[8];
    VSText text = {.text = small, .capacity = sizeof(small)};
    vsPut(&text, "%s", "1234567");
    assert(!text.failed);
    vsPut(&text, "8");
    assert(text.failed && !strcmp(small, "1234567"));
}

#include "vs_managed_game.h"

static VSResult act(const VSLive *live, VSCommandRun command, const char *argument, int expected) {
    char text[64];
    VSResult result = {0};
    snprintf(text, sizeof(text), "%s", argument);
    assert(command(live, (char *[]){text}, &result) == expected);
    return result;
}

/* A call that returns is not yet an effect: the game's own record decides. */
static void test_action_receipts(void) {
    static const struct { VSCommandRun run; const char *argument; } actions[] = {
        {vsRunAction, "openMerchant"}, {vsRunAction, "openArcanaSelection"}, {vsRunAction, "openSurvarotSelection"},
        {vsRunAction, "triggerVacuum"}, {vsRunAction, "clearEnemies"}, {vsRunAction, "triggerGoldFever"},
        {vsRunAction, "triggerGoldFinger"}, {vsRunPickup, "ROAST"}, {vsRunTreasure, "normal"},
        {vsRunTreasure, "evolution"}, {vsRunEvent, "CANDYBOX"}, {vsRunEvent, "GOLD_FEVER"},
        {vsRunEvent, "LIGHT_SOURCES"}, {vsRunEvent, "PANIC_TIME"},
    };
    for (size_t i = 0; i < sizeof(actions) / sizeof(*actions); ++i) {
        VSLive live = startGame();
        VSResult result = act(&live, actions[i].run, actions[i].argument, VS_DONE);
        assert(result.started && !result.confirmed);
        gameWorks = true;
        result = act(&live, actions[i].run, actions[i].argument, VS_DONE);
        assert(result.started && result.confirmed);
    }

    VSLive live = startGame();
    gameWorks = game.dropsCoins = true;
    assert(act(&live, vsRunPickup, "ROAST", VS_DONE).confirmed);

    /* Without its record an action still runs, and stays unconfirmed. */
    vsField.gmScreens = NULL;
    VSResult result = act(&live, vsRunAction, "openMerchant", VS_DONE);
    assert(result.started && !result.confirmed && game.screens->cells[LIST_SIZE].whole == 1);

    live = startGame();
    gameWorks = gameThrows = true;
    result = act(&live, vsRunAction, "triggerVacuum", VS_DONE);
    assert(result.started && !result.confirmed);
}

static VSResult removeWeapon(const VSLive *live, const char *index, int expected) {
    char kind[] = "weapon", at[4], name[] = "WHIP";
    VSResult result = {0};
    snprintf(at, sizeof(at), "%s", index);
    assert(vsRunRemove(live, (char *[]){kind, at, name}, &result) == expected);
    return result;
}

/* The game removes by type, so only the first of two whips can be removed. */
static void test_removal(void) {
    VSLive live = startGame();
    Object *list = game.weapons->cells[0].object;
    Object *second = list->cells[LIST_ITEMS].object->cells[ARRAY_ITEMS + 1].object;
    assert(!removeWeapon(&live, "1", VS_REFUSED).started && list->cells[LIST_SIZE].whole == 2);
    VSResult result = removeWeapon(&live, "0", VS_DONE);
    assert(result.started && !result.confirmed);
    gameWorks = true;
    assert(removeWeapon(&live, "0", VS_DONE).confirmed);
    assert(list->cells[LIST_SIZE].whole == 1 && list->cells[LIST_ITEMS].object->cells[ARRAY_ITEMS].object == second);
}

static VSResult setValue(const VSLive *live, const char *field, const char *number, int expected) {
    char id[16], text[16];
    VSResult result = {0};
    snprintf(id, sizeof(id), "%s", field);
    snprintf(text, sizeof(text), "%s", number);
    assert(vsRunRunValue(live, (char *[]){id, text}, &result) == expected);
    return result;
}

static double readRunValue(const VSLive *live, const char *field) {
    for (int i = 0; i < VS_RUN_VALUES; ++i) {
        VSValue value;
        double shown = 0;
        if (strcmp(kVSRunValues[i].id, field)) continue;
        assert(vsFindValue(live, &kVSRunValues[i], &value) && vsObservedValue(&kVSRunValues[i], &value, &shown));
        return shown;
    }
    assert(!"unknown value");
    return 0;
}

/* Two ranks and a character bonus took the base of 30 to 93.75, as the game
 * shows on its pause screen, while the stat reads 1.5. */
static void test_magnet(void) {
    VSLive live = startGame();
    gameWorks = true;
    game.bonus->cells[0].single = 1.5f;
    game.radius->cells[0].single = 93.75f;
    game.radius->cells[1].single = 2;
    resizeZone(live.character, NULL);
    assert(approx((float)readRunValue(&live, "magnet"), 95.75f));
    VSResult result = setValue(&live, "magnet", "200", VS_DONE);
    assert(result.started && result.confirmed && readRunValue(&live, "magnet") == 200);
    /* The body uses game units (1/100), and the Golden Egg share is untouched. */
    assert(game.body->cells[1].single == 2 && game.radius->cells[0].single == 198 && game.radius->cells[1].single == 2);
    assert(game.bonus->cells[0].single == 1.5f);

    /* A returning UpdateMagnet that never changed the body is not a receipt. */
    gameWorks = false;
    result = setValue(&live, "magnet", "100", VS_DONE);
    assert(result.started && !result.confirmed && game.radius->cells[0].single == 98);
    assert(readRunValue(&live, "magnet") == 200);
    gameWorks = true;

    /* The effective range can only prove the same physical body. */
    game.replaceMagnetBody = true;
    result = setValue(&live, "magnet", "100", VS_DONE);
    assert(result.started && !result.confirmed && readRunValue(&live, "magnet") == 100);
    game.replaceMagnetBody = false;
    assert(setValue(&live, "magnet", "200", VS_DONE).confirmed);

    /* A stale numeric radius without an actual circle cannot prove a receipt. */
    game.body->cells[0].flag = 0;
    gameWorks = false;
    result = setValue(&live, "magnet", "200", VS_DONE);
    assert(result.started && !result.confirmed);
    gameWorks = true;
    assert(setValue(&live, "magnet", "200", VS_DONE).confirmed);

    /* Without the body or the zone there is nothing to change. */
    game.zone->cells[1].object = NULL;
    assert(!setValue(&live, "magnet", "100", VS_REFUSED).started && game.radius->cells[0].single == 198);
    game.zone->cells[1].object = game.body;
    game.character->cells[1].object = NULL;
    assert(!setValue(&live, "magnet", "100", VS_REFUSED).started && game.body->cells[1].single == 2);

    /* Every other stat takes effect where it is kept. */
    assert(setValue(&live, "might", "2", VS_DONE).confirmed && game.stats->cells[1].object->cells[0].single == 2);
    assert(game.body->cells[1].single == 2);
}

/* The kill count is a whole number that the config keeps beside the run's Coins. */
static void test_kills(void) {
    const VSLive live = startGame();
    game.config->cells[3].whole = 40;
    assert(readRunValue(&live, "kills") == 40);
    assert(setValue(&live, "kills", "999999999", VS_DONE).confirmed && game.config->cells[3].whole == 999999999);
    assert(!setValue(&live, "kills", "1.5", VS_INVALID).started && readRunValue(&live, "kills") == 999999999);
}

static VSResult addEggs(const VSLive *live, float before, const char *amount, int expected) {
    char character[] = "ANTONIO", text[16];
    VSResult result = {0};
    snprintf(text, sizeof(text), "%s", amount);
    game.eggCount = before;
    assert(vsRunAddEggs(live, (char *[]){character, text}, &result) == expected);
    return result;
}

static void test_eggs(void) {
    const VSLive live = startGame();
    assert(addEggs(&live, 0, "5", VS_DONE).confirmed && game.eggCount == 5);
    assert(addEggs(&live, 1.5f, "1", VS_DONE).confirmed && game.eggCount == 2.5f);
    /* The next whole number has no single-precision value. */
    assert(!addEggs(&live, 16777216, "1", VS_REFUSED).started && game.eggCount == 16777216);
    assert(!addEggs(&live, 1e20f, "1", VS_REFUSED).started);
    game.eggGain = 2;
    assert(!addEggs(&live, 0, "5", VS_DONE).confirmed);
    game.eggGain = 0;
    assert(!addEggs(&live, 3, "5", VS_DONE).confirmed);
}

/* A weapon and an item share one name, and each has its own list. */
static void test_collection(void) {
    const struct { const char *entry; int expected, weapons, items; } cases[] = {
        {"ItemType.SHARED", VS_DONE, 0, 1}, {"WeaponType.SHARED", VS_DONE, 1, 0}, {"ItemType.WHIP", VS_REFUSED, 0, 0},
        {"SHARED", VS_INVALID, 0, 0}, {"StageType.SHARED", VS_INVALID, 0, 0},
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(*cases); ++i) {
        const VSLive live = startGame();
        gameWorks = true;
        char group[] = "collection", entry[32];
        VSResult result = {0};
        snprintf(entry, sizeof(entry), "%s", cases[i].entry);
        assert(vsRunUnlock(&live, (char *[]){group, entry}, &result) == cases[i].expected);
        assert(result.confirmed == (cases[i].expected == VS_DONE));
        assert(game.config->cells[0].object->cells[LIST_SIZE].whole == cases[i].weapons);
        assert(game.config->cells[1].object->cells[LIST_SIZE].whole == cases[i].items);
    }
}
#endif

int main(void) {
    test_speed_state_machine();
    test_effects();
    test_stage_clock();
#if defined(__APPLE__) && defined(__arm64__)
    test_commands();
    test_action_receipts();
    test_removal();
    test_magnet();
    test_kills();
    test_eggs();
    test_collection();
#endif
    puts("vampire_survivors_native_runtime_ok");
    return 0;
}
