#include <assert.h>
#include <stdio.h>
#include "MahjongGuardSemantics.h"
#include "MahjongMetaGuardPolicy.h"
#include "MahjongCountGuardPolicy.h"
#include "MahjongEventChoicePolicy.h"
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
    assert(metaPurchaseDebit(0x375c078,3,-4));
    assert(metaPurchaseDebit(0x37e9328,3,-1));
    assert(metaPurchaseDebit(0x3e192cc,4,-3));
    assert(metaPurchaseDebit(0x3e1eaac,4,-7));
    assert(!metaPurchaseDebit(0x375c078,2,-4)); // paid token forbidden even on local path
    assert(!metaPurchaseDebit(0x37e9328,3,4));  // gain preserved
    assert(!metaPurchaseDebit(0x37e9328,3,0));
    assert(!metaPurchaseDebit(0x37ea054,3,-4)); // reset/refund is separate
    assert(!metaPurchaseDebit(0x37e5544,2,-4)); // cash-store commerce
    assert(!metaPurchaseDebit(0x3da0830,4,-4)); // in-run premium shop is distinct
    assert(!metaPurchaseDebit(0x37ed824,4,-4)); // exchange conversion semantics not proved
    assert(!metaPurchaseDebit(0x12345678,4,-4)); // direct edit or unrelated caller
    assert(drawGuardDelta(true,false,4,-1)==0);
    assert(drawGuardDelta(true,false,4,3)==3);
    assert(drawGuardDelta(false,false,4,-1)==-1);
    assert(drawGuardDelta(true,true,4,-1)==-1);
    assert(drawGuardDelta(true,false,0,-1)==-1);
    assert(consumedOneHuSlot(6,2,6,3));
    assert(!consumedOneHuSlot(6,2,6,2)); // no synthetic award
    assert(!consumedOneHuSlot(6,2,7,3)); // already altered by native capacity event
    assert(!consumedOneHuSlot(6,6,6,7)); // no physical slot was available
    assert(!consumedOneHuSlot(6,2,6,4)); // ambiguous multiple consumption
    assert(huSlotAppended(6,3,7,3));
    assert(!huSlotAppended(6,3,7,4)); // old occupied history cannot be overwritten
    assert(!huSlotAppended(6,3,8,3)); // exactly one new physical blank slot
    int32_t threshold=-1;
    assert(eventThreshold(13,7,25,&threshold)&&threshold==13);
    assert(!eventThreshold(25,1,25,&threshold)); // not in actual pool
    assert(!eventThreshold(4,0,25,&threshold));  // disabled zero weight
    assert(!eventThreshold(21,5,25,&threshold)); // inconsistent stock total
    assert(eventConsumption(10,9,21,22,false,true));
    assert(!eventConsumption(10,10,21,22,false,true));
    assert(!eventConsumption(10,9,21,22,true,true)); // wrong row removed
    assert(!eventConsumption(10,9,21,22,false,false)); // returned mismatch
    puts("mahjong_vital_guard_semantics_ok");
}
