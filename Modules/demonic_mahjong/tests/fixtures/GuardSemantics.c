#include <assert.h>
#include <stdio.h>
#include "MahjongGuardSemantics.h"
int main(void) {
    assert(guardHealthValue(true,false,4,3)==4);    // damage
    assert(guardHealthValue(true,false,4,0)==4);    // defeat cannot debit a live HP owner
    assert(guardHealthValue(true,false,4,5)==5);    // gains untouched
    assert(guardHealthValue(true,false,0,-1)==-1);  // does not resurrect
    assert(guardHealthValue(false,false,4,3)==3);   // stale owner / different save
    assert(guardHealthValue(true,true,4,3)==3);     // explicit numeric edit
    assert(guardSoulDelta(true,false,-5)==0);      // native unchanged-balance path
    assert(guardSoulDelta(true,false,5)==5);       // gains untouched
    assert(guardSoulDelta(true,true,-5)==-5);       // intentional edit
    assert(guardSoulDelta(false,false,-5)==-5);    // stale owner / detached
    assert(guardMapValue(true,true,4,6,2,false)==4);
    assert(guardMapValue(true,true,4,6,-3,true)==0);
    assert(guardMapValue(true,true,6,4,-5,true)==-2); // legitimate cap reduction
    assert(guardMapValue(true,true,6,4,2,false)==4);
    assert(guardMapValue(true,true,0,6,-1,true)==-1); // no resurrection
    assert(guardMapValue(false,true,0,6,-1,true)==0);
    assert(guardMapValue(false,false,4,6,-2,true)==-2);
    assert(guardMapValue(false,true,4,6,1,true)==1);
    puts("mahjong_vital_guard_semantics_ok");
}
