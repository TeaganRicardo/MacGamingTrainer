#ifndef MGT_MAHJONG_MAP_SPIRITS_H
#define MGT_MAHJONG_MAP_SPIRITS_H
#include "MahjongStockItems.h"
#include "MahjongSpiritTerms.generated.h"

enum { MAP_SPIRIT_LIMIT=1024 };
static struct {
    bool ready;
    Class *idType,*payload,*itemArray,*pendingType;
    MapRelicList owned;
    Field *ids,*pending;
    const Method *pool,*canonical,*add,*canAdd;
} mapSpiritAPI;
static MatchBinding mapSpiritBinding;
static int32_t mapSpiritVersion;
static void clearMapSpiritBinding(void){clearMatchBinding(&mapSpiritBinding);}
static void bindMapSpirits(const Image *game,const Image *core) {
    (void)game;(void)core;
    if(!stockItemsReady())return;
    mapSpiritAPI.idType=inventoryAPI.spiritItem.idType;
    mapSpiritAPI.payload=inventoryAPI.spiritItem.payload;
    if(!mapSpiritAPI.idType||!managed.class_is_enum(mapSpiritAPI.idType)||
        !exactType(managed.class_enum_basetype(mapSpiritAPI.idType),api.integer)||!mapSpiritAPI.payload||
        !managed.class_is_assignable_from(stockItemsAPI.item,mapSpiritAPI.payload)||!inventoryAPI.spiritItem.nameTerm)return;
    Class *list=mapRelicFieldClass(api.saver,"_xiaoChouSaveDataIds"),*checkArray=NULL;
    mapSpiritAPI.ids=typedField(api.saver,"_xiaoChouSaveDataIds",list,false);
    mapSpiritAPI.owned=mapRelicList(list,mapSpiritAPI.idType);
    mapSpiritAPI.pendingType=mapRelicFieldClass(api.saver,"_xiaoChouSlotNeedRemove");
    mapSpiritAPI.pending=typedField(api.saver,"_xiaoChouSlotNeedRemove",mapSpiritAPI.pendingType,false);
    mapSpiritAPI.pool=stockPoolGetter("get_AvailableXiaoChouTotalListExceptCurrent");
    mapSpiritAPI.canonical=signature(api.global,"GetPlayerLingYong",false,mapSpiritAPI.payload,1,(Class *[]){mapSpiritAPI.idType});
    mapSpiritAPI.add=stockArrayMethod("AddCurrentXiaoChouPayloads",stockItemsAPI.item,api.boolean,&mapSpiritAPI.itemArray);
    mapSpiritAPI.canAdd=stockArrayMethod("CheckCanAddXiaoChouPai",stockItemsAPI.item,api.boolean,&checkArray);
    mapSpiritAPI.ready=mapSpiritAPI.ids&&mapSpiritAPI.owned.type&&mapSpiritAPI.pending&&mapSpiritAPI.pool&&
        mapSpiritAPI.canonical&&mapSpiritAPI.add&&mapSpiritAPI.canAdd&&checkArray==mapSpiritAPI.itemArray;
}
static int32_t spiritTermIndex(Object *payload) {
    char term[96]={0};inventoryNameTerm(payload,inventoryAPI.spiritItem.nameTerm,term);
    if(!term[0])return -1;
    size_t lo=0,hi=sizeof(spiritTerms)/sizeof(*spiritTerms);
    while(lo<hi) {size_t mid=lo+(hi-lo)/2;int cmp=strcmp(term,spiritTerms[mid]);
        if(!cmp)return (int32_t)mid;
        if(cmp<0)hi=mid;else lo=mid+1;}
    return -1;
}
typedef struct {Object *payload;int32_t id,term;} MapSpiritChoice;
typedef struct {
    MatchOwner owner;int32_t version,count,catalogCount;
    int32_t *owned,*ownedTerms;MapSpiritChoice *catalog;
    bool catalogKnown,canAdd;Object *global;
} MapSpiritObservation;
static void disposeMapSpirits(MapSpiritObservation *r){free(r->owned);free(r->ownedTerms);free(r->catalog);*r=(MapSpiritObservation){0};}
static bool visitSpiritStock(Object *payload,void *context) {
    MapSpiritObservation *r=context;
    if(!isObject(payload,mapSpiritAPI.payload))return true;
    int32_t id;managed.field_get_value(payload,inventoryAPI.spiritItem.id,&id);
    if(id<=0||id>=10000)return true;
    int32_t term=spiritTermIndex(payload);if(term<0)return true;
    for(int32_t i=0;i<r->count;++i)if(r->owned[i]==id)return true;
    Object *canonical;uint8_t dirty;managed.field_get_value(r->global,stockItemsAPI.dirty,&dirty);
    if(dirty)return false;
    if(!callChecked(mapSpiritAPI.canonical,r->global,(void *[]){&id},&canonical)||canonical!=payload)return true;
    for(int32_t i=0;i<r->catalogCount;++i)if(r->catalog[i].id==id)return true;
    if(r->catalogCount>=MAP_SPIRIT_LIMIT)return false;
    r->catalog[r->catalogCount++]=(MapSpiritChoice){payload,id,term};return true;
}
static bool readMapSpirits(MapSpiritObservation *r,bool catalog) {
    *r=(MapSpiritObservation){0};
    MahjongMapOwner map;Object *list,*array,*pending;int32_t seed;
    if(!mapSpiritAPI.ready||!mapInventoryPhase()||!readMapOwner(&map)||!economyRun(map,&seed)||
        !objectField(map.saver,mapSpiritAPI.pending,mapSpiritAPI.pendingType,&pending)||pending||
        !objectField(map.saver,mapSpiritAPI.ids,mapSpiritAPI.owned.type,&list)||
        !mapRelicListData(list,mapSpiritAPI.owned,sizeof(int32_t),&array,&r->count,&r->version))return false;
    r->owned=calloc(r->count?r->count:1,sizeof(int32_t));if(!r->owned)return false;
    memcpy(r->owned,(unsigned char*)array+managed.array_object_header_size(),(size_t)r->count*sizeof(int32_t));
    for(int32_t i=0;i<r->count;++i)if(r->owned[i]<=0){disposeMapSpirits(r);return false;}
    r->global=map.global;
    if(catalog) {
        r->catalog=calloc(MAP_SPIRIT_LIMIT,sizeof(*r->catalog));
        r->catalogKnown=r->catalog&&visitStockPool(map,mapSpiritAPI.pool,visitSpiritStock,r);
        if(!r->catalogKnown){free(r->catalog);r->catalog=NULL;r->catalogCount=0;}
        r->ownedTerms=malloc((r->count?r->count:1)*sizeof(int32_t));
        if(r->ownedTerms)for(int32_t i=0;i<r->count;++i) {
            r->ownedTerms[i]=-1;uint8_t dirty;managed.field_get_value(map.global,stockItemsAPI.dirty,&dirty);
            if(dirty||r->owned[i]>=10000)continue;
            Object *payload;int32_t id=r->owned[i];
            if(callChecked(mapSpiritAPI.canonical,map.global,(void *[]){&id},&payload)&&isObject(payload,mapSpiritAPI.payload))
                r->ownedTerms[i]=spiritTermIndex(payload);
        }
        EconomyReading cap;Object *wrapper;int32_t slots=0;
        for(int32_t i=0;i<r->count;++i)if(r->owned[i]<10000)++slots;
        r->canAdd=economyRead(map,ECONOMY_SPIRIT,&cap,&wrapper)&&slots<cap.value;
    }
    if(!mapInventoryPhase()||!sameMapOwner(map)||!mapRelicListStill(list,mapSpiritAPI.owned,array,r->count,r->version)||
        !matchCurrentField(map.saver,mapSpiritAPI.ids,mapSpiritAPI.owned.type,list)){disposeMapSpirits(r);return false;}
    r->owner=(MatchOwner){{map.global,map.values,map.manager,map.saver,map.gameSaver,list},6,((uint64_t)(uint32_t)seed<<32)|(uint32_t)map.slot};
    return true;
}
typedef struct {char owner[33],selection[80];int32_t version,id,term,count;} MapSpiritAcquireRequest;
static bool parseMapSpiritAcquire(const MGTMailboxRequest *request,MapSpiritAcquireRequest *out) {
    const char prefix[]="map_spirit_acquire:";size_t n=sizeof(prefix)-1;
    if(request->length<=n+33||request->length>=144||memcmp(request->source,prefix,n))return false;
    char buf[144];memcpy(buf,request->source,request->length);buf[request->length]=0;
    if(strlen(buf)!=request->length)return false;
    char *owner=buf+n,*fields=owner+33;
    if(owner[32]!=':'||strlen(fields)>=sizeof(out->selection))return false;
    for(size_t i=0;i<32;++i)if(!((owner[i]>='0'&&owner[i]<='9')||(owner[i]>='a'&&owner[i]<='f')))return false;
    memcpy(out->owner,owner,32);out->owner[32]=0;strcpy(out->selection,fields);
    int32_t *values[]={&out->version,&out->id,&out->term,&out->count};
    for(size_t i=0;i<4;++i) {if(!*fields||(*fields!='-'&&(*fields<'0'||*fields>'9')))return false;
        char *end;errno=0;long long v=strtoll(fields,&end,10);
        if(errno||v<INT32_MIN||v>INT32_MAX||(i<3?*end!=':':*end!=0))return false;
        *values[i]=(int32_t)v;fields=end+1;}
    return out->id>0&&out->id<10000&&out->term>=0&&(size_t)out->term<sizeof(spiritTerms)/sizeof(*spiritTerms)&&out->count>=0&&out->count<=MAP_RELIC_LIMIT;
}
static bool mapSpiritExactlyAdded(MapSpiritObservation before,MapSpiritObservation after,int32_t id) {
    return after.count==before.count+1&&after.version!=before.version&&
        !memcmp(before.owned,after.owned,(size_t)before.count*sizeof(int32_t))&&after.owned[before.count]==id;
}
static bool mapSpiritExactlyRemoved(MapSpiritObservation before,MapSpiritObservation after,int32_t index) {
    if(index<0||index>=before.count||after.count!=before.count-1||after.version==before.version)return false;
    for(int32_t i=0,j=0;i<before.count;++i)if(i!=index&&before.owned[i]!=after.owned[j++])return false;
    return true;
}
static MatchOutcome executeMapSpiritAcquire(MapSpiritAcquireRequest req) {
    if(strcmp(req.owner,mapSpiritBinding.token)||req.version!=mapSpiritVersion)return MATCH_NOT_STARTED;
    MapSpiritObservation before,after={0};
    if(!readMapSpirits(&before,true))return MATCH_NOT_STARTED;
    bool ready=sameMatchBinding(&mapSpiritBinding,before.owner)&&before.version==req.version&&before.count==req.count&&before.catalogKnown&&before.canAdd;
    Object *payload=NULL,*result;
    if(ready)for(int32_t i=0;i<before.catalogCount;++i)if(before.catalog[i].id==req.id&&before.catalog[i].term==req.term)payload=before.catalog[i].payload;
    Object *array=singleStockItemArray(mapSpiritAPI.itemArray,payload);
    bool admissible=array&&callChecked(mapSpiritAPI.canAdd,before.global,(void *[]){array},&result)&&isObject(result,api.boolean);
    const uint8_t *can=admissible?managed.object_unbox(result):NULL;
    if(!ready||!can||!*can){disposeMapSpirits(&before);return MATCH_NOT_STARTED;}
    bool invoked=callChecked(mapSpiritAPI.add,before.global,(void *[]){array},&result)&&isObject(result,api.boolean);
    const uint8_t *added=invoked?managed.object_unbox(result):NULL;
    bool confirmed=added&&*added&&readMapSpirits(&after,false)&&sameMatchBinding(&mapSpiritBinding,after.owner)&&mapSpiritExactlyAdded(before,after,req.id);
    disposeMapSpirits(&before);disposeMapSpirits(&after);return confirmed?MATCH_CONFIRMED:MATCH_UNCONFIRMED;
}
static int formatMapSpirits(char *text,size_t capacity,bool replaceAvailable) {
    MapSpiritObservation r;
    if(!readMapSpirits(&r,true)||!bindMatchOwner(&mapSpiritBinding,r.owner)){disposeMapSpirits(&r);clearMapSpiritBinding();return snprintf(text,capacity,"null");}
    mapSpiritVersion=r.version;int n=snprintf(text,capacity,"{\"owner\":\"%s\",\"version\":%d,\"owned\":[",mapSpiritBinding.token,r.version);
    if(n<0||(size_t)n>=capacity)goto overflow;
    size_t used=(size_t)n;
    for(int32_t i=0;i<r.count;++i){n=snprintf(text+used,capacity-used,"%s%d",i?",":"",r.owned[i]);if(n<0||(size_t)n>=capacity-used)goto overflow;used+=(size_t)n;}
    n=snprintf(text+used,capacity-used,"],\"eligible\":%s",r.catalogKnown?"[":"null");if(n<0||(size_t)n>=capacity-used)goto overflow;used+=(size_t)n;
    if(r.catalogKnown){for(int32_t i=0;i<r.catalogCount;++i){n=snprintf(text+used,capacity-used,"%s[%d,%d]",i?",":"",r.catalog[i].id,r.catalog[i].term);if(n<0||(size_t)n>=capacity-used)goto overflow;used+=(size_t)n;}if(used+1>=capacity)goto overflow;text[used++]=']';}
    n=snprintf(text+used,capacity-used,",\"ownedTerms\":[");if(n<0||(size_t)n>=capacity-used)goto overflow;used+=(size_t)n;
    for(int32_t i=0;i<r.count;++i){n=snprintf(text+used,capacity-used,"%s%d",i?",":"",r.ownedTerms?r.ownedTerms[i]:-1);if(n<0||(size_t)n>=capacity-used)goto overflow;used+=(size_t)n;}
    n=snprintf(text+used,capacity-used,"],\"canAdd\":%s,\"canReplace\":%s}",r.canAdd?"true":"false",replaceAvailable?"true":"false");
    if(n<0||(size_t)n>=capacity-used)goto overflow;
    disposeMapSpirits(&r);return (int)used+n;
overflow: disposeMapSpirits(&r);clearMapSpiritBinding();return snprintf(text,capacity,"null");
}
#endif
