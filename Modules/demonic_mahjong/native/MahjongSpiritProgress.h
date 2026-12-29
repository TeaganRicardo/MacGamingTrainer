#ifndef MGT_MAHJONG_SPIRIT_PROGRESS_H
#define MGT_MAHJONG_SPIRIT_PROGRESS_H
#include "MahjongInventoryMutations.h"
#include <math.h>

static struct {
    Class *saved,*single,*buffList,*buff,*pixiu,*cat,*egg,*counter;
    Field *savedData,*savedID,*savedGrowth,*savedCharge,*growthBuff,*buffValue,*growthMulti,
          *catThreshold,*eggCount,*eggCounter;
    const Method *getBuffList,*applyGrowth,*getCatCount,*setCatCount,*setEggCounter;
    bool growthReady,catReady,eggReady;
} spiritProgressAPI;
static void bindSpiritProgress(const Image *game,const Image *core) {
    memset(&spiritProgressAPI,0,sizeof(spiritProgressAPI));
    Class *empty=managed.class_from_name(core,"System","Void");
    const char *space="MaJiang.PlayMaJiang.Player.PlayerXiaoChouPai";
    spiritProgressAPI.saved=managed.class_from_name(game,"MaJiang.DataConstruct.XiaoChouPai","XiaoChouSaveData");
    spiritProgressAPI.single=managed.class_from_name(core,"System","Single");
    spiritProgressAPI.savedData=typedField(inventoryAPI.spiritItem.type,"<XiaoChouSaveData>k__BackingField",spiritProgressAPI.saved,false);
    spiritProgressAPI.savedID=typedField(spiritProgressAPI.saved,"id",inventoryAPI.spiritItem.idType,false);
    spiritProgressAPI.savedGrowth=typedField(spiritProgressAPI.saved,"permanentAddBaseScore",spiritProgressAPI.single,false);
    spiritProgressAPI.savedCharge=typedField(spiritProgressAPI.saved,"addUpTimes",api.integer,false);
    spiritProgressAPI.buffList=managed.class_from_name(game,"MaJiang.PlayMaJiang.Buff","BuffList");
    spiritProgressAPI.buff=managed.class_from_name(game,"MaJiang.PlayMaJiang.Buff.BuffPayloads","FloatBuffPayload");
    spiritProgressAPI.pixiu=managed.class_from_name(game,space,"PiXiuDisplay");
    spiritProgressAPI.growthBuff=typedField(spiritProgressAPI.pixiu,"_buffPayload",spiritProgressAPI.buff,false);
    spiritProgressAPI.buffValue=typedField(spiritProgressAPI.buff,"value",spiritProgressAPI.single,false);
    spiritProgressAPI.growthMulti=typedField(spiritProgressAPI.pixiu,"_multi",spiritProgressAPI.single,false);
    spiritProgressAPI.getBuffList=getter(inventoryAPI.pipeline,"get_BuffList",false,spiritProgressAPI.buffList);
    spiritProgressAPI.applyGrowth=signature(spiritProgressAPI.pixiu,"EnsureInitPayload",false,empty,2,
        (Class *[]){spiritProgressAPI.buffList,spiritProgressAPI.single});
    spiritProgressAPI.cat=managed.class_from_name(game,space,"ShunXinMaoDisplay");
    spiritProgressAPI.catThreshold=typedField(inventoryAPI.spiritItem.payload,"requiredCount",api.integer,false);
    spiritProgressAPI.getCatCount=getter(spiritProgressAPI.cat,"get_Count",false,api.integer);
    spiritProgressAPI.setCatCount=signature(spiritProgressAPI.cat,"set_Count",false,empty,1,(Class *[]){api.integer});
    spiritProgressAPI.egg=managed.class_from_name(game,space,"ChouLouDeDanDisplay");
    spiritProgressAPI.counter=managed.class_from_name(game,"MaJiang","ConRenWuCtr");
    spiritProgressAPI.eggCount=typedField(spiritProgressAPI.egg,"_jiFenCount",api.integer,false);
    spiritProgressAPI.eggCounter=typedField(spiritProgressAPI.egg,"_taskCounter",spiritProgressAPI.counter,false);
    spiritProgressAPI.setEggCounter=signature(spiritProgressAPI.counter,"SetCount",false,empty,1,(Class *[]){api.integer});
    bool saved=spiritProgressAPI.savedData&&spiritProgressAPI.savedID;
    spiritProgressAPI.growthReady=saved&&spiritProgressAPI.savedGrowth&&spiritProgressAPI.growthBuff&&
        spiritProgressAPI.buffValue&&spiritProgressAPI.growthMulti&&spiritProgressAPI.getBuffList&&spiritProgressAPI.applyGrowth;
    spiritProgressAPI.catReady=saved&&spiritProgressAPI.savedCharge&&spiritProgressAPI.catThreshold&&
        spiritProgressAPI.getCatCount&&spiritProgressAPI.setCatCount;
    spiritProgressAPI.eggReady=saved&&spiritProgressAPI.savedCharge&&spiritProgressAPI.eggCount&&
        spiritProgressAPI.eggCounter&&spiritProgressAPI.setEggCounter;
}
typedef enum {SPIRIT_GROWTH,SPIRIT_CHARGE_CAT,SPIRIT_CHARGE_EGG} SpiritProgressKind;
typedef struct {
    Object *display,*payload,*saved,*buff,*buffList,*counter;
    int32_t instance,id,charge,maximum;
    float growth,multi;
    SpiritProgressKind kind;
} SpiritProgressRow;

