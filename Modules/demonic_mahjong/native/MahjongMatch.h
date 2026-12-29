#ifndef MGT_MAHJONG_MATCH_H
#define MGT_MAHJONG_MATCH_H
#include "MahjongManaged.h"
#include <stdio.h>
#include <inttypes.h>
#include <stdlib.h>
#include <stdatomic.h>

// All references are reacquired through SceneHelper on the Unity main thread.
// These are observations of specific game fields, not evidence that a write,
// scoring callback or action can be invoked. Never cache a scene object.
typedef struct {
    bool present;
    int32_t value;
} MatchInt;
typedef struct {
    bool present;
    char value[40]; // signed 96-bit integer with at most 28 decimal places
} MatchDecimal;
typedef struct {
    OwnerObservation owner;
    int32_t sceneInstance;
    bool roundEndedKnown, roundEnded, canForceWin;
    MatchInt playerInstance, statisticsInstance, scoreboardInstance;
    MatchInt health, maxHealth, soul, maxSoul;
    MatchInt turnCount, openingSwapsLeft, drawsLeft, drawsTotal, fetchNumber;
    MatchInt huSlotCursor, winSlots, winsRemaining;
    char drawOwner[33], scoreOwner[33], winOwner[33], healthOwner[33], soulOwner[33];
    MatchDecimal playerScore, opponentScore, statisticsPlayerScore, statisticsOpponentScore;
} MahjongMatchObservation;

static struct {
    bool ready;
    Class *scene, *player, *stats, *scoreboard, *hp, *soul, *hand, *swap, *draws, *hu, *decimal, *huListType;
    Field *instance, *scenePlayer, *sceneStats, *sceneBoard, *roundEnded, *battleSeed;
    Field *playerHP, *playerSoul, *playerHand, *playerSwap, *playerHu;
    Field *hpValue, *hpMax, *soulValue, *soulMax;
    Field *turnCount, *statsPlayer, *statsOpponent, *boardPlayer, *boardOpponent;
    Field *initSwaps, *drawOwner, *swapDrawOwner, *drawsLeft, *drawsTotal, *fetchNumber, *huCursor;
    Field *swapHu, *huList, *huListSize;
    Field *decimalFlags, *decimalHigh, *decimalLow, *decimalMiddle;
    const Method *addDraws, *addPlayerScore, *setOpponentScore, *decimalFromInt64, *decimalSubtract, *changeWinSlots, *forceWin, *decimalCompare;
} matchAPI;

