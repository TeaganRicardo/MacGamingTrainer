#ifndef MGT_MAHJONG_SCORE_EFFECTS_H
#define MGT_MAHJONG_SCORE_EFFECTS_H
#include "MahjongMatchMutations.h"
#include "MahjongGuardOwners.h"
#include "MailboxPinnedEntry.h"

typedef struct { uint32_t flags, high, low, middle; } ScoreDecimal;
_Static_assert(sizeof(ScoreDecimal)==16,"Decimal register ABI");
typedef enum { SCORE_FINAL, SCORE_OPPONENT, SCORE_BASE, SCORE_FAN, SCORE_ORDINARY, SCORE_INDEPENDENT, SCORE_EFFECT_COUNT } ScoreEffectKind;
typedef enum { SCORE_ADD_PLAYER, SCORE_ENQUEUE_PLAYER, SCORE_ADD_AI, SCORE_PARTS, SCORE_ENTRY_COUNT } ScoreEntry;
static struct {
    bool ready;
    Class *animation, *overflow;
    Field *target;
    const Method *add, *multiply;
    uintptr_t image;
    bool installed[SCORE_ENTRY_COUNT];
    int64_t points[SCORE_EFFECT_COUNT];
    MatchBinding save[SCORE_EFFECT_COUNT];
} scoreEffects={.points={100,0,-1,-1,100,100}};
static bool scorePositive(ScoreDecimal number) {
    return !(number.flags & UINT32_C(0x80000000)) && (number.high || number.middle || number.low);
}
static bool scoreValid(ScoreDecimal number) {
    return !(number.flags&UINT32_C(0x7f00ffff)) && ((number.flags>>16)&255)<=28;
}
static bool bindScoreEffectAPI(void) {
    if(scoreEffects.ready)return true;
    Class *decimal=matchAPI.decimal;
    if(!decimal||!matchAPI.decimalFlags||!matchAPI.decimalHigh||!matchAPI.decimalLow||
        !matchAPI.decimalMiddle||!matchAPI.boardPlayer||!matchAPI.decimalSubtract)return false;
    uint32_t alignment;
    size_t base=managed.field_get_offset(matchAPI.decimalFlags);
    if(managed.class_value_size(decimal,&alignment)!=sizeof(ScoreDecimal)||
        managed.field_get_offset(matchAPI.decimalHigh)!=base+4||
        managed.field_get_offset(matchAPI.decimalLow)!=base+8||
        managed.field_get_offset(matchAPI.decimalMiddle)!=base+12)return false;
    scoreEffects.animation=managed.class_from_name(gameImage,"MaJiang.PlayMaJiang.DelayAnimation","DelayAnimationTotalScore");
    scoreEffects.overflow=managed.class_from_name(coreImage,"System","OverflowException");
    scoreEffects.target=typedField(scoreEffects.animation,"ToValue",decimal,false);
    scoreEffects.add=signature(decimal,"op_Addition",true,decimal,2,(Class *[]){decimal,decimal});
    scoreEffects.multiply=signature(decimal,"op_Multiply",true,decimal,2,(Class *[]){decimal,decimal});
    Class *empty=managed.class_from_name(coreImage,"System","Void");
    scoreEffects.ready=scoreEffects.overflow&&scoreEffects.target&&scoreEffects.add&&scoreEffects.multiply&&
        signature(matchAPI.scoreboard,"PlayerEnqueueTotalScoreMultiply",false,empty,1,(Class *[]){scoreEffects.animation})&&
        signature(matchAPI.scoreboard,"AddAIScore",false,empty,1,(Class *[]){decimal})&&matchAPI.addPlayerScore;
    return scoreEffects.ready;
}
typedef enum { SCORE_CALC_FAILED, SCORE_CALC_OK, SCORE_CALC_OVERFLOW } ScoreCalculation;
static ScoreCalculation scoreCalculate(const Method *method,ScoreDecimal a,ScoreDecimal b,ScoreDecimal *result) {
    Exception *exception=NULL;
    Object *box=managed.runtime_invoke(method,NULL,(void *[]){&a,&b},&exception);
    if(exception)return isObject((Object *)exception,scoreEffects.overflow)?SCORE_CALC_OVERFLOW:SCORE_CALC_FAILED;
    if(!isObject(box,matchAPI.decimal))return SCORE_CALC_FAILED;
    void *value=managed.object_unbox(box);
    if(!value)return SCORE_CALC_FAILED;
    memcpy(result,value,sizeof(*result));return scoreValid(*result)?SCORE_CALC_OK:SCORE_CALC_FAILED;
}
static const ScoreDecimal scoreMax={0,UINT32_MAX,UINT32_MAX,UINT32_MAX};
static const int64_t scoreNeutral[]={100,0,-1,-1,100,100};
static void clearScoreEffect(ScoreEffectKind kind) {
    clearMatchBinding(&scoreEffects.save[kind]);scoreEffects.points[kind]=scoreNeutral[kind];
}
static void clearScoreEffects(void) {
    for(size_t i=0;i<SCORE_EFFECT_COUNT;++i)clearScoreEffect((ScoreEffectKind)i);
}
static bool scoreSaveEnabled(ScoreEffectKind kind) {
    MatchBinding *binding=&scoreEffects.save[kind];
    if(!binding->token[0])return false;
    MatchOwner save;
    if(!guardCurrentSave(&save))return false;
    if(!sameMatchBinding(binding,save)){clearScoreEffect(kind);return false;}
    return true;
}
static bool scoreSubject(ScoreEffectKind kind,Object *board) {
    if(!scoreSaveEnabled(kind))return false;
    Object *scene,*again;int32_t id;
    if(!staticObject(matchAPI.scene,matchAPI.instance,matchAPI.scene,&scene)||
        unityIdentity(scene,matchAPI.scene,&id)!=OWNER_PRESENT||
        !matchCurrentField(scene,matchAPI.sceneBoard,matchAPI.scoreboard,board)||
        unityIdentity(board,matchAPI.scoreboard,&id)!=OWNER_PRESENT)return false;
    return staticObject(matchAPI.scene,matchAPI.instance,matchAPI.scene,&again)&&again==scene&&scoreSaveEnabled(kind);
}
static ScoreCalculation scoreScale(ScoreDecimal delta,ScoreDecimal *scaled) {
    if(!scorePositive(delta)||scoreEffects.points[SCORE_FINAL]==100){*scaled=delta;return SCORE_CALC_OK;}
    ScoreDecimal factor={2u<<16,0,(uint32_t)scoreEffects.points[SCORE_FINAL],0};
    return scoreCalculate(scoreEffects.multiply,delta,factor,scaled);
}

