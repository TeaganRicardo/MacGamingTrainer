#ifndef MGT_MAHJONG_ONE_HEALTH_H
#define MGT_MAHJONG_ONE_HEALTH_H
#include "MahjongGuards.h"
#include "MahjongMapVitals.h"
#include "MahjongChallengeState.h"

__attribute__((used)) static uintptr_t mahjong_challenge_resume,mahjong_challenge_init_resume;
static bool challengeInstalled[2];
static const uintptr_t challengeEntries[]={0x3898834,0x39e0cb4};
static const uint8_t challengeOriginalBytes[16]={0xfc,0x6f,0xba,0xa9,0xfa,0x67,0x01,0xa9,0xf8,0x5f,0x02,0xa9,0xf6,0x57,0x03,0xa9};
__attribute__((used,naked,noinline)) static void challengeOriginal(Object *subject,int32_t value,const Method *method) {
    __asm__ volatile(".long 0xa9ba6ffc\n.long 0xa90167fa\n.long 0xa9025ff8\n.long 0xa90357f6\n"
        "adrp x16, _mahjong_challenge_resume@PAGE\nldr x16,[x16,_mahjong_challenge_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,noinline)) static void challengeHook(Object *subject,int32_t value,const Method *method) {
    if(pthread_main_np()&&challengeMatchSubject(subject)&&mahjongEffectLeaseCurrent())value=1;
    challengeOriginal(subject,value,method);
}
__attribute__((used,naked,noinline)) static void challengeInitOriginal(Object *pipeline,Object *callback,const Method *method) {
    __asm__ volatile(".long 0xa9ba6ffc\n.long 0xa90167fa\n.long 0xa9025ff8\n.long 0xa90357f6\n"
        "adrp x16, _mahjong_challenge_init_resume@PAGE\nldr x16,[x16,_mahjong_challenge_init_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,noinline)) static void challengeInitHook(Object *pipeline,Object *callback,const Method *method) {
    challengeInitOriginal(pipeline,callback,method);
    // OnXiaoChouInitApply independently adds the same max-HP delta to
    // Saver's backing field after AddHpMax. Reconcile only that native
    // event's exact owner; no periodic repair or unrelated Saver writes.
    if(!pthread_main_np()||!challengeSameSave()||oneHealth.bypass)return;
    Object *hp=matchChild(pipeline,vitalAPI.pipelineHP,matchAPI.hp,NULL);
    if(!challengeMatchSubject(hp))return;
    Object *manager,*saver,*gameSaver;int32_t slot;
    if(!currentNativeSave(&manager,&saver,&gameSaver,&slot)||!challengeSameSave())return;
    MatchInt cap=matchReadInt(hp,matchAPI.hpMax),saved=matchReadInt(saver,vitalAPI.savedMaxHealth);
    if(!cap.present||cap.value!=1||!saved.present||saved.value==1)return;
    int32_t one=1;Object *ignored;
    if(!mahjongEffectLeaseCurrent())return;
    (void)callChecked(vitalAPI.saveHPMax,saver,(void *[]){&one},&ignored);
}
static uintptr_t challengeWrapper(size_t i){return i==0?(uintptr_t)challengeHook:(uintptr_t)challengeInitHook;}
static bool challengeMatchFullyInstalled(void){return challengeInstalled[0]&&challengeInstalled[1];}
static bool challengeMatchAvailable(void) {
    if(!guardImage||!vitalAPI.changeHPMax||!vitalAPI.saveHPMax)return false;
    Class *callback=managed.class_from_name(gameImage,"MaJiang.PlayMaJiang.XiaoChouPaiCommon.Interfaces","IOnXiaoChouInitApply");
    Class *empty=managed.class_from_name(coreImage,"System","Void");
    if(!signature(vitalAPI.pipeline,"OnXiaoChouInitApply",false,empty,1,(Class *[]){callback}))return false;
    for(size_t i=0;i<2;++i){
        uint8_t observed[16],expected[16];
        if(challengeInstalled[i])mgtArm64AbsoluteJump(expected,challengeWrapper(i));
        else memcpy(expected,challengeOriginalBytes,16);
        if(!readSelf(guardImage+challengeEntries[i],observed,16)||memcmp(expected,observed,16))return false;
    }
    return true;
}
static bool installChallengeMatch(void) {
    if(!challengeMatchAvailable())return false;
    for(size_t i=0;i<2;++i)if(!challengeInstalled[i]){
        uintptr_t *resume=i==0?&mahjong_challenge_resume:&mahjong_challenge_init_resume;
        uint64_t now=mgt_mailbox_monotonic_ns();
        if(!now||mgtInstallPinnedArm64Entry(guardImage+challengeEntries[i],challengeOriginalBytes,challengeWrapper(i),
            resume,now+UINT64_C(1000000000)))return false;
        challengeInstalled[i]=true;
    }
    return challengeMatchAvailable();
}
// Native New Game may reuse the same Saver, slot and even chosen seed.
// This exact static reset event runs before any new-run writes; the neutral
// hook only advances local ownership generation, never invokes a gameplay edit.
__attribute__((used)) static uintptr_t mahjong_challenge_reset_resume;
static bool challengeResetInstalled;
static const uintptr_t challengeResetEntry=0x3d39ef0;
static const uint8_t challengeResetOriginalBytes[16]={0xf6,0x57,0xbd,0xa9,0xf4,0x4f,0x01,0xa9,0xfd,0x7b,0x02,0xa9,0xfd,0x83,0x00,0x91};
__attribute__((used,naked,noinline)) static void challengeResetOriginal(const Method *method){
    __asm__ volatile(".long 0xa9bd57f6\n.long 0xa9014ff4\n.long 0xa9027bfd\n.long 0x910083fd\n"
        "adrp x16,_mahjong_challenge_reset_resume@PAGE\nldr x16,[x16,_mahjong_challenge_reset_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,noinline)) static void challengeResetHook(const Method *method){
    noteNativeNewRun();challengeResetOriginal(method);
}
static bool challengeResetAvailable(void){
    if(!guardImage||!challengeResetInstalled)return false;
    uint8_t observed[16],expected[16];
    mgtArm64AbsoluteJump(expected,(uintptr_t)challengeResetHook);
    return readSelf(guardImage+challengeResetEntry,observed,16)&&!memcmp(observed,expected,16);
}
static void bindChallengeReset(const Image *game,const Image *core){
    if(challengeResetInstalled||!guardImage||!challengeRunSeed||!challengeRunActive)return;
    Class *map=managed.class_from_name(game,"MaJiang.GameMap","GameMapMgr");
    Class *empty=managed.class_from_name(core,"System","Void");
    if(!getter(map,"ClearSaverOnNewGame1",true,empty))return;
    uint8_t observed[16];
    if(!readSelf(guardImage+challengeResetEntry,observed,16)||memcmp(observed,challengeResetOriginalBytes,16))return;
    uint64_t now=mgt_mailbox_monotonic_ns();
    if(now&&!mgtInstallPinnedArm64Entry(guardImage+challengeResetEntry,challengeResetOriginalBytes,
        (uintptr_t)challengeResetHook,&mahjong_challenge_reset_resume,now+UINT64_C(1000000000)))
        challengeResetInstalled=nativeRunEpochReady=true;
}
typedef struct {MatchBinding *binding;int32_t cap;bool match;MatchOwner capability;} ChallengeOwner;
static bool currentChallengeOwner(ChallengeOwner *out,bool bind) {
    MatchOwner run;bool active;
    if(!challengeResetAvailable()||!challengeCurrentRun(&run,&active)||!active)return false;
    VitalObservation match;
    if(readVitals(&match)&&match.healthOwner.count&&match.maxHealth.present&&
        match.savedMaxHealth.present&&match.maxHealth.value==match.savedMaxHealth.value&&challengeMatchAvailable()){
        if(bind&&!bindRunOwner(&healthBinding,match.healthOwner))return false;
        if(!sameRunBinding(&healthBinding,match.healthOwner))return false;
        match.healthOwner.seed=run.seed;
        *out=(ChallengeOwner){&healthBinding,match.maxHealth.value,true,match.healthOwner};return true;
    }
    Object *scene;
    int32_t sceneID;
    if(staticObject(matchAPI.scene,matchAPI.instance,matchAPI.scene,&scene)&&
        unityIdentity(scene,matchAPI.scene,&sceneID)==OWNER_PRESENT){
        uint8_t ended;
        managed.field_get_value(scene,matchAPI.roundEnded,&ended);
        if(!ended)return false; // do not retarget a live match into an older map wrapper
    }
    MapGuardValue map;
    if(mapGuardAvailable(guardImage)&&mapWriteAvailable()&&readMapGuardValue(GUARD_HEALTH,&map)&&mapVitalMirror(GUARD_HEALTH,map)){
        if(bind&&!bindRunOwner(&mapGuardBinding[GUARD_HEALTH],map.owner))return false;
        if(!sameRunBinding(&mapGuardBinding[GUARD_HEALTH],map.owner))return false;
        map.owner.seed=run.seed;
        *out=(ChallengeOwner){&mapGuardBinding[GUARD_HEALTH],map.cap,false,map.owner};return true;
    }
    return false;
}
static MatchOutcome changeChallengeCap(ChallengeOwner owner,int32_t cap,int32_t *actual,bool *hasActual) {
    VitalRequest request={.kind=VITAL_MAX_HEALTH,.id="maxHealth",.requested=cap};
    memcpy(request.owner,owner.binding->token,33);
    oneHealth.bypass=true;
    bool old=guardBypass[GUARD_HEALTH];guardBypass[GUARD_HEALTH]=true;
    MatchOutcome result=owner.match?executeVital(request,actual,hasActual):executeMapVital(request,actual,hasActual);
    guardBypass[GUARD_HEALTH]=old;oneHealth.bypass=false;
    return result;
}
// OFF neutralizes future effects immediately. Restore only the exact saved
// cap when the current same-save physical owner still reads our held value.
static bool restoreChallengeSaveWithoutScene(int32_t previous) {
    Object *scene,*global,*manager,*saver,*gameSaver;int32_t slot,id;
    // Only when the match is definitively absent/ended and the map is
    // absent does the current exact Saver stand alone as the cap owner.
    if(!staticObject(matchAPI.scene,matchAPI.instance,matchAPI.scene,&scene))return false;
    OwnerObservation sceneState=unityIdentity(scene,matchAPI.scene,&id);
    uint8_t ended=0;
    if(sceneState==OWNER_PRESENT)managed.field_get_value(scene,matchAPI.roundEnded,&ended);
    if(!staticObject(api.global,api.globalInstance,api.global,&global)||
        !challengeStandaloneSaveAllowed(sceneState,ended!=0,unityIdentity(global,api.global,&id))||
        !currentNativeSave(&manager,&saver,&gameSaver,&slot)||!challengeSameSave()||
        !vitalAPI.savedMaxHealth||!vitalAPI.saveHPMax)return false;
    MatchInt cap=matchReadInt(saver,vitalAPI.savedMaxHealth);
    if(!cap.present)return false;
    if(cap.value!=1)return true;
    Object *ignored;
    bool invoked=callChecked(vitalAPI.saveHPMax,saver,(void *[]){&previous},&ignored);
    MatchInt actual=matchReadInt(saver,vitalAPI.savedMaxHealth);
    return invoked&&sameSave(manager,saver,gameSaver,slot)&&challengeSameSave()&&actual.present&&actual.value==previous;
}
static bool clearChallenge(void) {
    ChallengeSaveState state=challengeReleaseSaveState();
    if(state==CHALLENGE_NO_HOLD)return true;
    if(state!=CHALLENGE_SAME_SAVE){retireChallenge();return state==CHALLENGE_REPLACED_SAVE;}
    int32_t previous=oneHealth.previous;
    ChallengeOwner owner;
    if(!currentChallengeOwner(&owner,true)){
        bool restored=restoreChallengeSaveWithoutScene(previous);retireChallenge();return restored;
    }
    if(owner.cap!=1){retireChallenge();return true;}
    int32_t actual;bool hasActual;
    MatchOutcome result=changeChallengeCap(owner,previous,&actual,&hasActual);
    bool same=challengeSameSave();retireChallenge();
    return same&&result==MATCH_CONFIRMED&&hasActual&&actual==previous;
}
typedef struct {char owner[33];int32_t requested;} ChallengeRequest;
static bool parseChallenge(const MGTMailboxRequest *request,ChallengeRequest *out) {
    const char prefix[]="one_health:";size_t n=sizeof(prefix)-1;
    if(request->length!=n+34||memcmp(request->source,prefix,n)||request->source[n+32]!=':')return false;
    for(size_t i=0;i<32;++i){unsigned char c=request->source[n+i];if(!((c>='0'&&c<='9')||(c>='a'&&c<='f')))return false;}
    unsigned char value=request->source[n+33];if(value!='0'&&value!='1')return false;
    memcpy(out->owner,request->source+n,32);out->owner[32]=0;out->requested=value-'0';return true;
}
static MatchOutcome executeChallenge(ChallengeRequest request,int32_t *actual,bool *hasActual) {
    *hasActual=false;
    if(!request.requested){
        bool restored=clearChallenge();*actual=0;*hasActual=true;
        return restored?MATCH_CONFIRMED:MATCH_UNCONFIRMED;
    }
    ChallengeOwner owner;MatchOwner save;bool active;uint64_t epoch=nativeRunEpoch();
    if(!challengeCurrentRun(&save,&active)||!active||!currentChallengeOwner(&owner,false)||strcmp(challengeBinding.token,request.owner)||
        !sameChallengeCapability(owner.capability)||owner.cap<1)
        return MATCH_NOT_STARTED;
    if(challengeSameSave()){
        if(owner.cap!=1)return MATCH_NOT_STARTED;
        *actual=1;*hasActual=true;return MATCH_CONFIRMED;
    }
    // Install both known root paths before touching the cap, so the setting
    // naturally follows map/match transitions of the same run.
    bool matchReady=challengeMatchAvailable()&&installChallengeMatch();
    bool mapReady=mapGuardAvailable(guardImage)&&installMapGuards(guardImage);
    if(process_tainted||(owner.match?!matchReady:!mapReady))return MATCH_NOT_STARTED;
    MatchOwner now;
    if(epoch!=nativeRunEpoch()||!challengeCurrentRun(&now,&active)||!active||now.seed!=save.seed||now.refs[0]!=save.refs[0]||now.refs[1]!=save.refs[1]||now.refs[2]!=save.refs[2]||
        !currentChallengeOwner(&owner,false)||strcmp(challengeBinding.token,request.owner)||!sameChallengeCapability(owner.capability)||!bindMatchOwner(&oneHealth.save,save))
        return MATCH_NOT_STARTED;
    oneHealth.previous=owner.cap;oneHealth.epoch=epoch;
    int32_t cap;bool hasCap;
    MatchOutcome result=changeChallengeCap(owner,1,&cap,&hasCap);
    if(result==MATCH_NOT_STARTED){retireChallenge();return result;}
    if(hasCap&&cap==1){*actual=1;*hasActual=true;}
    // Keep the exact previous-cap witness after an unconfirmed write. A
    // later release may still verify and restore the held cap, never replay.
    return result==MATCH_CONFIRMED&&*hasActual&&challengeSameSave()?MATCH_CONFIRMED:MATCH_UNCONFIRMED;
}
static void formatChallenge(char text[256]) {
    bool same=challengeSameSave();
    ChallengeOwner owner;bool available=currentChallengeOwner(&owner,false)&&bindChallengeCapability(owner.capability);
    if(!available)clearChallengeBinding();
    bool enabled=oneHealth.save.token[0]!=0;
    const char *active=available&&(!enabled||same)?(enabled&&owner.cap==1&&
        (owner.match?challengeMatchFullyInstalled():mapGuardFullyInstalled())?"true":"false"):"null";
    char token[36]="null";
    if(available)snprintf(token,sizeof(token),"\"%s\"",challengeBinding.token);
    snprintf(text,256,"\"oneHealthAvailable\":%s,\"oneHealthEnabled\":%s,\"oneHealth\":%s,\"oneHealthOwner\":%s",
        available?"true":"false",enabled?"true":"false",active,token);
}
#endif
