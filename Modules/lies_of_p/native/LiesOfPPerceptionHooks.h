#ifndef MGT_LOP_PERCEPTION_HOOKS_H
#define MGT_LOP_PERCEPTION_HOOKS_H

#include "LiesOfPOwnerFence.h"

// Only NEW ordinary visual detection in the verified native TickPerception
// path. Stock already scanned its ELAISense::Sight array and found no
// matching actor; the existing-known branch never calls this predicate.
// The positive native result can be withheld for the exact local player,
// ordinary hostile NPC and unalerted/untargeted controller. Do not alter
// ProcessSenseEvent (damage/sensitive/warning), SeeThroughPC, forced
// targets, existing senses, pathfinding, AI state or scripted actors.
enum {
    LOP_VISUAL_PERCEPTION_EFFECT_BIT=1u<<17,
    LOP_VISUAL_CHECK_RVA=0x1560e84,
    LOP_VISUAL_NEW_SIGHT_RETURN=0x15606cc
};
typedef enum {LOP_VISUAL_KIND_NPC,LOP_VISUAL_KIND_CONTROLLER} LOPVisualKind;
typedef struct {
    bool (*kind)(void *,LOPVisualKind);
    void *(*world)(void *);
    bool (*enemy)(void *,void *);
    bool (*story)(void);
    bool (*target_exists)(void *),(*warning_exists)(void *),(*master_exists)(void *);
} LOPPerceptionBindings;
typedef struct {
    LOPStatHookScope local;
    const LOPPerceptionBindings *bindings;
    void *perception,*npc,*controller,*target;
    const void *npc_info;
    MGTUnrealWeakObject npc_weak,controller_weak;
} LOPVisualScope;

