#define _GNU_SOURCE 1
#define _DARWIN_C_SOURCE 1
#define _POSIX_C_SOURCE 200809L
#include <assert.h>
#include <stdio.h>
#include <dlfcn.h>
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
// The production slot-pair transaction, using the same compare-and-swap
// contract without Mach page changes. Fail the second swap deterministically.
#define MGT_MAILBOX_PATCH_H
typedef struct { int protection; } MGTPatchPages;
enum { VM_PROT_READ = 1, VM_PROT_WRITE = 2 };
static int mgtPatchPages(uintptr_t address, size_t size, MGTPatchPages *pages) {
    (void)address; (void)size; (void)pages; return 0;
}
static int prefixMatches(uintptr_t address, const char *prefix) {
    (void)address; (void)prefix; return 0;
}
static int mgtRdvReadImageUuid(uintptr_t address, uint8_t uuid[16]) {
    (void)address; (void)uuid; return 0;
}
static uintptr_t failSlot;
static int mgtPatchDataSlot(uintptr_t address, uintptr_t expected, uintptr_t value) {
    return address == failSlot || !atomic_compare_exchange_strong((_Atomic uintptr_t *)address, &expected, value);
}
#include "UnityTimeScaleHook.h"

static float wrappedGet(void) { return -1; }
static void wrappedSet(float value) { (void)value; }

static void slotPair(void) {
    _Atomic uintptr_t slots[] = {0, 0};
    MGTUnitySpeedHook hook = {
        .speed = {.get = getEngine, .set = setEngine, .points = 100},
        .hookedGet = wrappedGet, .hookedSet = wrappedSet,
        .getSlot = &slots[0], .setSlot = &slots[1],
        .minimum = MAHJONG_SPEED_MIN_POINTS, .maximum = MAHJONG_SPEED_MAX_POINTS
    };
    assert(mgtUnitySpeedSlotsCurrent(&hook));
    failSlot = (uintptr_t)&slots[1];
    assert(!mgtUnitySpeedInstall(&hook) && !hook.installed);
    assert(atomic_load(&slots[0]) == (uintptr_t)getEngine && atomic_load(&slots[1]) == 0);
    failSlot = 0;
    assert(mgtUnitySpeedInstall(&hook) && hook.installed && mgtUnitySpeedSlotsCurrent(&hook));
    assert(atomic_load(&slots[0]) == (uintptr_t)wrappedGet && atomic_load(&slots[1]) == (uintptr_t)wrappedSet);
    atomic_store(&slots[1], (uintptr_t)setEngine);
    assert(!mgtUnitySpeedInstall(&hook));
    assert(atomic_load(&slots[0]) == (uintptr_t)wrappedGet && atomic_load(&slots[1]) == (uintptr_t)setEngine);
}