static bool bindMatch(const Image *game, const Image *core) {
    matchAPI.ready = false;
#define MATCH_CLASS(name,ns,type) matchAPI.name = managed.class_from_name(game, ns, type)
    MATCH_CLASS(scene, "MaJiang.PlayMaJiang", "SceneHelper");
    MATCH_CLASS(player, "MaJiang.PlayMaJiang.Player", "PlayerManager");
    MATCH_CLASS(stats, "MaJiang.PlayMaJiang", "InRoundStatistics");
    MATCH_CLASS(scoreboard, "MaJiang.PlayMaJiang.UI.ScoreBarComp", "ScoreBoard");
    MATCH_CLASS(hp, "MaJiang.PlayMaJiang.UI", "PlayerHp");
    MATCH_CLASS(soul, "MaJiang.PlayMaJiang.UI", "PlayerSoul");
    MATCH_CLASS(hand, "MaJiang.PlayMaJiang.Player", "PlayerHandPaiMianContainer");
    MATCH_CLASS(swap, "MaJiang.PlayMaJiang.Player", "PlayerSwapPaiMianContainer");
    MATCH_CLASS(draws, "MaJiang.PlayMaJiang.Player", "PlayerSwapPaiLeftCount");
    MATCH_CLASS(hu, "MaJiang.PlayMaJiang.Player.HuPai", "HuPaiSlots");
#undef MATCH_CLASS
    matchAPI.decimal = managed.class_from_name(core, "System", "Decimal");
    Class *classes[] = {matchAPI.scene, matchAPI.player, matchAPI.stats, matchAPI.scoreboard, matchAPI.hp,
        matchAPI.soul, matchAPI.hand, matchAPI.swap, matchAPI.draws, matchAPI.hu};
    for (size_t i = 0; i < sizeof(classes) / sizeof(*classes); i++)
        if (!classes[i] || !managed.class_is_assignable_from(api.unityObject, classes[i]))
            return false;
    if (!matchAPI.decimal || !managed.class_is_valuetype(matchAPI.decimal)) return false;
#define MATCH_FIELD(field,owner,name,type) matchAPI.field = typedField(matchAPI.owner, name, matchAPI.type, false)
#define MATCH_INT(field,owner,name) matchAPI.field = typedField(matchAPI.owner, name, api.integer, false)
    matchAPI.instance = typedField(matchAPI.scene, "<Instance>k__BackingField", matchAPI.scene, true);
    MATCH_FIELD(scenePlayer, scene, "<PlayerManager>k__BackingField", player);
    MATCH_FIELD(sceneStats, scene, "<InRoundStatistics>k__BackingField", stats);
    MATCH_FIELD(sceneBoard, scene, "_scoreBoard", scoreboard);
    matchAPI.roundEnded = typedField(matchAPI.scene, "_roundEnded", api.boolean, false);
    MATCH_FIELD(playerHP, player, "_playerHp", hp);
    MATCH_FIELD(playerSoul, player, "<PlayerSoul>k__BackingField", soul);
    MATCH_FIELD(playerHand, player, "<PlayerHandPaiMianContainer>k__BackingField", hand);
    MATCH_FIELD(playerSwap, player, "<PlayerSwapPaiMianContainer>k__BackingField", swap);
    MATCH_FIELD(playerHu, player, "<HuPaiSlots>k__BackingField", hu);
    MATCH_INT(battleSeed, scene, "<BattleSeed>k__BackingField");
    MATCH_INT(hpValue, hp, "<Hp>k__BackingField");
    MATCH_INT(hpMax, hp, "hpMax");
    MATCH_INT(soulValue, soul, "_currentSoul");
    MATCH_INT(soulMax, soul, "maxSoul");
    MATCH_INT(turnCount, stats, "TurnCount");
    MATCH_FIELD(statsPlayer, stats, "_playerScore", decimal);
    MATCH_FIELD(statsOpponent, stats, "_aiScore", decimal);
    MATCH_FIELD(boardPlayer, scoreboard, "<PlayerScore>k__BackingField", decimal);
    MATCH_FIELD(boardOpponent, scoreboard, "<AIScore>k__BackingField", decimal);
    MATCH_INT(initSwaps, hand, "_initSwapLeftCount");
    MATCH_FIELD(drawOwner, stats, "playerSwapPaiLeftCount", draws);
    MATCH_FIELD(swapDrawOwner, swap, "_playerSwapPaiLeftCount", draws);
    MATCH_INT(drawsLeft, draws, "<SwapPaiLeftCount>k__BackingField");
    MATCH_INT(drawsTotal, draws, "_totalCount");
    MATCH_INT(fetchNumber, swap, "<CanFetchNumber>k__BackingField");
    MATCH_INT(huCursor, hu, "_huPaiSlotIndex");
    MATCH_FIELD(swapHu, swap, "_huPaiSlots", hu);
    matchAPI.huListSize = NULL;
    matchAPI.huList = managed.class_get_field_from_name(matchAPI.hu, "_huPaiSlots");
    matchAPI.huListType = matchAPI.huList ? managed.class_from_type(managed.field_get_type(matchAPI.huList)) : NULL;
    if (matchAPI.huListType && !managed.class_is_valuetype(matchAPI.huListType) &&
        typedField(matchAPI.hu, "_huPaiSlots", matchAPI.huListType, false) == matchAPI.huList)
        matchAPI.huListSize = typedField(matchAPI.huListType, "_size", api.integer, false);
    MATCH_INT(decimalFlags, decimal, "flags");
    MATCH_INT(decimalHigh, decimal, "hi");
    MATCH_INT(decimalLow, decimal, "lo");
    MATCH_INT(decimalMiddle, decimal, "mid");
    Class *empty = managed.class_from_name(core, "System", "Void");
    matchAPI.addDraws = signature(matchAPI.draws, "AddLeftCount", false, empty, 2,
        (Class *[]){api.integer, api.boolean});
    Class *int64 = managed.class_from_name(core, "System", "Int64");
    matchAPI.addPlayerScore = signature(matchAPI.scoreboard, "AddPlayerScore", false, empty, 1, (Class *[]){matchAPI.decimal});
    matchAPI.setOpponentScore = signature(matchAPI.scoreboard, "ForceSetAIScore", false, empty, 1, (Class *[]){matchAPI.decimal});
    matchAPI.decimalFromInt64 = signature(matchAPI.decimal, "op_Implicit", true, matchAPI.decimal, 1, (Class *[]){int64});
    matchAPI.decimalSubtract = signature(matchAPI.decimal, "op_Subtraction", true, matchAPI.decimal, 2,
        (Class *[]){matchAPI.decimal, matchAPI.decimal});
    matchAPI.changeWinSlots = signature(matchAPI.hu, "DynamicChangeSlotsCountDelta", false, empty, 1,
        (Class *[]){api.integer});
    matchAPI.forceWin = getter(matchAPI.scene, "DebugForceWin", false, empty);
    matchAPI.decimalCompare = signature(matchAPI.decimal, "Compare", true, api.integer, 2,
        (Class *[]){matchAPI.decimal, matchAPI.decimal});
#undef MATCH_INT
#undef MATCH_FIELD
    matchAPI.ready = matchAPI.instance && matchAPI.scenePlayer && matchAPI.sceneStats && matchAPI.sceneBoard && matchAPI.roundEnded;
    return matchAPI.ready;
}