__attribute__((used)) static uintptr_t mahjong_score_player_resume,mahjong_score_enqueue_resume,mahjong_score_ai_resume;
static const uintptr_t scoreEntries[]={0x38a22ec,0x38a339c,0x38a2df8,0x3901138};
static const uint8_t scoreOriginal[][16]={
    {0xff,0x83,0x01,0xd1,0xf8,0x5f,0x02,0xa9,0xf6,0x57,0x03,0xa9,0xf4,0x4f,0x04,0xa9},
    {0xf8,0x5f,0xbc,0xa9,0xf6,0x57,0x01,0xa9,0xf4,0x4f,0x02,0xa9,0xfd,0x7b,0x03,0xa9},
    {0xff,0x03,0x03,0xd1,0xe9,0x23,0x05,0x6d,0xfc,0x6f,0x06,0xa9,0xfa,0x67,0x07,0xa9},
    {0xff,0xc3,0x02,0xd1,0xfc,0x6f,0x05,0xa9,0xfa,0x67,0x06,0xa9,0xf8,0x5f,0x07,0xa9}
};
__attribute__((used,naked,noinline)) static void scorePlayerOriginal(Object *board,ScoreDecimal delta,const Method *method) {
    __asm__ volatile(".long 0xd10183ff\n.long 0xa9025ff8\n.long 0xa90357f6\n.long 0xa9044ff4\n"
        "adrp x16, _mahjong_score_player_resume@PAGE\nldr x16,[x16,_mahjong_score_player_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,naked,noinline)) static void scoreEnqueueOriginal(Object *board,Object *animation,const Method *method) {
    __asm__ volatile(".long 0xa9bc5ff8\n.long 0xa90157f6\n.long 0xa9024ff4\n.long 0xa9037bfd\n"
        "adrp x16, _mahjong_score_enqueue_resume@PAGE\nldr x16,[x16,_mahjong_score_enqueue_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,naked,noinline)) static void scoreAIOriginal(Object *board,ScoreDecimal delta,const Method *method) {
    __asm__ volatile(".long 0xd10303ff\n.long 0x6d0523e9\n.long 0xa9066ffc\n.long 0xa90767fa\n"
        "adrp x16, _mahjong_score_ai_resume@PAGE\nldr x16,[x16,_mahjong_score_ai_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,noinline)) static void scorePlayerEntry(Object *board,ScoreDecimal delta,const Method *method) {
    uintptr_t caller=(uintptr_t)__builtin_return_address(0);
    // Only Heatwave's normal scoring callback, not the debug/explicit edit path.
    if(caller==scoreEffects.image+0x3a00610&&pthread_main_np()&&scoreSubject(SCORE_FINAL,board)&&scorePositive(delta)){
        ScoreDecimal scaled,current,target;
        managed.field_get_value(board,matchAPI.boardPlayer,&current);
        ScoreCalculation result=scoreScale(delta,&scaled);
        if(result==SCORE_CALC_OK){
            result=scoreCalculate(scoreEffects.add,current,scaled,&target);
            if(result==SCORE_CALC_OK)delta=scaled;
        }
        if(result==SCORE_CALC_OVERFLOW&&scoreCalculate(matchAPI.decimalSubtract,scoreMax,current,&target)==SCORE_CALC_OK)
            delta=target;
    }
    scorePlayerOriginal(board,delta,method);
}
__attribute__((used,noinline)) static void scoreEnqueueEntry(Object *board,Object *animation,const Method *method) {
    uintptr_t caller=(uintptr_t)__builtin_return_address(0);
    // Ordinary OnHu builds one new target animation. Other callers multiply
    // cumulative score (relics/buffs), so they must retain native behavior.
    if(caller==scoreEffects.image+0x39fbc44&&pthread_main_np()&&scoreSubject(SCORE_FINAL,board)&&isObject(animation,scoreEffects.animation)){
        ScoreDecimal current,target,delta,scaled,total;
        managed.field_get_value(board,matchAPI.boardPlayer,&current);
        managed.field_get_value(animation,scoreEffects.target,&target);
        if(scoreCalculate(matchAPI.decimalSubtract,target,current,&delta)==SCORE_CALC_OK&&scorePositive(delta)){
            ScoreCalculation result=scoreScale(delta,&scaled);
            if(result==SCORE_CALC_OK)result=scoreCalculate(scoreEffects.add,current,scaled,&total);
            if(result==SCORE_CALC_OVERFLOW)total=scoreMax;
            if(result!=SCORE_CALC_FAILED)managed.field_set_value(animation,scoreEffects.target,&total);
        }
    }
    scoreEnqueueOriginal(board,animation,method);
}
__attribute__((used,noinline)) static void scoreAIEntry(Object *board,ScoreDecimal delta,const Method *method) {
    uintptr_t caller=(uintptr_t)__builtin_return_address(0);
    // AIRoundStatistics.AddScore tail-calls the original. Only these two
    // real AI score events are suppressed, never negatives or explicit edits.
    if((caller==scoreEffects.image+0x3c29558||caller==scoreEffects.image+0x3c29d74)&&pthread_main_np()&&
        scoreSubject(SCORE_OPPONENT,board)&&scorePositive(delta))delta=(ScoreDecimal){0};
    scoreAIOriginal(board,delta,method);
}
// GetTotalScore returns four System.Decimal values through ARM64's
// indirect-result x8. Installed callers consume base, total fan (buff plus
// raw fan), independent, raw fan in exactly this order. Native legal hand
// detection and buff information are left untouched.
typedef struct { ScoreDecimal base, fan, independent, rawFan; } ScoreParts;
_Static_assert(sizeof(ScoreParts)==64,"scoring tuple ABI");
static struct {Class *statistics;Field *instance,*pipelineStatistics;bool ready;} scorePartsAPI;
static bool bindScorePartsAPI(void) {
    if(scorePartsAPI.ready)return true;
    if(!vitalAPI.ready)return false;
    Class *owner=managed.class_from_name(gameImage,"MaJiang.PlayMaJiang.RoundStatistics","PlayerRoundStatistics");
    Field *instance=typedField(owner,"<Instance>k__BackingField",owner,true);
    Field *pipeline=typedField(vitalAPI.pipeline,"_playerRoundStatistics",owner,false);
    if(!instance||!pipeline)return false;
    void *cursor=NULL;const Method *selected=NULL,*method;
    while((method=managed.class_get_methods(owner,&cursor))){
        uint32_t implementation;
        if(strcmp(managed.method_get_name(method),"GetTotalScore")||managed.method_is_generic(method)||
            (managed.method_get_flags(method,&implementation)&0x10)||managed.method_get_param_count(method)!=4)continue;
        Class *result=managed.class_from_type(managed.method_get_return_type(method));
        uint32_t alignment;
        if(!result||!managed.class_is_valuetype(result)||managed.class_value_size(result,&alignment)!=sizeof(ScoreParts))continue;
        Field *items[4];bool shape=true;
        for(size_t i=0;i<4;++i){
            const char *names[]={"Item1","Item2","Item3","Item4"};
            items[i]=typedField(result,names[i],matchAPI.decimal,false);
            if(!items[i]||(i&&managed.field_get_offset(items[i])!=managed.field_get_offset(items[0])+16*i)){shape=false;break;}
            const Type *parameter=managed.method_get_param(method,(uint32_t)i);
            Class *arg=managed.class_from_type(parameter);
            if(!arg||managed.type_is_byref(parameter)||managed.class_is_valuetype(arg)){shape=false;break;}
        }
        if(!shape)continue;
        if(selected)return false;
        selected=method;
    }
    if(!selected)return false;
    scorePartsAPI.statistics=owner;scorePartsAPI.instance=instance;scorePartsAPI.pipelineStatistics=pipeline;
    scorePartsAPI.ready=true;return true;
}
static Object *scorePartsBoard(Object *statistics) {
    Object *scene,*again,*active;int32_t id;
    if(!staticObject(matchAPI.scene,matchAPI.instance,matchAPI.scene,&scene)||
        unityIdentity(scene,matchAPI.scene,&id)!=OWNER_PRESENT||
        !staticObject(scorePartsAPI.statistics,scorePartsAPI.instance,scorePartsAPI.statistics,&active)||
        active!=statistics||unityIdentity(active,scorePartsAPI.statistics,&id)!=OWNER_PRESENT)return NULL;
    Object *pipeline=matchChild(scene,vitalAPI.scenePipeline,vitalAPI.pipeline,NULL);
    Object *player=matchChild(scene,matchAPI.scenePlayer,matchAPI.player,NULL);
    Object *board=matchChild(scene,matchAPI.sceneBoard,matchAPI.scoreboard,NULL);
    if(!pipeline||!player||!board||!matchCurrentField(player,vitalAPI.playerPipeline,vitalAPI.pipeline,pipeline)||
        !matchCurrentField(pipeline,vitalAPI.pipelinePlayer,matchAPI.player,player)||
        !matchCurrentField(pipeline,scorePartsAPI.pipelineStatistics,scorePartsAPI.statistics,statistics)||
        !staticObject(matchAPI.scene,matchAPI.instance,matchAPI.scene,&again)||again!=scene)return NULL;
    return board;
}
static bool scorePartsCurrent(void) {
    Object *statistics;
    return scorePartsAPI.ready&&staticObject(scorePartsAPI.statistics,scorePartsAPI.instance,scorePartsAPI.statistics,&statistics)&&
        statistics&&scorePartsBoard(statistics);
}
static ScoreDecimal scoreWhole(int64_t value) {
    uint64_t exact=(uint64_t)value;
    return (ScoreDecimal){0,0,(uint32_t)exact,(uint32_t)(exact>>32)};
}
static ScoreDecimal scoreApplyFactor(ScoreDecimal current,int64_t points) {
    ScoreDecimal factor={2u<<16,0,(uint32_t)points,0},changed;
    ScoreCalculation result=scoreCalculate(scoreEffects.multiply,current,factor,&changed);
    return result==SCORE_CALC_OK?changed:result==SCORE_CALC_OVERFLOW&&scorePositive(current)?scoreMax:current;
}
__attribute__((used)) static uintptr_t mahjong_score_parts_resume;
__attribute__((used,naked,noinline)) static ScoreParts scorePartsOriginal(Object *statistics,Object *patterns,Object *basePayload,
    Object *fanPayload,Object *independentPayload,const Method *method) {
    __asm__ volatile(".long 0xd102c3ff\n.long 0xa9056ffc\n.long 0xa90667fa\n.long 0xa9075ff8\n"
        "adrp x16, _mahjong_score_parts_resume@PAGE\nldr x16,[x16,_mahjong_score_parts_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,noinline)) static ScoreParts scorePartsEntry(Object *statistics,Object *patterns,Object *basePayload,
    Object *fanPayload,Object *independentPayload,const Method *method) {
    uintptr_t caller=(uintptr_t)__builtin_return_address(0);
    ScoreParts result=scorePartsOriginal(statistics,patterns,basePayload,fanPayload,independentPayload,method);
    if((caller!=scoreEffects.image+0x39faa6c&&caller!=scoreEffects.image+0x39febb0)||!pthread_main_np())return result;
    Object *board=scorePartsBoard(statistics);
    if(!board)return result;
    if(scoreSubject(SCORE_BASE,board))result.base=scoreWhole(scoreEffects.points[SCORE_BASE]);
    if(scoreSubject(SCORE_FAN,board)){
        // Preserve the native additive fan buff; replace only the raw
        // hand fan contribution used by scoring, not the legal hand list.
        ScoreDecimal buff,requested=scoreWhole(scoreEffects.points[SCORE_FAN]),total;
        if(scoreCalculate(matchAPI.decimalSubtract,result.fan,result.rawFan,&buff)==SCORE_CALC_OK&&
            scoreCalculate(scoreEffects.add,buff,requested,&total)==SCORE_CALC_OK){
            result.rawFan=requested;result.fan=total;
        }
    }
    if(scoreSubject(SCORE_ORDINARY,board))result.fan=scoreApplyFactor(result.fan,scoreEffects.points[SCORE_ORDINARY]);
    if(scoreSubject(SCORE_INDEPENDENT,board))result.independent=scoreApplyFactor(result.independent,scoreEffects.points[SCORE_INDEPENDENT]);
    return result;
}
static const uintptr_t scoreWrappers[]={(uintptr_t)scorePlayerEntry,(uintptr_t)scoreEnqueueEntry,(uintptr_t)scoreAIEntry,(uintptr_t)scorePartsEntry};
static uintptr_t *const scoreResumes[]={&mahjong_score_player_resume,&mahjong_score_enqueue_resume,&mahjong_score_ai_resume,&mahjong_score_parts_resume};
static void bindScoreEffectImage(uintptr_t base){scoreEffects.image=base;}
static bool scoreEntryAvailable(ScoreEntry entry) {
    if(!scoreEffects.image||!bindScoreEffectAPI()||(entry==SCORE_PARTS&&!bindScorePartsAPI()))return false;
    uint8_t observed[16],expected[16];
    if(scoreEffects.installed[entry])mgtArm64AbsoluteJump(expected,scoreWrappers[entry]);
    else memcpy(expected,scoreOriginal[entry],16);
    return readSelf(scoreEffects.image+scoreEntries[entry],observed,16)&&!memcmp(observed,expected,16);
}
static bool scoreInstallEntry(ScoreEntry entry) {
    if(!scoreEntryAvailable(entry))return false;
    if(scoreEffects.installed[entry])return true;
    uint64_t now=mgt_mailbox_monotonic_ns();
    if(!now||mgtInstallPinnedArm64Entry(scoreEffects.image+scoreEntries[entry],scoreOriginal[entry],
        scoreWrappers[entry],scoreResumes[entry],now+UINT64_C(1000000000)))return false;
    scoreEffects.installed[entry]=true;return scoreEntryAvailable(entry);
}
static bool scoreEffectAvailable(ScoreEffectKind kind) {
    return kind==SCORE_FINAL?scoreEntryAvailable(SCORE_ADD_PLAYER)&&scoreEntryAvailable(SCORE_ENQUEUE_PLAYER):kind==SCORE_OPPONENT?scoreEntryAvailable(SCORE_ADD_AI):(scoreEntryAvailable(SCORE_PARTS)&&scorePartsCurrent());
}
static bool scoreEffectInstalled(ScoreEffectKind kind) {
    return kind==SCORE_FINAL?scoreEffects.installed[SCORE_ADD_PLAYER]&&scoreEffects.installed[SCORE_ENQUEUE_PLAYER]:kind==SCORE_OPPONENT?scoreEffects.installed[SCORE_ADD_AI]:scoreEffects.installed[SCORE_PARTS];
}
typedef struct {char owner[33];ScoreEffectKind kind;const char *id;int64_t requested;bool lock;} ScoreEffectRequest;
static bool parseScoreEffect(const MGTMailboxRequest *request,ScoreEffectRequest *out) {
    const char prefix[]="score_effect:",lockPrefix[]="score_lock:";
    size_t n=sizeof(prefix)-1;
    out->lock=false;
    if(request->length>=sizeof(lockPrefix)-1&&!memcmp(request->source,lockPrefix,sizeof(lockPrefix)-1)){
        out->lock=true;n=sizeof(lockPrefix)-1;
    } else if(request->length<n||memcmp(request->source,prefix,n))return false;
    if(request->length<n+38||request->length>=80)return false;
    char text[80];memcpy(text,request->source,request->length);text[request->length]=0;
    if(strlen(text)!=request->length)return false;
    char *owner=text+n,*effect=owner+33;
    if(owner[32]!=':')return false;
    for(size_t i=0;i<32;++i)if(!((owner[i]>='0'&&owner[i]<='9')||(owner[i]>='a'&&owner[i]<='f')))return false;
    memcpy(out->owner,owner,32);out->owner[32]=0;
    char *amount=strchr(effect,':');if(!amount||!amount[1])return false;*amount++=0;
    if(!strcmp(effect,"final")){out->kind=SCORE_FINAL;out->id="final";}
    else if(!strcmp(effect,"opponent")){out->kind=SCORE_OPPONENT;out->id="opponent";}
    else if(!strcmp(effect,"base")){out->kind=SCORE_BASE;out->id="base";}
    else if(!strcmp(effect,"fan")){out->kind=SCORE_FAN;out->id="fan";}
    else if(!strcmp(effect,"ordinary")){out->kind=SCORE_ORDINARY;out->id="ordinary";}
    else if(!strcmp(effect,"independent")){out->kind=SCORE_INDEPENDENT;out->id="independent";}
    else return false;
    for(char *p=amount;*p;++p)if(*p<'0'||*p>'9')return false;
    char *end;errno=0;long long value=strtoll(amount,&end,10);
    if(out->lock&&out->kind!=SCORE_BASE&&out->kind!=SCORE_FAN)return false;
    int64_t maximum=out->lock||out->kind==SCORE_OPPONENT?1:
        out->kind==SCORE_BASE||out->kind==SCORE_FAN?INT64_C(1000000000000000):1000;
    if(errno||*end||value<0||value>maximum)return false;
    out->requested=value;return true;
}
static MatchOutcome executeScoreEffect(ScoreEffectRequest request,int64_t *actual,bool *hasActual) {
    ScoreEffectKind kind=request.kind;*hasActual=false;
    if(request.lock){
        if(!request.requested){
            clearScoreEffect(kind);*actual=0;*hasActual=true;return MATCH_CONFIRMED;
        }
        // Locking an unset scoring component is a UI draft, not an
        // instruction to invent a value. Core sends the eventual exact edit.
        if(!scoreSaveEnabled(kind)||scoreEffects.points[kind]<0)return MATCH_NOT_STARTED;
        request.requested=scoreEffects.points[kind];
    }
    if(request.requested==scoreNeutral[kind]){
        clearScoreEffect(kind);*actual=request.requested;*hasActual=true;return MATCH_CONFIRMED;
    }
    MahjongMatchObservation before;MatchOwners owners;MatchOwner save;
    if(strcmp(scoreBinding.token,request.owner)||!observeMatchOwner(&before,&owners)||!sameScoreBinding(owners.score)||
        !guardCurrentSave(&save)||!scoreEffectAvailable(kind))return MATCH_NOT_STARTED;
    bool installed=kind==SCORE_FINAL?scoreInstallEntry(SCORE_ADD_PLAYER)&&scoreInstallEntry(SCORE_ENQUEUE_PLAYER):kind==SCORE_OPPONENT?scoreInstallEntry(SCORE_ADD_AI):scoreInstallEntry(SCORE_PARTS);
    MatchOwner now;MatchOwners currentOwners;
    if(!installed||process_tainted||!guardCurrentSave(&now)||now.seed!=save.seed||
        now.refs[0]!=save.refs[0]||now.refs[1]!=save.refs[1]||now.refs[2]!=save.refs[2]||
        !observeMatchOwner(&before,&currentOwners)||!sameScoreBinding(currentOwners.score)||
        !bindMatchOwner(&scoreEffects.save[kind],save))return MATCH_NOT_STARTED;
    scoreEffects.points[kind]=request.requested;*actual=request.lock?1:request.requested;*hasActual=true;return MATCH_CONFIRMED;
}
static void formatScoreEffects(const MahjongMatchObservation *match,char text[1024]) {
    MatchOwner save;bool known=guardCurrentSave(&save);
    bool enabled[SCORE_EFFECT_COUNT],available[SCORE_EFFECT_COUNT];const char *active[SCORE_EFFECT_COUNT];
    for(size_t i=0;i<SCORE_EFFECT_COUNT;++i){
        bool same=scoreSaveEnabled((ScoreEffectKind)i);
        enabled[i]=scoreEffects.points[i]!=scoreNeutral[i];
        available[i]=known&&match->scoreOwner[0]&&scoreEffectAvailable((ScoreEffectKind)i);
        active[i]=available[i]&&(!enabled[i]||same)?(enabled[i]&&scoreEffectInstalled((ScoreEffectKind)i)?"true":"false"):"null";
    }
    char owner[36]="null",base[24]="null",fan[24]="null";
    for(size_t i=0;i<SCORE_EFFECT_COUNT;++i)if(available[i]){snprintf(owner,sizeof(owner),"\"%s\"",match->scoreOwner);break;}
    if(enabled[SCORE_BASE])snprintf(base,sizeof(base),"%" PRId64,scoreEffects.points[SCORE_BASE]);
    if(enabled[SCORE_FAN])snprintf(fan,sizeof(fan),"%" PRId64,scoreEffects.points[SCORE_FAN]);
    snprintf(text,1024,"\"scoreEffectOwner\":%s,\"finalScoreAvailable\":%s,\"finalScorePoints\":%" PRId64 ",\"finalScoreActive\":%s,"
        "\"opponentScoreGuardAvailable\":%s,\"opponentScoreGuardEnabled\":%s,\"opponentScoreGuard\":%s,"
        "\"baseScoreAvailable\":%s,\"baseScoreTarget\":%s,\"baseScoreActive\":%s,"
        "\"fanCountAvailable\":%s,\"fanCountTarget\":%s,\"fanCountActive\":%s,"
        "\"ordinaryScoreAvailable\":%s,\"ordinaryScorePoints\":%" PRId64 ",\"ordinaryScoreActive\":%s,"
        "\"independentScoreAvailable\":%s,\"independentScorePoints\":%" PRId64 ",\"independentScoreActive\":%s",
        owner,available[0]?"true":"false",scoreEffects.points[0],active[0],available[1]?"true":"false",enabled[1]?"true":"false",active[1],
        available[2]?"true":"false",base,active[2],available[3]?"true":"false",fan,active[3],
        available[4]?"true":"false",scoreEffects.points[4],active[4],available[5]?"true":"false",scoreEffects.points[5],active[5]);
}
#endif
