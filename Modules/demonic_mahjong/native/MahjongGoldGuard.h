#ifndef MGT_MAHJONG_GOLD_GUARD_H
#define MGT_MAHJONG_GOLD_GUARD_H
#include "MahjongGoldGuardOwner.h"
#include "MahjongMatchMutations.h"
#include "MailboxPinnedEntry.h"

static uintptr_t goldGuardImage;
static bool goldGuardInstalled;
__attribute__((used)) static uintptr_t mahjong_gold_modify_resume;
static const uintptr_t goldModifyEntry=0x3d31244;
static const uint8_t goldModifyOriginalBytes[16]={
    0xff,0x43,0x01,0xd1,0xf8,0x5f,0x01,0xa9,0xf6,0x57,0x02,0xa9,0xf4,0x4f,0x03,0xa9
};
__attribute__((used,naked,noinline)) static void goldModifyOriginal(Object *subject,Object *value,Object *record,const Method *method) {
    __asm__ volatile(".long 0xd10143ff\n.long 0xa9015ff8\n.long 0xa90257f6\n.long 0xa9034ff4\n"
        "adrp x16,_mahjong_gold_modify_resume@PAGE\nldr x16,[x16,_mahjong_gold_modify_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,noinline)) static void goldModifyHook(Object *subject,Object *value,Object *record,const Method *method) {
    // Retain the stock purchase/record/Saver/value-change path. GDC's own
    // ModifyCoins(0) instead returns before its transaction callbacks.
    if(pthread_main_np()&&goldGuardInstalled&&goldGuardRun.token[0]&&subject&&value&&
        managed.object_get_class(subject)==economyAPI.field[ECONOMY_COINS].wrapper&&
        managed.object_get_class(value)==economyAPI.single) {
        float *delta=managed.object_unbox(value);
        if(delta&&isfinite(*delta)&&*delta<0&&goldGuardSubject(subject)) {
            float zero=0;
            Object *replacement=managed.value_box(economyAPI.single,&zero);
            if(replacement)value=replacement;
        }
    }
    goldModifyOriginal(subject,value,record,method);
}
static void bindGoldGuardImage(uintptr_t image){goldGuardImage=image;}
static bool goldGuardAvailable(void) {
    if(!goldGuardImage||!economyAPI.field[ECONOMY_COINS].wrapper||!economyAPI.single)return false;
    uint8_t observed[16],expected[16];
    if(goldGuardInstalled)mgtArm64AbsoluteJump(expected,(uintptr_t)goldModifyHook);
    else memcpy(expected,goldModifyOriginalBytes,16);
    return readSelf(goldGuardImage+goldModifyEntry,observed,16)&&!memcmp(expected,observed,16);
}
static bool installGoldGuard(void) {
    if(!goldGuardAvailable())return false;
    if(goldGuardInstalled)return true;
    uint64_t now=mgt_mailbox_monotonic_ns();
    if(!now||mgtInstallPinnedArm64Entry(goldGuardImage+goldModifyEntry,goldModifyOriginalBytes,
        (uintptr_t)goldModifyHook,&mahjong_gold_modify_resume,now+UINT64_C(1000000000)))return false;
    goldGuardInstalled=true;
    return goldGuardAvailable();
}
typedef struct {char owner[33];int32_t requested;} GoldGuardRequest;
static bool parseGoldGuard(const MGTMailboxRequest *request,GoldGuardRequest *out) {
    const char prefix[]="gold_guard:";size_t offset=sizeof(prefix)-1;
    if(request->length!=offset+34||memcmp(request->source,prefix,offset))return false;
    const unsigned char *owner=request->source+offset;
    for(size_t i=0;i<32;++i)if(!((owner[i]>='0'&&owner[i]<='9')||(owner[i]>='a'&&owner[i]<='f')))return false;
    if(owner[32]!=':'||(owner[33]!='0'&&owner[33]!='1'))return false;
    memcpy(out->owner,owner,32);out->owner[32]=0;out->requested=owner[33]-'0';return true;
}
static MatchOutcome executeGoldGuard(GoldGuardRequest request,int32_t *actual,bool *hasActual) {
    *hasActual=false;
    if(!request.requested){clearGoldGuard();*actual=0;*hasActual=true;return MATCH_CONFIRMED;}
    MatchOwner owner,run,after,afterRun;
    if(strcmp(goldGuardAuthority.token,request.owner)||!readGoldGuardOwner(&owner,&run)||
        !sameMatchBinding(&goldGuardAuthority,owner)||!installGoldGuard()||
        !readGoldGuardOwner(&after,&afterRun)||!sameMatchBinding(&goldGuardAuthority,after)||
        !bindMatchOwner(&goldGuardRun,afterRun)||!goldGuardSameRun())return MATCH_NOT_STARTED;
    *actual=1;*hasActual=true;return MATCH_CONFIRMED;
}
static void formatGoldGuard(char text[256]) {
    bool same=goldGuardSameRun(),enabled=goldGuardRun.token[0]!=0;
    MatchOwner owner,run;
    bool available=goldGuardAvailable()&&readGoldGuardOwner(&owner,&run)&&
        bindMatchOwner(&goldGuardAuthority,owner);
    if(!available)clearGoldGuardBinding();
    const char *active=available&&(!enabled||same)?(enabled&&goldGuardInstalled?"true":"false"):"null";
    char token[36]="null";
    if(available)snprintf(token,sizeof(token),"\"%s\"",goldGuardAuthority.token);
    snprintf(text,256,"\"goldGuardOwner\":%s,\"goldGuardAvailable\":%s,\"goldGuardEnabled\":%s,\"goldGuard\":%s",
        token,available?"true":"false",enabled?"true":"false",active);
}
#endif
