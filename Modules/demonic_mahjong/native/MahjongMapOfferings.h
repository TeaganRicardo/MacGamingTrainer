#ifndef MGT_MAHJONG_MAP_OFFERINGS_H
#define MGT_MAHJONG_MAP_OFFERINGS_H
#include "MahjongStockItems.h"

enum { MAP_OFFERING_CATALOG_LIMIT=1024 };
static struct {
    bool ready;
    Class *saved,*idType,*display,*payload,*payloadArray,*itemArray,*tuple,*tupleArray,*pendingType;
    Field *savedList,*id,*level,*payloads,*payloadID,*payloadLevel,*pending,*tupleDisplay,*tupleIndex;
    MapRelicList owned;
    const Method *pool,*getDisplay,*add,*canAdd,*remove;
} mapOfferingAPI;
static MatchBinding mapOfferingBinding;
static int32_t mapOfferingVersion;
static void clearMapOfferingBinding(void){clearMatchBinding(&mapOfferingBinding);}
static void bindMapOfferings(const Image *game,const Image *core) {
    if(!stockItemsReady())return;
    mapOfferingAPI.saved=managed.class_from_name(game,"MaJiang.DataConstruct.Offering","OfferingSaveData");
    mapOfferingAPI.idType=inventoryAPI.offeringItem.idType;
    mapOfferingAPI.display=inventoryAPI.offeringItem.type;
    mapOfferingAPI.payload=inventoryAPI.offeringItem.payload;
    if(!mapOfferingAPI.saved||!mapOfferingAPI.idType||!mapOfferingAPI.display||!mapOfferingAPI.payload||
        !managed.class_is_enum(mapOfferingAPI.idType)||!exactType(managed.class_enum_basetype(mapOfferingAPI.idType),api.integer)||
        !managed.class_is_assignable_from(stockItemsAPI.item,mapOfferingAPI.payload))return;
    Class *list=mapRelicFieldClass(api.saver,"<OfferingSaveData>k__BackingField");
    mapOfferingAPI.savedList=typedField(api.saver,"<OfferingSaveData>k__BackingField",list,false);
    mapOfferingAPI.owned=mapRelicList(list,mapOfferingAPI.saved);
    mapOfferingAPI.id=typedField(mapOfferingAPI.saved,"OfferingID",mapOfferingAPI.idType,false);
    mapOfferingAPI.level=typedField(mapOfferingAPI.saved,"Level",api.integer,false);
    mapOfferingAPI.payloadArray=mapRelicFieldClass(mapOfferingAPI.display,"Payloads");
    if(!mapOfferingAPI.payloadArray||managed.class_get_rank(mapOfferingAPI.payloadArray)!=1||
        managed.class_get_element_class(mapOfferingAPI.payloadArray)!=mapOfferingAPI.payload)return;
    mapOfferingAPI.payloads=typedField(mapOfferingAPI.display,"Payloads",mapOfferingAPI.payloadArray,false);
    mapOfferingAPI.payloadID=typedField(mapOfferingAPI.payload,"displayId",mapOfferingAPI.idType,false);
    mapOfferingAPI.payloadLevel=typedField(mapOfferingAPI.payload,"level",api.integer,false);
    mapOfferingAPI.pendingType=mapRelicFieldClass(api.saver,"_offeringSlotNeedRemove");
    mapOfferingAPI.pending=typedField(api.saver,"_offeringSlotNeedRemove",mapOfferingAPI.pendingType,false);
    mapOfferingAPI.pool=stockPoolGetter("GetNormalOfferingPool");
    mapOfferingAPI.getDisplay=signature(api.global,"GetOffering",false,mapOfferingAPI.display,1,(Class *[]){mapOfferingAPI.idType});
    Class *empty=managed.class_from_name(core,"System","Void"),*checkArray=NULL;
    mapOfferingAPI.add=stockArrayMethod("AddOffering",stockItemsAPI.item,empty,&mapOfferingAPI.itemArray);
    mapOfferingAPI.canAdd=stockArrayMethod("CheckCanAddOffering",stockItemsAPI.item,api.boolean,&checkArray);
    void *cursor=NULL;const Method *method;
    while((method=managed.class_get_methods(api.global,&cursor))) {
        uint32_t impl;
        if(strcmp(managed.method_get_name(method),"RemoveOffering")||managed.method_is_generic(method)||
            !mgtManagedMethodKindMatches((MGTManagedMethodShape){1,false},managed.method_get_flags(method,&impl))||
            managed.method_get_param_count(method)!=1||!exactType(managed.method_get_return_type(method),empty))continue;
        const Type *arg=managed.method_get_param(method,0);
        Class *array=arg&&!managed.type_is_byref(arg)?managed.class_from_type(arg):NULL;
        if(!array||managed.class_get_rank(array)!=1)continue;
        Class *tuple=managed.class_get_element_class(array);
        if(!tuple||!managed.class_is_valuetype(tuple))continue;
        Field *display=typedField(tuple,"Item1",mapOfferingAPI.display,false);
        Field *index=typedField(tuple,"Item2",api.integer,false);
        uint32_t alignment;
        if(!display||!index||managed.class_value_size(tuple,&alignment)!=16||alignment!=8||
            managed.field_get_offset(index)!=managed.field_get_offset(display)+sizeof(Object*))continue;
        if(mapOfferingAPI.remove){mapOfferingAPI.remove=NULL;return;}
        mapOfferingAPI.remove=method;mapOfferingAPI.tuple=tuple;mapOfferingAPI.tupleArray=array;
        mapOfferingAPI.tupleDisplay=display;mapOfferingAPI.tupleIndex=index;
    }
    mapOfferingAPI.ready=mapOfferingAPI.savedList&&mapOfferingAPI.owned.type&&mapOfferingAPI.id&&mapOfferingAPI.level&&
        mapOfferingAPI.payloads&&mapOfferingAPI.payloadID&&mapOfferingAPI.payloadLevel&&mapOfferingAPI.pending&&
        mapOfferingAPI.pool&&mapOfferingAPI.getDisplay&&mapOfferingAPI.add&&mapOfferingAPI.canAdd&&mapOfferingAPI.remove&&
        checkArray==mapOfferingAPI.itemArray;
}
typedef struct {Object *object;int32_t id,level;bool removable;} MapOfferingItem;
typedef struct {Object *payload,*display;int32_t id,level;} MapOfferingChoice;
typedef struct {
    MatchOwner owner;int32_t count,version,catalogCount;
    MapOfferingItem *owned;MapOfferingChoice *catalog;
    Object *global;bool catalogKnown,canAdd;
} MapOfferingObservation;
static void disposeMapOfferings(MapOfferingObservation *r){free(r->owned);free(r->catalog);*r=(MapOfferingObservation){0};}
static bool visitOfferingStock(Object *display,void *context) {
    MapOfferingObservation *r=context;
    int32_t instance;
    if(unityIdentity(display,mapOfferingAPI.display,&instance)!=OWNER_PRESENT)return true;
    Object *array;
    if(!objectField(display,mapOfferingAPI.payloads,mapOfferingAPI.payloadArray,&array)||!array)return true;
    uint32_t count=managed.array_length(array),header=managed.array_object_header_size();
    if(count>256||managed.array_get_byte_length(array)!=(uint64_t)count*sizeof(Object*)||!header||header%_Alignof(Object*))return false;
    int32_t displayID=0;
    for(uint32_t i=0;i<count;++i) {
        Object *payload;memcpy(&payload,(unsigned char*)array+header+i*sizeof(Object*),sizeof(payload));
        if(!isObject(payload,mapOfferingAPI.payload))return false;
        int32_t id,level;managed.field_get_value(payload,mapOfferingAPI.payloadID,&id);managed.field_get_value(payload,mapOfferingAPI.payloadLevel,&level);
        if(id<=0||level!=(int32_t)i||(i&&id!=displayID))return true;
        displayID=id;
    }
    if(!displayID)return true;
    uint8_t dirty;managed.field_get_value(r->global,stockItemsAPI.dirty,&dirty);
    Object *canonical;
    // The Saver stores only ID+level. Never choose an alternate payload
    // that the native ID lookup would resolve to a different display.
    if(dirty)return false;
    if(!callChecked(mapOfferingAPI.getDisplay,r->global,(void *[]){&displayID},&canonical)||canonical!=display)return true;
    for(uint32_t i=0;i<count;++i) {
        Object *payload;memcpy(&payload,(unsigned char*)array+header+i*sizeof(Object*),sizeof(payload));
        bool duplicate=false;
        for(int32_t j=0;j<r->catalogCount;++j)if(r->catalog[j].id==displayID&&r->catalog[j].level==(int32_t)i){duplicate=true;break;}
        if(duplicate)continue;
        if(r->catalogCount>=MAP_OFFERING_CATALOG_LIMIT)return false;
        r->catalog[r->catalogCount++]=(MapOfferingChoice){payload,display,displayID,(int32_t)i};
    }
    return true;
}
// A saved ID+level is not sufficient authority to remove its native item.
static Object *ownedOfferingDisplay(Object *global,int32_t id,int32_t level) {
    uint8_t dirty;managed.field_get_value(global,stockItemsAPI.dirty,&dirty);
    if(dirty||level<0)return NULL;
    Object *display,*payloads,*payload;int32_t instance;
    if(!callChecked(mapOfferingAPI.getDisplay,global,(void *[]){&id},&display)||
        unityIdentity(display,mapOfferingAPI.display,&instance)!=OWNER_PRESENT||
        !objectField(display,mapOfferingAPI.payloads,mapOfferingAPI.payloadArray,&payloads)||!payloads||
        (uint32_t)level>=managed.array_length(payloads)||
        managed.array_get_byte_length(payloads)!=(uint64_t)managed.array_length(payloads)*sizeof(Object*))return NULL;
    memcpy(&payload,(unsigned char*)payloads+managed.array_object_header_size()+(size_t)level*sizeof(Object*),sizeof(payload));
    if(!isObject(payload,mapOfferingAPI.payload))return NULL;
    int32_t actualID,actualLevel;
    managed.field_get_value(payload,mapOfferingAPI.payloadID,&actualID);
    managed.field_get_value(payload,mapOfferingAPI.payloadLevel,&actualLevel);
    managed.field_get_value(global,stockItemsAPI.dirty,&dirty);
    return !dirty&&actualID==id&&actualLevel==level&&
        matchCurrentField(display,mapOfferingAPI.payloads,mapOfferingAPI.payloadArray,payloads)?display:NULL;
}
static bool readMapOfferings(MapOfferingObservation *r,bool catalog) {
    *r=(MapOfferingObservation){0};
    MahjongMapOwner map;Object *list,*array,*pending;int32_t seed;
    if(!mapOfferingAPI.ready||!mapInventoryPhase()||!readMapOwner(&map)||!economyRun(map,&seed)||
        !objectField(map.saver,mapOfferingAPI.pending,mapOfferingAPI.pendingType,&pending)||pending||
        !objectField(map.saver,mapOfferingAPI.savedList,mapOfferingAPI.owned.type,&list)||
        !mapRelicListData(list,mapOfferingAPI.owned,sizeof(Object*),&array,&r->count,&r->version))return false;
    r->owned=calloc(r->count?r->count:1,sizeof(*r->owned));if(!r->owned)return false;
    uint32_t header=managed.array_object_header_size();
    for(int32_t i=0;i<r->count;++i) {
        MapOfferingItem *item=&r->owned[i];memcpy(&item->object,(unsigned char*)array+header+i*sizeof(Object*),sizeof(Object*));
        if(!item->object||managed.object_get_class(item->object)!=mapOfferingAPI.saved){disposeMapOfferings(r);return false;}
        managed.field_get_value(item->object,mapOfferingAPI.id,&item->id);managed.field_get_value(item->object,mapOfferingAPI.level,&item->level);
        if(item->id<=0||item->level<0){disposeMapOfferings(r);return false;}
    }
    r->global=map.global;
    if(catalog) {
        r->catalog=calloc(MAP_OFFERING_CATALOG_LIMIT,sizeof(*r->catalog));
        r->catalogKnown=r->catalog&&visitStockPool(map,mapOfferingAPI.pool,visitOfferingStock,r);
        if(!r->catalogKnown){free(r->catalog);r->catalog=NULL;r->catalogCount=0;}
        EconomyReading cap;Object *wrapper;r->canAdd=economyRead(map,ECONOMY_OFFERING,&cap,&wrapper)&&r->count<cap.value;
        for(int32_t i=0;i<r->count;++i)
            r->owned[i].removable=ownedOfferingDisplay(map.global,r->owned[i].id,r->owned[i].level)!=NULL;
    }
    if(!mapInventoryPhase()||!sameMapOwner(map)||!mapRelicListStill(list,mapOfferingAPI.owned,array,r->count,r->version)||
        !matchCurrentField(map.saver,mapOfferingAPI.savedList,mapOfferingAPI.owned.type,list)){disposeMapOfferings(r);return false;}
    r->owner=(MatchOwner){{map.global,map.values,map.manager,map.saver,map.gameSaver,list},6,((uint64_t)(uint32_t)seed<<32)|(uint32_t)map.slot};return true;
}
static Object *offeringRemoveTuple(Object *display,int32_t index) {
    unsigned char zeros[16]={0};Object *box=managed.value_box(mapOfferingAPI.tuple,zeros);
    if(!box)return NULL;
    unsigned char *fields=managed.object_unbox(box);if(!fields)return NULL;
    size_t base=managed.field_get_offset(mapOfferingAPI.tupleDisplay);
    if(base!=(size_t)(fields-(unsigned char*)box)||managed.field_get_offset(mapOfferingAPI.tupleIndex)!=base+sizeof(Object*))return NULL;
    uint32_t alignment;
    if(managed.class_value_size(mapOfferingAPI.tuple,&alignment)!=16||alignment!=8)return NULL;
    Object *array=managed.array_new(mapOfferingAPI.tuple,1);uint32_t header=managed.array_object_header_size();
    if(!array||managed.object_get_class(array)!=mapOfferingAPI.tupleArray||managed.array_length(array)!=1||
        managed.array_get_byte_length(array)!=16||managed.array_element_size(mapOfferingAPI.tupleArray)!=16||!header||header%8)return NULL;
    // Managed ValueTuple stored in its typed array; write-reference barrier for Item1.
    unsigned char *entry=(unsigned char*)array+header;
    memcpy(entry,fields,16);memcpy(entry+sizeof(Object*),&index,sizeof(index));
    managed.gc_wbarrier_set_field(array,(void**)entry,display);return array;
}
typedef struct {char owner[33],selection[96];int32_t version,index,oldId,oldLevel,newId,newLevel,count;} MapOfferingRequest;
static bool parseMapOffering(const MGTMailboxRequest *request,MapOfferingRequest *out) {
    const char prefix[]="map_offering:";size_t n=sizeof(prefix)-1;
    if(request->length<=n+33||request->length>=160||memcmp(request->source,prefix,n))return false;
    char buf[160];memcpy(buf,request->source,request->length);buf[request->length]=0;if(strlen(buf)!=request->length)return false;
    char *owner=buf+n,*fields=owner+33;
    if(owner[32]!=':'||strlen(fields)>=sizeof(out->selection))return false;
    for(size_t i=0;i<32;++i)if(!((owner[i]>='0'&&owner[i]<='9')||(owner[i]>='a'&&owner[i]<='f')))return false;
    memcpy(out->owner,owner,32);out->owner[32]=0;strcpy(out->selection,fields);
    int32_t *values[]={&out->version,&out->index,&out->oldId,&out->oldLevel,&out->newId,&out->newLevel,&out->count};
    for(size_t i=0;i<7;++i) {if(!*fields||(*fields!='-'&&(*fields<'0'||*fields>'9')))return false;
        char *end;errno=0;long long v=strtoll(fields,&end,10);
        if(errno||v<INT32_MIN||v>INT32_MAX||(i<6?*end!=':':*end!=0))return false;
        *values[i]=(int32_t)v;fields=end+1;}
    return out->count>=0&&out->count<=MAP_RELIC_LIMIT&&out->newId>=0&&out->newLevel>=0&&out->oldLevel>=0&&
        ((out->index==-1&&out->oldId==0&&out->oldLevel==0&&out->newId>0)||
         (out->index>=0&&out->index<out->count&&out->oldId>0&&(out->newId>0||out->newLevel==0)&&
          (out->oldId!=out->newId||out->oldLevel!=out->newLevel)));
}
static bool offeringExactlyChanged(MapOfferingObservation before,MapOfferingObservation after,int32_t index,int32_t id,int32_t level) {
    if(after.count!=before.count-(index>=0)+(id>0)||after.version==before.version)return false;
    int32_t j=0;
    for(int32_t i=0;i<before.count;++i)if(i!=index) {
        if(before.owned[i].object!=after.owned[j].object||before.owned[i].id!=after.owned[j].id||before.owned[i].level!=after.owned[j].level)return false;
        ++j;
    }
    if(id>0) {
        if(after.owned[j].id!=id||after.owned[j].level!=level)return false;
        for(int32_t i=0;i<before.count;++i)if(before.owned[i].object==after.owned[j].object)return false;
    }
    return true;
}
static Object *offeringChoice(MapOfferingObservation *r,int32_t id,int32_t level) {
    if(!r->catalogKnown)return NULL;
    for(int32_t i=0;i<r->catalogCount;++i)if(r->catalog[i].id==id&&r->catalog[i].level==level)return r->catalog[i].payload;
    return NULL;
}
static bool offeringAdmits(Object *global,Object *array) {
    Object *result;
    if(!array||!callChecked(mapOfferingAPI.canAdd,global,(void *[]){array},&result)||!isObject(result,api.boolean))return false;
    const uint8_t *can=managed.object_unbox(result);return can&&*can;
}
static MatchOutcome executeMapOffering(MapOfferingRequest req) {
    if(strcmp(req.owner,mapOfferingBinding.token)||req.version!=mapOfferingVersion)return MATCH_NOT_STARTED;
    MapOfferingObservation before,intermediate={0},after={0};
    if(!readMapOfferings(&before,req.newId>0))return MATCH_NOT_STARTED;
    bool ready=sameRunBinding(&mapOfferingBinding,before.owner)&&before.version==req.version&&before.count==req.count;
    if(ready&&req.index>=0)ready=before.owned[req.index].id==req.oldId&&before.owned[req.index].level==req.oldLevel;
    Object *array=NULL,*tuple=NULL,*result=NULL,*display=NULL;
    if(ready&&req.newId>0)array=singleStockItemArray(mapOfferingAPI.itemArray,offeringChoice(&before,req.newId,req.newLevel));
    if(req.newId>0&&!array)ready=false;
    if(ready&&req.index>=0) {
        display=ownedOfferingDisplay(before.global,req.oldId,req.oldLevel);
        if(display)tuple=offeringRemoveTuple(display,req.index);
        ready=ready&&tuple;
    }
    if(ready&&req.index<0)ready=before.canAdd&&offeringAdmits(before.global,array);
    if(!ready){disposeMapOfferings(&before);return MATCH_NOT_STARTED;}
    bool invoked=true;
    if(req.index>=0) {
        invoked=callChecked(mapOfferingAPI.remove,before.global,(void *[]){tuple},&result);
        if(req.newId>0) {
            bool removed=invoked&&readMapOfferings(&intermediate,true)&&sameRunBinding(&mapOfferingBinding,intermediate.owner)&&
                offeringExactlyChanged(before,intermediate,req.index,0,0)&&intermediate.canAdd;
            array=removed?singleStockItemArray(mapOfferingAPI.itemArray,offeringChoice(&intermediate,req.newId,req.newLevel)):NULL;
            invoked=removed&&offeringAdmits(intermediate.global,array)&&callChecked(mapOfferingAPI.add,intermediate.global,(void *[]){array},&result);
        }
    } else invoked=callChecked(mapOfferingAPI.add,before.global,(void *[]){array},&result);
    bool confirmed=invoked&&readMapOfferings(&after,false)&&sameRunBinding(&mapOfferingBinding,after.owner)&&
        offeringExactlyChanged(before,after,req.index,req.newId,req.newLevel);
    disposeMapOfferings(&before);disposeMapOfferings(&intermediate);disposeMapOfferings(&after);
    return confirmed?MATCH_CONFIRMED:MATCH_UNCONFIRMED;
}
static int formatMapOfferings(char *text,size_t capacity) {
    MapOfferingObservation r;
    if(!readMapOfferings(&r,true)||!bindRunOwner(&mapOfferingBinding,r.owner)){disposeMapOfferings(&r);clearMapOfferingBinding();return snprintf(text,capacity,"null");}
    mapOfferingVersion=r.version;
    int n=snprintf(text,capacity,"{\"owner\":\"%s\",\"version\":%d,\"owned\":[",mapOfferingBinding.token,r.version);
    if(n<0||(size_t)n>=capacity)goto overflow;
    size_t used=(size_t)n;
    for(int32_t i=0;i<r.count;++i){n=snprintf(text+used,capacity-used,"%s[%d,%d]",i?",":"",r.owned[i].id,r.owned[i].level);if(n<0||(size_t)n>=capacity-used)goto overflow;used+=(size_t)n;}
    n=snprintf(text+used,capacity-used,"],\"removable\":[");if(n<0||(size_t)n>=capacity-used)goto overflow;used+=(size_t)n;
    bool first=true;
    for(int32_t i=0;i<r.count;++i)if(r.owned[i].removable){
        n=snprintf(text+used,capacity-used,"%s%d",first?"":",",i);if(n<0||(size_t)n>=capacity-used)goto overflow;used+=(size_t)n;first=false;
    }
    n=snprintf(text+used,capacity-used,"],\"eligible\":%s",r.catalogKnown?"[":"null");if(n<0||(size_t)n>=capacity-used)goto overflow;used+=(size_t)n;
    if(r.catalogKnown){for(int32_t i=0;i<r.catalogCount;++i){n=snprintf(text+used,capacity-used,"%s[%d,%d]",i?",":"",r.catalog[i].id,r.catalog[i].level);if(n<0||(size_t)n>=capacity-used)goto overflow;used+=(size_t)n;}if(used+1>=capacity)goto overflow;text[used++]=']';}
    n=snprintf(text+used,capacity-used,",\"canAdd\":%s}",r.canAdd?"true":"false");
    if(n<0||(size_t)n>=capacity-used)goto overflow;
    disposeMapOfferings(&r);return (int)used+n;
overflow: disposeMapOfferings(&r);clearMapOfferingBinding();return snprintf(text,capacity,"null");
}
#endif