static inline bool lop_visual_field(const void *object,size_t off,void *out,size_t size) {
    uintptr_t p=(uintptr_t)object;
    return p&&out&&size&&off<=UINTPTR_MAX-p&&size-1<=UINTPTR_MAX-p-off&&readSelf(p+off,out,size);
}
static inline bool lop_visual_weak_resolves(MGTUnrealWeakObject weak,void *expected) {
    return expected&&weak.index>=0&&weak.serial>0&&api.ue.weak_get(&weak)==expected;
}
static inline bool lop_visual_ordinary_npc(LOPVisualScope *s) {
    const void *info=NULL;
    uint8_t grade=0,faction=0,respawn=0,kind=0;
    uint64_t phase=1,immune=1;
    return lop_visual_field(s->npc,0xf38,&info,sizeof info)&&info&&info==s->npc_info&&
        lop_visual_field(info,0x128,&grade,1)&&grade==1&&
        lop_visual_field(info,0x129,&faction,1)&&lop_visual_field(info,0x12a,&respawn,1)&&respawn==1&&
        lop_visual_field(info,0x20d,&kind,1)&&((kind==1&&faction==6)||(kind==2&&faction==7))&&
        lop_visual_field(info,0x12c,&immune,sizeof immune)&&!immune&&
        lop_visual_field(s->npc,0x1334,&phase,sizeof phase)&&!phase;
}
static inline bool lop_visual_links(LOPVisualScope *s) {
    MGTUnrealWeakObject controller={-1,0},npc={-1,0},targeting={-1,0},special={-1,0};
    void *pawn=NULL,*cached_npc=NULL,*npc_controller=NULL;
    uint8_t flags=0,special_flag=1;
    int32_t existing_count=-1;
    // BeginPlayController::InitPerception establishes exact embedded
    // controller+0x6a0 and the two weak references. OnPossess stores
    // APawn at +0x220 and ALNPCCharacter at +0x3d0; pawn+0x218 is its
    // controller. No foreign/copy or previous possession is eligible.
    if(!s->controller||(uintptr_t)s->controller>UINTPTR_MAX-0x6a0||
       (uintptr_t)s->perception!=(uintptr_t)s->controller+0x6a0||
       !lop_visual_field(s->perception,0x24,&controller,sizeof controller)||
       !lop_visual_field(s->perception,0x2c,&npc,sizeof npc)||
       controller.index!=s->controller_weak.index||controller.serial!=s->controller_weak.serial||
       npc.index!=s->npc_weak.index||npc.serial!=s->npc_weak.serial||
       !lop_visual_weak_resolves(controller,s->controller)||!lop_visual_weak_resolves(npc,s->npc)||
       !lop_visual_field(s->controller,0x220,&pawn,sizeof pawn)||pawn!=s->npc||
       !lop_visual_field(s->controller,0x3d0,&cached_npc,sizeof cached_npc)||cached_npc!=s->npc||
       !lop_visual_field(s->npc,0x218,&npc_controller,sizeof npc_controller)||npc_controller!=s->controller||
       !lop_visual_field(s->perception,0x20,&flags,1)||(flags&(8u|32u))!=8u)return false;
    // The controller's native target owner is itself at +0x628; require
    // no entries at all in its native targeting array (do not traverse
    // even stale known targets). Native IsTargetExist additionally checks
    // other retained targets/alarms. Preserve any special ignore/forced
    // target witness used at the end of CheckSenseTargetActor.
    return lop_visual_field(s->controller,0x628,&targeting,sizeof targeting)&&
        lop_visual_weak_resolves(targeting,s->controller)&&
        lop_visual_field(s->controller,0x670,&existing_count,sizeof existing_count)&&existing_count==0&&
        lop_visual_field(s->controller,0x678,&special,sizeof special)&&special.index<0&&special.serial==0&&
        lop_visual_field(s->controller,0x680,&special_flag,1)&&special_flag==0;
}
static inline bool lop_visual_current(LOPVisualScope *s) {
    return lop_stat_hook_current(&s->local)&&s->local.scope.player==s->target&&
        lop_visual_weak_resolves(s->controller_weak,s->controller)&&lop_visual_weak_resolves(s->npc_weak,s->npc)&&
        lop_visual_links(s)&&lop_visual_ordinary_npc(s)&&!api.stats.is_dead(s->npc)&&
        lop_stat_hook_current(&s->local);
}
static inline bool lop_visual_capture(const LOPPerceptionBindings *b,void *perception,void *target,LOPVisualScope *s) {
    if(!b||!b->kind||!b->world||!b->enemy||!b->story||!b->target_exists||!b->warning_exists||!b->master_exists||
       !s||!perception||!target||!lop_stat_lease_current(atomic_load(&active_epoch)))return false;
    void *world=mgt_unreal_world(&api.ue);
    void *player=mgt_unreal_player(&api.ue,world,api.stats.player_class),*component=NULL;
    if(target!=player||!lop_visual_field(player,LOP_PAWN_STAT_COMPONENT_OFFSET,&component,sizeof component)||!component)return false;
    *s=(LOPVisualScope){.bindings=b,.perception=perception,.target=target};
    LOPEventOwner owner;
    if(!lop_stat_hook_scope(&s->local,component,&owner)||owner.player!=player||
       !lop_event_owner_valid(&api.stats,owner,component)||!lop_stat_hook_current(&s->local)||
       !lop_visual_field(perception,0x24,&s->controller_weak,sizeof s->controller_weak)||
       !lop_visual_field(perception,0x2c,&s->npc_weak,sizeof s->npc_weak)||
       s->controller_weak.index<0||s->controller_weak.serial<=0||s->npc_weak.index<0||s->npc_weak.serial<=0)return false;
    s->controller=api.ue.weak_get(&s->controller_weak);s->npc=api.ue.weak_get(&s->npc_weak);
    if(!s->controller||!s->npc||s->npc==player||
       !b->kind(s->controller,LOP_VISUAL_KIND_CONTROLLER)||!b->kind(s->npc,LOP_VISUAL_KIND_NPC)||
       !lop_visual_links(s)||!lop_visual_field(s->npc,0xf38,&s->npc_info,sizeof s->npc_info)||
       !lop_visual_current(s))return false;
    return true;
}
static inline bool lop_visual_eligible(LOPVisualScope *s) {
    const LOPPerceptionBindings *b=s->bindings;
    void *world=s->local.scope.world;
    return lop_visual_current(s)&&b->world(s->npc)==world&&lop_visual_current(s)&&
        b->world(s->controller)==world&&lop_visual_current(s)&&
        b->enemy(s->npc,s->target)&&lop_visual_current(s)&&b->story()&&lop_visual_current(s)&&
        !b->target_exists(s->controller)&&lop_visual_current(s)&&
        !b->warning_exists(s->controller)&&lop_visual_current(s)&&
        !b->master_exists(s->controller)&&lop_visual_current(s);
}
typedef bool (*LOPVisualOriginal)(void *,void *);
static inline bool lop_visual_dispatch(LOPVisualOriginal original,const LOPPerceptionBindings *b,
                                       uintptr_t image,uintptr_t lr,void *perception,void *target) {
    // Capture the event's original owner before the native call, so even
    // an unexpected reentrant owner transition/address reuse cannot turn
    // a previously positive result into permission to modify a new pawn.
    // Native predicate still owns eligibility and always executes once.
    LOPVisualScope s;
    bool captured=image&&lr>=image&&lr-image==LOP_VISUAL_NEW_SIGHT_RETURN&&
        MGT_MAILBOX_ON_GAME_THREAD()&&(atomic_load(&lop_stat_effects)&LOP_VISUAL_PERCEPTION_EFFECT_BIT)&&
        lop_visual_capture(b,perception,target,&s);
    bool native=original(perception,target);
    if(native&&captured&&lop_visual_eligible(&s)&&
       lop_stat_effect_current(s.local.binding,LOP_VISUAL_PERCEPTION_EFFECT_BIT))return false;
    return native;
}

