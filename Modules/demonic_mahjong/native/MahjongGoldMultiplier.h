#ifndef MGT_MAHJONG_GOLD_MULTIPLIER_H
#define MGT_MAHJONG_GOLD_MULTIPLIER_H
#include "MahjongGoldMultiplierOwner.h"
#include "MahjongMatchMutations.h"
#include "MailboxPinnedEntry.h"

static uintptr_t goldMultiplierImage;
static bool goldMultiplierInstalled;
__attribute__((used)) static uintptr_t mahjong_gold_multiplier_resume;
static const uintptr_t goldMultiplierEntry=0x116239c;
static const uint8_t goldMultiplierOriginalBytes[16]={
    0xff,0x03,0x01,0xd1,0xf6,0x57,0x01,0xa9,0xf4,0x4f,0x02,0xa9,0xfd,0x7b,0x03,0xa9
};
__attribute__((used,naked,noinline)) static float goldMultiplierOriginal(Object *global,int32_t kind,const Method *method) {
    __asm__ volatile(".long 0xd10103ff\n.long 0xa90157f6\n.long 0xa9024ff4\n.long 0xa9037bfd\n"
        "adrp x16,_mahjong_gold_multiplier_resume@PAGE\nldr x16,[x16,_mahjong_gold_multiplier_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,noinline)) static float goldMultiplierHook(Object *global,int32_t kind,const Method *method) {
    uintptr_t caller=(uintptr_t)__builtin_return_address(0);
    float stock=goldMultiplierOriginal(global,kind,method);
    if(!goldMultiplierInstalled||!goldMultiplierRun.token[0]||!pthread_main_np()||caller<goldMultiplierImage||!mahjongEffectLeaseCurrent())return stock;
    return goldMultiplierValue(caller-goldMultiplierImage,global,kind,stock);
}
static void bindGoldMultiplierImage(uintptr_t image){goldMultiplierImage=image;}
static bool goldMultiplierAvailable(void) {
    if(!nativeRunEpochIsReady()||!goldMultiplierImage||!economyAPI.field[ECONOMY_COINS].wrapper||!economyAPI.single)return false;
    uint8_t observed[16],expected[16];
    if(goldMultiplierInstalled)mgtArm64AbsoluteJump(expected,(uintptr_t)goldMultiplierHook);
    else memcpy(expected,goldMultiplierOriginalBytes,16);
    return readSelf(goldMultiplierImage+goldMultiplierEntry,observed,16)&&!memcmp(expected,observed,16);
}
static bool installGoldMultiplier(void) {
    if(!goldMultiplierAvailable())return false;
    if(goldMultiplierInstalled)return true;
    uint64_t now=mgt_mailbox_monotonic_ns();
    if(!now||mgtInstallPinnedArm64Entry(goldMultiplierImage+goldMultiplierEntry,goldMultiplierOriginalBytes,
        (uintptr_t)goldMultiplierHook,&mahjong_gold_multiplier_resume,now+UINT64_C(1000000000)))return false;
    goldMultiplierInstalled=true;
    return goldMultiplierAvailable();
}
typedef struct {char owner[33];int32_t requested;} GoldMultiplierRequest;
static bool parseGoldMultiplier(const MGTMailboxRequest *request,GoldMultiplierRequest *out) {
    const char prefix[]="gold_multiplier:";size_t offset=sizeof(prefix)-1;
    if(request->length<offset+35||request->length>offset+36||memcmp(request->source,prefix,offset))return false;
    const unsigned char *owner=request->source+offset;
    for(size_t i=0;i<32;++i)if(!((owner[i]>='0'&&owner[i]<='9')||(owner[i]>='a'&&owner[i]<='f')))return false;
    if(owner[32]!=':'||owner[33]=='0')return false;
    int32_t points=0;
    for(size_t i=offset+33;i<request->length;++i) {
        unsigned char c=request->source[i];if(c<'0'||c>'9')return false;
        points=points*10+c-'0';
    }
    if(points<50||points>500)return false;
    memcpy(out->owner,owner,32);out->owner[32]=0;out->requested=points;return true;
}
static MatchOutcome executeGoldMultiplier(GoldMultiplierRequest request,int32_t *actual,bool *hasActual) {
    *hasActual=false;
    if(request.requested<50||request.requested>500)return MATCH_NOT_STARTED;
    if(request.requested==100){clearGoldMultiplier();*actual=100;*hasActual=true;return MATCH_CONFIRMED;}
    MatchOwner owner,run,after,afterRun;
    if(strcmp(goldMultiplierAuthority.token,request.owner)||!readGoldGuardOwner(&owner,&run)||
        !sameRunBinding(&goldMultiplierAuthority,owner)||!installGoldMultiplier()||
        !readGoldGuardOwner(&after,&afterRun)||!sameRunBinding(&goldMultiplierAuthority,after)||
        !bindRunOwner(&goldMultiplierRun,afterRun))return MATCH_NOT_STARTED;
    goldMultiplierPoints=request.requested;
    if(!goldMultiplierSameRun())return MATCH_NOT_STARTED;
    *actual=goldMultiplierPoints;*hasActual=true;return MATCH_CONFIRMED;
}
static void formatGoldMultiplier(char text[256]) {
    bool same=goldMultiplierSameRun(),enabled=goldMultiplierRun.token[0]!=0;
    MatchOwner owner,run;
    bool available=goldMultiplierAvailable()&&readGoldGuardOwner(&owner,&run)&&
        bindRunOwner(&goldMultiplierAuthority,owner);
    if(!available)clearGoldMultiplierBinding();
    const char *active=available&&(!enabled||same)?(enabled&&goldMultiplierInstalled?"true":"false"):"null";
    char token[36]="null";
    if(available)snprintf(token,sizeof(token),"\"%s\"",goldMultiplierAuthority.token);
    snprintf(text,256,"\"goldMultiplierOwner\":%s,\"goldMultiplierAvailable\":%s,\"goldMultiplierPoints\":%d,\"goldMultiplierActive\":%s",
        token,available?"true":"false",goldMultiplierPoints,active);
}
#endif
