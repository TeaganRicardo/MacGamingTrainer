#ifndef MGT_MAHJONG_RESTORE_PREFERENCES_H
#define MGT_MAHJONG_RESTORE_PREFERENCES_H
#include "MahjongRestorePolicy.h"

typedef enum {
    RESTORE_SPEED,RESTORE_HEALTH,RESTORE_SOUL,RESTORE_GOLD,RESTORE_OFFERING,
    RESTORE_META,RESTORE_ALTAR,RESTORE_FINAL,RESTORE_OPPONENT,RESTORE_ORDINARY,
    RESTORE_INDEPENDENT,RESTORE_GOLD_MULTIPLIER,RESTORE_DRAWS,RESTORE_WINS
} RestoreKey;
typedef struct {
    RestoreKey key;
    union {
        int32_t speed;
        GuardRequest guard;
        GoldGuardRequest gold;
        OfferingGuardRequest offering;
        MetaGuardRequest meta;
        AltarRequest altar;
        ScoreEffectRequest score;
        GoldMultiplierRequest multiplier;
        CountGuardRequest countGuard;
    } request;
} RestoreEntry;
static bool parseRestoreEntry(const RestoreLine *line,RestoreEntry *entry) {
    MGTMailboxRequest packet={.source=(const unsigned char*)line->source,.length=line->length};
    if(parseSpeed(&packet,&entry->request.speed)){entry->key=RESTORE_SPEED;return true;}
    if(parseGuard(&packet,&entry->request.guard)){
        entry->key=entry->request.guard.kind==GUARD_HEALTH?RESTORE_HEALTH:RESTORE_SOUL;return true;
    }
    if(parseGoldGuard(&packet,&entry->request.gold)){entry->key=RESTORE_GOLD;return true;}
    if(parseOfferingGuard(&packet,&entry->request.offering)){entry->key=RESTORE_OFFERING;return true;}
    if(parseMetaGuard(&packet,&entry->request.meta)){entry->key=RESTORE_META;return true;}
    if(parseAltar(&packet,&entry->request.altar)&&!entry->request.altar.force){entry->key=RESTORE_ALTAR;return true;}
    if(parseGoldMultiplier(&packet,&entry->request.multiplier)){entry->key=RESTORE_GOLD_MULTIPLIER;return true;}
    if(parseCountGuard(&packet,&entry->request.countGuard)){
        entry->key=entry->request.countGuard.kind==COUNT_DRAW?RESTORE_DRAWS:RESTORE_WINS;return true;
    }
    if(!parseScoreEffect(&packet,&entry->request.score)||entry->request.score.lock)return false;
    switch(entry->request.score.kind){
    case SCORE_FINAL:entry->key=RESTORE_FINAL;return true;
    case SCORE_OPPONENT:entry->key=RESTORE_OPPONENT;return true;
    case SCORE_ORDINARY:entry->key=RESTORE_ORDINARY;return true;
    case SCORE_INDEPENDENT:entry->key=RESTORE_INDEPENDENT;return true;
    default:return false;
    }
}
typedef struct {
    const char *command,*owner,*selector,*selection;
    int64_t requested,actual;
    bool started,confirmed,hasActual;
} RestoreResult;
static RestoreResult executeRestoreEntry(const RestoreEntry *entry) {
    RestoreResult result={0};
    int32_t actual=0;MatchOutcome outcome=MATCH_NOT_STARTED;
    switch(entry->key){
    case RESTORE_SPEED:{
        int32_t req=entry->request.speed;
        result.command="speed";result.owner="process";result.requested=req;
        MGTUnitySpeedOutcome speedResult=mgtUnitySpeedExecute(&speedHook, req,&actual,&result.hasActual);
        outcome=speedResult==MGT_UNITY_SPEED_CONFIRMED?MATCH_CONFIRMED:
            speedResult==MGT_UNITY_SPEED_NOT_STARTED?MATCH_NOT_STARTED:MATCH_UNCONFIRMED;break;
    }
    case RESTORE_HEALTH:case RESTORE_SOUL:{
        GuardRequest req=entry->request.guard;
        result.command="match_guard";result.owner=entry->request.guard.owner;
        result.selector="vital";result.selection=req.id;result.requested=req.requested;
        outcome=executeGuard(req,&actual,&result.hasActual);break;
    }
    case RESTORE_GOLD:{
        GoldGuardRequest req=entry->request.gold;
        result.command="gold_guard";result.owner=entry->request.gold.owner;result.requested=req.requested;
        outcome=executeGoldGuard(req,&actual,&result.hasActual);break;
    }
    case RESTORE_OFFERING:{
        OfferingGuardRequest req=entry->request.offering;
        result.command="keep_offerings";result.owner=entry->request.offering.owner;result.requested=req.requested;
        outcome=executeOfferingGuard(req,&actual,&result.hasActual);break;
    }
    case RESTORE_META:{
        MetaGuardRequest req=entry->request.meta;
        result.command="free_meta";result.owner=entry->request.meta.owner;result.requested=req.requested;
        CurrencyOutcome metaResult=executeMetaGuard(req,&actual,&result.hasActual);
        outcome=metaResult==CURRENCY_CONFIRMED?MATCH_CONFIRMED:
            metaResult==CURRENCY_NOT_STARTED?MATCH_NOT_STARTED:MATCH_UNCONFIRMED;break;
    }
    case RESTORE_ALTAR:{
        AltarRequest req=entry->request.altar;
        result.command="altar_guard";result.owner=entry->request.altar.owner;result.requested=req.requested;
        outcome=executeAltar(req,&actual,&result.hasActual);break;
    }
    case RESTORE_GOLD_MULTIPLIER:{
        GoldMultiplierRequest req=entry->request.multiplier;
        result.command="gold_multiplier";result.owner=entry->request.multiplier.owner;result.requested=req.requested;
        outcome=executeGoldMultiplier(req,&actual,&result.hasActual);break;
    }
    case RESTORE_DRAWS:case RESTORE_WINS:{
        CountGuardRequest req=entry->request.countGuard;
        result.command="match_count_guard";result.owner=entry->request.countGuard.owner;
        result.selector="counter";result.selection=req.id;result.requested=req.requested;
        outcome=executeCountGuard(req,&actual,&result.hasActual);break;
    }
    default:{
        ScoreEffectRequest req=entry->request.score;int64_t wideActual=0;
        result.command="score_effect";result.owner=entry->request.score.owner;
        result.selector="effect";result.selection=req.id;result.requested=req.requested;
        outcome=executeScoreEffect(req,&wideActual,&result.hasActual);
        actual=(int32_t)wideActual; // aggregate score coefficients and toggles are bounded <=1000
        break;
    }
    }
    result.actual=actual;result.started=outcome!=MATCH_NOT_STARTED;
    result.confirmed=outcome==MATCH_CONFIRMED&&result.hasActual;
    return result;
}
static int formatRestoreResult(char *text,size_t capacity,const RestoreLine *line,RestoreResult result){
    if(!result.started)return snprintf(text,capacity,"{\"source\":\"%s\",\"outcome\":\"not_started\"}",line->source);
    char selector[64]="",actual[32]="null";
    if(result.selector)snprintf(selector,sizeof(selector),",\"%s\":\"%s\"",result.selector,result.selection);
    if(result.hasActual)snprintf(actual,sizeof(actual),"%" PRId64,result.actual);
    return snprintf(text,capacity,"{\"source\":\"%s\",\"outcome\":\"%s\",\"receipt\":{\"command\":\"%s\",\"owner\":\"%s\"%s,\"requested\":%" PRId64 ",\"actual\":%s}}",
        line->source,result.confirmed?"confirmed":"unconfirmed",result.command,result.owner,selector,result.requested,actual);
}
#endif
