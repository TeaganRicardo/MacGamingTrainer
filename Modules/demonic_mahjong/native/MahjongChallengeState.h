#ifndef MGT_MAHJONG_CHALLENGE_STATE_H
#define MGT_MAHJONG_CHALLENGE_STATE_H
#include "MahjongGuardOwners.h"

// A challenge owns the verified prior cap of one save, not a property of
// another save or a stale physical scene. Neutral after lease release.
static struct {
    MatchBinding save;
    int32_t previous;
    bool bypass;
} oneHealth;
static void retireChallenge(void) {
    clearMatchBinding(&oneHealth.save);oneHealth.previous=0;oneHealth.bypass=false;
}
static bool challengeSameSave(void) {
    if(!oneHealth.save.token[0])return false;
    MatchOwner current;
    if(!guardCurrentSave(&current))return false;
    if(!sameMatchBinding(&oneHealth.save,current)){retireChallenge();return false;}
    return true;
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
