#ifndef MGT_MAHJONG_OFFERING_GUARD_H
#define MGT_MAHJONG_OFFERING_GUARD_H
#include "MahjongOfferingGuardOwner.h"
#include "MailboxPinnedEntry.h"

static uintptr_t offeringGuardImage;
static bool offeringGuardInstalled;
__attribute__((used)) static uintptr_t mahjong_offering_consume_resume,mahjong_offering_consume_skip,
    mahjong_offering_consume_null,mahjong_offering_consume_metadata;
static const uintptr_t offeringConsumeEntry=0x39a58e4;
static const uint8_t offeringConsumeOriginal[16]={
    0x60,0x12,0x40,0xf9,0xe0,0x30,0x00,0xb4,0xc8,0x64,0x01,0x90,0x08,0x81,0x13,0x91
};
__attribute__((used,noinline)) static bool mahjongShouldKeepOffering(Object *container,Object *display){
    MatchOwner owner;
    return pthread_main_np()&&offeringGuardInstalled&&offeringGuardSameSave()&&
        readOfferingGuardOwner(&owner,false)&&owner.refs[2]==container&&offeringGuardContains(owner,display)&&
        offeringGuardSameSave()&&mahjongEffectLeaseCurrent();
}
// Exact mid-function block entered only by the ordinary (not skill) branch
// after the native effect and use-detail UI have completed. x19/x20 are the
// stock container/display. Immediately preceding and following BL calls make
// volatile registers dead; x19..x28 and d8..d15 stay under the signed C ABI.
// Reconstruct the overwritten LDR/CBZ/ADRP/ADD when the feature is neutral.
__attribute__((used,naked,noinline)) static void mahjongOfferingConsumption(void){
    __asm__ volatile(
        "str x30,[sp,#-16]!\n"
        "mov x0,x19\nmov x1,x20\nbl _mahjongShouldKeepOffering\n"
        "ldr x30,[sp],#16\ncbnz w0,1f\n"
        "ldr x0,[x19,#0x20]\ncbz x0,2f\n"
        "adrp x16,_mahjong_offering_consume_metadata@PAGE\n"
        "ldr x8,[x16,_mahjong_offering_consume_metadata@PAGEOFF]\n"
        "adrp x16,_mahjong_offering_consume_resume@PAGE\n"
        "ldr x16,[x16,_mahjong_offering_consume_resume@PAGEOFF]\nbr x16\n"
        "1:\nadrp x16,_mahjong_offering_consume_skip@PAGE\n"
        "ldr x16,[x16,_mahjong_offering_consume_skip@PAGEOFF]\nbr x16\n"
        "2:\nadrp x16,_mahjong_offering_consume_null@PAGE\n"
        "ldr x16,[x16,_mahjong_offering_consume_null@PAGEOFF]\nbr x16\n"
    );
}
static void bindOfferingGuardImage(uintptr_t image){offeringGuardImage=image;}
static bool offeringGuardAvailable(void){
    if(!offeringGuardImage||!inventoryAPI.ready||!inventoryAPI.offeringItem.type||
        !inventoryAPI.offeringDisplays.items||!inventoryAPI.offeringDisplays.version)return false;
    uint8_t observed[16],expected[16];
    if(offeringGuardInstalled)mgtArm64AbsoluteJump(expected,(uintptr_t)mahjongOfferingConsumption);
    else memcpy(expected,offeringConsumeOriginal,16);
    return readSelf(offeringGuardImage+offeringConsumeEntry,observed,16)&&!memcmp(observed,expected,16);
}
static bool installOfferingGuard(void){
    if(!offeringGuardAvailable())return false;
    if(offeringGuardInstalled)return true;
    mahjong_offering_consume_skip=offeringGuardImage+0x39a5938;
    mahjong_offering_consume_null=offeringGuardImage+0x39a5f04;
    mahjong_offering_consume_metadata=offeringGuardImage+0x663d4e0;
    uint64_t now=mgt_mailbox_monotonic_ns();
    if(!now||mgtInstallPinnedArm64Entry(offeringGuardImage+offeringConsumeEntry,offeringConsumeOriginal,
        (uintptr_t)mahjongOfferingConsumption,&mahjong_offering_consume_resume,now+UINT64_C(1000000000)))return false;
    offeringGuardInstalled=true;
    return offeringGuardAvailable();
}
typedef struct {char owner[33];int32_t requested;} OfferingGuardRequest;
static bool parseOfferingGuard(const MGTMailboxRequest *request,OfferingGuardRequest *out){
    const char prefix[]="keep_offerings:";size_t offset=sizeof(prefix)-1;
    if(request->length!=offset+34||memcmp(request->source,prefix,offset))return false;
    const unsigned char *owner=request->source+offset;
    for(size_t i=0;i<32;++i)if(!((owner[i]>='0'&&owner[i]<='9')||(owner[i]>='a'&&owner[i]<='f')))return false;
    if(owner[32]!=':'||(owner[33]!='0'&&owner[33]!='1'))return false;
    memcpy(out->owner,owner,32);out->owner[32]=0;out->requested=owner[33]-'0';return true;
}
static MatchOutcome executeOfferingGuard(OfferingGuardRequest request,int32_t *actual,bool *hasActual){
    *hasActual=false;
    if(!request.requested){clearOfferingGuard();*actual=0;*hasActual=true;return MATCH_CONFIRMED;}
    MatchOwner owner,save,after;
    if(strcmp(offeringGuardAuthority.token,request.owner)||!readOfferingGuardOwner(&owner,true)||
        !sameRunBinding(&offeringGuardAuthority,owner)||!guardCurrentSave(&save)||!installOfferingGuard()||
        !readOfferingGuardOwner(&after,true)||!sameRunBinding(&offeringGuardAuthority,after)||
        !bindMatchOwner(&offeringGuardSave,save)||!offeringGuardSameSave())return MATCH_NOT_STARTED;
    *actual=1;*hasActual=true;return MATCH_CONFIRMED;
}
static void formatOfferingGuard(char text[256]){
    bool same=offeringGuardSameSave(),enabled=offeringGuardSave.token[0]!=0;
    MatchOwner owner;
    bool available=offeringGuardAvailable()&&readOfferingGuardOwner(&owner,true)&&
        bindRunOwner(&offeringGuardAuthority,owner);
    if(!available)clearOfferingGuardBinding();
    const char *active=available&&(!enabled||same)?(enabled&&offeringGuardInstalled?"true":"false"):"null";
    char token[36]="null";
    if(available)snprintf(token,sizeof(token),"\"%s\"",offeringGuardAuthority.token);
    snprintf(text,256,"\"keepOfferingOwner\":%s,\"keepOfferingAvailable\":%s,\"keepOfferingEnabled\":%s,\"keepOffering\":%s",
        token,available?"true":"false",enabled?"true":"false",active);
}
#endif
