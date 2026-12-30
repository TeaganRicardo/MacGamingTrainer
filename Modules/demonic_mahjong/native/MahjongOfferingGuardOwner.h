#ifndef MGT_MAHJONG_OFFERING_GUARD_OWNER_H
#define MGT_MAHJONG_OFFERING_GUARD_OWNER_H
#include "MahjongInventory.h"
#include "MahjongGuardOwners.h"

static MatchBinding offeringGuardSave, offeringGuardAuthority;
static void clearOfferingGuard(void){clearMatchBinding(&offeringGuardSave);}
static void clearOfferingGuardBinding(void){clearMatchBinding(&offeringGuardAuthority);}
static bool offeringGuardSameSave(void){
    if(!offeringGuardSave.token[0])return false;
    MatchOwner save;
    if(!guardCurrentSave(&save))return false;
    if(!sameMatchBinding(&offeringGuardSave,save)){
        clearOfferingGuard();return false;
    }
    return true;
}
static bool readOfferingGuardOwner(MatchOwner *out,bool active) {
    *out=(MatchOwner){0};
    if(!inventoryAPI.ready||!managed.thread_current()||
        !inventoryAPI.offeringDisplays.items||!inventoryAPI.offeringDisplays.version)return false;
    Object *scene,*again;int32_t id=0;
    if(!staticObject(matchAPI.scene,matchAPI.instance,matchAPI.scene,&scene)||
        unityIdentity(scene,matchAPI.scene,&id)!=OWNER_PRESENT)return false;
    uint8_t ended;
    managed.field_get_value(scene,matchAPI.roundEnded,&ended);
    if(active&&ended)return false;
    MatchInt seed=matchReadInt(scene,matchAPI.battleSeed);
    Object *player=matchChild(scene,matchAPI.scenePlayer,matchAPI.player,NULL);
    Object *container=matchChild(scene,inventoryAPI.sceneOffering,inventoryAPI.offering,NULL);
    if(!seed.present||!player||!container||
        !matchCurrentField(player,inventoryAPI.playerOffering,inventoryAPI.offering,container)||
        !matchCurrentField(container,inventoryAPI.offeringPlayer,matchAPI.player,player))return false;
    Object *list;
    MatchInt count=inventoryReadCount(container,inventoryAPI.offeringDisplays,&list);
    MatchOwner save;
    if(!count.present||!list||!guardCurrentSave(&save)||
        !staticObject(matchAPI.scene,matchAPI.instance,matchAPI.scene,&again)||again!=scene||
        !matchCurrentField(scene,matchAPI.scenePlayer,matchAPI.player,player)||
        !matchCurrentField(scene,inventoryAPI.sceneOffering,inventoryAPI.offering,container)||
        !matchCurrentField(player,inventoryAPI.playerOffering,inventoryAPI.offering,container)||
        !matchCurrentField(container,inventoryAPI.offeringPlayer,matchAPI.player,player)||
        !matchCurrentField(container,inventoryAPI.offeringDisplays.reference,inventoryAPI.offeringDisplays.type,list))return false;
    MatchInt currentSeed=matchReadInt(scene,matchAPI.battleSeed);
    if(!currentSeed.present||currentSeed.value!=seed.value)return false;
    *out=(MatchOwner){{scene,player,container,list,save.refs[0],save.refs[1],save.refs[2]},7,
        ((uint64_t)(uint32_t)seed.value<<32)|(uint32_t)save.seed};
    return true;
}
static bool offeringGuardContains(MatchOwner owner,Object *subject) {
    if(!subject||owner.count!=7)return false;
    int32_t identity=0;
    if(unityIdentity(subject,inventoryAPI.offeringItem.type,&identity)!=OWNER_PRESENT)return false;
    InventoryList list=inventoryAPI.offeringDisplays;
    Object *array,*current;
    MatchInt size=matchReadInt(owner.refs[3],list.size),version=matchReadInt(owner.refs[3],list.version);
    if(!size.present||size.value<=0||!version.present||
        !objectField(owner.refs[3],list.items,list.array,&array)||!array||
        managed.object_get_class(array)!=list.array)return false;
    uint32_t slots=managed.array_length(array),bytes=managed.array_get_byte_length(array),header=managed.array_object_header_size();
    if((uint32_t)size.value>slots||(uint64_t)slots*sizeof(Object*)!=bytes||!header||header%_Alignof(Object*))return false;
    unsigned hits=0;
    for(int32_t i=0;i<size.value;++i){
        Object *item;
        memcpy(&item,(const unsigned char*)array+header+(size_t)i*sizeof(item),sizeof(item));
        if(item==subject)++hits;
    }
    return hits==1&&matchReadInt(owner.refs[3],list.version).value==version.value&&
        objectField(owner.refs[3],list.items,list.array,&current)&&current==array&&
        matchCurrentField(owner.refs[2],list.reference,list.type,owner.refs[3])&&
        sameSave(owner.refs[4],owner.refs[5],owner.refs[6],(int32_t)(uint32_t)owner.seed);
}
#endif