// Decimal's native fields are resolved as exact managed Int32 metadata,
// never reinterpreted as binary floating point or assumed object offsets.
static bool matchDecimalText(uint32_t flags, uint32_t hi, uint32_t lo, uint32_t mid, char out[40]) {
    unsigned scale = (flags >> 16) & 0xff;
    if ((flags & UINT32_C(0x7f00ffff)) || scale > 28) return false;
    unsigned __int128 magnitude = ((unsigned __int128)hi << 64) | ((uint64_t)mid << 32) | lo;
    char rev[29];
    size_t n = 0;
    do {
        rev[n++] = (char)('0' + magnitude % 10);
        magnitude /= 10;
    } while (magnitude);
    size_t pos = 0;
    if ((flags >> 31) && (n != 1 || rev[0] != '0')) out[pos++] = '-';
    // Expand leading zeroes before the decimal separator. No precision is lost.
    size_t digits = n > scale ? n : scale + 1;
    while (digits) {
        if (digits == scale) out[pos++] = '.';
        --digits;
        out[pos++] = digits < n ? rev[digits] : '0';
    }
    out[pos] = 0;
    return true;
}

static MatchInt matchReadInt(Object *owner, Field *field) {
    MatchInt r = {0};
    if (!owner || !field) return r;
    managed.field_get_value(owner, field, &r.value);
    r.present = true;
    return r;
}
static MatchDecimal matchReadDecimal(Object *owner, Field *field) {
    MatchDecimal r = {0};
    if (!owner || !field || !matchAPI.decimalFlags || !matchAPI.decimalHigh ||
        !matchAPI.decimalLow || !matchAPI.decimalMiddle) return r;
    Object *box = managed.field_get_value_object(field, owner);
    if (!isObject(box, matchAPI.decimal)) return r;
    uint32_t flags, hi, lo, mid;
    managed.field_get_value(box, matchAPI.decimalFlags, &flags);
    managed.field_get_value(box, matchAPI.decimalHigh, &hi);
    managed.field_get_value(box, matchAPI.decimalLow, &lo);
    managed.field_get_value(box, matchAPI.decimalMiddle, &mid);
    r.present = matchDecimalText(flags, hi, lo, mid, r.value);
    return r;
}
static Object *matchChild(Object *owner, Field *field, Class *type, MatchInt *instance) {
    Object *child;
    int32_t id = 0;
    if (!objectField(owner, field, type, &child) || unityIdentity(child, type, &id) != OWNER_PRESENT) return NULL;
    if (instance) *instance = (MatchInt){true, id};
    return child;
}
static bool matchCurrentField(Object *owner, Field *field, Class *type, Object *expected) {
    Object *now;
    return objectField(owner, field, type, &now) && now == expected;
}
enum { MATCH_OWNER_MAX_REFS = 10 };
typedef struct {
    Object *refs[MATCH_OWNER_MAX_REFS]; // only for this synchronous main-thread command
    size_t count;
    uint64_t seed;
} MatchOwner;
typedef MatchOwner MatchDrawOwner;
typedef MatchOwner MatchScoreOwner;
typedef MatchOwner MatchWinOwner;
typedef struct { MatchDrawOwner draw; MatchScoreOwner score; MatchWinOwner win; } MatchOwners;

