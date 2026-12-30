#ifndef MGT_MAHJONG_META_GUARD_H
#define MGT_MAHJONG_META_GUARD_H
#include "MahjongProgression.h"
#include "MahjongMatch.h"
#include "MahjongMetaGuardPolicy.h"
#include "MailboxPinnedEntry.h"

static uintptr_t metaGuardImage;
static bool metaGuardInstalled;
static MatchBinding metaGuardProfile;
__attribute__((used)) static uintptr_t mahjong_meta_resume;
static const uintptr_t metaGuardEntry=0x37574ec;
static const uint8_t metaGuardOriginal[16]={
    0xff,0x03,0x02,0xd1,0xfc,0x6f,0x02,0xa9,0xfa,0x67,0x03,0xa9,0xf8,0x5f,0x04,0xa9
};
static void clearMetaGuard(void){clearMatchBinding(&metaGuardProfile);}
static bool readMetaOwner(MatchOwner *owner,Object **handle) {
    MahjongObservation o={0};
    MahjongLiveProfile p={0};
    if(!observeMahjong(&o,&p)||!o.hasCurrencies||!(*handle=profileHandle(o))||!profileCurrent(p,*handle))return false;
    *owner=(MatchOwner){.refs={p.manager,p.saver,p.gameSaver,p.account,p.currency,*handle},.count=6,.seed=(uint32_t)p.slot};
    return true;
}
static bool metaSameProfile(MatchOwner owner) {
    if(!metaGuardProfile.token[0])return false;
    if(sameMatchBinding(&metaGuardProfile,owner))return true;
    clearMetaGuard();return false;
}
__attribute__((used,naked,noinline)) static void metaOriginal(Object *handle,int32_t token,int32_t delta,
    uint8_t accumulate,uint8_t save,const Method *method) {
    __asm__ volatile(".long 0xd10203ff\n.long 0xa9026ffc\n.long 0xa90367fa\n.long 0xa9045ff8\n"
        "adrp x16,_mahjong_meta_resume@PAGE\nldr x16,[x16,_mahjong_meta_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,noinline)) static void metaUpdate(Object *handle,int32_t token,int32_t delta,
    uint8_t accumulate,uint8_t save,const Method *method) {
    uintptr_t caller=(uintptr_t)__builtin_return_address(0);
    if(metaGuardInstalled&&metaGuardProfile.token[0]&&pthread_main_np()&&caller>=metaGuardImage&&
        metaPurchaseDebit(caller-metaGuardImage,token,delta)){
        MatchOwner owner;Object *current;
        if(readMetaOwner(&owner,&current)&&current==handle&&metaSameProfile(owner)&&mahjongEffectLeaseCurrent())delta=0;
    }
    // Preserve the stock zero-delta update, native balance callbacks, caller's
    // accumulation/save flags and actual purchase effect. No generated grant.
    metaOriginal(handle,token,delta,accumulate,save,method);
}
static void bindMetaGuardImage(uintptr_t image){metaGuardImage=image;}
static bool metaGuardAvailable(void){
    if(!metaGuardImage||!progression.handle||!progression.updateToken)return false;
    uint8_t observed[16],expected[16];
    if(metaGuardInstalled)mgtArm64AbsoluteJump(expected,(uintptr_t)metaUpdate);
    else memcpy(expected,metaGuardOriginal,16);
    return readSelf(metaGuardImage+metaGuardEntry,observed,16)&&!memcmp(observed,expected,16);
}
static bool installMetaGuard(void){
    if(!metaGuardAvailable())return false;
    if(metaGuardInstalled)return true;
    uint64_t now=mgt_mailbox_monotonic_ns();
    if(!now||mgtInstallPinnedArm64Entry(metaGuardImage+metaGuardEntry,metaGuardOriginal,
        (uintptr_t)metaUpdate,&mahjong_meta_resume,now+UINT64_C(1000000000)))return false;
    metaGuardInstalled=true;return metaGuardAvailable();
}
typedef struct {char owner[33];int32_t requested;} MetaGuardRequest;
static bool parseMetaGuard(const MGTMailboxRequest *request,MetaGuardRequest *out){
    const char prefix[]="free_meta:";size_t n=sizeof(prefix)-1;
    if(request->length!=n+34||memcmp(request->source,prefix,n)||request->source[n+32]!=':')return false;
    for(size_t i=0;i<32;++i){unsigned char c=request->source[n+i];if(!((c>='0'&&c<='9')||(c>='a'&&c<='f')))return false;}
    unsigned char value=request->source[n+33];if(value!='0'&&value!='1')return false;
    memcpy(out->owner,request->source+n,32);out->owner[32]=0;out->requested=value-'0';return true;
}
static CurrencyOutcome executeMetaGuard(MetaGuardRequest req,int32_t *actual,bool *hasActual){
    *hasActual=false;
    if(!req.requested){clearMetaGuard();*actual=0;*hasActual=true;return CURRENCY_CONFIRMED;}
    MatchOwner owner,after;Object *handle,*again;
    if(strcmp(profileBinding.token,req.owner)||!readMetaOwner(&owner,&handle)||!installMetaGuard()||
        !readMetaOwner(&after,&again)||again!=handle||after.seed!=owner.seed||
        memcmp(owner.refs,after.refs,owner.count*sizeof(owner.refs[0]))||
        !bindMatchOwner(&metaGuardProfile,after))return CURRENCY_NOT_STARTED;
    *actual=1;*hasActual=true;return CURRENCY_CONFIRMED;
}
static void formatMetaGuard(char text[256]){
    MatchOwner owner;Object *handle;
    bool available=metaGuardAvailable()&&readMetaOwner(&owner,&handle);
    bool same=available&&metaSameProfile(owner),enabled=metaGuardProfile.token[0]!=0;
    char token[36]="null";
    if(available)snprintf(token,sizeof(token),"\"%s\"",profileBinding.token);
    const char *active=available&&(!enabled||same)?(enabled&&metaGuardInstalled?"true":"false"):"null";
    snprintf(text,256,"\"freeMetaOwner\":%s,\"freeMetaAvailable\":%s,\"freeMetaEnabled\":%s,\"freeMeta\":%s",
        token,available?"true":"false",enabled?"true":"false",active);
}
#endif
