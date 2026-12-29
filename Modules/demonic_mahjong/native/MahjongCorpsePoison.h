#ifndef MGT_MAHJONG_CORPSE_POISON_H
#define MGT_MAHJONG_CORPSE_POISON_H
#include "MahjongVitals.h"
#include "MahjongMatchMutations.h"
static struct {
    Class *display,*buff,*interface;
    Field *instance,*pipeline,*displayBuff,*buffController,*buffPipeline,*count;
    const Method *clear,*refresh;
    bool ready;
} corpseAPI;
static MatchBinding corpseBinding;
static void clearCorpseBinding(void){clearMatchBinding(&corpseBinding);}
static void bindCorpsePoison(const Image *game,const Image *core){
    corpseAPI.display=managed.class_from_name(game,"MaJiang.PlayMaJiang.Player.PlayerXiaoChouPai","ShiDuDisplay");
    corpseAPI.buff=managed.class_from_name(game,"MaJiang.PlayMaJiang.Player.PlayerXiaoChouPai.ShiDuBuff","ShiDuBuff");
    corpseAPI.interface=managed.class_from_name(game,"MaJiang.PlayMaJiang","IPipeline");
    Class *empty=managed.class_from_name(core,"System","Void");
    corpseAPI.instance=typedField(corpseAPI.display,"m_ins",corpseAPI.display,true);
    corpseAPI.pipeline=typedField(corpseAPI.display,"m_pipeline",corpseAPI.interface,false);
    corpseAPI.displayBuff=typedField(corpseAPI.display,"_shiDuBuff",corpseAPI.buff,false);
    corpseAPI.buffController=typedField(corpseAPI.buff,"ControllerXiaoChouPai",corpseAPI.display,false);
    corpseAPI.buffPipeline=typedField(corpseAPI.buff,"_playerPipeline",vitalAPI.pipeline,false);
    corpseAPI.count=typedField(corpseAPI.buff,"_count",api.integer,false);
    corpseAPI.clear=getter(corpseAPI.buff,"ClearAll",false,empty);
    corpseAPI.refresh=getter(corpseAPI.buff,"Refresh",false,empty);
    corpseAPI.ready=corpseAPI.instance&&corpseAPI.pipeline&&corpseAPI.displayBuff&&corpseAPI.buffController&&
        corpseAPI.buffPipeline&&corpseAPI.count&&corpseAPI.clear&&corpseAPI.refresh;
}
static bool readCorpsePoison(MatchOwner *owner,int32_t *count){
    *owner=(MatchOwner){0};
    Object *scene,*display,*buff,*manager,*saver,*gameSaver,*again;
    int32_t id,slot;uint8_t ended;
    if(!corpseAPI.ready||!currentNativeSave(&manager,&saver,&gameSaver,&slot)||
        !staticObject(matchAPI.scene,matchAPI.instance,matchAPI.scene,&scene)||
        unityIdentity(scene,matchAPI.scene,&id)!=OWNER_PRESENT)return false;
    managed.field_get_value(scene,matchAPI.roundEnded,&ended);
    if(ended)return false;
    MatchInt seed=matchReadInt(scene,matchAPI.battleSeed);
    Object *player=matchChild(scene,matchAPI.scenePlayer,matchAPI.player,NULL);
    Object *pipeline=matchChild(scene,vitalAPI.scenePipeline,vitalAPI.pipeline,NULL);
    if(!seed.present||!player||!pipeline||!matchCurrentField(player,vitalAPI.playerPipeline,vitalAPI.pipeline,pipeline)||
        !matchCurrentField(pipeline,vitalAPI.pipelinePlayer,matchAPI.player,player)||
        !staticObject(corpseAPI.display,corpseAPI.instance,corpseAPI.display,&display)||
        unityIdentity(display,corpseAPI.display,&id)!=OWNER_PRESENT||
        !matchCurrentField(display,corpseAPI.pipeline,corpseAPI.interface,pipeline)||
        !objectField(display,corpseAPI.displayBuff,corpseAPI.buff,&buff)||unityIdentity(buff,corpseAPI.buff,&id)!=OWNER_PRESENT||
        !matchCurrentField(buff,corpseAPI.buffController,corpseAPI.display,display)||
        !matchCurrentField(buff,corpseAPI.buffPipeline,vitalAPI.pipeline,pipeline))return false;
    managed.field_get_value(buff,corpseAPI.count,count);
    if(*count<0||!sameSave(manager,saver,gameSaver,slot)||
        !staticObject(matchAPI.scene,matchAPI.instance,matchAPI.scene,&again)||again!=scene||
        !staticObject(corpseAPI.display,corpseAPI.instance,corpseAPI.display,&again)||again!=display||
        !matchCurrentField(display,corpseAPI.displayBuff,corpseAPI.buff,buff)||
        !matchCurrentField(scene,vitalAPI.scenePipeline,vitalAPI.pipeline,pipeline))return false;
    MatchInt now=matchReadInt(scene,matchAPI.battleSeed);
    if(!now.present||now.value!=seed.value)return false;
    *owner=(MatchOwner){{scene,player,pipeline,display,buff,manager,saver,gameSaver},8,matchSaveSeed(seed.value,slot)};
    return true;
}
typedef struct {char owner[33];} CorpsePoisonRequest;
static bool parseCorpsePoison(const MGTMailboxRequest *request,CorpsePoisonRequest *out){
    const char prefix[]="clear_corpse_poison:";size_t n=sizeof(prefix)-1;
    if(request->length!=n+32||memcmp(request->source,prefix,n))return false;
    for(size_t i=0;i<32;++i){unsigned char c=request->source[n+i];if(!((c>='0'&&c<='9')||(c>='a'&&c<='f')))return false;}
    memcpy(out->owner,request->source+n,32);out->owner[32]=0;return true;
}
static MatchOutcome executeCorpsePoison(CorpsePoisonRequest req,int32_t *actual,bool *hasActual){
    *hasActual=false;MatchOwner before,after;int32_t count;
    if(strcmp(corpseBinding.token,req.owner)||!readCorpsePoison(&before,&count)||
        !sameMatchBinding(&corpseBinding,before))return MATCH_NOT_STARTED;
    if(!count){*actual=0;*hasActual=true;return MATCH_CONFIRMED;}
    Object *ignored;
    // Vanilla ClearAll clears real effect counts. Vanilla Refresh recomputes
    // the actual aggregate _count, presentation and callbacks.
    if(!callChecked(corpseAPI.clear,before.refs[4],NULL,&ignored))return MATCH_UNCONFIRMED;
    if(!readCorpsePoison(&after,&count)||!sameMatchBinding(&corpseBinding,after))return MATCH_UNCONFIRMED;
    bool invoked=callChecked(corpseAPI.refresh,after.refs[4],NULL,&ignored);
    *hasActual=readCorpsePoison(&after,actual)&&sameMatchBinding(&corpseBinding,after);
    return invoked&&*hasActual&&!*actual?MATCH_CONFIRMED:MATCH_UNCONFIRMED;
}
static int formatCorpsePoison(char *text,size_t capacity){
    MatchOwner owner;int32_t count;
    bool present=readCorpsePoison(&owner,&count);
    if(!present||!bindMatchOwner(&corpseBinding,owner)){
        clearCorpseBinding();return snprintf(text,capacity,"null");
    }
    return snprintf(text,capacity,"{\"owner\":\"%s\",\"count\":%d}",corpseBinding.token,count);
}
#endif
