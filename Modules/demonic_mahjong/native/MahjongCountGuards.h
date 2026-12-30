#ifndef MGT_MAHJONG_COUNT_GUARDS_H
#define MGT_MAHJONG_COUNT_GUARDS_H
#include "MahjongMatchMutations.h"
#include "MahjongCountGuardPolicy.h"
#include "MailboxPinnedEntry.h"

typedef enum { COUNT_DRAW,COUNT_HU,COUNT_GUARD_COUNT } CountGuardKind;
static uintptr_t countGuardImage;
static const Method *huGuardMethod;
static Class *huGuardTween;
static bool countGuardInstalled[COUNT_GUARD_COUNT];
static MatchBinding countGuardOwner[COUNT_GUARD_COUNT];
static bool drawGuardExplicitEdit,huAppendInFlight;
__attribute__((used)) static uintptr_t mahjong_draw_guard_resume,mahjong_hu_guard_resume;
static const uintptr_t countGuardEntries[]={0x3a062bc,0x3abe7e0};
static const uint8_t countGuardOriginal[][16]={
    {0xf6,0x57,0xbd,0xa9,0xf4,0x4f,0x01,0xa9,0xfd,0x7b,0x02,0xa9,0xfd,0x83,0x00,0x91},
    {0xff,0x43,0x03,0xd1,0xe9,0x23,0x06,0x6d,0xfc,0x6f,0x07,0xa9,0xfa,0x67,0x08,0xa9}
};
static void clearCountGuard(CountGuardKind kind){clearMatchBinding(&countGuardOwner[kind]);}
static void clearCountGuards(void){clearCountGuard(COUNT_DRAW);clearCountGuard(COUNT_HU);}
static MatchOwner readCountGuard(CountGuardKind kind,MahjongMatchObservation *match){
    MatchOwners owners={0};
    if(!observeMatchOwner(match,&owners))return (MatchOwner){0};
    return kind==COUNT_DRAW?owners.draw:owners.win;
}
static bool countGuardSame(CountGuardKind kind,MatchOwner owner){
    MatchBinding *binding=&countGuardOwner[kind];
    if(!binding->token[0]||!owner.count)return false;
    if(sameRunBinding(binding,owner))return true;
    clearCountGuard(kind);return false;
}
__attribute__((used,naked,noinline)) static void drawGuardOriginal(Object *counter,int32_t delta,uint8_t effect,const Method *method){
    __asm__ volatile(".long 0xa9bd57f6\n.long 0xa9014ff4\n.long 0xa9027bfd\n.long 0x910083fd\n"
        "adrp x16,_mahjong_draw_guard_resume@PAGE\nldr x16,[x16,_mahjong_draw_guard_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,noinline)) static void drawGuardUpdate(Object *counter,int32_t delta,uint8_t effect,const Method *method){
    if(countGuardInstalled[COUNT_DRAW]&&delta<0&&!drawGuardExplicitEdit&&
        countGuardOwner[COUNT_DRAW].token[0]&&pthread_main_np()){
        MahjongMatchObservation match;
        MatchOwner owner=readCountGuard(COUNT_DRAW,&match);
        if(owner.count&&owner.refs[4]==counter&&match.drawsLeft.present&&countGuardSame(COUNT_DRAW,owner)&&mahjongEffectLeaseCurrent())
            delta=drawGuardDelta(true,false,match.drawsLeft.value,delta);
    }
    drawGuardOriginal(counter,delta,effect,method);
}
__attribute__((used,naked,noinline)) static Object *huGuardOriginal(Object *slots,Object *display,uint8_t mPai,const Method *method){
    __asm__ volatile(".long 0xd10343ff\n.long 0x6d0623e9\n.long 0xa9076ffc\n.long 0xa90867fa\n"
        "adrp x16,_mahjong_hu_guard_resume@PAGE\nldr x16,[x16,_mahjong_hu_guard_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,noinline)) static Object *huGuardConsume(Object *slots,Object *display,uint8_t mPai,const Method *method){
    MahjongMatchObservation before={0};MatchOwner owner={0};
    bool preserve=false;
    uintptr_t caller=(uintptr_t)__builtin_return_address(0);
    if(caller==countGuardImage+0x39d9710&&countGuardInstalled[COUNT_HU]&&countGuardOwner[COUNT_HU].token[0]&&!huAppendInFlight&&pthread_main_np()&&mahjongEffectLeaseCurrent()){
        owner=readCountGuard(COUNT_HU,&before);
        preserve=owner.count&&owner.refs[3]==slots&&before.winSlots.present&&before.huSlotCursor.present&&
            before.winSlots.value>before.huSlotCursor.value&&countGuardSame(COUNT_HU,owner);
    }
    // The stock function selects/occupies one real slot, advances the cursor
    // and creates the player's normal winning tween. Never roll that back.
    Object *tween=huGuardOriginal(slots,display,mPai,method);
    if(preserve){
        MahjongMatchObservation after={0};MatchOwner current=readCountGuard(COUNT_HU,&after);
        if(!countGuardSame(COUNT_HU,current)||current.refs[3]!=slots||!after.winSlots.present||!after.huSlotCursor.present){
            clearCountGuard(COUNT_HU);
            return tween;
        }
        HuConsumption consumed=observedHuConsumption(isObject(tween,huGuardTween),before.winSlots.value,
            before.huSlotCursor.value,after.winSlots.value,after.huSlotCursor.value);
        if(consumed==HU_NO_CONSUMPTION)return tween;
        if(consumed!=HU_CONSUMED_ONE){
            // The original may have consumed a real slot despite lacking
            // a normal returned tween. Do not claim retention or add blindly.
            clearCountGuard(COUNT_HU);
            return tween;
        }
        if(!mahjongEffectLeaseCurrent())return tween;
        int32_t one=1;Object *ignored;
        huAppendInFlight=true;
        bool invoked=callChecked(matchAPI.changeWinSlots,slots,(void *[]){&one},&ignored);
        huAppendInFlight=false;
        MahjongMatchObservation final={0};MatchOwner last=readCountGuard(COUNT_HU,&final);
        if(!invoked||!countGuardSame(COUNT_HU,last)||!final.winSlots.present||!final.huSlotCursor.present||
            !huSlotAppended(before.winSlots.value,after.huSlotCursor.value,final.winSlots.value,final.huSlotCursor.value))
            clearCountGuard(COUNT_HU);
    }
    return tween;
}
static void bindCountGuardImage(uintptr_t image){countGuardImage=image;}
static void bindCountGuards(const Image *game,const Image *core){
    (void)core;
    Class *display=managed.class_from_name(game,"MaJiang.DataConstruct.MaJiang","PaiMianDisplay");
    size_t count=0;
    const Assembly **all=managed.domain_get_assemblies(managed.domain_get(),&count);
    for(size_t i=0;all&&i<count;++i){
        const Image *image=managed.assembly_get_image(all[i]);
        if(image&&!strcmp(managed.image_get_name(image),"DOTween.dll"))
            huGuardTween=managed.class_from_name(image,"DG.Tweening","Tween");
    }
    huGuardMethod=signature(matchAPI.hu,"DoHuTweenToFrontPlayer",false,huGuardTween,2,(Class *[]){display,api.boolean});
}
static bool countGuardAvailable(CountGuardKind kind){
    if(!countGuardImage||(kind==COUNT_DRAW?!matchAPI.addDraws:(!huGuardMethod||!matchAPI.changeWinSlots)))return false;
    uint8_t observed[16],expected[16];
    if(countGuardInstalled[kind])mgtArm64AbsoluteJump(expected,kind==COUNT_DRAW?(uintptr_t)drawGuardUpdate:(uintptr_t)huGuardConsume);
    else memcpy(expected,countGuardOriginal[kind],16);
    return readSelf(countGuardImage+countGuardEntries[kind],observed,16)&&!memcmp(observed,expected,16);
}
static bool installCountGuard(CountGuardKind kind){
    if(!countGuardAvailable(kind))return false;
    if(countGuardInstalled[kind])return true;
    uint64_t now=mgt_mailbox_monotonic_ns();
    if(!now||mgtInstallPinnedArm64Entry(countGuardImage+countGuardEntries[kind],countGuardOriginal[kind],
        kind==COUNT_DRAW?(uintptr_t)drawGuardUpdate:(uintptr_t)huGuardConsume,
        kind==COUNT_DRAW?&mahjong_draw_guard_resume:&mahjong_hu_guard_resume,now+UINT64_C(1000000000)))return false;
    countGuardInstalled[kind]=true;return countGuardAvailable(kind);
}
typedef struct {char owner[33];CountGuardKind kind;const char *id;int32_t requested;} CountGuardRequest;
static bool parseCountGuard(const MGTMailboxRequest *request,CountGuardRequest *out){
    const char prefix[]="match_count_guard:";size_t n=sizeof(prefix)-1;
    if(request->length<n+39||request->length>n+40||memcmp(request->source,prefix,n))return false;
    const unsigned char *p=request->source+n;
    for(size_t i=0;i<32;++i)if(!((p[i]>='0'&&p[i]<='9')||(p[i]>='a'&&p[i]<='f')))return false;
    if(p[32]!=':')return false;
    size_t tail=request->length-n-33;
    if(tail==7&&!memcmp(p+33,"draws:",6)){out->kind=COUNT_DRAW;out->id="draws";}
    else if(tail==6&&!memcmp(p+33,"wins:",5)){out->kind=COUNT_HU;out->id="wins";}
    else return false;
    unsigned char value=p[32+tail];if(value!='0'&&value!='1')return false;
    memcpy(out->owner,p,32);out->owner[32]=0;out->requested=value-'0';return true;
}
static MatchOutcome executeCountGuard(CountGuardRequest req,int32_t *actual,bool *hasActual){
    *hasActual=false;
    if(!req.requested){clearCountGuard(req.kind);*actual=0;*hasActual=true;return MATCH_CONFIRMED;}
    MatchBinding *binding=req.kind==COUNT_DRAW?&drawBinding:&winBinding;
    MahjongMatchObservation match;MatchOwner owner=readCountGuard(req.kind,&match);
    if(strcmp(binding->token,req.owner)||!sameRunBinding(binding,owner)||!installCountGuard(req.kind))
        return MATCH_NOT_STARTED;
    owner=readCountGuard(req.kind,&match);
    if(!sameRunBinding(binding,owner)||!bindRunOwner(&countGuardOwner[req.kind],owner))return MATCH_NOT_STARTED;
    *actual=1;*hasActual=true;return MATCH_CONFIRMED;
}
static void formatCountGuards(char text[512]){
    size_t used=0; text[0]=0;
    for(size_t i=0;i<COUNT_GUARD_COUNT;++i){
        CountGuardKind kind=(CountGuardKind)i;
        MatchBinding *binding=kind==COUNT_DRAW?&drawBinding:&winBinding;
        MahjongMatchObservation match;MatchOwner owner=readCountGuard(kind,&match);
        bool available=countGuardAvailable(kind)&&sameRunBinding(binding,owner);
        bool same=countGuardSame(kind,owner);
        if(!owner.count&&match.owner==OWNER_ABSENT)clearCountGuard(kind);
        if(match.roundEndedKnown&&match.roundEnded)clearCountGuard(kind);
        bool enabled=countGuardOwner[kind].token[0]!=0;
        char token[36]="null";
        if(available)snprintf(token,sizeof(token),"\"%s\"",binding->token);
        const char *active=available&&(!enabled||same)?(enabled&&countGuardInstalled[kind]?"true":"false"):"null";
        const char *name=kind==COUNT_DRAW?"drawGuard":"winGuard";
        int n=snprintf(text+used,512-used,"%s\"%sOwner\":%s,\"%sAvailable\":%s,\"%sEnabled\":%s,\"%s\":%s",
            i?",":"",name,token,name,available?"true":"false",name,enabled?"true":"false",name,active);
        if(n>0&&(size_t)n<512-used)used+=(size_t)n;
    }
}
#endif