#if (defined(__arm64__) || defined(__aarch64__)) && !defined(MGT_LOP_PERCEPTION_FIXTURE)
static uintptr_t lop_visual_image;
static LOPPerceptionBindings lop_visual_native;
static atomic_bool lop_visual_installed;
__attribute__((used)) static uintptr_t lop_visual_resume;
static bool lop_visual_hook_ready(void) {
    return atomic_load(&lop_visual_installed)&&lop_visual_image&&lop_visual_image==resident_image&&!process_tainted;
}
static bool lop_visual_native_kind(void *object,LOPVisualKind kind) {
    if(kind==LOP_VISUAL_KIND_NPC)return lop_item_native_kind(object,LOP_ITEM_KIND_NPC);
    if(kind!=LOP_VISUAL_KIND_CONTROLLER)return false;
    uintptr_t vptr=0,raw=0,class_vptr=0;
    if(!lop_visual_field(object,0,&vptr,sizeof vptr)||!vptr||
       !lop_visual_field(object,0x10,&raw,sizeof raw)||!raw||!readSelf(raw,&class_vptr,sizeof class_vptr)||
       !class_vptr||!mgt_unreal_identity(&api.ue,object))return false;
    void *actual=api.ue.get_class(object),*expected=((void *(*)(void))(lop_visual_image+0x17f3c80))();
    return expected&&(uintptr_t)actual==raw&&(actual==expected||api.ue.is_child(actual,expected));
}
static bool lop_visual_native_story(void) {return lop_item_native_story(&lop_item_native_bindings);}
__attribute__((used,naked,noinline)) static bool lop_visual_trampoline(void *perception,void *target) {
    __asm__ volatile(".long 0xa9bd57f6\n.long 0xa9014ff4\n.long 0xa9027bfd\n.long 0x910083fd\n"
        "adrp x16, _lop_visual_resume@PAGE\nldr x16, [x16, _lop_visual_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,noinline)) static bool lop_visual_entry(void *perception,void *target) {
    if(!lop_visual_hook_ready())return lop_visual_trampoline(perception,target);
    return lop_visual_dispatch(lop_visual_trampoline,&lop_visual_native,lop_visual_image,
                               (uintptr_t)__builtin_return_address(0),perception,target);
}
static inline int lop_install_visual_entry(uintptr_t image,uint64_t deadline) {
    if(!MGT_MAILBOX_ON_GAME_THREAD()||!image||image!=resident_image||image>UINTPTR_MAX-0x35edecc||
       (lop_visual_image&&lop_visual_image!=image)||!lop_item_bind_native(image))return INSTALL_FAILURE;
    const struct {uintptr_t rva;uint32_t word;} stock[]={
        // Possession, exact embedded perception and actual native tick.
        {0x1518c68,0xf901ea68},{0x1518d00,0x911a8274},{0x1518d04,0xf9411262},
        {0x1518d10,0x94011c68},{0x1519560,0x1e204100},{0x1519564,0x94011b2c},
        // Sight kind and known-sight exclusion, exact new candidate call.
        {0x1560248,0x39408268},{0x156024c,0x36281528},{0x15604f4,0x36181268},
        {0x1560564,0x7100055f},{0x1560694,0x91005100},{0x15606ac,0x97f48fca},
        {0x15606b4,0xb5fffd3b},{0x15606c8,0x940001ef},{0x15606cc,0x34fffc60},
        // Native target / warning / master entrypoints are read-only.
        {0x151b6fc,0x9118a000},{0x151b700,0x140144a4},
        {0x151b704,0x9118a000},{0x151b708,0x1400dbf0}};
    for(size_t i=0;i<sizeof stock/sizeof stock[0];i++){uint32_t word;
        if(!readSelf(image+stock[i].rva,&word,sizeof word)||word!=stock[i].word)return INSTALL_RESTART_REQUIRED;}
    if(atomic_load(&lop_visual_installed)){
        uint8_t expected[16],observed[16];mgtArm64AbsoluteJump(expected,(uintptr_t)lop_visual_entry);
        return readSelf(image+LOP_VISUAL_CHECK_RVA,observed,sizeof observed)&&!memcmp(expected,observed,sizeof observed)?0:INSTALL_RESTART_REQUIRED;
    }
    lop_visual_native=(LOPPerceptionBindings){lop_visual_native_kind,(void *(*)(void *))(image+0x35edecc),
        (bool (*)(void *,void *))(image+0x1322948),lop_visual_native_story,(bool (*)(void *))(image+0x151b6fc),
        (bool (*)(void *))(image+0x151b704),(bool (*)(void *))(image+0x151b70c)};
    lop_visual_image=image;
    const uint32_t words[]={0xa9bd57f6,0xa9014ff4,0xa9027bfd,0x910083fd};
    uint8_t original[16];memcpy(original,words,sizeof original);
    int rc=lop_install_pinned_entry(image+LOP_VISUAL_CHECK_RVA,original,(uintptr_t)lop_visual_entry,&lop_visual_resume,deadline);
    if(!rc)atomic_store(&lop_visual_installed,true);
    return rc;
}
#endif
#endif
