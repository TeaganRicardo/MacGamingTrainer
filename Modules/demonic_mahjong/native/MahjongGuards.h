#ifndef MGT_MAHJONG_GUARDS_H
#define MGT_MAHJONG_GUARDS_H
#include "MahjongVitals.h"
#include "MahjongGuardSemantics.h"
#include "MailboxPinnedEntry.h"

#include "MahjongGuardOwners.h"
#include "MahjongMapGuards.h"

static uintptr_t guardImage;
static bool guardInstalled[GUARD_COUNT];
__attribute__((used)) static uintptr_t mahjong_guard_hp_resume, mahjong_guard_soul_resume;
static const uintptr_t guardEntries[] = {0x3898c7c, 0x3899028};
static const uint8_t guardOriginal[][16] = {
    {0xff,0x43,0x01,0xd1,0xf8,0x5f,0x01,0xa9,0xf6,0x57,0x02,0xa9,0xf4,0x4f,0x03,0xa9},
    {0xf6,0x57,0xbd,0xa9,0xf4,0x4f,0x01,0xa9,0xfd,0x7b,0x02,0xa9,0xfd,0x83,0x00,0x91}
};
__attribute__((used,naked,noinline)) static void guardHPOriginal(Object *subject,int32_t value,const Method *method) {
    __asm__ volatile(".long 0xd10143ff\n.long 0xa9015ff8\n.long 0xa90257f6\n.long 0xa9034ff4\n"
                     "adrp x16, _mahjong_guard_hp_resume@PAGE\nldr x16,[x16,_mahjong_guard_hp_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,naked,noinline)) static int32_t guardSoulOriginal(Object *subject,int32_t delta,const Method *method) {
    __asm__ volatile(".long 0xa9bd57f6\n.long 0xa9014ff4\n.long 0xa9027bfd\n.long 0x910083fd\n"
                     "adrp x16, _mahjong_guard_soul_resume@PAGE\nldr x16,[x16,_mahjong_guard_soul_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,noinline)) static void guardHPEntry(Object *subject,int32_t value,const Method *method) {
    if (pthread_main_np() && guards[GUARD_HEALTH].save.token[0] && !guardBypass[GUARD_HEALTH] &&
        guardSubject(GUARD_HEALTH,subject)) {
        MatchInt before=matchReadInt(subject,matchAPI.hpValue);
        if (before.present&&mahjongEffectLeaseCurrent()) value=guardHealthValue(true,false,before.value,value);
    }
    guardHPOriginal(subject,value,method);
}
__attribute__((used,noinline)) static int32_t guardSoulEntry(Object *subject,int32_t delta,const Method *method) {
    if (delta<0 && pthread_main_np() && guards[GUARD_SOUL].save.token[0] && !guardBypass[GUARD_SOUL] &&
        guardSubject(GUARD_SOUL,subject)&&mahjongEffectLeaseCurrent()) delta=guardSoulDelta(true,false,delta);
    // Native zero delta returns the real unchanged balance, not a fake success.
    return guardSoulOriginal(subject,delta,method);
}
static uintptr_t guardWrapper(GuardKind kind) {
    return kind==GUARD_HEALTH ? (uintptr_t)guardHPEntry : (uintptr_t)guardSoulEntry;
}
static void bindGuardImage(uintptr_t base) { guardImage=base; }
static bool guardHookAvailable(GuardKind kind) {
    if (!guardImage || !vitalAPI.ready ||
        (kind==GUARD_HEALTH ? !vitalAPI.changeHP : !vitalAPI.addSoul)) return false;
    uint8_t observed[16], expected[16];
    if (guardInstalled[kind]) mgtArm64AbsoluteJump(expected,guardWrapper(kind));
    else memcpy(expected,guardOriginal[kind],sizeof(expected));
    return readSelf(guardImage+guardEntries[kind],observed,sizeof(observed)) && !memcmp(observed,expected,sizeof(expected));
}
static bool installGuard(GuardKind kind) {
    if (!guardHookAvailable(kind)) return false;
    if (guardInstalled[kind]) return true;
    uintptr_t *resume=kind==GUARD_HEALTH ? &mahjong_guard_hp_resume : &mahjong_guard_soul_resume;
    uint64_t now=mgt_mailbox_monotonic_ns();
    if (!now || mgtInstallPinnedArm64Entry(guardImage+guardEntries[kind],guardOriginal[kind],
        guardWrapper(kind),resume,now+UINT64_C(1000000000))) return false;
    guardInstalled[kind]=true;
    return guardHookAvailable(kind);
}
typedef struct { char owner[33]; GuardKind kind; const char *id; int32_t requested; } GuardRequest;
static bool parseGuard(const MGTMailboxRequest *request,GuardRequest *out) {
    const char prefix[]="match_guard:";
    size_t offset=sizeof(prefix)-1;
    if(request->length<offset+39 || request->length>offset+41 || memcmp(request->source,prefix,offset)) return false;
    char text[64];
    memcpy(text,request->source,request->length);text[request->length]=0;
    if(strlen(text)!=request->length) return false;
    char *owner=text+offset,*id=owner+33;
    if(owner[32]!=':')return false;
    for(size_t i=0;i<32;++i)if(!((owner[i]>='0'&&owner[i]<='9')||(owner[i]>='a'&&owner[i]<='f')))return false;
    memcpy(out->owner,owner,32);out->owner[32]=0;
    char *value=strchr(id,':');
    if(!value||strlen(value)!=2||(value[1]!='0'&&value[1]!='1'))return false;
    *value=0;out->requested=value[1]-'0';
    if(!strcmp(id,"health")){out->kind=GUARD_HEALTH;out->id="health";}
    else if(!strcmp(id,"soul")){out->kind=GUARD_SOUL;out->id="soul";}
    else return false;
    return true;
}
static MatchOutcome executeGuard(GuardRequest request,int32_t *actual,bool *hasActual) {
    MatchBinding *binding=&guards[request.kind].save;
    *hasActual=false;
    if(!request.requested) {
        // Disabling intent affects no game state and never needs a fresh scene.
        clearMatchBinding(binding);
        *actual=0;*hasActual=true;return MATCH_CONFIRMED;
    }
    VitalObservation before;
    MatchBinding *vital=request.kind==GUARD_HEALTH?&healthBinding:&soulBinding;
    MatchOwner save;
    if(!guardCurrentSave(&save))return MATCH_NOT_STARTED;
    bool useMatch=false;
    MatchOwner subject={0};
    MapGuardValue map;
    if(!strcmp(vital->token,request.owner)&&readVitals(&before)){
        subject=request.kind==GUARD_HEALTH?before.healthOwner:before.soulOwner;
        useMatch=subject.count&&sameRunBinding(vital,subject);
    }
    if(!useMatch&&
        (strcmp(mapGuardBinding[request.kind].token,request.owner)||!readMapGuardValue(request.kind,&map)||
         !sameRunBinding(&mapGuardBinding[request.kind],map.owner)))return MATCH_NOT_STARTED;
    // Install the other verified scene's neutral hook as well where usable,
    // so this same-save setting naturally follows menu/match transitions.
    bool matchReady=guardHookAvailable(request.kind)&&installGuard(request.kind);
    bool mapReady=mapGuardAvailable(guardImage)&&installMapGuards(guardImage);
    if(process_tainted||(useMatch?!matchReady:!mapReady))return MATCH_NOT_STARTED;
    MatchOwner current;
    if(!guardCurrentSave(&current)||current.refs[0]!=save.refs[0]||current.refs[1]!=save.refs[1]||
        current.refs[2]!=save.refs[2]||current.seed!=save.seed||!bindMatchOwner(binding,save))return MATCH_NOT_STARTED;
    MapGuardValue verified;
    if(useMatch?(!guardSubject(request.kind,subject.refs[3])||!guardHookAvailable(request.kind)):
        (!mapGuardSubject(request.kind,map.owner.refs[2],&verified)||!mapGuardAvailable(guardImage))) {
        clearMatchBinding(binding);
        return MATCH_NOT_STARTED;
    }
    *actual=1;*hasActual=true;return MATCH_CONFIRMED;
}
static void formatGuards(const MahjongMatchObservation *match,char text[512]) {
    bool enabled[GUARD_COUNT],available[GUARD_COUNT];
    const char *active[GUARD_COUNT];
    char ownerText[GUARD_COUNT][36];
    MatchOwner currentSave;
    bool saveKnown=guardCurrentSave(&currentSave);
    for(size_t i=0;i<GUARD_COUNT;++i) {
        GuardKind kind=(GuardKind)i;
        bool same=guardSaveEnabled(kind);
        enabled[i]=guards[i].save.token[0]!=0;
        const char *owner=kind==GUARD_HEALTH?match->healthOwner:match->soulOwner;
        bool matchReady=saveKnown&&owner[0]&&guardHookAvailable(kind);
        bool currentInstalled=matchReady&&guardInstalled[kind];
        MapGuardValue map;
        bool mapKnown=saveKnown&&readMapGuardValue(kind,&map)&&bindRunOwner(&mapGuardBinding[i],map.owner);
        bool mapReady=mapKnown&&mapGuardAvailable(guardImage);
        if(!mapKnown)clearMatchBinding(&mapGuardBinding[i]);
        if(!matchReady&&mapReady){
            owner=mapGuardBinding[i].token;
            currentInstalled=mapGuardFullyInstalled();
        }
        available[i]=matchReady||mapReady;
        active[i]=available[i]&&(!enabled[i]||same)?(enabled[i]&&currentInstalled?"true":"false"):"null";
        memcpy(ownerText[i],"null",5);
        if(available[i])snprintf(ownerText[i],sizeof(ownerText[i]),"\"%s\"",owner);
    }
    snprintf(text,512,"\"healthGuardAvailable\":%s,\"healthGuardEnabled\":%s,\"healthGuard\":%s,\"healthGuardOwner\":%s,"
        "\"soulGuardAvailable\":%s,\"soulGuardEnabled\":%s,\"soulGuard\":%s,\"soulGuardOwner\":%s",
        available[0]?"true":"false",enabled[0]?"true":"false",active[0],ownerText[0],
        available[1]?"true":"false",enabled[1]?"true":"false",active[1],ownerText[1]);
}
#endif
