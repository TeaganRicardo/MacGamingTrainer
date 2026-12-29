#ifndef MGT_MAHJONG_SCORE_EFFECTS_H
#define MGT_MAHJONG_SCORE_EFFECTS_H
#include "MahjongMatchMutations.h"
#include "MahjongGuardOwners.h"
#include "MailboxPinnedEntry.h"

typedef struct { uint32_t flags, high, low, middle; } ScoreDecimal;
_Static_assert(sizeof(ScoreDecimal)==16,"Decimal register ABI");
typedef enum { SCORE_FINAL, SCORE_OPPONENT, SCORE_EFFECT_COUNT } ScoreEffectKind;
typedef enum { SCORE_ADD_PLAYER, SCORE_ENQUEUE_PLAYER, SCORE_ADD_AI, SCORE_ENTRY_COUNT } ScoreEntry;
static struct {
    bool ready;
    Class *animation, *overflow;
    Field *target;
    const Method *add, *multiply;
    uintptr_t image;
    bool installed[SCORE_ENTRY_COUNT];
    int32_t points[SCORE_EFFECT_COUNT];
    MatchBinding save[SCORE_EFFECT_COUNT];
} scoreEffects={.points={100,0}};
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
static const int32_t scoreNeutral[]={100,0};
static void clearScoreEffect(ScoreEffectKind kind) {
    clearMatchBinding(&scoreEffects.save[kind]);scoreEffects.points[kind]=scoreNeutral[kind];
}
static void clearScoreEffects(void) {
    clearScoreEffect(SCORE_FINAL);clearScoreEffect(SCORE_OPPONENT);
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
static const uintptr_t scoreEntries[]={0x38a22ec,0x38a339c,0x38a2df8};
static const uint8_t scoreOriginal[][16]={
    {0xff,0x83,0x01,0xd1,0xf8,0x5f,0x02,0xa9,0xf6,0x57,0x03,0xa9,0xf4,0x4f,0x04,0xa9},
    {0xf8,0x5f,0xbc,0xa9,0xf6,0x57,0x01,0xa9,0xf4,0x4f,0x02,0xa9,0xfd,0x7b,0x03,0xa9},
    {0xff,0x03,0x03,0xd1,0xe9,0x23,0x05,0x6d,0xfc,0x6f,0x06,0xa9,0xfa,0x67,0x07,0xa9}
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
static const uintptr_t scoreWrappers[]={(uintptr_t)scorePlayerEntry,(uintptr_t)scoreEnqueueEntry,(uintptr_t)scoreAIEntry};
static uintptr_t *const scoreResumes[]={&mahjong_score_player_resume,&mahjong_score_enqueue_resume,&mahjong_score_ai_resume};
static void bindScoreEffectImage(uintptr_t base){scoreEffects.image=base;}
static bool scoreEntryAvailable(ScoreEntry entry) {
    if(!scoreEffects.image||!bindScoreEffectAPI())return false;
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
    return kind==SCORE_FINAL?scoreEntryAvailable(SCORE_ADD_PLAYER)&&scoreEntryAvailable(SCORE_ENQUEUE_PLAYER):scoreEntryAvailable(SCORE_ADD_AI);
}
static bool scoreEffectInstalled(ScoreEffectKind kind) {
    return kind==SCORE_FINAL?scoreEffects.installed[SCORE_ADD_PLAYER]&&scoreEffects.installed[SCORE_ENQUEUE_PLAYER]:scoreEffects.installed[SCORE_ADD_AI];
}
typedef struct {char owner[33];ScoreEffectKind kind;const char *id;int32_t requested;} ScoreEffectRequest;
static bool parseScoreEffect(const MGTMailboxRequest *request,ScoreEffectRequest *out) {
    const char prefix[]="score_effect:";size_t n=sizeof(prefix)-1;
    if(request->length<n+40||request->length>=64||memcmp(request->source,prefix,n))return false;
    char text[64];memcpy(text,request->source,request->length);text[request->length]=0;
    if(strlen(text)!=request->length)return false;
    char *owner=text+n,*effect=owner+33;
    if(owner[32]!=':')return false;
    for(size_t i=0;i<32;++i)if(!((owner[i]>='0'&&owner[i]<='9')||(owner[i]>='a'&&owner[i]<='f')))return false;
    memcpy(out->owner,owner,32);out->owner[32]=0;
    char *amount=strchr(effect,':');if(!amount||!amount[1])return false;*amount++=0;
    if(!strcmp(effect,"final")){out->kind=SCORE_FINAL;out->id="final";}
    else if(!strcmp(effect,"opponent")){out->kind=SCORE_OPPONENT;out->id="opponent";}
    else return false;
    for(char *p=amount;*p;++p)if(*p<'0'||*p>'9')return false;
    char *end;errno=0;long value=strtol(amount,&end,10);
    if(errno||*end||value<0||value>(out->kind==SCORE_FINAL?1000:1))return false;
    out->requested=(int32_t)value;return true;
}
static MatchOutcome executeScoreEffect(ScoreEffectRequest request,int32_t *actual,bool *hasActual) {
    ScoreEffectKind kind=request.kind;*hasActual=false;
    if(request.requested==scoreNeutral[kind]){
        clearScoreEffect(kind);*actual=request.requested;*hasActual=true;return MATCH_CONFIRMED;
    }
    MahjongMatchObservation before;MatchOwners owners;MatchOwner save;
    if(strcmp(scoreBinding.token,request.owner)||!observeMatchOwner(&before,&owners)||!sameScoreBinding(owners.score)||
        !guardCurrentSave(&save)||!scoreEffectAvailable(kind))return MATCH_NOT_STARTED;
    bool installed=kind==SCORE_FINAL?scoreInstallEntry(SCORE_ADD_PLAYER)&&scoreInstallEntry(SCORE_ENQUEUE_PLAYER):scoreInstallEntry(SCORE_ADD_AI);
    MatchOwner now;MatchOwners currentOwners;
    if(!installed||process_tainted||!guardCurrentSave(&now)||now.seed!=save.seed||
        now.refs[0]!=save.refs[0]||now.refs[1]!=save.refs[1]||now.refs[2]!=save.refs[2]||
        !observeMatchOwner(&before,&currentOwners)||!sameScoreBinding(currentOwners.score)||
        !bindMatchOwner(&scoreEffects.save[kind],save))return MATCH_NOT_STARTED;
    scoreEffects.points[kind]=request.requested;*actual=request.requested;*hasActual=true;return MATCH_CONFIRMED;
}
static void formatScoreEffects(const MahjongMatchObservation *match,char text[512]) {
    MatchOwner save;bool known=guardCurrentSave(&save);
    bool enabled[SCORE_EFFECT_COUNT],available[SCORE_EFFECT_COUNT];const char *active[SCORE_EFFECT_COUNT];
    for(size_t i=0;i<SCORE_EFFECT_COUNT;++i){
        bool same=scoreSaveEnabled((ScoreEffectKind)i);
        enabled[i]=scoreEffects.points[i]!=scoreNeutral[i];
        available[i]=known&&match->scoreOwner[0]&&scoreEffectAvailable((ScoreEffectKind)i);
        active[i]=available[i]&&(!enabled[i]||same)?(enabled[i]&&scoreEffectInstalled((ScoreEffectKind)i)?"true":"false"):"null";
    }
    char owner[36]="null";
    if(available[0]||available[1])snprintf(owner,sizeof(owner),"\"%s\"",match->scoreOwner);
    snprintf(text,512,"\"scoreEffectOwner\":%s,\"finalScoreAvailable\":%s,\"finalScorePoints\":%d,\"finalScoreActive\":%s,"
        "\"opponentScoreGuardAvailable\":%s,\"opponentScoreGuardEnabled\":%s,\"opponentScoreGuard\":%s",
        owner,available[0]?"true":"false",scoreEffects.points[0],active[0],available[1]?"true":"false",enabled[1]?"true":"false",active[1]);
}
#endif
