#ifndef MGT_MAHJONG_GOLD_MULTIPLIER_OWNER_H
#define MGT_MAHJONG_GOLD_MULTIPLIER_OWNER_H
#include "MahjongGoldGuardOwner.h"

static MatchBinding goldMultiplierRun,goldMultiplierAuthority;
static int32_t goldMultiplierPoints=100;
static void clearGoldMultiplier(void){clearMatchBinding(&goldMultiplierRun);goldMultiplierPoints=100;}
static void clearGoldMultiplierBinding(void){clearMatchBinding(&goldMultiplierAuthority);}
static bool goldMultiplierSameRun(void) {
    if(!goldMultiplierRun.token[0]||goldMultiplierPoints==100)return false;
    MatchOwner run;bool active;
    if(!goldRunOwner(&run,&active))return false;
    if(!active||!sameMatchBinding(&goldMultiplierRun,run)){clearGoldMultiplier();return false;}
    return true;
}
static float goldMultiplierValue(uintptr_t caller,Object *global,int32_t kind,float stock) {
    // Verified positive-gain native GetData<Single> calls in ModifyCoins and
    // its corresponding price/reward preview; not the generic getter's other users.
    if((caller!=0x3a1f7f0&&caller!=0x3a1fd30)||(kind!=100&&kind!=101)||
        !isfinite(stock)||stock<=0||!goldMultiplierSameRun())return stock;
    MatchOwner authority,run;
    if(!readGoldGuardOwner(&authority,&run)||authority.refs[0]!=global||
        !sameMatchBinding(&goldMultiplierRun,run))return stock;
    float adjusted=stock*((float)goldMultiplierPoints/100.0f);
    return isfinite(adjusted)?adjusted:stock;
}
#endif
