#define _POSIX_C_SOURCE 200809L
#include <assert.h>
#include <stdio.h>
#include "MahjongGuardSemantics.h"
#include "MahjongMetaGuardPolicy.h"
#include "MahjongCountGuardPolicy.h"
#include "MahjongEventChoicePolicy.h"
#include "MahjongDeferredClaim.h"
#include "MahjongRestorePolicy.h"
int main(void) {
    RestoreLine lines[RESTORE_LIMIT];size_t count;
    const char restorePacket[]=RESTORE_PREFIX "speed:150\nmatch_guard:00000000000000000000000000000000:health:0";
    MGTMailboxRequest packet={.source=(const unsigned char*)restorePacket,.length=sizeof(restorePacket)-1};
    assert(splitRestoreLines(&packet,lines,&count)&&count==2);
    assert(!strcmp(lines[0].source,"speed:150")&&!strcmp(lines[1].source,"match_guard:00000000000000000000000000000000:health:0"));
    const char trailing[]=RESTORE_PREFIX "speed:150\n";
    packet.source=(const unsigned char*)trailing;packet.length=sizeof(trailing)-1;
    assert(!splitRestoreLines(&packet,lines,&count));
    const char invalid[]=RESTORE_PREFIX "speed:150\n\nscore_effect:abc:final:200";
    packet.source=(const unsigned char*)invalid;packet.length=sizeof(invalid)-1;
    assert(!splitRestoreLines(&packet,lines,&count));
    const char escaped[]=RESTORE_PREFIX "speed:150\"";
    packet.source=(const unsigned char*)escaped;packet.length=sizeof(escaped)-1;
    assert(!splitRestoreLines(&packet,lines,&count));
    // Even after an actual first suboperation, elapsed queue + execution
    // time prohibits another late hook installation; final receipt can
    // still describe the completed prefix and not-started remainder.
    uint64_t submitted=UINT64_C(10000000000);
    assert(restoreMayStart(submitted,submitted));
    assert(restoreMayStart(submitted,submitted+UINT64_C(3999999999)));
    assert(!restoreMayStart(submitted,submitted+UINT64_C(4000000000)));
    assert(!restoreMayStart(submitted,submitted+UINT64_C(8000000000)));
    assert(!restoreMayStart(0,submitted)&&!restoreMayStart(submitted,submitted-1));
    uint32_t seen=0;
    for(unsigned key=0;key<RESTORE_LIMIT;++key)assert(admitRestoreKey(&seen,key));
    assert(!admitRestoreKey(&seen,0)&&!admitRestoreKey(&seen,RESTORE_LIMIT));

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
    assert(observedHuConsumption(false,6,2,6,2)==HU_NO_CONSUMPTION);
    assert(observedHuConsumption(true,6,2,6,3)==HU_CONSUMED_ONE);
    assert(observedHuConsumption(false,6,2,6,3)==HU_CONSUMPTION_UNCONFIRMED);
    assert(observedHuConsumption(true,6,2,6,2)==HU_CONSUMPTION_UNCONFIRMED);
    assert(observedHuConsumption(true,6,2,7,3)==HU_CONSUMPTION_UNCONFIRMED);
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
    static MGTMailboxSlot slot,other;
    assert(mgt_mailbox_init(&slot,10,20,123,124)==MGT_MAILBOX_OK);
    assert(mgt_mailbox_init(&other,10,21,123,124)==MGT_MAILBOX_OK);
    assert(mgt_mailbox_submit(&slot,10,20,1,"replace",7)==MGT_MAILBOX_OK);
    MGTMailboxRequest request;
    assert(mgt_mailbox_claim(&slot,10,20,&request)==MGT_MAILBOX_OK);
    MahjongDeferredClaim claim={&slot,10,20,request.sequence,slot.submitted_ns+slot.queue_ns,5};
    assert(deferredClaimMayContinue(&claim,&slot,10,20,5));
    assert(deferredEffectLeaseAllows(&slot,false,3,false));
    assert(!deferredEffectLeaseAllows(&slot,true,3,false));
    assert(!deferredEffectLeaseAllows(&slot,false,0,false));
    assert(!deferredEffectLeaseAllows(&slot,false,3,true));
    assert(!deferredClaimMatches(&claim,&other,10,21,5));
    assert(!deferredClaimMatches(&claim,&slot,10,20,4));
    assert(mgt_mailbox_submit(&slot,10,20,2,"another",7)==MGT_MAILBOX_BUSY);
    assert(mgt_mailbox_close(&slot,10,20)==MGT_MAILBOX_OK);
    assert(deferredClaimMatches(&claim,&slot,10,20,5));
    assert(!deferredClaimMayContinue(&claim,&slot,10,20,5));
    assert(!deferredEffectLeaseAllows(&slot,false,3,false));
    assert(mgt_mailbox_complete(&slot,10,20,1,MGT_MAILBOX_ERROR,-21,"partial",7,10)==MGT_MAILBOX_OK);
    assert(mgt_mailbox_state(&slot)==MGT_MAILBOX_COMPLETE);
    assert(!deferredClaimMatches(&claim,&slot,10,20,5));
    assert(mgt_mailbox_submit(&other,10,21,1,"replace",7)==MGT_MAILBOX_OK);
    assert(mgt_mailbox_claim(&other,10,21,&request)==MGT_MAILBOX_OK);
    MahjongDeferredClaim timed={&other,10,21,1,0,6};
    assert(mgt_mailbox_complete(&other,10,21,1,MGT_MAILBOX_UNKNOWN,-21,"unfinished",10,10)==MGT_MAILBOX_OK);
    assert(mgt_mailbox_flags(&other)&MGT_MAILBOX_POISONED_FLAG);
    assert(!deferredClaimMayContinue(&timed,&other,10,21,6));
    puts("mahjong_vital_guard_semantics_ok");
}
