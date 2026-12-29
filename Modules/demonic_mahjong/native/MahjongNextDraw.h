#ifndef MGT_MAHJONG_NEXT_DRAW_H
#define MGT_MAHJONG_NEXT_DRAW_H
#include "MahjongReadyDraw.h"
#include "MailboxPinnedEntry.h"

static uintptr_t nextDrawImage;
static bool nextDrawInstalled;
static MatchBinding nextDrawRun;
static int32_t nextDrawTarget,nextDrawVersion;
static enum { NEXT_IDLE, NEXT_ARMED, NEXT_APPLIED, NEXT_EXPIRED, NEXT_UNCONFIRMED } nextDrawState;
static const Method *nextDrawReverse,*nextDrawResultCount,*nextDrawResultItem;
__attribute__((used)) static uintptr_t mahjong_next_draw_resume;
static const uintptr_t nextDrawEntry=0x3801070;
static const uint8_t nextDrawOriginalBytes[16]={
    0xf8,0x5f,0xbc,0xa9,0xf6,0x57,0x01,0xa9,0xf4,0x4f,0x02,0xa9,0xfd,0x7b,0x03,0xa9
};
static void clearNextDraw(void) {
    clearMatchBinding(&nextDrawRun);clearReadyDrawHand();nextDrawTarget=0;nextDrawVersion=0;nextDrawState=NEXT_IDLE;
}
static void finishNextDraw(int state) {
    clearReadyDrawHand();nextDrawState=state;
}
static bool nextDrawResultProof(Object *result,const TileZone *before,int32_t selected,int32_t consumed) {
    int32_t actualCount;
    if(!isObject(result,tileAPI.list[TILE_DECK].type)||
       !readInt(nextDrawResultCount,result,&actualCount)||actualCount!=consumed)return false;
    for(int32_t i=0;i<consumed;++i) {
        Object *payload;
        if(!callChecked(nextDrawResultItem,result,(void *[]){&i},&payload)||
           payload!=expectedNextDrawRow(before,selected,i).payload)return false;
    }
    return true;
}
__attribute__((used,naked,noinline)) static Object *nextDrawOriginal(Object *deck,int32_t count,const Method *method) {
    __asm__ volatile(".long 0xa9bc5ff8\n.long 0xa90157f6\n.long 0xa9024ff4\n.long 0xa9037bfd\n"
        "adrp x16,_mahjong_next_draw_resume@PAGE\nldr x16,[x16,_mahjong_next_draw_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,noinline)) static Object *nextDrawHook(Object *deck,int32_t count,const Method *method) {
    uintptr_t caller=(uintptr_t)__builtin_return_address(0);
    if(!nextDrawInstalled||nextDrawState!=NEXT_ARMED||!pthread_main_np()||caller<nextDrawImage||
        !nextDrawPlayerCaller(caller-nextDrawImage)||count<=0||!mahjongEffectLeaseCurrent())
        return nextDrawOriginal(deck,count,method);
    TileZone before={0},reordered={0},after={0};
    if(!readTileZone(TILE_DECK,&before)||!sameRunBinding(&nextDrawRun,before.owner)||deck!=before.owner.refs[2]) {
        finishNextDraw(NEXT_EXPIRED);disposeTileZone(&before);
        return nextDrawOriginal(deck,count,method);
    }
    int32_t selected=-1;
    if(nextDrawTarget==NEXT_LEGAL_READY) {
        TileZone hand={0};
        if(readTileZone(TILE_HAND,&hand)&&sameReadyDrawHand(&readyDrawHand,&hand))
            selected=nativeLegalReadyIndex(&before);
        disposeTileZone(&hand);
    } else selected=nextDrawIndex(&before,nextDrawTarget);
    if(selected<0||count>before.count||!mahjongEffectLeaseCurrent()) {
        finishNextDraw(NEXT_EXPIRED);disposeTileZone(&before);
        return nextDrawOriginal(deck,count,method);
    }
    // Consume the pending intention before invoking a native callback. A
    // nested or duplicate native call must never apply it twice.
    nextDrawState=NEXT_UNCONFIRMED;
    bool reorderedProved=true;
    if(selected>0) {
        int32_t start=0,length=selected+1;
        Object *ignored;
        reorderedProved=callChecked(nextDrawReverse,before.owner.refs[3],(void *[]){&start,&length},&ignored)&&
            readTileZone(TILE_DECK,&reordered)&&sameRunBinding(&nextDrawRun,reordered.owner)&&
            reordered.version!=before.version&&nextDrawFirstReverseProof(&before,&reordered,selected);
        if(reorderedProved&&selected>1) {
            disposeTileZone(&reordered);
            start=1;length=selected;
            bool called=callChecked(nextDrawReverse,before.owner.refs[3],(void *[]){&start,&length},&ignored);
            bool observed=readTileZone(TILE_DECK,&reordered)&&sameRunBinding(&nextDrawRun,reordered.owner);
            reorderedProved=called&&observed&&nextDrawOrderedProof(&before,&reordered,selected,0);
            if(!reorderedProved&&observed&&nextDrawFirstReverseProof(&before,&reordered,selected)) {
                // The second mutation did not change the proven intermediate.
                // Restore the original prefix, but never claim this draw was arranged.
                start=0;length=selected+1;
                (void)callChecked(nextDrawReverse,before.owner.refs[3],(void *[]){&start,&length},&ignored);
            }
        }
    }
    Object *result=nextDrawOriginal(deck,count,method);
    bool proved=reorderedProved&&nextDrawResultProof(result,&before,selected,count)&&
        readTileZone(TILE_DECK,&after)&&sameRunBinding(&nextDrawRun,after.owner)&&
        after.version!=before.version&&nextDrawOrderedProof(&before,&after,selected,count);
    finishNextDraw(proved?NEXT_APPLIED:NEXT_UNCONFIRMED);
    disposeTileZone(&before);disposeTileZone(&reordered);disposeTileZone(&after);
    return result;
}
static void bindNextDrawImage(uintptr_t image) { nextDrawImage=image; }
static void bindNextDraw(void) {
    Class *list=tileAPI.list[TILE_DECK].type,*empty=managed.class_from_name(coreImage,"System","Void");
    nextDrawReverse=signature(list,"Reverse",false,empty,2,(Class *[]){api.integer,api.integer});
    nextDrawResultCount=getter(list,"get_Count",false,api.integer);
    nextDrawResultItem=signature(list,"get_Item",false,tileAPI.payload,1,(Class *[]){api.integer});
    bindLegalReadyDraw();
}
static bool nextDrawAvailable(void) {
    if(!nextDrawImage||!nextDrawReverse||!nextDrawResultCount||!nextDrawResultItem)return false;
    uint8_t observed[16],expected[16];
    if(nextDrawInstalled)mgtArm64AbsoluteJump(expected,(uintptr_t)nextDrawHook);
    else memcpy(expected,nextDrawOriginalBytes,16);
    return readSelf(nextDrawImage+nextDrawEntry,observed,16)&&!memcmp(expected,observed,16);
}
static bool installNextDraw(void) {
    if(!nextDrawAvailable())return false;
    if(nextDrawInstalled)return true;
    uint64_t now=mgt_mailbox_monotonic_ns();
    if(!now||mgtInstallPinnedArm64Entry(nextDrawImage+nextDrawEntry,nextDrawOriginalBytes,
        (uintptr_t)nextDrawHook,&mahjong_next_draw_resume,now+UINT64_C(1000000000)))return false;
    nextDrawInstalled=true;
    return nextDrawAvailable();
}
typedef struct { char owner[33];int32_t version,target; } NextDrawRequest;
static bool parseNextDraw(const MGTMailboxRequest *request,NextDrawRequest *out) {
    const char prefix[]="next_player_draw:";size_t offset=sizeof(prefix)-1;
    if(request->length<=offset+34||request->length>offset+58||memcmp(request->source,prefix,offset))return false;
    char wire[72];
    size_t length=request->length-offset;
    memcpy(wire,request->source+offset,length);wire[length]=0;
    if(strlen(wire)!=length||wire[32]!=':')return false;
    for(size_t i=0;i<32;++i)if(!((wire[i]>='0'&&wire[i]<='9')||(wire[i]>='a'&&wire[i]<='f')))return false;
    char *end,*start=wire+33;errno=0;
    long long version=strtoll(start,&end,10);
    if(errno||end==start||*end!=':'||version<INT32_MIN||version>INT32_MAX)return false;
    start=end+1;errno=0;
    long long target=strtoll(start,&end,10);
    if(errno||end==start||*end||target<0||target>NEXT_LEGAL_READY)return false;
    memcpy(out->owner,wire,32);out->owner[32]=0;out->version=(int32_t)version;out->target=(int32_t)target;
    return true;
}
static TileOutcome executeNextDraw(NextDrawRequest request,int32_t *actual,bool *hasActual) {
    *hasActual=false;
    TileZone wall={0};
    if(!request.target) {
        if(nextDrawState!=NEXT_ARMED||strcmp(nextDrawRun.token,request.owner)||nextDrawVersion!=request.version)
            return TILE_NOT_STARTED;
        clearNextDraw();*actual=0;*hasActual=true;return TILE_CONFIRMED;
    }
    if(strcmp(tileAPI.binding[TILE_DECK].token,request.owner)||!readTileZone(TILE_DECK,&wall)||
       !sameRunBinding(&tileAPI.binding[TILE_DECK],wall.owner)||wall.version!=request.version||!wall.writable)goto refused;
    TileZone hand={0};
    bool legal=request.target==NEXT_LEGAL_READY;
    bool selected=legal?readTileZone(TILE_HAND,&hand)&&hand.writable&&hand.owner.count==10&&nativeLegalReadyIndex(&wall)>=0:
        nextDrawIndex(&wall,request.target)>=0;
    MatchBinding run={0};
    ReadyHand ready={0};
    bool armed=selected&&installNextDraw()&&bindRunOwner(&run,wall.owner)&&
        (!legal||captureReadyDrawHand(&ready,&hand));
    disposeTileZone(&hand);
    if(!armed) {
        clearMatchBinding(&run);clearMatchBinding(&ready.owner);goto refused;
    }
    clearNextDraw();nextDrawRun=run;readyDrawHand=ready;
    nextDrawTarget=request.target;nextDrawVersion=request.version;nextDrawState=NEXT_ARMED;
    *actual=nextDrawTarget;*hasActual=true;disposeTileZone(&wall);
    return TILE_CONFIRMED;
refused:
    disposeTileZone(&wall);return TILE_NOT_STARTED;
}
static void formatNextDraw(const TileZone *hand,const TileZone *wall,char text[512]) {
    bool present=wall->present&&sameRunBinding(&tileAPI.binding[TILE_DECK],wall->owner);
    if(nextDrawState!=NEXT_IDLE&&(!present||!sameRunBinding(&nextDrawRun,wall->owner)))
        clearNextDraw();
    if(present&&nextDrawState==NEXT_ARMED&&nextDrawTarget!=NEXT_LEGAL_READY&&
        nextDrawIndex(wall,nextDrawTarget)<0)finishNextDraw(NEXT_EXPIRED);
    bool available=present&&wall->writable&&nextDrawAvailable();
    char owner[36]="null",pendingOwner[36]="null",pendingVersion[16]="null";
    if(nextDrawState==NEXT_ARMED) {
        snprintf(pendingOwner,sizeof(pendingOwner),"\"%s\"",nextDrawRun.token);
        snprintf(pendingVersion,sizeof(pendingVersion),"%d",nextDrawVersion);
    }
    if(available)snprintf(owner,sizeof(owner),"\"%s\"",tileAPI.binding[TILE_DECK].token);
    const char *states[]={"idle","armed","applied","expired","unconfirmed"};
    int n=snprintf(text,512,"{\"owner\":%s,\"version\":%d,\"available\":%s,\"target\":%d,\"state\":\"%s\",\"legalAvailable\":%s,\"pendingOwner\":%s,\"pendingVersion\":%s,\"faces\":[",
        owner,present?wall->version:0,available?"true":"false",nextDrawTarget,states[nextDrawState],
        available&&hand->present&&hand->writable&&hand->owner.count==10&&nativeLegalReadyIndex(wall)>=0?"true":"false",pendingOwner,pendingVersion);
    size_t used=(size_t)n;
    bool first=true;
    if(available)for(int32_t face=1;face<=TILE_FACE_COUNT;++face)if(nextDrawIndex(wall,face)>=0) {
        n=snprintf(text+used,512-used,"%s%d",first?"":",",face);used+=(size_t)n;first=false;
    }
    snprintf(text+used,512-used,"]}");
}
#endif
