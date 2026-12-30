#ifndef MGT_MAHJONG_GUARD_OWNERS_H
#define MGT_MAHJONG_GUARD_OWNERS_H
#include "MahjongVitals.h"
typedef enum { GUARD_HEALTH, GUARD_SOUL, GUARD_COUNT } GuardKind;
typedef struct {
    MatchBinding save;
} MahjongGuard;
static MahjongGuard guards[GUARD_COUNT];
static void clearGuards(void) {
    for (size_t i=0; i<GUARD_COUNT; ++i) clearMatchBinding(&guards[i].save);
}
static bool guardCurrentSave(MatchOwner *owner) {
    Object *manager,*saver,*gameSaver; int32_t slot;
    if (!currentVitalSave(&manager,&saver,&gameSaver,&slot)) return false;
    *owner=(MatchOwner){{manager,saver,gameSaver},3,(uint32_t)slot};
    return true;
}
static bool guardSaveEnabled(GuardKind kind) {
    MatchBinding *binding=&guards[kind].save;
    if (!binding->token[0]) return false;
    MatchOwner owned;
    if (!guardCurrentSave(&owned)) return false;
    if (!sameMatchBinding(binding,owned)) {
        clearMatchBinding(binding); // verified different save, not temporary load uncertainty
        return false;
    }
    return true;
}
static bool guardSubject(GuardKind kind, Object *subject) {
    // The physical owner must still be the current SceneHelper/player/pipeline
    // and its exact HP/Soul component. Settlement may occur after roundEnded;
    // do not erase a valid same-scene protection at that intermediate flag.
    if (!subject || !vitalAPI.ready || !guardSaveEnabled(kind)) return false;
    Object *scene,*again;
    int32_t id=0;
    if (!staticObject(matchAPI.scene,matchAPI.instance,matchAPI.scene,&scene) ||
        unityIdentity(scene,matchAPI.scene,&id)!=OWNER_PRESENT) return false;
    Object *player=matchChild(scene,matchAPI.scenePlayer,matchAPI.player,NULL);
    Object *pipeline=matchChild(scene,vitalAPI.scenePipeline,vitalAPI.pipeline,NULL);
    if (!player || !pipeline ||
        !matchCurrentField(player,vitalAPI.playerPipeline,vitalAPI.pipeline,pipeline) ||
        !matchCurrentField(pipeline,vitalAPI.pipelinePlayer,matchAPI.player,player)) return false;
    bool exact = kind == GUARD_HEALTH ?
        matchCurrentField(player,matchAPI.playerHP,matchAPI.hp,subject) &&
        matchCurrentField(scene,vitalAPI.sceneHP,matchAPI.hp,subject) &&
        matchCurrentField(pipeline,vitalAPI.pipelineHP,matchAPI.hp,subject) :
        matchCurrentField(player,matchAPI.playerSoul,matchAPI.soul,subject) &&
        matchCurrentField(pipeline,vitalAPI.pipelineSoul,matchAPI.soul,subject);
    return exact && staticObject(matchAPI.scene,matchAPI.instance,matchAPI.scene,&again) && again==scene &&
        guardSaveEnabled(kind);
}

#endif
