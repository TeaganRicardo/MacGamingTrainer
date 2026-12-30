#define _POSIX_C_SOURCE 200809L
#include <assert.h>
#include <stdio.h>
#include "MahjongSpeed.h"
#include "MahjongDeferredClaim.h"
static float engine;
static float clamp;
static bool ignoreSet;
static int writes;
static float getEngine(void) { return engine; }
static void setEngine(float value) {
    ++writes;
    if (!ignoreSet) engine = clamp && value > clamp ? clamp : value;
}
static MGTMailboxRequest packet(const char *text) {
    return (MGTMailboxRequest){.source = (const unsigned char *)text, .length = strlen(text)};
}
int main(void) {
    MahjongSpeed speed = {.get=getEngine,.set=setEngine,.points=100};
    int32_t actual = 0; bool hasActual = false;
    engine=2;
    assert(actualSpeed(&speed,&actual) && actual == 100 && !writes);
    assert(changeSpeed(&speed,150,&actual,&hasActual) == SPEED_CONFIRMED && hasActual && actual==150 && engine==3);
    assert(gameSpeedGet(&speed)==2); // stock getter never returns multiplied value
    gameSpeedSet(&speed,4);          // stock auto-play
    assert(engine==6 && gameSpeedGet(&speed)==4 && actualSpeed(&speed,&actual) && actual==150);
    gameSpeedSet(&speed,0);          // stock menu/focus pause
    assert(engine==0 && gameSpeedGet(&speed)==0 && !actualSpeed(&speed,&actual));
    int before = writes;
    assert(changeSpeed(&speed,250,&actual,&hasActual)==SPEED_NOT_STARTED && !hasActual && writes==before);
    gameSpeedSet(&speed,4);          // restore stock, factor does not compound
    assert(engine==6 && gameSpeedGet(&speed)==4);
    assert(changeSpeed(&speed,300,&actual,&hasActual)==SPEED_CONFIRMED && engine==12 && actual==300);
    assert(neutralSpeed(&speed) && engine==4 && actualSpeed(&speed,&actual) && actual==100);
    assert(changeSpeed(&speed,200,&actual,&hasActual)==SPEED_CONFIRMED && engine==8);
    engine=3;                      // external engine write supersedes old owner
    assert(!actualSpeed(&speed,&actual) && gameSpeedGet(&speed)==3);
    before=writes;
    assert(neutralSpeed(&speed) && engine==3 && writes==before);
    assert(changeSpeed(&speed,200,&actual,&hasActual)==SPEED_CONFIRMED && engine==6);
    ignoreSet=true;                // reset cannot claim stale acceleration released
    assert(!neutralSpeed(&speed) && !actualSpeed(&speed,&actual));
    assert(!neutralSpeed(&speed) && !actualSpeed(&speed,&actual));
    assert(changeSpeed(&speed,200,&actual,&hasActual)==SPEED_NOT_STARTED);
    ignoreSet=false;
    assert(neutralSpeed(&speed) && engine==3 && actualSpeed(&speed,&actual) && actual==100);
    // Failed release must not become permanent when another stock/foreign
    // engine write subsequently supersedes the last exact held value.
    assert(changeSpeed(&speed,200,&actual,&hasActual)==SPEED_CONFIRMED && engine==6);
    ignoreSet=true;
    assert(!neutralSpeed(&speed) && speed.resetPending);
    ignoreSet=false;
    engine=5;
    before=writes;
    assert(neutralSpeed(&speed) && engine==5 && writes==before &&
        actualSpeed(&speed,&actual) && actual==100 && !speed.resetPending);
    engine=3;
    clamp=4;
    assert(changeSpeed(&speed,300,&actual,&hasActual)==SPEED_UNCONFIRMED && !hasActual && engine==4);
    assert(gameSpeedGet(&speed)==3 && neutralSpeed(&speed) && engine==3);
    assert(changeSpeed(&speed,125,&actual,&hasActual)==SPEED_CONFIRMED && engine==3.75f);
    gameSpeedSet(&speed,0);
    assert(neutralSpeed(&speed) && engine==0 && actualSpeed(&speed,&actual) && actual==100);
    // Actual active slot closes before asynchronous owner cleanup. A stock
    // setter must not reapply the old factor; even a failed stock write keeps
    // the new stock target for the independent neutral cleanup.
    static MGTMailboxSlot slot;
    assert(mgt_mailbox_init(&slot,10,20,123,124)==MGT_MAILBOX_OK);
    engine=2;clamp=0;
    assert(changeSpeed(&speed,150,&actual,&hasActual)==SPEED_CONFIRMED&&engine==3);
    assert(mgt_mailbox_close(&slot,10,20)==MGT_MAILBOX_OK);
    gameSpeedSetForLease(&speed,4,deferredEffectLeaseAllows(&slot,false,1,false));
    assert(engine==4&&actualSpeed(&speed,&actual)&&actual==100);
    assert(changeSpeed(&speed,150,&actual,&hasActual)==SPEED_CONFIRMED&&engine==6);
    ignoreSet=true;
    gameSpeedSetForLease(&speed,5,deferredEffectLeaseAllows(&slot,false,1,false));
    assert(engine==6&&speed.resetPending&&!actualSpeed(&speed,&actual));
    ignoreSet=false;
    assert(neutralSpeed(&speed)&&engine==5&&actualSpeed(&speed,&actual)&&actual==100);
    assert(parseSpeed(&(MGTMailboxRequest){.source=(const unsigned char*)"speed:25",.length=8},&actual) && actual==25);
    MGTMailboxRequest req=packet("speed:300");
    assert(parseSpeed(&req,&actual) && actual==300);
    const char *bad[]={"speed:0","speed:24","speed:301","speed:2.5","speed:-1","speed: 25","speed:1000","speed:100x"};
    for (size_t i=0;i<sizeof(bad)/sizeof(*bad);++i) {req=packet(bad[i]);assert(!parseSpeed(&req,&actual));}
    puts("mahjong_speed_stock_and_release_ok");
    return 0;
}
