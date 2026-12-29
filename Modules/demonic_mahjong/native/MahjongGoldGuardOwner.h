#ifndef MGT_MAHJONG_GOLD_GUARD_OWNER_H
#define MGT_MAHJONG_GOLD_GUARD_OWNER_H
#include "MahjongEconomy.h"

static MatchBinding goldGuardRun,goldGuardAuthority;
static void clearGoldGuard(void){clearMatchBinding(&goldGuardRun);}
static void clearGoldGuardBinding(void){clearMatchBinding(&goldGuardAuthority);}

// Persist only across scene changes within the same physical active saved run.
static bool goldRunOwner(MatchOwner *run,bool *active) {
    Object *manager,*saver,*gameSaver;
    int32_t slot,seed;
    uint8_t running;
    if(!economyAPI.runActive||!economyAPI.runSeed||
        !currentNativeSave(&manager,&saver,&gameSaver,&slot))return false;
    managed.field_get_value(saver,economyAPI.runActive,&running);
    managed.field_get_value(saver,economyAPI.runSeed,&seed);
    if(!sameSave(manager,saver,gameSaver,slot))return false;
    *run=(MatchOwner){{manager,saver,gameSaver},3,((uint64_t)(uint32_t)seed<<32)|(uint32_t)slot};
    *active=running!=0;
    return true;
}
static bool goldGuardSameRun(void) {
    if(!goldGuardRun.token[0])return false;
    MatchOwner run;bool active;
    if(!goldRunOwner(&run,&active))return false;
    if(!active||!sameMatchBinding(&goldGuardRun,run)){clearGoldGuard();return false;}
    return true;
}
static bool readGoldGuardOwner(MatchOwner *authority,MatchOwner *run) {
    MahjongMapOwner owner;bool active;
    int32_t seed;
    EconomyField coins=economyAPI.field[ECONOMY_COINS];
    if(!coins.wrapper||!economyAPI.single||
        !goldRunOwner(run,&active)||!active||!readMapOwner(&owner)||
        owner.manager!=run->refs[0]||owner.saver!=run->refs[1]||owner.gameSaver!=run->refs[2]||
        !economyRun(owner,&seed)||run->seed!=(((uint64_t)(uint32_t)seed<<32)|(uint32_t)owner.slot))return false;
    Object *wrapper=mapValue(owner,economyKeys[ECONOMY_COINS].dataKind,coins.wrapper);
    if(!wrapper||!sameMapOwner(owner))return false;
    *authority=economyOwner(owner,wrapper,seed);
    return true;
}
static bool goldGuardSubject(Object *subject) {
    MatchOwner owner,run;
    return goldGuardSameRun()&&subject&&
        readGoldGuardOwner(&owner,&run)&&owner.refs[5]==subject&&sameMatchBinding(&goldGuardRun,run);
}
static Object *goldGuardArgument(Object *subject,Object *value) {
    if(!goldGuardRun.token[0]||!subject||!value||
        managed.object_get_class(subject)!=economyAPI.field[ECONOMY_COINS].wrapper||
        managed.object_get_class(value)!=economyAPI.single)return value;
    float *delta=managed.object_unbox(value);
    if(!delta||!isfinite(*delta)||*delta>=0||!goldGuardSubject(subject))return value;
    float zero=0;
    Object *replacement=managed.value_box(economyAPI.single,&zero);
    return replacement?replacement:value;
}
#endif
