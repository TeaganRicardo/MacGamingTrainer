#ifndef MGT_MAHJONG_MAP_RESOURCES_H
#define MGT_MAHJONG_MAP_RESOURCES_H
#include "MahjongMapOwner.h"
#include "MahjongGuardOwners.h"

static struct {
    Class *base,*value[GUARD_COUNT],*cap[GUARD_COUNT];
    Field *amount,*savedValue[GUARD_COUNT],*savedCap[GUARD_COUNT];
    const Method *set,*modify;
    bool ready;
} mapGuardAPI;
static MatchBinding mapGuardBinding[GUARD_COUNT];
static bool bindMapGuards(const Image *game,const Image *core) {
    mapGuardAPI.ready=false;
    if(!mapAPI.ready||!mapAPI.object||!mapAPI.recordInterface)return false;
    mapGuardAPI.base=managed.class_from_name(game,"MaJiang.ValueClasses","SimpleDataIntHasLimitValue");
    mapGuardAPI.value[GUARD_HEALTH]=managed.class_from_name(game,"MaJiang.ValueClasses","GvHp");
    mapGuardAPI.cap[GUARD_HEALTH]=managed.class_from_name(game,"MaJiang.ValueClasses","GvHpMax");
    mapGuardAPI.value[GUARD_SOUL]=managed.class_from_name(game,"MaJiang.ValueClasses","GvSoul");
    mapGuardAPI.cap[GUARD_SOUL]=managed.class_from_name(game,"MaJiang.ValueClasses","GvSoulMax");
    if(!mapGuardAPI.base)return false;
    for(size_t i=0;i<GUARD_COUNT;++i)
        if(!mapGuardAPI.value[i]||!mapGuardAPI.cap[i]||
            !managed.class_is_assignable_from(mapGuardAPI.base,mapGuardAPI.value[i])||
            !managed.class_is_assignable_from(mapGuardAPI.base,mapGuardAPI.cap[i]))return false;
    mapGuardAPI.amount=typedField(mapGuardAPI.base,"Value",api.integer,false);
    mapGuardAPI.savedValue[GUARD_HEALTH]=typedField(api.saver,"_hp",api.integer,false);
    mapGuardAPI.savedCap[GUARD_HEALTH]=typedField(api.saver,"_hpMax",api.integer,false);
    mapGuardAPI.savedValue[GUARD_SOUL]=typedField(api.saver,"_soul",api.integer,false);
    mapGuardAPI.savedCap[GUARD_SOUL]=typedField(api.saver,"_soulMax",api.integer,false);
    Class *empty=managed.class_from_name(core,"System","Void");
    mapGuardAPI.set=signature(mapGuardAPI.base,"SetValue",false,empty,2,
        (Class *[]){mapAPI.object,mapAPI.recordInterface});
    mapGuardAPI.modify=signature(mapGuardAPI.base,"ModifyValue",false,empty,2,
        (Class *[]){mapAPI.object,mapAPI.recordInterface});
    mapGuardAPI.ready=mapGuardAPI.amount&&mapGuardAPI.set&&mapGuardAPI.modify;
    return mapGuardAPI.ready;
}
typedef struct { MatchOwner owner; int32_t value,cap; } MapGuardValue;
static bool readMapGuardValue(GuardKind kind,MapGuardValue *out) {
    *out=(MapGuardValue){0};
    MahjongMapOwner map;
    if(!mapGuardAPI.ready||!readMapOwner(&map))return false;
    int32_t dataKind=kind==GUARD_HEALTH?1:3; // exact v39 GlobalDataType.Hp/Soul
    Object *value=mapValue(map,dataKind,mapGuardAPI.value[kind]),
        *cap=mapValue(map,dataKind+1,mapGuardAPI.cap[kind]);
    if(!value||!cap)return false;
    managed.field_get_value(value,mapGuardAPI.amount,&out->value);
    managed.field_get_value(cap,mapGuardAPI.amount,&out->cap);
    if(out->value<0||out->cap<0||!sameMapOwner(map))return false;
    out->owner=(MatchOwner){{map.global,map.values,value,cap,map.manager,map.saver,map.gameSaver},7,(uint32_t)map.slot};
    return true;
}
static void clearMapGuardBindings(void) {
    for(size_t i=0;i<GUARD_COUNT;++i)clearMatchBinding(&mapGuardBinding[i]);
}
static bool mapGuardSubject(GuardKind kind,Object *subject,MapGuardValue *out) {
    return guardSaveEnabled(kind)&&readMapGuardValue(kind,out)&&out->owner.refs[2]==subject&&
        guardSaveEnabled(kind);
}
#endif