typedef struct {
    uintptr_t refs[MATCH_OWNER_MAX_REFS];
    size_t count;
    uint64_t seed, runEpoch;
    char token[33];
} MatchBinding;
// One actual GameMapMgr New Game event, shared by every run-local owner.
// Profile/save-only settings deliberately keep their existing lifetime.
static _Atomic uint64_t nativeRunGeneration;
static bool nativeRunEpochReady;
static bool nativeRunEpochIsReady(void){return nativeRunEpochReady;}
static uint64_t nativeRunEpoch(void){return atomic_load_explicit(&nativeRunGeneration,memory_order_acquire);}
static void noteNativeNewRun(void){atomic_fetch_add_explicit(&nativeRunGeneration,1,memory_order_acq_rel);}
static MatchBinding drawBinding, scoreBinding, winBinding;
static void clearMatchBinding(MatchBinding *binding) {
    for (size_t i = 0; i < binding->count; ++i)
        if (binding->refs[i]) managed.gchandle_free(binding->refs[i]);
    memset(binding, 0, sizeof(*binding));
}
static bool sameMatchBinding(MatchBinding *binding, MatchOwner owner) {
    if (!binding->token[0] || binding->seed != owner.seed || binding->count != owner.count) return false;
    for (size_t i = 0; i < owner.count; ++i)
        if (!owner.refs[i] || !binding->refs[i] || managed.gchandle_get_target(binding->refs[i]) != owner.refs[i])
            return false;
    return true;
}
static bool bindMatchOwner(MatchBinding *binding, MatchOwner owner) {
    if (sameMatchBinding(binding, owner)) return true;
    clearMatchBinding(binding);
    binding->count = owner.count;
    for (size_t i = 0; i < owner.count; ++i) {
        if (!owner.refs[i] || !(binding->refs[i] = managed.gchandle_new_weakref(owner.refs[i], false))) {
            clearMatchBinding(binding);
            return false;
        }
    }
    binding->seed = owner.seed;
    uint64_t nonce[2];
    arc4random_buf(nonce, sizeof(nonce));
    snprintf(binding->token, sizeof(binding->token), "%016" PRIx64 "%016" PRIx64, nonce[0], nonce[1]);
    return true;
}
static bool sameRunBinding(MatchBinding *binding,MatchOwner owner) {
    return binding->runEpoch==nativeRunEpoch()&&sameMatchBinding(binding,owner);
}
static bool bindRunOwner(MatchBinding *binding,MatchOwner owner) {
    uint64_t epoch=nativeRunEpoch();
    if(binding->runEpoch!=epoch)clearMatchBinding(binding);
    if(!bindMatchOwner(binding,owner))return false;
    if(epoch!=nativeRunEpoch()){clearMatchBinding(binding);return false;}
    binding->runEpoch=epoch;
    return true;
}
static void clearDrawBinding(void) { clearMatchBinding(&drawBinding); }
static void clearScoreBinding(void) { clearMatchBinding(&scoreBinding); }
static void clearWinBinding(void) { clearMatchBinding(&winBinding); }
static bool sameWinBinding(MatchWinOwner owner) { return sameMatchBinding(&winBinding, owner); }
static bool sameDrawBinding(MatchDrawOwner owner) { return sameMatchBinding(&drawBinding, owner); }
static bool sameScoreBinding(MatchScoreOwner owner) { return sameMatchBinding(&scoreBinding, owner); }
static uint64_t matchSaveSeed(int32_t battle, int32_t slot) {
    return ((uint64_t)(uint32_t)battle<<32) | (uint32_t)slot;
}
static bool observeMatchOwner(MahjongMatchObservation *out, MatchOwners *owners) {
    *owners = (MatchOwners){0};
    *out = (MahjongMatchObservation){0};
    if (!matchAPI.ready || !managed.thread_current()) return false;
    Object *scene;
    if (!staticObject(matchAPI.scene, matchAPI.instance, matchAPI.scene, &scene)) return true;
    out->owner = unityIdentity(scene, matchAPI.scene, &out->sceneInstance);
    if (out->owner != OWNER_PRESENT) return true;
    uint8_t ended;
    managed.field_get_value(scene, matchAPI.roundEnded, &ended);
    out->roundEndedKnown = true;
    out->roundEnded = ended != 0;
    MatchInt seed = matchReadInt(scene, matchAPI.battleSeed);
    Object *stats = matchChild(scene, matchAPI.sceneStats, matchAPI.stats, &out->statisticsInstance);
    Object *board = matchChild(scene, matchAPI.sceneBoard, matchAPI.scoreboard, &out->scoreboardInstance);
    Object *player = matchChild(scene, matchAPI.scenePlayer, matchAPI.player, &out->playerInstance);
    if (stats) {
        out->turnCount = matchReadInt(stats, matchAPI.turnCount);
        out->statisticsPlayerScore = matchReadDecimal(stats, matchAPI.statsPlayer);
        out->statisticsOpponentScore = matchReadDecimal(stats, matchAPI.statsOpponent);
    }
    if (board) {
        out->playerScore = matchReadDecimal(board, matchAPI.boardPlayer);
        out->opponentScore = matchReadDecimal(board, matchAPI.boardOpponent);
    }
    Object *hp = matchChild(player, matchAPI.playerHP, matchAPI.hp, NULL);
    Object *soul = matchChild(player, matchAPI.playerSoul, matchAPI.soul, NULL);
    Object *hand = matchChild(player, matchAPI.playerHand, matchAPI.hand, NULL);
    Object *swap = matchChild(player, matchAPI.playerSwap, matchAPI.swap, NULL);
    Object *draws = matchChild(stats, matchAPI.drawOwner, matchAPI.draws, NULL);
    Object *swapDraws = matchChild(swap, matchAPI.swapDrawOwner, matchAPI.draws, NULL);
    Object *hu = matchChild(player, matchAPI.playerHu, matchAPI.hu, NULL);
    out->health = matchReadInt(hp, matchAPI.hpValue);
    out->maxHealth = matchReadInt(hp, matchAPI.hpMax);
    out->soul = matchReadInt(soul, matchAPI.soulValue);
    out->maxSoul = matchReadInt(soul, matchAPI.soulMax);
    out->openingSwapsLeft = matchReadInt(hand, matchAPI.initSwaps);
    out->fetchNumber = matchReadInt(swap, matchAPI.fetchNumber);
    // Both scene-statistics and active swap-container fields must identify the
    // same counter before reporting it as current. No guessing from a stale UI.
    if (draws && draws == swapDraws) {
        out->drawsLeft = matchReadInt(draws, matchAPI.drawsLeft);
        out->drawsTotal = matchReadInt(draws, matchAPI.drawsTotal);
    }
    out->huSlotCursor = matchReadInt(hu, matchAPI.huCursor);
    Object *huList = NULL;
    if (hu && matchCurrentField(swap, matchAPI.swapHu, matchAPI.hu, hu) && matchAPI.huListSize &&
        objectField(hu, matchAPI.huList, matchAPI.huListType, &huList)) {
        MatchInt total = matchReadInt(huList, matchAPI.huListSize);
        if (total.present && out->huSlotCursor.present && out->huSlotCursor.value >= 0 &&
            total.value >= out->huSlotCursor.value) {
            out->winSlots = total;
            out->winsRemaining = (MatchInt){true, total.value - out->huSlotCursor.value};
        }
    }
    // All game-specific accesses above are backing-field reads; verify the
    // primary root and exact child references before projecting observations.
    Object *current;
    int32_t sceneID = 0;
    uint8_t endedAgain;
    managed.field_get_value(scene, matchAPI.roundEnded, &endedAgain);
    if (!staticObject(matchAPI.scene, matchAPI.instance, matchAPI.scene, &current) || current != scene ||
        unityIdentity(current, matchAPI.scene, &sceneID) != OWNER_PRESENT || sceneID != out->sceneInstance ||
        endedAgain != ended ||
        (stats && !matchCurrentField(scene, matchAPI.sceneStats, matchAPI.stats, stats)) ||
        (player && !matchCurrentField(scene, matchAPI.scenePlayer, matchAPI.player, player)) ||
        (board && !matchCurrentField(scene, matchAPI.sceneBoard, matchAPI.scoreboard, board))) {
        *out = (MahjongMatchObservation){0};
        return true;
    }
    if (hp && !matchCurrentField(player, matchAPI.playerHP, matchAPI.hp, hp))
        out->health.present = out->maxHealth.present = false;
    if (soul && !matchCurrentField(player, matchAPI.playerSoul, matchAPI.soul, soul))
        out->soul.present = out->maxSoul.present = false;
    if (hand && !matchCurrentField(player, matchAPI.playerHand, matchAPI.hand, hand))
        out->openingSwapsLeft.present = false;
    if (swap && !matchCurrentField(player, matchAPI.playerSwap, matchAPI.swap, swap)) {
        out->fetchNumber.present = out->drawsLeft.present = out->drawsTotal.present = false;
    }
    if (draws && (!matchCurrentField(stats, matchAPI.drawOwner, matchAPI.draws, draws) ||
                  !matchCurrentField(swap, matchAPI.swapDrawOwner, matchAPI.draws, draws)))
        out->drawsLeft.present = out->drawsTotal.present = false;
    if (hu && !matchCurrentField(player, matchAPI.playerHu, matchAPI.hu, hu))
        out->huSlotCursor.present = out->winSlots.present = out->winsRemaining.present = false;
    if (out->winSlots.present &&
        (!matchCurrentField(player, matchAPI.playerSwap, matchAPI.swap, swap) ||
         !matchCurrentField(swap, matchAPI.swapHu, matchAPI.hu, hu) ||
         !matchCurrentField(hu, matchAPI.huList, matchAPI.huListType, huList)))
        out->winSlots.present = out->winsRemaining.present = false;
    MatchInt seedAgain = matchReadInt(scene, matchAPI.battleSeed);
    Object *manager,*saver,*gameSaver;
    int32_t slot;
    if (!out->roundEnded && seed.present && seedAgain.present && seed.value == seedAgain.value &&
        currentNativeSave(&manager,&saver,&gameSaver,&slot)) {
        uint64_t ownerSeed=matchSaveSeed(seed.value,slot);
        if (out->drawsLeft.present && out->drawsTotal.present)
            owners->draw = (MatchDrawOwner){{scene, player, stats, swap, draws, manager, saver, gameSaver}, 8, ownerSeed};
        if (player && stats && board && out->playerScore.present && out->opponentScore.present)
            owners->score = (MatchScoreOwner){{scene, player, stats, board, manager, saver, gameSaver}, 7, ownerSeed};
        if (out->winSlots.present && out->winsRemaining.present)
            owners->win = (MatchWinOwner){{scene, player, swap, hu, huList, manager, saver, gameSaver}, 8, ownerSeed};
    }
    return true;
}
// DebugForceWin first neutralizes the opponent, then adds exactly one
// Decimal point to the player. Avoid the known partial write when the score
// has already saturated at Decimal.MaxValue through ordinary scoring.
static bool forceWinScoreAdmissible(MatchDecimal player) {
    return player.present && strcmp(player.value,"79228162514264337593543950335")!=0;
}
static bool observeMatch(MahjongMatchObservation *out) {
    MatchOwners owners;
    bool ok = observeMatchOwner(out, &owners);
    if (ok && matchAPI.addDraws && owners.draw.count && bindMatchOwner(&drawBinding, owners.draw))
        memcpy(out->drawOwner, drawBinding.token, sizeof(out->drawOwner));
    else
        clearDrawBinding();
    if (ok && matchAPI.addPlayerScore && matchAPI.setOpponentScore && matchAPI.decimalFromInt64 &&
        matchAPI.decimalSubtract && owners.score.count && bindMatchOwner(&scoreBinding, owners.score))
        memcpy(out->scoreOwner, scoreBinding.token, sizeof(out->scoreOwner));
    else
        clearScoreBinding();
    out->canForceWin = out->scoreOwner[0] && matchAPI.forceWin && matchAPI.decimalCompare && forceWinScoreAdmissible(out->playerScore);
    if (ok && matchAPI.changeWinSlots && owners.win.count && bindMatchOwner(&winBinding, owners.win))
        memcpy(out->winOwner, winBinding.token, sizeof(out->winOwner));
    else
        clearWinBinding();
    return ok;
}

