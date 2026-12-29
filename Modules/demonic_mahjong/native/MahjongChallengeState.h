#ifndef MGT_MAHJONG_CHALLENGE_STATE_H
#define MGT_MAHJONG_CHALLENGE_STATE_H
#include "MahjongGuardOwners.h"
#include <stdatomic.h>

// A challenge owns the previously witnessed cap of one active native run.
// Saver and slot can survive New Game; the native map seed/activity fields
// distinguish the run rather than silently retargeting the old cap.
static struct {
    MatchBinding save;
    int32_t previous;
    uint64_t epoch;
    bool bypass;
} oneHealth;
static Field *challengeRunActive,*challengeRunSeed;
static MatchBinding challengeBinding;
static _Atomic uint64_t challengeRunEpoch;
static uint64_t challengeBindingEpoch;
static uint64_t challengeEpoch(void){return atomic_load_explicit(&challengeRunEpoch,memory_order_acquire);}
static void noteChallengeNewRun(void){atomic_fetch_add_explicit(&challengeRunEpoch,1,memory_order_acq_rel);}
static bool bindChallengeCapability(MatchOwner owner){
    uint64_t epoch=challengeEpoch();
    if(challengeBindingEpoch!=epoch)clearMatchBinding(&challengeBinding);
    challengeBindingEpoch=epoch;
    return bindMatchOwner(&challengeBinding,owner);
}
static bool sameChallengeCapability(MatchOwner owner){
    return challengeBindingEpoch==challengeEpoch()&&sameMatchBinding(&challengeBinding,owner);
}
static void bindChallengeRun(void){
    challengeRunActive=typedField(api.saver,"_mapHasUncompletedGame",api.boolean,false);
    challengeRunSeed=typedField(api.saver,"_mapCurGameRandomSeed",api.integer,false);
}
static void retireChallenge(void) {
    clearMatchBinding(&oneHealth.save);clearMatchBinding(&challengeBinding);oneHealth.previous=0;oneHealth.epoch=0;oneHealth.bypass=false;
}
static void clearChallengeBinding(void){clearMatchBinding(&challengeBinding);}
typedef enum { CHALLENGE_NO_HOLD, CHALLENGE_SAME_SAVE, CHALLENGE_REPLACED_SAVE, CHALLENGE_UNKNOWN_SAVE } ChallengeSaveState;
// A readable inactive run is known finished, not an unknown owner.
static bool challengeCurrentRun(MatchOwner *owner,bool *active){
    MatchOwner save;
    if(!challengeRunActive||!challengeRunSeed||!guardCurrentSave(&save))return false;
    uint8_t running;
    int32_t seed;
    managed.field_get_value(save.refs[1],challengeRunActive,&running);
    managed.field_get_value(save.refs[1],challengeRunSeed,&seed);
    if(!sameSave(save.refs[0],save.refs[1],save.refs[2],(int32_t)save.seed))return false;
    save.seed=((uint64_t)(uint32_t)seed<<32)|(uint32_t)save.seed;
    *owner=save;*active=running!=0;return true;
}
static ChallengeSaveState challengeReleaseSaveState(void) {
    if(!oneHealth.save.token[0])return CHALLENGE_NO_HOLD;
    if(oneHealth.epoch!=challengeEpoch())return CHALLENGE_REPLACED_SAVE;
    MatchOwner current;bool active;
    if(!challengeCurrentRun(&current,&active))return CHALLENGE_UNKNOWN_SAVE;
    return active&&sameMatchBinding(&oneHealth.save,current)?CHALLENGE_SAME_SAVE:CHALLENGE_REPLACED_SAVE;
}
static bool challengeStandaloneSaveAllowed(OwnerObservation scene,bool ended,OwnerObservation map) {
    return (scene==OWNER_ABSENT||(scene==OWNER_PRESENT&&ended))&&map==OWNER_ABSENT;
}
static bool challengeSameSave(void) {
    ChallengeSaveState state=challengeReleaseSaveState();
    if(state==CHALLENGE_REPLACED_SAVE)retireChallenge();
    return state==CHALLENGE_SAME_SAVE;
}
static bool challengeMatchSubject(Object *subject) {
    if(!challengeSameSave()||oneHealth.bypass||!subject)return false;
    Object *scene,*again;int32_t id;
    if(!staticObject(matchAPI.scene,matchAPI.instance,matchAPI.scene,&scene)||
        unityIdentity(scene,matchAPI.scene,&id)!=OWNER_PRESENT)return false;
    Object *player=matchChild(scene,matchAPI.scenePlayer,matchAPI.player,NULL);
    Object *pipeline=matchChild(scene,vitalAPI.scenePipeline,vitalAPI.pipeline,NULL);
    return player&&pipeline&&matchCurrentField(player,vitalAPI.playerPipeline,vitalAPI.pipeline,pipeline)&&
        matchCurrentField(pipeline,vitalAPI.pipelinePlayer,matchAPI.player,player)&&
        matchCurrentField(player,matchAPI.playerHP,matchAPI.hp,subject)&&
        matchCurrentField(scene,vitalAPI.sceneHP,matchAPI.hp,subject)&&
        matchCurrentField(pipeline,vitalAPI.pipelineHP,matchAPI.hp,subject)&&
        staticObject(matchAPI.scene,matchAPI.instance,matchAPI.scene,&again)&&again==scene&&challengeSameSave();
}
#endif
