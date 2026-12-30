#ifndef MGT_MAHJONG_MAP_GUARDS_H
#define MGT_MAHJONG_MAP_GUARDS_H
#include "MahjongMapOwner.h"
#include "MahjongGuardOwners.h"
#include "MahjongGuardSemantics.h"
#include "MailboxPinnedEntry.h"

#include "MahjongMapResources.h"
#include "MahjongChallengeState.h"

static bool mapGuardInstalled[2], guardBypass[GUARD_COUNT];
__attribute__((used)) static uintptr_t mahjong_map_guard_set_resume,mahjong_map_guard_modify_resume;
static const uintptr_t mapGuardEntries[]={0x3d343f4,0x3d34680};
static const uint8_t mapGuardOriginal[][16]={
    {0xff,0x83,0x01,0xd1,0xfa,0x67,0x01,0xa9,0xf8,0x5f,0x02,0xa9,0xf6,0x57,0x03,0xa9},
    {0xff,0x43,0x01,0xd1,0xf8,0x5f,0x01,0xa9,0xf6,0x57,0x02,0xa9,0xf4,0x4f,0x03,0xa9}
};
__attribute__((used,naked,noinline)) static void mapGuardSetOriginal(Object *owner,Object *value,Object *record,const Method *method) {
    __asm__ volatile(".long 0xd10183ff\n.long 0xa90167fa\n.long 0xa9025ff8\n.long 0xa90357f6\n"
        "adrp x16, _mahjong_map_guard_set_resume@PAGE\nldr x16,[x16,_mahjong_map_guard_set_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,naked,noinline)) static void mapGuardModifyOriginal(Object *owner,Object *value,Object *record,const Method *method) {
    __asm__ volatile(".long 0xd10143ff\n.long 0xa9015ff8\n.long 0xa90257f6\n.long 0xa9034ff4\n"
        "adrp x16, _mahjong_map_guard_modify_resume@PAGE\nldr x16,[x16,_mahjong_map_guard_modify_resume@PAGEOFF]\nbr x16\n");
}
static bool mapGuardFullyInstalled(void){return mapGuardInstalled[0]&&mapGuardInstalled[1];}
static bool mapGuardArgument(Object *subject,Object **argument,bool delta) {
    if(!pthread_main_np()||!mapGuardFullyInstalled()||!subject||!*argument||
        (!guards[GUARD_HEALTH].save.token[0]&&!guards[GUARD_SOUL].save.token[0]&&!oneHealth.save.token[0])||
        !mahjongEffectLeaseCurrent())return true;
    Class *type=managed.object_get_class(subject);
    if(type==mapGuardAPI.cap[GUARD_HEALTH]&&!oneHealth.bypass&&challengeSameSave()&&
        managed.object_get_class(*argument)==api.integer){
        MapGuardValue cap;
        if(readMapGuardValue(GUARD_HEALTH,&cap)&&cap.owner.refs[3]==subject&&challengeSameSave()&&mahjongEffectLeaseCurrent()){
            int32_t held=delta?1-cap.cap:1;
            if(delta&&held==0)return false;
            Object *replacement=managed.value_box(api.integer,&held);
            if(replacement&&mahjongEffectLeaseCurrent())*argument=replacement;
        }
        return true;
    }
    GuardKind kind;
    if(type==mapGuardAPI.value[GUARD_HEALTH])kind=GUARD_HEALTH;
    else if(type==mapGuardAPI.value[GUARD_SOUL])kind=GUARD_SOUL;
    else return true;
    if(guardBypass[kind]||managed.object_get_class(*argument)!=api.integer)return true;
    int32_t proposed;
    void *raw=managed.object_unbox(*argument);
    if(!raw)return true;
    memcpy(&proposed,raw,sizeof(proposed));
    MapGuardValue v;
    if(!mapGuardSubject(kind,subject,&v)||!mahjongEffectLeaseCurrent())return true;
    int32_t adjusted=guardMapValue(kind==GUARD_HEALTH,true,v.value,v.cap,proposed,delta);
    if(adjusted==proposed)return true;
    if((delta&&adjusted==0)||(!delta&&adjusted==v.value))
        return false; // no debit or false cost record, leave actual balance alone
    Object *replacement=managed.value_box(api.integer,&adjusted);
    if(replacement&&mahjongEffectLeaseCurrent())*argument=replacement;
    return true;
}
__attribute__((used,noinline)) static void mapGuardSetEntry(Object *owner,Object *value,Object *record,const Method *method) {
    if(mapGuardArgument(owner,&value,false))mapGuardSetOriginal(owner,value,record,method);
}
__attribute__((used,noinline)) static void mapGuardModifyEntry(Object *owner,Object *value,Object *record,const Method *method) {
    if(mapGuardArgument(owner,&value,true))mapGuardModifyOriginal(owner,value,record,method);
}
static uintptr_t mapGuardWrapper(size_t i){return i==0?(uintptr_t)mapGuardSetEntry:(uintptr_t)mapGuardModifyEntry;}
static bool mapGuardAvailable(uintptr_t base) {
    if(!base||!mapGuardAPI.ready)return false;
    for(size_t i=0;i<2;++i){
        uint8_t observed[16],expected[16];
        if(mapGuardInstalled[i])mgtArm64AbsoluteJump(expected,mapGuardWrapper(i));
        else memcpy(expected,mapGuardOriginal[i],sizeof(expected));
        if(!readSelf(base+mapGuardEntries[i],observed,sizeof(observed))||memcmp(expected,observed,sizeof(expected)))return false;
    }
    return true;
}
static bool installMapGuards(uintptr_t base) {
    if(!mapGuardAvailable(base))return false;
    for(size_t i=0;i<2;++i)if(!mapGuardInstalled[i]){
        uintptr_t *resume=i==0?&mahjong_map_guard_set_resume:&mahjong_map_guard_modify_resume;
        uint64_t now=mgt_mailbox_monotonic_ns();
        if(!now||mgtInstallPinnedArm64Entry(base+mapGuardEntries[i],mapGuardOriginal[i],mapGuardWrapper(i),resume,
            now+UINT64_C(1000000000)))return false;
        mapGuardInstalled[i]=true;
    }
    return mapGuardAvailable(base);
}
#endif