static bool readSpiritProgress(MatchOwner owner,InventoryItems items,int32_t index,SpiritProgressRow *row) {
    if(owner.count!=8||!sameMatchBinding(&inventorySpiritBinding,owner)||!items.present||
       index<0||index>=items.count)return false;
    Object *list=owner.refs[4],*array;
    InventoryList binding=inventoryAPI.spiritDisplays;
    MatchInt version=matchReadInt(list,binding.version);
    if(!version.present||version.value!=items.version||!objectField(list,binding.items,binding.array,&array)||!array||
       managed.object_get_class(array)!=binding.array||
       (uint32_t)index>=managed.array_length(array)||
       managed.array_get_byte_length(array)!=(uint64_t)managed.array_length(array)*sizeof(Object*))return false;
    Object *display;
    memcpy(&display,(unsigned char*)array+managed.array_object_header_size()+(size_t)index*sizeof(display),sizeof(display));
    InventoryItem selected={0};
    if(!inventoryItem(display,inventoryAPI.spiritItem,owner.refs[3],inventoryAPI.spirit,&selected)||
       selected.instance!=items.items[index].instance||selected.id!=items.items[index].id)return false;
    // The saved record is keyed by native ID, not occurrence.
    for(int32_t i=0;i<items.count;++i)if(i!=index&&items.items[i].id==selected.id)return false;
    *row=(SpiritProgressRow){.display=display,.id=selected.id,.instance=selected.instance};
    Class *type=managed.object_get_class(display);
    if(row->id==112&&type==spiritProgressAPI.pixiu&&spiritProgressAPI.growthReady)row->kind=SPIRIT_GROWTH;
    else if(row->id==140&&type==spiritProgressAPI.cat&&spiritProgressAPI.catReady)row->kind=SPIRIT_CHARGE_CAT;
    else if(row->id==259&&type==spiritProgressAPI.egg&&spiritProgressAPI.eggReady)row->kind=SPIRIT_CHARGE_EGG;
    else return false;
    if(!objectField(display,inventoryAPI.spiritItem.payloadField,inventoryAPI.spiritItem.payload,&row->payload)||!row->payload||
       !objectField(display,spiritProgressAPI.savedData,spiritProgressAPI.saved,&row->saved))return false;
    if(row->saved){int32_t id;managed.field_get_value(row->saved,spiritProgressAPI.savedID,&id);if(id!=row->id)return false;}
    switch(row->kind) {
    case SPIRIT_GROWTH:
        if(!objectField(display,spiritProgressAPI.growthBuff,spiritProgressAPI.buff,&row->buff)||!row->buff||
           !callChecked(spiritProgressAPI.getBuffList,owner.refs[2],NULL,&row->buffList)||
           !isObject(row->buffList,spiritProgressAPI.buffList))return false;
        managed.field_get_value(row->buff,spiritProgressAPI.buffValue,&row->growth);
        managed.field_get_value(display,spiritProgressAPI.growthMulti,&row->multi);
        if(!isfinite(row->growth)||row->growth<0||!isfinite(row->multi))return false;
        break;
    case SPIRIT_CHARGE_CAT:
        if(!readInt(spiritProgressAPI.getCatCount,display,&row->charge))return false;
        managed.field_get_value(row->payload,spiritProgressAPI.catThreshold,&row->maximum);
        if(row->maximum<=0)return false;
        --row->maximum; // pending progress before normal native reward
        break;
    case SPIRIT_CHARGE_EGG:
        managed.field_get_value(display,spiritProgressAPI.eggCount,&row->charge);
        row->maximum=3; // exact OnJiFen threshold and round-end hatch
        if(!objectField(display,spiritProgressAPI.eggCounter,spiritProgressAPI.counter,&row->counter)||!row->counter)return false;
        break;
    }
    if(row->kind!=SPIRIT_GROWTH&&(row->charge<0||row->charge>row->maximum))return false;
    return sameMatchBinding(&inventorySpiritBinding,owner)&&
        matchCurrentField(display,inventoryAPI.spiritItem.payloadField,inventoryAPI.spiritItem.payload,row->payload);
}
static uint32_t spiritGrowthBits(float value){uint32_t bits;memcpy(&bits,&value,sizeof(bits));return bits;}
static bool spiritGrowthTarget(uint32_t bits,float *value){memcpy(value,&bits,sizeof(bits));return isfinite(*value)&&!signbit(*value);}
static int formatSpiritProgress(const MahjongInventoryObservation *inventory,char *text,size_t capacity) {
    MatchOwner owner={.count=inventorySpiritBinding.count,.seed=inventorySpiritBinding.seed};
    if(!inventory->spiritOwner[0]||!inventory->spiritItems.present||owner.count!=8)return snprintf(text,capacity,"null");
    for(size_t i=0;i<owner.count;++i)owner.refs[i]=managed.gchandle_get_target(inventorySpiritBinding.refs[i]);
    if(!sameMatchBinding(&inventorySpiritBinding,owner))return snprintf(text,capacity,"null");
    size_t used=0;int n;bool first=true;
#define SP_APPEND(...) do {n=snprintf(text+used,capacity-used,__VA_ARGS__);if(n<0||(size_t)n>=capacity-used)return snprintf(text,capacity,"null");used+=(size_t)n;}while(0)
    SP_APPEND("{\"owner\":\"%s\",\"version\":%d,\"rows\":[",inventory->spiritOwner,inventory->spiritItems.version);
    for(int32_t i=0;i<inventory->spiritItems.count;++i){
        SpiritProgressRow row;
        if(!readSpiritProgress(owner,inventory->spiritItems,i,&row))continue;
        if(row.kind==SPIRIT_GROWTH)
            SP_APPEND("%s{\"instance\":%d,\"id\":%d,\"growthBits\":%u}",first?"":",",row.instance,row.id,spiritGrowthBits(row.growth));
        else
            SP_APPEND("%s{\"instance\":%d,\"id\":%d,\"charge\":%d,\"maximum\":%d}",first?"":",",row.instance,row.id,row.charge,row.maximum);
        first=false;
    }
    SP_APPEND("]}");
#undef SP_APPEND
    return (int)used;
}

