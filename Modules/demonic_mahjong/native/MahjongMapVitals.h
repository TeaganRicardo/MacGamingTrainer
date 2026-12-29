#ifndef MGT_MAHJONG_MAP_VITALS_H
#define MGT_MAHJONG_MAP_VITALS_H
#include "MahjongMapResources.h"
// Reuse the same exact map resource capability used by the guard, not a
// second independent owner token or an edit to the stale match UI.
static bool mapVitalMirror(GuardKind kind,MapGuardValue v) {
    Field *value=mapGuardAPI.savedValue[kind],*cap=mapGuardAPI.savedCap[kind];
    if(!value||!cap)return false;
    int32_t saved,savedMax;
    managed.field_get_value(v.owner.refs[5],value,&saved);
    managed.field_get_value(v.owner.refs[5],cap,&savedMax);
    return saved==v.value&&savedMax==v.cap;
}
static MahjongMapOwner mapVitalOwner(MapGuardValue v) {
    return (MahjongMapOwner){v.owner.refs[0],v.owner.refs[1],v.owner.refs[4],v.owner.refs[5],v.owner.refs[6],
        (int32_t)v.owner.seed};
}
static int formatMapVitals(char *text,size_t capacity) {
    char values[GUARD_COUNT][24],caps[GUARD_COUNT][24],tokens[GUARD_COUNT][36];
    bool any=false;
    for(size_t i=0;i<GUARD_COUNT;++i){
        memcpy(values[i],"null",5);memcpy(caps[i],"null",5);memcpy(tokens[i],"null",5);
        MapGuardValue v;
        if(!readMapGuardValue((GuardKind)i,&v))continue;
        any=true;
        snprintf(values[i],sizeof(values[i]),"%d",v.value);
        snprintf(caps[i],sizeof(caps[i]),"%d",v.cap);
        if(mapWriteAvailable()&&mapVitalMirror((GuardKind)i,v)&&sameMatchBinding(&mapGuardBinding[i],v.owner))
            snprintf(tokens[i],sizeof(tokens[i]),"\"%s\"",mapGuardBinding[i].token);
    }
    if(!any)return snprintf(text,capacity,"null");
    return snprintf(text,capacity,"{\"health\":%s,\"maxHealth\":%s,\"healthOwner\":%s,"
        "\"soul\":%s,\"maxSoul\":%s,\"soulOwner\":%s}",
        values[0],caps[0],tokens[0],values[1],caps[1],tokens[1]);
}
static MatchOutcome executeMapVital(VitalRequest request,int32_t *actual,bool *hasActual) {
    *hasActual=false;
    GuardKind kind=request.kind==VITAL_HEALTH||request.kind==VITAL_MAX_HEALTH?GUARD_HEALTH:GUARD_SOUL;
    bool maximum=request.kind==VITAL_MAX_HEALTH||request.kind==VITAL_MAX_SOUL;
    MatchBinding *binding=&mapGuardBinding[kind];
    MapGuardValue before;
    if(!binding->token[0]||strcmp(binding->token,request.owner)||!mapWriteAvailable()||
        !readMapGuardValue(kind,&before)||!sameMatchBinding(binding,before.owner)||!mapVitalMirror(kind,before)||
        (!maximum&&request.requested>before.cap))return MATCH_NOT_STARTED;
    int32_t prior=maximum?before.cap:before.value;
    if(prior==request.requested){
        *actual=prior;*hasActual=true;return MATCH_CONFIRMED;
    }
    int32_t dataKind=(kind==GUARD_HEALTH?1:3)+(maximum?1:0);
    Class *wrapper=maximum?mapGuardAPI.cap[kind]:mapGuardAPI.value[kind];
    Object *target=before.owner.refs[maximum?3:2];
    Object *box=managed.value_box(api.integer,&request.requested);
    // The dispatcher only bypasses the matching explicitly edited guard.
    MapSetOutcome invoked=mapSetValue(mapVitalOwner(before),dataKind,wrapper,target,box);
    if(invoked==MAP_NOT_STARTED)return MATCH_NOT_STARTED;
    MapGuardValue after;
    bool other=false;
    if(readMapGuardValue(kind,&after)&&sameMatchBinding(binding,after.owner)&&mapVitalMirror(kind,after)){
        *actual=maximum?after.cap:after.value;*hasActual=true;
        other=maximum?after.value<=after.cap:after.cap==before.cap;
    }
    return invoked==MAP_INVOKED&&*hasActual&&*actual==request.requested&&other?
        MATCH_CONFIRMED:MATCH_UNCONFIRMED;
}
#endif
