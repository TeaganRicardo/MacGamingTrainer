#ifndef MGT_MAHJONG_MAP_RELICS_H
#define MGT_MAHJONG_MAP_RELICS_H
#include "MahjongInventory.h"
#include "MahjongEconomy.h"
#include "MahjongMatchMutations.h"

enum { MAP_RELIC_LIMIT=512 };
typedef struct {
    Class *type,*array,*element;
    Field *items,*size,*version;
} MapRelicList;
static struct {
    bool ready;
    Class *savedItem,*idType,*catalogArray;
    Field *savedList,*id,*regularCatalog,*dirty;
    MapRelicList owned,locked;
    const Method *remove,*replace,*lockList,*add;
    Class *idArray;
} mapRelicAPI;
static MatchBinding mapRelicBinding;
static int32_t mapRelicVersion;
static void clearMapRelicBinding(void){clearMatchBinding(&mapRelicBinding);}
static MapRelicList mapRelicList(Class *list,Class *element) {
    MapRelicList result={.type=list,.element=element};
    if(!list||!element||managed.class_is_valuetype(list))return (MapRelicList){0};
    Field *items=managed.class_get_field_from_name(list,"_items");
    result.array=items?managed.class_from_type(managed.field_get_type(items)):NULL;
    result.items=typedField(list,"_items",result.array,false);
    result.size=typedField(list,"_size",api.integer,false);
    result.version=typedField(list,"_version",api.integer,false);
    if(!result.array||managed.class_get_rank(result.array)!=1||managed.class_get_element_class(result.array)!=element||
        !result.items||!result.size||!result.version)return (MapRelicList){0};
    return result;
}
static Class *mapRelicFieldClass(Class *owner,const char *name) {
    Field *field=owner?managed.class_get_field_from_name(owner,name):NULL;
    return field?managed.class_from_type(managed.field_get_type(field)):NULL;
}
static const Method *mapRelicGetter(const char *name,Class **result) {
    const Method *m,*found=NULL;void *cursor=NULL;
    while((m=managed.class_get_methods(api.global,&cursor))) {
        uint32_t impl;
        if(strcmp(managed.method_get_name(m),name)||managed.method_is_generic(m)||
            !mgtManagedMethodKindMatches((MGTManagedMethodShape){0,false},managed.method_get_flags(m,&impl))||
            managed.method_get_param_count(m))continue;
        const Type *type=managed.method_get_return_type(m);
        if(!type||managed.type_is_byref(type)||found)return NULL;
        *result=managed.class_from_type(type);found=m;
    }
    return found;
}
static void bindMapRelics(const Image *game,const Image *core) {
    mapRelicAPI.savedItem=managed.class_from_name(game,"MaJiang.DataConstruct.Relic","RelicSaveData");
    mapRelicAPI.idType=managed.class_from_name(game,"MaJiang.DataConstruct.Relic","RelicId");
    if(!mapRelicAPI.savedItem||!mapRelicAPI.idType||!managed.class_is_enum(mapRelicAPI.idType)||
        !exactType(managed.class_enum_basetype(mapRelicAPI.idType),api.integer))return;
    Class *list=mapRelicFieldClass(api.saver,"<RelicSaveDatas>k__BackingField");
    mapRelicAPI.savedList=typedField(api.saver,"<RelicSaveDatas>k__BackingField",list,false);
    mapRelicAPI.owned=mapRelicList(list,mapRelicAPI.savedItem);
    mapRelicAPI.id=typedField(mapRelicAPI.savedItem,"DisplayId",mapRelicAPI.idType,false);
    mapRelicAPI.catalogArray=mapRelicFieldClass(api.global,"_cachedMergedRelicDisplayList");
    if(!mapRelicAPI.catalogArray||managed.class_get_rank(mapRelicAPI.catalogArray)!=1||
        managed.class_get_element_class(mapRelicAPI.catalogArray)!=inventoryAPI.relicItem.type||
        !inventoryAPI.relicItem.id)return;
    mapRelicAPI.regularCatalog=typedField(api.global,"_cachedMergedRelicDisplayList",mapRelicAPI.catalogArray,false);
    mapRelicAPI.dirty=typedField(api.global,"_dlcMergedDirty",api.boolean,false);
    Class *locks=NULL;
    mapRelicAPI.lockList=mapRelicGetter("GetRelicLockList",&locks);
    mapRelicAPI.locked=mapRelicList(locks,api.integer);
    mapRelicAPI.remove=signature(api.global,"RemoveRelicByIndex",false,mapRelicAPI.savedItem,1,(Class *[]){api.integer});
    mapRelicAPI.replace=signature(api.global,"ReplaceRelic",false,api.boolean,2,(Class *[]){api.integer,mapRelicAPI.idType});
    Class *empty=managed.class_from_name(core,"System","Void");
    void *cursor=NULL;const Method *m;
    while((m=managed.class_get_methods(api.global,&cursor))) {
        uint32_t impl;
        if(strcmp(managed.method_get_name(m),"AddRelicSaveData")||managed.method_is_generic(m)||
            !mgtManagedMethodKindMatches((MGTManagedMethodShape){1,false},managed.method_get_flags(m,&impl))||
            managed.method_get_param_count(m)!=1||!exactType(managed.method_get_return_type(m),empty))continue;
        const Type *param=managed.method_get_param(m,0);
        Class *array=param&&!managed.type_is_byref(param)?managed.class_from_type(param):NULL;
        if(!array||managed.class_get_rank(array)!=1||managed.class_get_element_class(array)!=mapRelicAPI.idType)continue;
        if(mapRelicAPI.add){mapRelicAPI.add=NULL;break;}
        mapRelicAPI.add=m;mapRelicAPI.idArray=array;
    }
    mapRelicAPI.ready=mapRelicAPI.savedList&&mapRelicAPI.owned.type&&mapRelicAPI.id&&
        mapRelicAPI.regularCatalog&&mapRelicAPI.dirty&&mapRelicAPI.lockList&&
        mapRelicAPI.locked.type&&mapRelicAPI.remove&&mapRelicAPI.replace;
}
static bool mapRelicListData(Object *list,MapRelicList fields,size_t stride,Object **array,int32_t *count,int32_t *version) {
    if(!list||managed.object_get_class(list)!=fields.type||
        !objectField(list,fields.items,fields.array,array)||!*array||managed.object_get_class(*array)!=fields.array)return false;
    managed.field_get_value(list,fields.size,count);managed.field_get_value(list,fields.version,version);
    uint32_t slots=managed.array_length(*array),bytes=managed.array_get_byte_length(*array),header=managed.array_object_header_size();
    return *count>=0&&*count<=MAP_RELIC_LIMIT&&(uint32_t)*count<=slots&&
        (uint64_t)slots*stride==bytes&&header&&header%stride==0;
}
static bool mapRelicListStill(Object *list,MapRelicList fields,Object *array,int32_t count,int32_t version) {
    Object *again;int32_t n,v;
    managed.field_get_value(list,fields.size,&n);managed.field_get_value(list,fields.version,&v);
    return n==count&&v==version&&objectField(list,fields.items,fields.array,&again)&&again==array;
}
typedef struct {Object *object;int32_t id;} MapRelicItem;

