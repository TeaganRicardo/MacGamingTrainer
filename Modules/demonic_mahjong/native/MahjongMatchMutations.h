#ifndef MGT_MAHJONG_MATCH_MUTATIONS_H
#define MGT_MAHJONG_MATCH_MUTATIONS_H
#include "MahjongMatch.h"
#include <errno.h>

typedef struct {
    char owner[33];
    int32_t requested;
} MatchDrawRequest;
typedef enum { MATCH_NOT_STARTED, MATCH_CONFIRMED, MATCH_UNCONFIRMED } MatchOutcome;
static bool parseMatchDrawsLeft(const MGTMailboxRequest *request, MatchDrawRequest *out) {
    const unsigned char prefix[] = "match_draws_left:";
    size_t offset = sizeof(prefix)-1;
    if (request->length < offset + 34 || request->length >= offset + 45 ||
        memcmp(request->source, prefix, offset)) return false;
    char text[64];
    memcpy(text, request->source, request->length);
    text[request->length] = 0;
    if (strlen(text) != request->length) return false;
    char *owner = text + offset, *amount = owner + 33;
    if (owner[32] != ':') return false;
    for (size_t i = 0; i < 32; ++i)
        if (!((owner[i] >= '0' && owner[i] <= '9') || (owner[i] >= 'a' && owner[i] <= 'f'))) return false;
    memcpy(out->owner, owner, 32);
    out->owner[32] = 0;
    for (char *p = amount; *p; ++p)
        if (*p < '0' || *p > '9') return false;
    errno = 0;
    char *end;
    long long target = strtoll(amount, &end, 10);
    if (errno || *end || target < 0 || target > INT32_MAX) return false;
    out->requested = (int32_t)target;
    return true;
}