static const char *matchJSONInt(MatchInt r, char text[24]) {
    if (!r.present) return "null";
    snprintf(text, 24, "%d", r.value);
    return text;
}
static const char *matchJSONDecimal(MatchDecimal r, char text[42]) {
    if (!r.present) return "null";
    snprintf(text, 42, "\"%s\"", r.value);
    return text;
}
static int formatMatch(const MahjongMatchObservation *r, char *text, size_t capacity) {
    char i[16][24], d[4][42], ownerText[36] = "null", scoreText[36] = "null", winText[36] = "null";
    char healthText[36] = "null", soulText[36] = "null";
    if (r->drawOwner[0]) snprintf(ownerText, sizeof(ownerText), "\"%s\"", r->drawOwner);
    if (r->scoreOwner[0]) snprintf(scoreText, sizeof(scoreText), "\"%s\"", r->scoreOwner);
    if (r->winOwner[0]) snprintf(winText, sizeof(winText), "\"%s\"", r->winOwner);
    if (r->healthOwner[0]) snprintf(healthText, sizeof(healthText), "\"%s\"", r->healthOwner);
    if (r->soulOwner[0]) snprintf(soulText, sizeof(soulText), "\"%s\"", r->soulOwner);
    return snprintf(text, capacity,
        "{\"ownerObservation\":\"%s\",\"sceneInstance\":%s,\"roundEnded\":%s,\"canForceWin\":%s,"
        "\"playerInstance\":%s,\"statisticsInstance\":%s,\"scoreboardInstance\":%s,"
        "\"health\":%s,\"maxHealth\":%s,\"soul\":%s,\"maxSoul\":%s,\"healthOwner\":%s,\"soulOwner\":%s,"
        "\"turnCount\":%s,\"openingSwapsLeft\":%s,\"drawsLeft\":%s,\"drawsTotal\":%s,"
        "\"fetchNumber\":%s,\"huSlotCursor\":%s,\"drawOwner\":%s,\"scoreOwner\":%s,\"winOwner\":%s,\"winSlots\":%s,\"winsRemaining\":%s,\"playerScore\":%s,\"opponentScore\":%s,"
        "\"statisticsPlayerScore\":%s,\"statisticsOpponentScore\":%s}",
        ownerObservationName(r->owner),
        matchJSONInt((MatchInt){r->owner == OWNER_PRESENT, r->sceneInstance}, i[0]),
        r->roundEndedKnown ? (r->roundEnded ? "true" : "false") : "null",
        r->canForceWin ? "true" : "false", matchJSONInt(r->playerInstance, i[1]), matchJSONInt(r->statisticsInstance, i[2]),
        matchJSONInt(r->scoreboardInstance, i[3]), matchJSONInt(r->health, i[4]),
        matchJSONInt(r->maxHealth, i[5]), matchJSONInt(r->soul, i[6]), matchJSONInt(r->maxSoul, i[7]), healthText, soulText,
        matchJSONInt(r->turnCount, i[8]), matchJSONInt(r->openingSwapsLeft, i[9]),
        matchJSONInt(r->drawsLeft, i[10]), matchJSONInt(r->drawsTotal, i[11]),
        matchJSONInt(r->fetchNumber, i[12]), matchJSONInt(r->huSlotCursor, i[13]), ownerText, scoreText, winText,
        matchJSONInt(r->winSlots, i[14]), matchJSONInt(r->winsRemaining, i[15]),
        matchJSONDecimal(r->playerScore, d[0]), matchJSONDecimal(r->opponentScore, d[1]),
        matchJSONDecimal(r->statisticsPlayerScore, d[2]), matchJSONDecimal(r->statisticsOpponentScore, d[3]));
}
#endif
