#ifndef MGT_MAHJONG_MAP_OWNER_H
#define MGT_MAHJONG_MAP_OWNER_H
#include "MahjongManaged.h"
#include <stdio.h>
#include <math.h>

// The map scene's actual resource objects live in the GlobalDataCenter
// dictionary. No lazy getter, missing-value log path or saved-file guess.
typedef struct {
    Object *global, *values, *manager, *saver, *gameSaver;
    int32_t slot;
} MahjongMapOwner;
static struct {
    bool ready;
    Class *kind, *valueInterface, *dictionary, *single, *string, *object, *recordClass, *recordInterface;
    Field *values;
    const Method *findValue, *setData, *recordConstructor;
} mapAPI;

static bool bindMapOwner(const Image *game, const Image *core) {
    mapAPI.ready=false;
    mapAPI.kind=managed.class_from_name(game,"MaJiang","GlobalDataType");
    mapAPI.valueInterface=managed.class_from_name(game,"MaJiang.ValueClasses","IGobalValue");
    mapAPI.values=managed.class_get_field_from_name(api.global,"_globalValues");
    mapAPI.dictionary=mapAPI.values?managed.class_from_type(managed.field_get_type(mapAPI.values)):NULL;
    if(!mapAPI.kind||!managed.class_is_enum(mapAPI.kind)||
        !exactType(managed.class_enum_basetype(mapAPI.kind),api.integer)||!mapAPI.valueInterface||
        !mapAPI.dictionary||managed.class_is_valuetype(mapAPI.dictionary)||
        typedField(api.global,"_globalValues",mapAPI.dictionary,false)!=mapAPI.values) return false;
    void *cursor=NULL;
    const Method *m,*found=NULL;
    const MGTManagedMethodShape shape={2,false};
    while((m=managed.class_get_methods(mapAPI.dictionary,&cursor))) {
        uint32_t implementation;
        if(!mgtManagedNameMatches(managed.method_get_name(m),"TryGetValue")||managed.method_is_generic(m)||
            !mgtManagedMethodKindMatches(shape,managed.method_get_flags(m,&implementation))||
            !mgtManagedParameterCountMatches(shape,managed.method_get_param_count(m))||
            !exactType(managed.method_get_return_type(m),api.boolean)||
            !exactType(managed.method_get_param(m,0),mapAPI.kind))continue;
        const Type *out=managed.method_get_param(m,1);
        if(!out||!managed.type_is_byref(out)||managed.class_from_type(out)!=mapAPI.valueInterface)continue;
        if(found)return false;
        found=m;
    }
    mapAPI.findValue=found;
    mapAPI.ready=found!=NULL;
    mapAPI.single=managed.class_from_name(core,"System","Single");
    mapAPI.string=managed.class_from_name(core,"System","String");
    mapAPI.object=managed.class_from_name(core,"System","Object");
    Class *empty=managed.class_from_name(core,"System","Void");
    mapAPI.recordClass=managed.class_from_name(game,"MaJiang","SimpleRecord");
    mapAPI.recordInterface=managed.class_from_name(game,"MaJiang","IRecord");
    if(mapAPI.recordClass&&mapAPI.recordInterface&&
        managed.class_is_assignable_from(mapAPI.recordInterface,mapAPI.recordClass)) {
        mapAPI.recordConstructor=signature(mapAPI.recordClass,".ctor",false,empty,3,
            (Class *[]){mapAPI.string,mapAPI.string,mapAPI.string});
        mapAPI.setData=signature(api.global,"SetData",false,empty,3,
            (Class *[]){mapAPI.kind,mapAPI.object,mapAPI.recordInterface});
    }
    return mapAPI.ready;
}
static bool sameMapOwner(MahjongMapOwner owner) {
    Object *global,*values;
    int32_t instance=0;
    return mapAPI.ready&&owner.global&&owner.values&&
        staticObject(api.global,api.globalInstance,api.global,&global)&&global==owner.global&&
        unityIdentity(global,api.global,&instance)==OWNER_PRESENT&&
        objectField(global,mapAPI.values,mapAPI.dictionary,&values)&&values==owner.values&&
        sameSave(owner.manager,owner.saver,owner.gameSaver,owner.slot);
}
static bool readMapOwner(MahjongMapOwner *owner) {
    *owner=(MahjongMapOwner){0};
    int32_t instance=0;
    return mapAPI.ready&&currentNativeSave(&owner->manager,&owner->saver,&owner->gameSaver,&owner->slot)&&
        staticObject(api.global,api.globalInstance,api.global,&owner->global)&&
        unityIdentity(owner->global,api.global,&instance)==OWNER_PRESENT&&
        objectField(owner->global,mapAPI.values,mapAPI.dictionary,&owner->values)&&owner->values&&
        sameMapOwner(*owner);
}
static Object *mapValue(MahjongMapOwner owner,int32_t kind,Class *expected) {
    if(!expected||!managed.class_is_assignable_from(mapAPI.valueInterface,expected)||!sameMapOwner(owner))return NULL;
    Field *dataType=typedField(expected,"<DataType>k__BackingField",mapAPI.kind,false);
    Object *value=NULL,*box;
    if(!dataType||!callChecked(mapAPI.findValue,owner.values,(void *[]){&kind,&value},&box))return NULL;
    uint8_t *found=isObject(box,api.boolean)?managed.object_unbox(box):NULL;
    if(!found||!*found||!value||managed.object_get_class(value)!=expected)return NULL;
    int32_t actual;
    managed.field_get_value(value,dataType,&actual);
    return actual==kind&&sameMapOwner(owner)?value:NULL;
}
typedef enum { MAP_NOT_STARTED, MAP_INVOKED, MAP_UNCONFIRMED } MapSetOutcome;
static bool mapWriteAvailable(void) {
    return mapAPI.ready&&mapAPI.recordConstructor&&mapAPI.setData&&mapAPI.single&&mapAPI.string;
}
static MapSetOutcome mapSetValue(MahjongMapOwner owner,int32_t kind,Class *expected,Object *wrapper,Object *boxedValue) {
    if(!mapWriteAvailable()||!wrapper||!boxedValue||mapValue(owner,kind,expected)!=wrapper) return MAP_NOT_STARTED;
    char number[48];
    Class *type=managed.object_get_class(boxedValue);
    if(type!=api.integer&&type!=mapAPI.single)return MAP_NOT_STARTED;
    void *raw=managed.object_unbox(boxedValue);
    if(!raw)return MAP_NOT_STARTED;
    if(type==api.integer) {
        int32_t v;
        memcpy(&v,raw,sizeof(v));
        snprintf(number,sizeof(number),"%d",v);
    } else if(type==mapAPI.single) {
        float v;
        memcpy(&v,raw,sizeof(v));
        if(!isfinite(v))return MAP_NOT_STARTED;
        snprintf(number,sizeof(number),"%.9g",(double)v);
    } else return MAP_NOT_STARTED;
    // The game's SetValue uses a non-null IRecord, its records collection
    // and existing ToSaver / ValueChangedEvent pipeline.
    Object *record=managed.object_new(mapAPI.recordClass),
        *name=managed.string_new("MGT"),*desc=managed.string_new("Trainer edit"),
        *value=managed.string_new(number),*ignored;
    if(!record||!name||!desc||!value||
        !callChecked(mapAPI.recordConstructor,record,(void *[]){name,desc,value},&ignored)||
        mapValue(owner,kind,expected)!=wrapper)return MAP_NOT_STARTED;
    return callChecked(mapAPI.setData,owner.global,(void *[]){&kind,boxedValue,record},&ignored)?
        MAP_INVOKED:MAP_UNCONFIRMED;
}
#endif