static MatchOutcome executeMatchDrawsLeft(MatchDrawRequest request, int32_t *actual, bool *hasActual) {
    MahjongMatchObservation before;
    MatchOwners owners;
    *hasActual = false;
    if (!matchAPI.addDraws || strcmp(drawBinding.token, request.owner) ||
        !observeMatchOwner(&before, &owners) || !sameDrawBinding(owners.draw) ||
        !before.drawsLeft.present || before.drawsLeft.value < 0 || !before.drawsTotal.present)
        return MATCH_NOT_STARTED;
    int32_t delta = request.requested - before.drawsLeft.value;
    if (!delta) {
        *actual = before.drawsLeft.value;
        *hasActual = true;
        return MATCH_CONFIRMED;
    }
    // Exact installed game method adds the delta to the live remaining
    // counter, refreshes the text, and dispatches the existing change event.
    // It does not edit the distinct total-count field.
    uint8_t needEffect = 0;
    Object *ignored;
    bool invoked = callChecked(matchAPI.addDraws, owners.draw.refs[4],
        (void *[]){&delta, &needEffect}, &ignored);
    MahjongMatchObservation after;
    MatchOwners next;
    *hasActual = observeMatchOwner(&after, &next) && sameDrawBinding(next.draw) && after.drawsLeft.present;
    if (*hasActual) *actual = after.drawsLeft.value;
    return invoked && *hasActual && *actual == request.requested &&
        after.drawsTotal.present && after.drawsTotal.value == before.drawsTotal.value ?
        MATCH_CONFIRMED : MATCH_UNCONFIRMED;
}
typedef struct {
    char owner[33];
    const char *side;
    bool player;
    int64_t requested;
} MatchScoreRequest;
static bool parseMatchScore(const MGTMailboxRequest *request, MatchScoreRequest *out) {
    const unsigned char prefix[] = "match_score:";
    size_t offset = sizeof(prefix)-1;
    if (request->length < offset + 41 || request->length >= 80 ||
        memcmp(request->source, prefix, offset)) return false;
    char text[80];
    memcpy(text, request->source, request->length);
    text[request->length] = 0;
    if (strlen(text) != request->length) return false;
    char *owner = text + offset, *side = owner + 33;
    if (owner[32] != ':') return false;
    for (size_t i = 0; i < 32; ++i)
        if (!((owner[i] >= '0' && owner[i] <= '9') || (owner[i] >= 'a' && owner[i] <= 'f'))) return false;
    memcpy(out->owner, owner, 32);
    out->owner[32] = 0;
    char *amount = strchr(side, ':');
    if (!amount || !amount[1]) return false;
    *amount++ = 0;
    if (!strcmp(side, "player")) { out->side = "player"; out->player = true; }
    else if (!strcmp(side, "opponent")) { out->side = "opponent"; out->player = false; }
    else return false;
    for (char *p = amount; *p; ++p)
        if (*p < '0' || *p > '9') return false;
    errno = 0;
    char *end;
    long long value = strtoll(amount, &end, 10);
    if (errno || *end || value < 0 || value > INT64_C(1000000000000000)) return false;
    out->requested = value;
    return true;
}
static bool matchScoreEquals(MatchDecimal reading, int64_t expected) {
    if (!reading.present) return false;
    char target[24];
    int n = snprintf(target, sizeof(target), "%" PRId64, expected);
    if (n <= 0 || strncmp(reading.value, target, (size_t)n)) return false;
    const char *tail = reading.value + n;
    if (!*tail) return true;
    if (*tail++ != '.') return false;
    while (*tail == '0') ++tail;
    return !*tail;
}
static void *matchDecimalValue(Object *box) {
    return isObject(box, matchAPI.decimal) ? managed.object_unbox(box) : NULL;
}
static MatchOutcome executeMatchScore(MatchScoreRequest request, MatchDecimal *actual) {
    MahjongMatchObservation before;
    MatchOwners owners;
    *actual = (MatchDecimal){0};
    if (!matchAPI.addPlayerScore || !matchAPI.setOpponentScore || !matchAPI.decimalFromInt64 ||
        !matchAPI.decimalSubtract || strcmp(scoreBinding.token, request.owner) ||
        !observeMatchOwner(&before, &owners) || !sameScoreBinding(owners.score))
        return MATCH_NOT_STARTED;
    MatchDecimal current = request.player ? before.playerScore : before.opponentScore;
    if (matchScoreEquals(current, request.requested)) {
        *actual = current;
        return MATCH_CONFIRMED;
    }
    Object *targetBox, *deltaBox;
    if (!callChecked(matchAPI.decimalFromInt64, NULL, (void *[]){&request.requested}, &targetBox))
        return MATCH_NOT_STARTED;
    void *target = matchDecimalValue(targetBox);
    if (!target) return MATCH_NOT_STARTED;
    void *argument = target;
    Object *board = owners.score.refs[3];
    if (request.player) {
        // The game's AddPlayerScore expects a Decimal delta, not a target.
        Object *currentBox = managed.field_get_value_object(matchAPI.boardPlayer, board);
        void *currentValue = matchDecimalValue(currentBox);
        if (!currentValue || !callChecked(matchAPI.decimalSubtract, NULL, (void *[]){target, currentValue}, &deltaBox) ||
            !(argument = matchDecimalValue(deltaBox))) return MATCH_NOT_STARTED;
    }
    Object *ignored;
    bool invoked = callChecked(request.player ? matchAPI.addPlayerScore : matchAPI.setOpponentScore,
        board, (void *[]){argument}, &ignored);
    MahjongMatchObservation after;
    MatchOwners next;
    if (observeMatchOwner(&after, &next) && sameScoreBinding(next.score))
        *actual = request.player ? after.playerScore : after.opponentScore;
    return invoked && matchScoreEquals(*actual, request.requested) ? MATCH_CONFIRMED : MATCH_UNCONFIRMED;
}
typedef MatchDrawRequest MatchWinRequest;
static bool parseMatchWinSlots(const MGTMailboxRequest *request, MatchWinRequest *out) {
    const unsigned char prefix[] = "match_win_slots:";
    size_t offset = sizeof(prefix)-1;
    if (request->length < offset + 34 || request->length > offset + 35 ||
        memcmp(request->source, prefix, offset)) return false;
    char text[64];
    memcpy(text, request->source, request->length);
    text[request->length] = 0;
    if (strlen(text) != request->length) return false;
    char *owner = text + offset, *amount = owner + 33;
    if (owner[32] != ':') return false;
    for (size_t i = 0; i < 32; ++i)
        if (!((owner[i] >= '0' && owner[i] <= '9') || (owner[i] >= 'a' && owner[i] <= 'f'))) return false;
    memcpy(out->owner, owner, 32);
    out->owner[32] = 0;
    for (char *p = amount; *p; ++p)
        if (*p < '0' || *p > '9') return false;
    out->requested = atoi(amount);
    return true;
}
static MatchOutcome executeMatchWinSlots(MatchWinRequest request, int32_t *actual, bool *hasActual) {
    MahjongMatchObservation before;
    MatchOwners owners;
    *hasActual = false;
    if (!matchAPI.changeWinSlots || strcmp(winBinding.token, request.owner) ||
        !observeMatchOwner(&before, &owners) || !sameWinBinding(owners.win) ||
        !before.winSlots.present || request.requested < before.huSlotCursor.value)
        return MATCH_NOT_STARTED;
    int32_t delta = request.requested - before.winSlots.value;
    if (!delta) { *actual = before.winSlots.value; *hasActual = true; return MATCH_CONFIRMED; }
    Object *ignored;
    bool invoked = callChecked(matchAPI.changeWinSlots, owners.win.refs[3], (void *[]){&delta}, &ignored);
    MahjongMatchObservation after;
    MatchOwners next;
    *hasActual = observeMatchOwner(&after, &next) && sameWinBinding(next.win) && after.winSlots.present;
    if (*hasActual) *actual = after.winSlots.value;
    return invoked && *hasActual && *actual == request.requested &&
        before.huSlotCursor.value == after.huSlotCursor.value ? MATCH_CONFIRMED : MATCH_UNCONFIRMED;
}
typedef struct { char owner[33]; } MatchForceWinRequest;
static bool parseMatchForceWin(const MGTMailboxRequest *request, MatchForceWinRequest *out) {
    const unsigned char prefix[] = "match_force_win:";
    size_t offset=sizeof(prefix)-1;
    if(request->length!=offset+32||memcmp(request->source,prefix,offset))return false;
    const unsigned char *owner=request->source+offset;
    for(size_t i=0;i<32;++i)
        if(!((owner[i]>='0'&&owner[i]<='9')||(owner[i]>='a'&&owner[i]<='f')))return false;
    memcpy(out->owner,owner,32);out->owner[32]=0;
    return true;
}
static bool scoreGreater(Object *board) {
    Object *player=managed.field_get_value_object(matchAPI.boardPlayer,board);
    Object *opponent=managed.field_get_value_object(matchAPI.boardOpponent,board);
    void *a=matchDecimalValue(player),*b=matchDecimalValue(opponent);
    Object *compared;
    if(!a||!b||!callChecked(matchAPI.decimalCompare,NULL,(void *[]){a,b},&compared))return false;
    void *raw=isObject(compared,api.integer)?managed.object_unbox(compared):NULL;
    int32_t order;
    if(!raw)return false;
    memcpy(&order,raw,sizeof(order));
    return order>0;
}
static MatchOutcome executeMatchForceWin(MatchForceWinRequest request,int32_t *actual,bool *hasActual) {
    MahjongMatchObservation before;MatchOwners owners;
    *hasActual=false;
    if(!matchAPI.forceWin||!matchAPI.decimalCompare||strcmp(scoreBinding.token,request.owner)||
       !observeMatchOwner(&before,&owners)||!sameScoreBinding(owners.score))return MATCH_NOT_STARTED;
    // The game's DebugForceWin adds one player point, neutralizes the AI
    // total, and enters its ordinary settlement. A negative trainer score
    // must first become zero so this action cannot produce a losing result.
    // Native AddPlayerScore catches OverflowException and saturates at
    // Decimal.MaxValue, preserving the normal winning path at the maximum.
    if(before.playerScore.value[0]=='-') {
        MatchScoreRequest prep={.side="player",.player=true,.requested=0};
        memcpy(prep.owner,request.owner,sizeof(prep.owner));
        MatchDecimal ignoredScore;
        MatchOutcome adjusted=executeMatchScore(prep,&ignoredScore);
        if(adjusted!=MATCH_CONFIRMED)return adjusted;
        if(!observeMatchOwner(&before,&owners)||!sameScoreBinding(owners.score))return MATCH_UNCONFIRMED;
    }
    Object *scene=owners.score.refs[0],*player=owners.score.refs[1],*stats=owners.score.refs[2],*board=owners.score.refs[3];
    Object *ignored;
    bool invoked=callChecked(matchAPI.forceWin,scene,NULL,&ignored);
    Object *now;int32_t id=0;uint8_t ended=0;
    if(staticObject(matchAPI.scene,matchAPI.instance,matchAPI.scene,&now)&&now==scene&&
       unityIdentity(now,matchAPI.scene,&id)==OWNER_PRESENT&&id==before.sceneInstance&&
       matchCurrentField(scene,matchAPI.scenePlayer,matchAPI.player,player)&&
       matchCurrentField(scene,matchAPI.sceneStats,matchAPI.stats,stats)&&
       matchCurrentField(scene,matchAPI.sceneBoard,matchAPI.scoreboard,board)&&
       sameScoreBinding(owners.score)) {
        MatchInt seed=matchReadInt(scene,matchAPI.battleSeed);
        managed.field_get_value(scene,matchAPI.roundEnded,&ended);
        int32_t slot=(int32_t)(uint32_t)owners.score.seed;
        *hasActual=seed.present&&matchSaveSeed(seed.value,slot)==owners.score.seed&&
            sameSave(owners.score.refs[4],owners.score.refs[5],owners.score.refs[6],slot)&&ended&&scoreGreater(board);
    }
    if(*hasActual)*actual=1;
    // This confirms the game's winning settlement was initiated exactly once,
    // not that its later animation and reward progression have already ended.
    return invoked&&*hasActual?MATCH_CONFIRMED:MATCH_UNCONFIRMED;
}
#endif