static MGTMailboxRequest packet(const char *text) {
    return (MGTMailboxRequest){.source = (const unsigned char *)text, .length = strlen(text)};
}
int main(void) {
    MGTUnitySpeed speed = {.get=getEngine,.set=setEngine,.points=100};
    int32_t actual = 0; bool hasActual = false;
    engine=2;
    assert(mgtUnitySpeedActual(&speed,&actual) && actual == 100 && !writes);
    assert(mgtUnitySpeedChange(&speed,150, MAHJONG_SPEED_MIN_POINTS, MAHJONG_SPEED_MAX_POINTS,&actual,&hasActual) == MGT_UNITY_SPEED_CONFIRMED && hasActual && actual==150 && engine==3);
    assert(mgtUnitySpeedGet(&speed)==2); // stock getter never returns multiplied value
    mgtUnitySpeedSet(&speed,4);          // stock auto-play
    assert(engine==6 && mgtUnitySpeedGet(&speed)==4 && mgtUnitySpeedActual(&speed,&actual) && actual==150);
    mgtUnitySpeedSet(&speed,0);          // stock menu/focus pause
    assert(engine==0 && mgtUnitySpeedGet(&speed)==0 && !mgtUnitySpeedActual(&speed,&actual));
    int before = writes;
    assert(mgtUnitySpeedChange(&speed,250, MAHJONG_SPEED_MIN_POINTS, MAHJONG_SPEED_MAX_POINTS,&actual,&hasActual)==MGT_UNITY_SPEED_NOT_STARTED && !hasActual && writes==before);
    mgtUnitySpeedSet(&speed,4);          // restore stock, factor does not compound
    assert(engine==6 && mgtUnitySpeedGet(&speed)==4);
    assert(mgtUnitySpeedChange(&speed,300, MAHJONG_SPEED_MIN_POINTS, MAHJONG_SPEED_MAX_POINTS,&actual,&hasActual)==MGT_UNITY_SPEED_CONFIRMED && engine==12 && actual==300);
    assert(mgtUnitySpeedNeutral(&speed) && engine==4 && mgtUnitySpeedActual(&speed,&actual) && actual==100);
    assert(mgtUnitySpeedChange(&speed,200, MAHJONG_SPEED_MIN_POINTS, MAHJONG_SPEED_MAX_POINTS,&actual,&hasActual)==MGT_UNITY_SPEED_CONFIRMED && engine==8);
    engine=3;                      // external engine write supersedes old owner
    assert(!mgtUnitySpeedActual(&speed,&actual) && mgtUnitySpeedGet(&speed)==3);
    before=writes;
    assert(mgtUnitySpeedNeutral(&speed) && engine==3 && writes==before);
    assert(mgtUnitySpeedChange(&speed,200, MAHJONG_SPEED_MIN_POINTS, MAHJONG_SPEED_MAX_POINTS,&actual,&hasActual)==MGT_UNITY_SPEED_CONFIRMED && engine==6);
    ignoreSet=true;                // reset cannot claim stale acceleration released
    assert(!mgtUnitySpeedNeutral(&speed) && !mgtUnitySpeedActual(&speed,&actual));
    assert(!mgtUnitySpeedNeutral(&speed) && !mgtUnitySpeedActual(&speed,&actual));
    assert(mgtUnitySpeedChange(&speed,200, MAHJONG_SPEED_MIN_POINTS, MAHJONG_SPEED_MAX_POINTS,&actual,&hasActual)==MGT_UNITY_SPEED_NOT_STARTED);
    ignoreSet=false;
    assert(mgtUnitySpeedNeutral(&speed) && engine==3 && mgtUnitySpeedActual(&speed,&actual) && actual==100);
    // Failed release must not become permanent when another stock/foreign
    // engine write subsequently supersedes the last exact held value.
    assert(mgtUnitySpeedChange(&speed,200, MAHJONG_SPEED_MIN_POINTS, MAHJONG_SPEED_MAX_POINTS,&actual,&hasActual)==MGT_UNITY_SPEED_CONFIRMED && engine==6);
    ignoreSet=true;
    assert(!mgtUnitySpeedNeutral(&speed) && speed.resetPending);
    ignoreSet=false;
    engine=5;
    before=writes;
    assert(mgtUnitySpeedNeutral(&speed) && engine==5 && writes==before &&
        mgtUnitySpeedActual(&speed,&actual) && actual==100 && !speed.resetPending);
    engine=3;
    clamp=4;
    assert(mgtUnitySpeedChange(&speed,300, MAHJONG_SPEED_MIN_POINTS, MAHJONG_SPEED_MAX_POINTS,&actual,&hasActual)==MGT_UNITY_SPEED_UNCONFIRMED && !hasActual && engine==4);
    assert(mgtUnitySpeedGet(&speed)==3 && mgtUnitySpeedNeutral(&speed) && engine==3);
    assert(mgtUnitySpeedChange(&speed,125, MAHJONG_SPEED_MIN_POINTS, MAHJONG_SPEED_MAX_POINTS,&actual,&hasActual)==MGT_UNITY_SPEED_CONFIRMED && engine==3.75f);
    mgtUnitySpeedSet(&speed,0);
    assert(mgtUnitySpeedNeutral(&speed) && engine==0 && mgtUnitySpeedActual(&speed,&actual) && actual==100);
    // Actual active slot closes before asynchronous owner cleanup. A stock
    // setter must not reapply the old factor; even a failed stock write keeps
    // the new stock target for the independent neutral cleanup.
    static MGTMailboxSlot slot;
    assert(mgt_mailbox_init(&slot,10,20,123,124)==MGT_MAILBOX_OK);
    engine=2;clamp=0;
    assert(mgtUnitySpeedChange(&speed,150, MAHJONG_SPEED_MIN_POINTS, MAHJONG_SPEED_MAX_POINTS,&actual,&hasActual)==MGT_UNITY_SPEED_CONFIRMED&&engine==3);
    assert(mgt_mailbox_close(&slot,10,20)==MGT_MAILBOX_OK);
    mgtUnitySpeedSetForLease(&speed,4,deferredEffectLeaseAllows(&slot,false,1,false));
    assert(engine==4&&mgtUnitySpeedActual(&speed,&actual)&&actual==100);
    assert(mgtUnitySpeedChange(&speed,150, MAHJONG_SPEED_MIN_POINTS, MAHJONG_SPEED_MAX_POINTS,&actual,&hasActual)==MGT_UNITY_SPEED_CONFIRMED&&engine==6);
    ignoreSet=true;
    mgtUnitySpeedSetForLease(&speed,5,deferredEffectLeaseAllows(&slot,false,1,false));
    assert(engine==6&&speed.resetPending&&!mgtUnitySpeedActual(&speed,&actual));
    ignoreSet=false;
    assert(mgtUnitySpeedNeutral(&speed)&&engine==5&&mgtUnitySpeedActual(&speed,&actual)&&actual==100);
    assert(parseSpeed(&(MGTMailboxRequest){.source=(const unsigned char*)"speed:25",.length=8},&actual) && actual==25);
    MGTMailboxRequest req=packet("speed:300");
    assert(parseSpeed(&req,&actual) && actual==300);
    const char *bad[]={"speed:0","speed:24","speed:301","speed:2.5","speed:-1","speed: 25","speed:1000","speed:100x"};
    for (size_t i=0;i<sizeof(bad)/sizeof(*bad);++i) {req=packet(bad[i]);assert(!parseSpeed(&req,&actual));}
    slotPair();
    puts("mahjong_speed_stock_and_release_ok");
    return 0;
}