typedef struct {
    MatchOwner owner;
    int32_t version,count,catalogCount;
    MapRelicItem *owned;
    int32_t *catalog;
    bool catalogKnown;
} MapRelicObservation;
static void disposeMapRelics(MapRelicObservation *out){free(out->owned);free(out->catalog);*out=(MapRelicObservation){0};}
static bool mapRelicCatalog(MahjongMapOwner map,MapRelicObservation *out) {
    uint8_t dirty;
    managed.field_get_value(map.global,mapRelicAPI.dirty,&dirty);
    Object *regular,*locks,*lockArray;
    if(dirty||!objectField(map.global,mapRelicAPI.regularCatalog,mapRelicAPI.catalogArray,&regular)||!regular||
        !callChecked(mapRelicAPI.lockList,map.global,NULL,&locks)||!locks)return false;
    int32_t nLocks,lockVersion;
    if(!mapRelicListData(locks,mapRelicAPI.locked,sizeof(int32_t),&lockArray,&nLocks,&lockVersion))return false;
    uint32_t header=managed.array_object_header_size(),nRegular=managed.array_length(regular);
    if(nRegular>MAP_RELIC_LIMIT||managed.array_get_byte_length(regular)!=(uint64_t)nRegular*sizeof(Object*))return false;
    out->catalog=calloc(nRegular?nRegular:1,sizeof(*out->catalog));if(!out->catalog)return false;
    for(uint32_t i=0;i<nRegular;++i) {
        Object *display;memcpy(&display,(unsigned char*)regular+header+(size_t)i*sizeof(display),sizeof(display));
        int32_t instance,id;
        if(unityIdentity(display,inventoryAPI.relicItem.type,&instance)!=OWNER_PRESENT)continue;
        managed.field_get_value(display,inventoryAPI.relicItem.id,&id);
        if(id<=0)continue;
        bool eligible=true;
        for(int32_t j=0;j<nLocks;++j) {
            int32_t lock;memcpy(&lock,(unsigned char*)lockArray+header+(size_t)j*sizeof(lock),sizeof(lock));
            if(lock==id){eligible=false;break;}
        }
        for(int32_t j=0;eligible&&j<out->catalogCount;++j)if(out->catalog[j]==id)eligible=false;
        if(eligible)out->catalog[out->catalogCount++]=id;
    }
    managed.field_get_value(map.global,mapRelicAPI.dirty,&dirty);
    return !dirty&&sameMapOwner(map)&&mapRelicListStill(locks,mapRelicAPI.locked,lockArray,nLocks,lockVersion)&&
        matchCurrentField(map.global,mapRelicAPI.regularCatalog,mapRelicAPI.catalogArray,regular);
}
// Map persistent inventory is never the authority while a physical match is alive.
static bool mapInventoryPhase(void) {
    if(!matchAPI.scene||!matchAPI.instance)return false;
    if(!managed.class_is_inited(matchAPI.scene))return true;
    Object *scene;int32_t identity;
    return staticObject(matchAPI.scene,matchAPI.instance,matchAPI.scene,&scene)&&
        unityIdentity(scene,matchAPI.scene,&identity)==OWNER_ABSENT;
}
static bool readMapRelics(MapRelicObservation *out,bool catalog) {
    *out=(MapRelicObservation){0};
    MahjongMapOwner map;Object *list,*array;int32_t seed;
    if(!mapRelicAPI.ready||!mapInventoryPhase()||!readMapOwner(&map)||!economyRun(map,&seed)||
        !objectField(map.saver,mapRelicAPI.savedList,mapRelicAPI.owned.type,&list)||
        !mapRelicListData(list,mapRelicAPI.owned,sizeof(Object*),&array,&out->count,&out->version))return false;
    out->owned=calloc(out->count?out->count:1,sizeof(*out->owned));if(!out->owned)return false;
    uint32_t header=managed.array_object_header_size();
    for(int32_t i=0;i<out->count;++i) {
        MapRelicItem *item=&out->owned[i];
        memcpy(&item->object,(unsigned char*)array+header+(size_t)i*sizeof(Object*),sizeof(Object*));
        if(!item->object||managed.object_get_class(item->object)!=mapRelicAPI.savedItem){disposeMapRelics(out);return false;}
        managed.field_get_value(item->object,mapRelicAPI.id,&item->id);
    }
    if(catalog) {
        out->catalogKnown=mapRelicCatalog(map,out);
        if(!out->catalogKnown){free(out->catalog);out->catalog=NULL;out->catalogCount=0;}
    }
    if(!mapInventoryPhase()||!sameMapOwner(map)||!mapRelicListStill(list,mapRelicAPI.owned,array,out->count,out->version)||
        !matchCurrentField(map.saver,mapRelicAPI.savedList,mapRelicAPI.owned.type,list)){
        disposeMapRelics(out);return false;
    }
    out->owner=(MatchOwner){{map.global,map.values,map.manager,map.saver,map.gameSaver,list},6,
        ((uint64_t)(uint32_t)seed<<32)|(uint32_t)map.slot};
    return true;
}
static bool mapRelicEligible(MapRelicObservation *r,int32_t id) {
    if(!r->catalogKnown)return false;
    for(int32_t i=0;i<r->catalogCount;++i)if(r->catalog[i]==id)return true;
    return false;
}
static bool mapRelicExactlyChanged(MapRelicObservation before,MapRelicObservation after,int32_t index,int32_t added) {
    int32_t removed=index>=0?1:0;
    if(after.count!=before.count-removed+(added>0)||after.version==before.version)return false;
    int32_t j=0;
    for(int32_t i=0;i<before.count;++i) {
        if(i==index)continue;
        if(before.owned[i].object!=after.owned[j].object||before.owned[i].id!=after.owned[j].id)return false;
        ++j;
    }
    if(added>0) {
        if(after.owned[j].id!=added)return false;
        for(int32_t i=0;i<before.count;++i)if(after.owned[j].object==before.owned[i].object)return false;
    }
    return true;
}
static int formatMapRelics(char *text,size_t capacity) {
    MapRelicObservation r;
    if(!readMapRelics(&r,true)) {clearMapRelicBinding();return snprintf(text,capacity,"null");}
    bool bound=bindMatchOwner(&mapRelicBinding,r.owner);
    if(!bound){disposeMapRelics(&r);return snprintf(text,capacity,"null");}
    mapRelicVersion=r.version;
    int n=snprintf(text,capacity,"{\"owner\":\"%s\",\"version\":%d,\"owned\":[",
        mapRelicBinding.token,r.version);
    if(n<0||(size_t)n>=capacity)goto overflow;
    size_t used=(size_t)n;
    for(int32_t i=0;i<r.count;++i) {
        n=snprintf(text+used,capacity-used,"%s%d",i?",":"",r.owned[i].id);
        if(n<0||(size_t)n>=capacity-used)goto overflow;
        used+=(size_t)n;
    }
    n=snprintf(text+used,capacity-used,"],\"eligible\":%s",r.catalogKnown?"[":"null");
    if(n<0||(size_t)n>=capacity-used)goto overflow;
    used+=(size_t)n;
    if(r.catalogKnown) {
        for(int32_t i=0;i<r.catalogCount;++i) {
            n=snprintf(text+used,capacity-used,"%s%d",i?",":"",r.catalog[i]);
            if(n<0||(size_t)n>=capacity-used)goto overflow;
            used+=(size_t)n;
        }
        if(used+1>=capacity)goto overflow;
        text[used++]=']';
    }
    n=snprintf(text+used,capacity-used,",\"canAdd\":%s}",mapRelicAPI.add&&managed.array_new?"true":"false");
    if(n<0||(size_t)n>=capacity-used)goto overflow;
    disposeMapRelics(&r);
    return (int)used+n;
overflow:
    disposeMapRelics(&r);clearMapRelicBinding();return snprintf(text,capacity,"null");
}
typedef struct {
    char owner[33],selection[80];
    int32_t version,index,oldId,newId,count;
} MapRelicRequest;
static bool parseMapRelic(const MGTMailboxRequest *request,MapRelicRequest *out) {
    const char prefix[]="map_relic:";size_t offset=sizeof(prefix)-1;
    if(request->length<=offset+33||request->length>=160||memcmp(request->source,prefix,offset))return false;
    char buffer[160];memcpy(buffer,request->source,request->length);buffer[request->length]=0;
    if(strlen(buffer)!=request->length)return false;
    char *owner=buffer+offset,*fields=owner+33;
    if(owner[32]!=':'||strlen(fields)>=sizeof(out->selection))return false;
    for(size_t i=0;i<32;++i)if(!((owner[i]>='0'&&owner[i]<='9')||(owner[i]>='a'&&owner[i]<='f')))return false;
    memcpy(out->owner,owner,32);out->owner[32]=0;strcpy(out->selection,fields);
    int32_t *values[]={&out->version,&out->index,&out->oldId,&out->newId,&out->count};
    for(size_t i=0;i<5;++i) {
        if(!*fields||(*fields!='-'&&(*fields<'0'||*fields>'9')))return false;
        char *end;errno=0;long long value=strtoll(fields,&end,10);
        if(errno||value<INT32_MIN||value>INT32_MAX||(i<4?*end!=':':*end!=0))return false;
        *values[i]=(int32_t)value;fields=end+1;
    }
    return out->count>=0&&out->count<=MAP_RELIC_LIMIT&&out->newId>=0&&
        ((out->index==-1&&out->oldId==0&&out->newId>0)||
         (out->index>=0&&out->index<out->count&&out->oldId>0&&out->oldId!=out->newId));
}
static MatchOutcome executeMapRelic(MapRelicRequest req) {
    if(strcmp(req.owner,mapRelicBinding.token)||req.version!=mapRelicVersion)return MATCH_NOT_STARTED;
    MapRelicObservation before,after;
    if(!readMapRelics(&before,req.newId>0))return MATCH_NOT_STARTED;
    if(!sameMatchBinding(&mapRelicBinding,before.owner)||before.version!=req.version||before.count!=req.count||
        (req.index>=0&&before.owned[req.index].id!=req.oldId)||
        (req.newId>0&&!mapRelicEligible(&before,req.newId))){
        disposeMapRelics(&before);return MATCH_NOT_STARTED;
    }
    Object *result;
    bool invoked;
    if(req.index<0) {
        if(!mapRelicAPI.add||!managed.array_new){disposeMapRelics(&before);return MATCH_NOT_STARTED;}
        Object *array=managed.array_new(mapRelicAPI.idType,1);
        if(!array||managed.object_get_class(array)!=mapRelicAPI.idArray||
            managed.array_length(array)!=1||managed.array_get_byte_length(array)!=sizeof(int32_t)||
            managed.array_element_size(mapRelicAPI.idArray)!=sizeof(int32_t)){
            disposeMapRelics(&before);return MATCH_NOT_STARTED;
        }
        memcpy((unsigned char*)array+managed.array_object_header_size(),&req.newId,sizeof(req.newId));
        invoked=callChecked(mapRelicAPI.add,before.owner.refs[0],(void *[]){array},&result);
    } else if(req.newId==0) {
        invoked=callChecked(mapRelicAPI.remove,before.owner.refs[0],(void *[]){&req.index},&result)&&
            result==before.owned[req.index].object;
    } else {
        invoked=callChecked(mapRelicAPI.replace,before.owner.refs[0],(void *[]){&req.index,&req.newId},&result)&&isObject(result,api.boolean);
        uint8_t *changed=invoked?managed.object_unbox(result):NULL;
        invoked=changed&&*changed;
    }
    bool observed=readMapRelics(&after,false);
    bool confirmed=invoked&&observed&&sameMatchBinding(&mapRelicBinding,after.owner)&&
        mapRelicExactlyChanged(before,after,req.index,req.newId);
    disposeMapRelics(&before);disposeMapRelics(&after);
    return confirmed?MATCH_CONFIRMED:MATCH_UNCONFIRMED;
}
#endif
