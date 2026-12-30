#ifndef MGT_MAHJONG_ALTAR_H
#define MGT_MAHJONG_ALTAR_H
#include "MahjongShop.h"
#include "MailboxPinnedEntry.h"

static struct {
    Class *altar,*ui,*list,*port,*string;
    Field *uiField,*current,*maximum,*listField,*uiList,*portField,*node,*nodeIndex,*button,*size,*version;
    const Method *reroll;
    uintptr_t image;
    bool ready,installed;
} altarAPI;
static MatchBinding altarBinding,altarGuard;
static int32_t altarBindingCount,altarBindingVersion;
__attribute__((used)) static uintptr_t mahjong_altar_resume;
static const uintptr_t altarEntry=0x3d8e91c;
static const uint8_t altarOriginal[16]={0xf4,0x4f,0xbe,0xa9,0xfd,0x7b,0x01,0xa9,0xfd,0x43,0x00,0x91,0xf3,0x03,0x00,0xaa};

typedef struct {
    MatchOwner owner,event;
    int32_t remaining,maximum,version,size;
    bool normalButton;
} AltarObservation;
static void clearAltarGuard(void){clearMatchBinding(&altarGuard);}
static void clearAltarLease(void){clearAltarGuard();clearMatchBinding(&altarBinding);}
static void bindAltarImage(uintptr_t image){altarAPI.image=image;}
static void bindAltar(const Image *game,const Image *core){
    altarAPI.altar=managed.class_from_name(game,"MaJiang.GameEvent.Runtime.Controller","BaoLingTai");
    altarAPI.ui=managed.class_from_name(game,"MaJiang.UI.GameEvent","PaiMianAdditionUI");
    altarAPI.list=shopFieldClass(altarAPI.altar,"<EnhanceList>k__BackingField");
    altarAPI.port=shopFieldClass(altarAPI.altar,"<EnhancePort>k__BackingField");
    altarAPI.string=managed.class_from_name(core,"System","String");
#define ALTAR_FIELD(member,cls,name,type) altarAPI.member=typedField(cls,name,type,false);if(!altarAPI.member)return
    ALTAR_FIELD(uiField,altarAPI.altar,"UI",altarAPI.ui);
    ALTAR_FIELD(current,altarAPI.altar,"curRefreshCount",api.integer);
    ALTAR_FIELD(maximum,altarAPI.altar,"maxRefreshCount",api.integer);
    ALTAR_FIELD(listField,altarAPI.altar,"<EnhanceList>k__BackingField",altarAPI.list);
    ALTAR_FIELD(uiList,altarAPI.ui,"<CurButtons>k__BackingField",altarAPI.list);
    ALTAR_FIELD(portField,altarAPI.altar,"<EnhancePort>k__BackingField",altarAPI.port);
    ALTAR_FIELD(size,altarAPI.list,"_size",api.integer);
    ALTAR_FIELD(version,altarAPI.list,"_version",api.integer);
    ALTAR_FIELD(node,api.saver,"_mapCurEnterMapNode",altarAPI.string);
    ALTAR_FIELD(nodeIndex,shopAPI.controller,"<NodeIndex>k__BackingField",api.integer);
    ALTAR_FIELD(button,altarAPI.ui,"enhanceRefreshButton",shopAPI.button);
#undef ALTAR_FIELD
    altarAPI.reroll=getter(altarAPI.altar,"RefreshBaoLing",false,managed.class_from_name(core,"System","Void"));
    altarAPI.ready=altarAPI.reroll&&shopAPI.ready;
}
static bool readAltar(AltarObservation *out){
    *out=(AltarObservation){0};
    MahjongMapOwner map;int32_t seed,id,index,indexAgain;uint8_t passing;
    Object *mgr,*ctrl,*event,*ui,*ownUI,*list,*uiList,*port,*node,*button,*again;
    if(!altarAPI.ready||!readMapOwner(&map)||!economyRun(map,&seed)||
        !staticObject(shopAPI.mapMgr,shopAPI.mapInstance,shopAPI.mapMgr,&mgr)||
        unityIdentity(mgr,shopAPI.mapMgr,&id)!=OWNER_PRESENT||
        !objectField(mgr,shopAPI.curController,shopAPI.controller,&ctrl)||!ctrl||
        managed.object_get_class(ctrl)!=altarAPI.altar||unityIdentity(ctrl,altarAPI.altar,&id)!=OWNER_PRESENT||
        !objectField(ctrl,shopAPI.eventField,shopAPI.event,&event)||!event||
        !objectField(mgr,shopAPI.curUI,shopAPI.baseUI,&ui)||unityIdentity(ui,altarAPI.ui,&id)!=OWNER_PRESENT||
        !objectField(ctrl,altarAPI.uiField,altarAPI.ui,&ownUI)||ownUI!=ui||
        !matchCurrentField(ui,shopAPI.uiController,shopAPI.controller,ctrl)||
        !objectField(ctrl,altarAPI.listField,altarAPI.list,&list)||!list||
        !objectField(ui,altarAPI.uiList,altarAPI.list,&uiList)||!uiList||
        !objectField(ctrl,altarAPI.portField,altarAPI.port,&port)||!port||
        !objectField(map.saver,altarAPI.node,altarAPI.string,&node)||!node||
        !objectField(ui,altarAPI.button,shopAPI.button,&button)||unityIdentity(button,shopAPI.button,&id)!=OWNER_PRESENT||
        !shopReadBool(shopAPI.active,ctrl)||!shopReadBool(shopAPI.active,ui))return false;
    managed.field_get_value(ctrl,shopAPI.passing,&passing);
    managed.field_get_value(ctrl,altarAPI.current,&out->remaining);
    managed.field_get_value(ctrl,altarAPI.maximum,&out->maximum);
    managed.field_get_value(ctrl,altarAPI.nodeIndex,&index);
    managed.field_get_value(list,altarAPI.size,&out->size);
    managed.field_get_value(list,altarAPI.version,&out->version);
    if(passing||index<0||out->remaining<0||out->maximum<=0||out->remaining>out->maximum||out->size<0||
        !staticObject(shopAPI.mapMgr,shopAPI.mapInstance,shopAPI.mapMgr,&again)||again!=mgr||
        !matchCurrentField(mgr,shopAPI.curController,shopAPI.controller,ctrl)||
        !matchCurrentField(mgr,shopAPI.curUI,shopAPI.baseUI,ui)||
        !matchCurrentField(ctrl,shopAPI.eventField,shopAPI.event,event)||
        !matchCurrentField(ctrl,altarAPI.listField,altarAPI.list,list)||
        !matchCurrentField(ui,altarAPI.uiList,altarAPI.list,uiList)||
        !matchCurrentField(ctrl,altarAPI.portField,altarAPI.port,port)||
        !matchCurrentField(map.saver,altarAPI.node,altarAPI.string,node)||!sameMapOwner(map))return false;
    managed.field_get_value(ctrl,altarAPI.nodeIndex,&indexAgain);if(indexAgain!=index)return false;
    out->event=(MatchOwner){{map.global,map.manager,map.saver,map.gameSaver,mgr,ctrl,event,ui,node,port},10,
        ((uint64_t)(uint32_t)seed<<32)|(uint32_t)map.slot};
    // Action generation binds the actual returned selectable list. The
    // independent event/guard owner survives a genuine native reroll.
    out->owner=out->event;out->owner.refs[0]=list;
    out->normalButton=out->remaining>0&&shopReadBool(shopAPI.active,button)&&shopReadBool(shopAPI.interactable,button);
    return true;
}
static bool altarSameEvent(MatchOwner a,MatchOwner b){
    return a.count&&a.count==b.count&&a.seed==b.seed&&!memcmp(a.refs,b.refs,a.count*sizeof(Object*));
}
static bool altarSameGuard(MatchOwner owner){
    if(!altarGuard.token[0])return false;
    if(sameRunBinding(&altarGuard,owner))return true;
    clearAltarGuard();return false;
}
static bool altarReroll(AltarObservation before){
    Object *ignored;AltarObservation after;
    return callChecked(altarAPI.reroll,before.event.refs[5],NULL,&ignored)&&
        readAltar(&after)&&altarSameEvent(before.event,after.event)&&
        after.remaining==before.remaining&&after.maximum==before.maximum&&
        (after.owner.refs[0]!=before.owner.refs[0]||after.version!=before.version);
}
__attribute__((used,naked,noinline)) static void altarOriginalCall(Object *self,const Method *method){
    __asm__ volatile(".long 0xa9be4ff4\n.long 0xa9017bfd\n.long 0x910043fd\n.long 0xaa0003f3\n"
        "adrp x16,_mahjong_altar_resume@PAGE\nldr x16,[x16,_mahjong_altar_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,noinline)) static void altarGuardCall(Object *self,const Method *method){
    AltarObservation before;
    if(altarAPI.installed&&altarGuard.token[0]&&pthread_main_np()&&readAltar(&before)&&
        before.event.refs[5]==self&&before.normalButton&&altarSameGuard(before.event)&&mahjongEffectLeaseCurrent()){
        // The native callback invokes this generator, decrements allowance
        // and hides itself at zero. Preserve the native generator unchanged.
        if(!altarReroll(before))clearAltarGuard();
        return;
    }
    altarOriginalCall(self,method);
}
static bool altarGuardAvailable(void){
    if(!altarAPI.ready||!altarAPI.image)return false;
    uint8_t observed[16],expected[16];
    if(altarAPI.installed)mgtArm64AbsoluteJump(expected,(uintptr_t)altarGuardCall);
    else memcpy(expected,altarOriginal,16);
    return readSelf(altarAPI.image+altarEntry,observed,16)&&!memcmp(observed,expected,16);
}
static bool installAltarGuard(void){
    if(!altarGuardAvailable())return false;
    if(altarAPI.installed)return true;
    uint64_t now=mgt_mailbox_monotonic_ns();
    if(!now||mgtInstallPinnedArm64Entry(altarAPI.image+altarEntry,altarOriginal,(uintptr_t)altarGuardCall,
        &mahjong_altar_resume,now+UINT64_C(1000000000)))return false;
    altarAPI.installed=true;return altarGuardAvailable();
}
static bool altarCapability(AltarObservation *out){
    if(!readAltar(out)){clearMatchBinding(&altarBinding);clearAltarGuard();return false;}
    if(altarBindingCount!=out->remaining||altarBindingVersion!=out->version)clearMatchBinding(&altarBinding);
    altarBindingCount=out->remaining;altarBindingVersion=out->version;
    altarSameGuard(out->event);
    return bindRunOwner(&altarBinding,out->owner);
}
static void formatAltar(char text[512]){
    AltarObservation altar;
    bool present=altarCapability(&altar),available=present&&altar.normalButton&&altarGuardAvailable();
    bool enabled=altarGuard.token[0]!=0;
    char token[36]="null",remaining[24]="null";
    if(present){snprintf(token,sizeof(token),"\"%s\"",altarBinding.token);snprintf(remaining,sizeof(remaining),"%d",altar.remaining);}
    snprintf(text,512,"\"altarOwner\":%s,\"altarRemaining\":%s,\"altarGuardAvailable\":%s,\"altarGuardEnabled\":%s,\"altarGuard\":%s,\"altarForceAvailable\":%s",
        token,remaining,available?"true":"false",enabled?"true":"false",available?(enabled?"true":"false"):"null",
        present&&altar.remaining==0?"true":"false");
}
typedef struct {char owner[33];int32_t requested;bool force;} AltarRequest;
static bool parseAltar(const MGTMailboxRequest *request,AltarRequest *out){
    const char force[]="altar_reroll:",guard[]="altar_guard:";size_t n;
    if(request->length==sizeof(force)-1+32&&!memcmp(request->source,force,sizeof(force)-1)){
        n=sizeof(force)-1;out->force=true;out->requested=1;
    }else if(request->length==sizeof(guard)-1+34&&!memcmp(request->source,guard,sizeof(guard)-1)){
        n=sizeof(guard)-1;out->force=false;
        if(request->source[n+32]!=':'||(request->source[n+33]!='0'&&request->source[n+33]!='1'))return false;
        out->requested=request->source[n+33]-'0';
    }else return false;
    for(size_t i=0;i<32;++i){char c=request->source[n+i];if(!((c>='0'&&c<='9')||(c>='a'&&c<='f')))return false;}
    memcpy(out->owner,request->source+n,32);out->owner[32]=0;return true;
}
static MatchOutcome executeAltar(AltarRequest request,int32_t *actual,bool *hasActual){
    *hasActual=false;
    if(!request.force&&!request.requested){clearAltarGuard();*actual=0;*hasActual=true;return MATCH_CONFIRMED;}
    AltarObservation before;
    if(strcmp(altarBinding.token,request.owner)||!readAltar(&before)||!sameRunBinding(&altarBinding,before.owner)||
        altarBindingCount!=before.remaining||altarBindingVersion!=before.version)return MATCH_NOT_STARTED;
    if(request.force){
        if(before.remaining!=0)return MATCH_NOT_STARTED;
        if(!altarReroll(before))return MATCH_UNCONFIRMED;
    }else{
        if(!before.normalButton||!installAltarGuard()||!readAltar(&before)||
            !sameRunBinding(&altarBinding,before.owner)||!before.normalButton||
            altarBindingCount!=before.remaining||altarBindingVersion!=before.version||
            !bindRunOwner(&altarGuard,before.event))return MATCH_NOT_STARTED;
    }
    *actual=1;*hasActual=true;return MATCH_CONFIRMED;
}
#endif