typedef struct { RemoveSpiritRequest physical; int32_t mode; uint32_t target; } SpiritProgressRequest;
static bool parseSpiritProgress(const MGTMailboxRequest *packet,SpiritProgressRequest *out) {
    const char prefix[]="spirit_progress:";
    size_t n=sizeof(prefix)-1;
    if(packet->length<=n+38||packet->length>=144||memcmp(packet->source,prefix,n))return false;
    char text[144];memcpy(text,packet->source,packet->length);text[packet->length]=0;
    if(strlen(text)!=packet->length)return false;
    char *last=strrchr(text,':');if(!last)return false;
    char *end;errno=0;unsigned long long target=strtoull(last+1,&end,10);
    if(errno||end==last+1||*end||target>UINT32_MAX)return false;
    char canonical[16];snprintf(canonical,sizeof(canonical),"%u",(uint32_t)target);
    if(strcmp(last+1,canonical))return false;
    *last=0;char *mode=strrchr(text,':');
    if(!mode||strlen(mode+1)!=1||(mode[1]!='0'&&mode[1]!='1'))return false;
    out->mode=mode[1]-'0';*mode=0;
    char physical[112];int len=snprintf(physical,sizeof(physical),"remove_spirit:%s",text+n);
    if(len<0||(size_t)len>=sizeof(physical))return false;
    MGTMailboxRequest parsed={1,(const unsigned char*)physical,(size_t)len};
    if(!parseRemoveSpirit(&parsed,&out->physical))return false;
    out->target=(uint32_t)target;
    float value;
    return out->mode==0?spiritGrowthTarget(out->target,&value):out->target<=INT32_MAX;
}
static int32_t spiritProgressIndex(SpiritProgressRequest request,MahjongInventoryObservation o,MatchOwner owner) {
    InventoryItems items=o.spiritItems;
    RemoveSpiritRequest p=request.physical;
    if(!sameMatchBinding(&inventorySpiritBinding,owner)||!items.present||items.version!=p.version||items.count!=p.beforeCount)return -1;
    for(int32_t i=0;i<items.count;++i)if(items.items[i].instance==p.instance&&items.items[i].id==p.id)return i;
    return -1;
}
static bool spiritProgressSame(SpiritProgressRequest req,MahjongInventoryObservation *after,MatchOwner *next,
                               int32_t index,SpiritProgressRow row,SpiritProgressRow *observed) {
    return observeInventoryOwner(after,true,next)&&spiritProgressIndex(req,*after,*next)==index&&
        readSpiritProgress(*next,after->spiritItems,index,observed)&&observed->display==row.display&&
        observed->payload==row.payload&&observed->saved==row.saved&&observed->kind==row.kind;
}
static InventoryOutcome executeSpiritProgress(SpiritProgressRequest req,uint32_t *actual,bool *hasActual) {
    *hasActual=false;
    if(strcmp(inventorySpiritBinding.token,req.physical.owner))return INVENTORY_NOT_STARTED;
    MahjongInventoryObservation before={0},after={0};
    MatchOwner owner,next;SpiritProgressRow row,observed;
    bool ready=observeInventoryOwner(&before,true,&owner);
    int32_t index=ready?spiritProgressIndex(req,before,owner):-1;
    ready=index>=0&&readSpiritProgress(owner,before.spiritItems,index,&row)&&
        (req.mode==0)==(row.kind==SPIRIT_GROWTH);
    float target=0,delta=0,multi=0;
    if(ready&&req.mode==0) {
        ready=spiritGrowthTarget(req.target,&target);
        delta=target-row.growth;multi=row.multi+delta;
        ready=ready&&isfinite(delta)&&isfinite(multi)&&row.growth+delta==target;
    }else if(ready)ready=req.target<=(uint32_t)row.maximum;
    if(!ready){disposeInventory(&before);return INVENTORY_NOT_STARTED;}
    uint32_t current=req.mode==0?spiritGrowthBits(row.growth):(uint32_t)row.charge;
    if(current==req.target){*actual=current;*hasActual=true;disposeInventory(&before);return INVENTORY_CONFIRMED;}
    Object *ignored;
    bool invoked=true;
    int32_t value=(int32_t)req.target;
    if(row.kind==SPIRIT_GROWTH)
        invoked=callChecked(spiritProgressAPI.applyGrowth,row.display,(void *[]){row.buffList,&delta},&ignored);
    else if(row.kind==SPIRIT_CHARGE_CAT)
        invoked=callChecked(spiritProgressAPI.setCatCount,row.display,(void *[]){&value},&ignored);
    else {
        managed.field_set_value(row.display,spiritProgressAPI.eggCount,&value);
        invoked=callChecked(spiritProgressAPI.setEggCounter,row.counter,(void *[]){&value},&ignored);
    }
    // Native callbacks may replace the scene. Never update stale mirrors.
    bool same=invoked&&spiritProgressSame(req,&after,&next,index,row,&observed);
    disposeInventory(&after);after=(MahjongInventoryObservation){0};
    if(!same){disposeInventory(&before);return INVENTORY_UNCONFIRMED;}
    if(row.kind==SPIRIT_GROWTH) {
        if(observed.buff!=row.buff||observed.buffList!=row.buffList||observed.growth!=target){disposeInventory(&before);return INVENTORY_UNCONFIRMED;}
        managed.field_set_value(row.display,spiritProgressAPI.growthMulti,&multi);
        if(row.saved)managed.field_set_value(row.saved,spiritProgressAPI.savedGrowth,&target);
    } else {
        if(observed.charge!=value){disposeInventory(&before);return INVENTORY_UNCONFIRMED;}
        if(row.saved)managed.field_set_value(row.saved,spiritProgressAPI.savedCharge,&value);
    }
    bool confirmed=spiritProgressSame(req,&after,&next,index,row,&observed);
    if(confirmed) {
        *actual=req.mode==0?spiritGrowthBits(observed.growth):(uint32_t)observed.charge;*hasActual=true;
        confirmed=*actual==req.target;
        if(row.kind==SPIRIT_GROWTH)confirmed=confirmed&&observed.buff==row.buff&&observed.buffList==row.buffList&&observed.multi==multi;
        if(row.kind==SPIRIT_CHARGE_EGG)confirmed=confirmed&&observed.counter==row.counter;
        if(confirmed&&row.saved) {
            uint32_t mirror;managed.field_get_value(row.saved,req.mode==0?spiritProgressAPI.savedGrowth:spiritProgressAPI.savedCharge,&mirror);
            confirmed=mirror==req.target;
        }
        for(int32_t i=0;confirmed&&i<before.spiritItems.count;++i)
            confirmed=before.spiritItems.items[i].id==after.spiritItems.items[i].id&&
                before.spiritItems.items[i].instance==after.spiritItems.items[i].instance;
    }
    disposeInventory(&before);disposeInventory(&after);
    return confirmed?INVENTORY_CONFIRMED:INVENTORY_UNCONFIRMED;
}
#endif
