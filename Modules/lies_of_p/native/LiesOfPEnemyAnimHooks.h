#ifndef MGT_LOP_ENEMY_ANIM_HOOKS_H
#define MGT_LOP_ENEMY_ANIM_HOOKS_H

#include <math.h>
#include <string.h>

// Existing stock actor-bearing ActMgr Tick -> global animation composition.
// The original composition advances and expires native contexts first. Only
// its finite positive scalar for this exact qualifying NPC can be reduced.
// The original outer routine still applies the result to its own body and
// registered weapons, handles per-montage rates independently and performs
// all native expiry/cleanup. No trainer timer, direct mesh/actor write,
// root-motion translation modification, or global world/player scaling.
// Disable restores native composition on the next qualifying authored Tick;
// a paused actor is not promised an immediate new rate.
enum { LOP_ENEMY_ANIM_EFFECT_BIT=1u<<19,
       LOP_ENEMY_ANIM_OUTER_RVA=0x126bd34, LOP_ENEMY_ANIM_TICK_LR=0x126a9b4,
       LOP_ENEMY_ANIM_COMPOSE_RVA=0x126f54c, LOP_ENEMY_ANIM_GLOBAL_LR=0x126bd70,
       LOP_ENEMY_ANIM_ARRAY_OFFSET=0x430, LOP_ENEMY_ANIM_MAX_WEAPONS=16 };
typedef enum { LOP_ENEMY_ANIM_NPC,LOP_ENEMY_ANIM_ACT_MGR,
    LOP_ENEMY_ANIM_MESH,LOP_ENEMY_ANIM_WEAPON } LOPEnemyAnimKind;
typedef struct {
    bool (*kind)(void *,LOPEnemyAnimKind);
    bool (*story)(void),(*same_world)(void *,void *),(*enemy)(void *,void *);
    bool (*living)(void *),(*protected_state)(void *);
    void *(*manager)(void *),*(*weapon_owner)(void *);
} LOPEnemyAnimBindings;
typedef struct {
    LOPStatHookScope local;
    const LOPEnemyAnimBindings *bindings;
    void *npc,*manager,*mesh;
    const void *info,*weapon_data;
    uint64_t npc_id,manager_id,mesh_id;
    int32_t weapon_count;
    MGTUnrealWeakObject weapons[LOP_ENEMY_ANIM_MAX_WEAPONS];
    uint32_t factor_bits;
    float delta;
    bool used;
} LOPEnemyAnimScope;
static LOPEnemyAnimScope *lop_enemy_anim_scope; // only during one synchronous native original on game thread
static atomic_uint_least32_t lop_enemy_anim_factor_bits=ATOMIC_VAR_INIT(UINT32_C(0x3f800000));
static inline bool lop_enemy_anim_factor_valid(float factor) {
    return isfinite(factor)&&factor>=0.25f&&factor<=1.0f;
}
static inline bool lop_enemy_anim_factor_set(float value) {
    if(!lop_enemy_anim_factor_valid(value))return false;
    uint32_t bits;memcpy(&bits,&value,sizeof bits);atomic_store(&lop_enemy_anim_factor_bits,bits);return true;
}
static inline float lop_enemy_anim_factor_from(uint32_t bits) {
    float value;memcpy(&value,&bits,sizeof value);return value;
}
static inline bool lop_enemy_anim_weak_ok(MGTUnrealWeakObject weak,void *p) {
    return p&&weak.index>=0&&weak.serial>0&&api.ue.weak_get(&weak)==p;
}
static inline bool lop_enemy_anim_id(void *p,uint64_t id) {
    MGTUnrealWeakObject weak={(int32_t)(uint32_t)id,(int32_t)(id>>32)};
    return id&&lop_enemy_anim_weak_ok(weak,p);
}
static inline bool lop_enemy_anim_bindings_ok(const LOPEnemyAnimBindings *b) {
    return b&&b->kind&&b->story&&b->same_world&&b->enemy&&b->living&&b->protected_state&&b->manager&&b->weapon_owner;
}
static inline bool lop_enemy_anim_ordinary(const LOPEnemyAnimScope *s) {
    const void *info=NULL;uint64_t immune=1,phase=1;
    uint8_t grade=0,faction=0,respawn=0,kind=0;
    return lop_item_field(s->npc,0xf38,&info,sizeof info)&&info&&info==s->info&&
        lop_item_field(info,0x128,&grade,1)&&grade==1&&lop_item_field(info,0x129,&faction,1)&&
        lop_item_field(info,0x12a,&respawn,1)&&respawn==1&&lop_item_field(info,0x20d,&kind,1)&&
        ((kind==1&&faction==6)||(kind==2&&faction==7))&&
        lop_item_field(info,0x12c,&immune,sizeof immune)&&!immune&&
        lop_item_field(s->npc,0x1334,&phase,sizeof phase)&&!phase;
}
static inline bool lop_enemy_anim_component(const LOPEnemyAnimScope *s,void *p,LOPEnemyAnimKind kind) {
    uint32_t flags=0;void *owner=NULL;
    return s->bindings->kind(p,kind)&&
        lop_item_field(p,LOP_STAT_COMPONENT_FLAGS_OFFSET,&flags,sizeof flags)&&
        (flags&((1u<<24)|(1u<<25)))==(1u<<24)&&
        lop_item_field(p,LOP_STAT_COMPONENT_OWNER_OFFSET,&owner,sizeof owner)&&owner==s->npc;
}
static inline bool lop_enemy_anim_weapons(LOPEnemyAnimScope *s,bool capture) {
    const void *data=NULL;int32_t count=-1,capacity=-1;
    if(!lop_item_field(s->manager,0x5d8,&data,sizeof data)||
       !lop_item_field(s->manager,0x5e0,&count,sizeof count)||
       !lop_item_field(s->manager,0x5e4,&capacity,sizeof capacity)||
       count<0||count>LOP_ENEMY_ANIM_MAX_WEAPONS||capacity<count||capacity>64||(!data&&count))return false;
    if(!capture&&(data!=s->weapon_data||count!=s->weapon_count))return false;
    for(int32_t i=0;i<count;i++) {
        MGTUnrealWeakObject weak={-1,0};
        if(!lop_item_field(data,(size_t)i*sizeof weak,&weak,sizeof weak)||weak.index<0||weak.serial<=0)return false;
        if(!capture&&(weak.index!=s->weapons[i].index||weak.serial!=s->weapons[i].serial))return false;
        void *weapon=api.ue.weak_get(&weak);
        if(!weapon||!s->bindings->kind(weapon,LOP_ENEMY_ANIM_WEAPON)||
           !lop_enemy_anim_weak_ok(weak,weapon)||s->bindings->weapon_owner(weapon)!=s->npc||
           !s->bindings->same_world(weapon,s->local.scope.world)||!lop_enemy_anim_weak_ok(weak,weapon))return false;
        if(capture)s->weapons[i]=weak;
    }
    if(capture){s->weapon_data=data;s->weapon_count=count;}
    return true;
}
static inline bool lop_enemy_anim_current(LOPEnemyAnimScope *s) {
    const LOPEnemyAnimBindings *b=s->bindings;
    void *manager=NULL,*mesh=NULL;
    if(!lop_stat_hook_current(&s->local)||atomic_load(&lop_enemy_anim_factor_bits)!=s->factor_bits||
       !lop_enemy_anim_id(s->npc,s->npc_id)||!lop_enemy_anim_id(s->manager,s->manager_id)||
       !lop_enemy_anim_id(s->mesh,s->mesh_id)||!b->kind(s->npc,LOP_ENEMY_ANIM_NPC)||
       !lop_enemy_anim_ordinary(s)||!lop_enemy_anim_component(s,s->manager,LOP_ENEMY_ANIM_ACT_MGR)||
       !lop_enemy_anim_component(s,s->mesh,LOP_ENEMY_ANIM_MESH)||
       !lop_item_field(s->npc,0x900,&manager,sizeof manager)||manager!=s->manager||b->manager(s->npc)!=manager||
       !lop_item_field(s->npc,0x240,&mesh,sizeof mesh)||mesh!=s->mesh||
       s->local.scope.player==s->npc||!b->same_world(s->npc,s->local.scope.world)||
       !b->same_world(s->local.scope.player,s->local.scope.world)||!b->story()||
       !b->enemy(s->npc,s->local.scope.player)||!b->living(s->npc)||b->protected_state(s->npc)||
       !lop_enemy_anim_weapons(s,false))return false;
    // Re-resolve all captured objects after native getter calls. No native
    // method follows the final effect fence in compose_dispatch.
    return lop_enemy_anim_id(s->npc,s->npc_id)&&lop_enemy_anim_id(s->manager,s->manager_id)&&
        lop_enemy_anim_id(s->mesh,s->mesh_id)&&lop_enemy_anim_ordinary(s)&&
        lop_item_field(s->npc,0x900,&manager,sizeof manager)&&manager==s->manager&&
        lop_item_field(s->npc,0x240,&mesh,sizeof mesh)&&mesh==s->mesh&&
        lop_enemy_anim_component(s,s->manager,LOP_ENEMY_ANIM_ACT_MGR)&&
        lop_enemy_anim_component(s,s->mesh,LOP_ENEMY_ANIM_MESH)&&
        lop_stat_hook_current(&s->local)&&atomic_load(&lop_enemy_anim_factor_bits)==s->factor_bits;
}
static inline bool lop_enemy_anim_capture(const LOPEnemyAnimBindings *b,void *manager,float delta,void *npc,
                                          LOPEnemyAnimScope *s) {
    LOPEventOwner owner;
    *s=(LOPEnemyAnimScope){.bindings=b,.npc=npc,.manager=manager,.delta=delta,
                          .factor_bits=atomic_load(&lop_enemy_anim_factor_bits)};
    float factor=lop_enemy_anim_factor_from(s->factor_bits);
    if(!lop_enemy_anim_bindings_ok(b)||!npc||!manager||!isfinite(delta)||delta<=0||
       !lop_enemy_anim_factor_valid(factor)||factor==1||!lop_item_base_scope(&s->local,&owner)||
       npc==owner.player||!b->kind(npc,LOP_ENEMY_ANIM_NPC)||
       !lop_item_field(npc,0x240,&s->mesh,sizeof s->mesh)||!s->mesh||
       !lop_enemy_anim_component(s,manager,LOP_ENEMY_ANIM_ACT_MGR)||
       !lop_enemy_anim_component(s,s->mesh,LOP_ENEMY_ANIM_MESH)||
       !lop_item_field(npc,0xf38,&s->info,sizeof s->info)||!s->info)return false;
    s->npc_id=mgt_unreal_identity(&api.ue,npc);s->manager_id=mgt_unreal_identity(&api.ue,manager);
    s->mesh_id=mgt_unreal_identity(&api.ue,s->mesh);
    return lop_enemy_anim_id(npc,s->npc_id)&&lop_enemy_anim_id(manager,s->manager_id)&&
        lop_enemy_anim_id(s->mesh,s->mesh_id)&&lop_enemy_anim_component(s,manager,LOP_ENEMY_ANIM_ACT_MGR)&&
        lop_enemy_anim_component(s,s->mesh,LOP_ENEMY_ANIM_MESH)&&lop_enemy_anim_weapons(s,true)&&
        lop_enemy_anim_current(s);
}
typedef float (*LOPEnemyAnimOuter)(void *,float,void *);
typedef float (*LOPEnemyAnimCompose)(void *,float,void *);
static inline float lop_enemy_anim_outer_dispatch(LOPEnemyAnimOuter original,const LOPEnemyAnimBindings *b,
                                                  uintptr_t image,uintptr_t lr,void *manager,float delta,void *npc) {
    if(!MGT_MAILBOX_ON_GAME_THREAD())return original(manager,delta,npc);
    LOPEnemyAnimScope s,*previous=lop_enemy_anim_scope;
    // Every nested actor-bearing call masks the parent, including unknown
    // or disabled ones. Never infer admission from an earlier outer call.
    lop_enemy_anim_scope=NULL;
    if(image&&lr>=image&&lr-image==LOP_ENEMY_ANIM_TICK_LR&&
       (atomic_load(&lop_stat_effects)&LOP_ENEMY_ANIM_EFFECT_BIT)&&
       atomic_load(&lop_enemy_anim_factor_bits)!=UINT32_C(0x3f800000)&&
       lop_enemy_anim_capture(b,manager,delta,npc,&s))lop_enemy_anim_scope=&s;
    float native=original(manager,delta,npc);
    lop_enemy_anim_scope=previous;
    return native;
}
static inline float lop_enemy_anim_compose_dispatch(LOPEnemyAnimCompose original,uintptr_t image,uintptr_t lr,
                                                    void *manager,float delta,void *array) {
    LOPEnemyAnimScope *s=MGT_MAILBOX_ON_GAME_THREAD()?lop_enemy_anim_scope:NULL;
    bool candidate=s&&!s->used&&image&&lr>=image&&lr-image==LOP_ENEMY_ANIM_GLOBAL_LR&&
        manager==s->manager&&(uintptr_t)manager<=UINTPTR_MAX-LOP_ENEMY_ANIM_ARRAY_OFFSET&&
        (uintptr_t)array==(uintptr_t)manager+LOP_ENEMY_ANIM_ARRAY_OFFSET&&delta==s->delta;
    if(candidate)s->used=true; // one original composition per admitted actor Tick; nested compose never acquires it
    float native=original(manager,delta,array);
    if(!candidate||!isfinite(native)||native<=0||!lop_enemy_anim_current(s))return native;
    float factor=lop_enemy_anim_factor_from(s->factor_bits),actual=native*factor;
    // Stock outer has a native 1e-5 floor. Do not invent reversed/zero,
    // nonfinite or below-floor rates, and never speed up a stock result.
    if(!lop_enemy_anim_factor_valid(factor)||factor==1||!isfinite(actual)||actual<1e-5f||actual>=native||
       !lop_stat_effect_current(s->local.binding,LOP_ENEMY_ANIM_EFFECT_BIT))return native;
    return actual;
}

#if (defined(__arm64__) || defined(__aarch64__)) && !defined(MGT_LOP_ENEMY_ANIM_FIXTURE)
static uintptr_t lop_enemy_anim_image;
static atomic_bool lop_enemy_anim_outer_installed,lop_enemy_anim_compose_installed;
__attribute__((used)) static uintptr_t lop_enemy_anim_outer_resume,lop_enemy_anim_compose_resume;
static inline bool lop_enemy_anim_partially_installed(void) {
    return atomic_load(&lop_enemy_anim_outer_installed)||atomic_load(&lop_enemy_anim_compose_installed);
}
static inline bool lop_enemy_anim_hooks_ready(void) {
    return atomic_load(&lop_enemy_anim_outer_installed)&&atomic_load(&lop_enemy_anim_compose_installed)&&
        lop_enemy_anim_image&&lop_enemy_anim_image==resident_image&&!process_tainted;
}
static bool lop_enemy_anim_native_kind(void *object,LOPEnemyAnimKind kind) {
    uintptr_t rva=kind==LOP_ENEMY_ANIM_NPC?0x192079c:kind==LOP_ENEMY_ANIM_ACT_MGR?0x17e85e0:
        kind==LOP_ENEMY_ANIM_MESH?0x0cb5f68:kind==LOP_ENEMY_ANIM_WEAPON?0x19bd13c:0;
    return rva&&lop_damage_class(object,rva);
}
static bool lop_enemy_anim_native_story(void){return lop_item_native_story(&lop_item_native_bindings);}
static void *lop_enemy_anim_native_mgr(void *npc){return ((void *(*)(void *))(lop_enemy_anim_image+0x12eec20))(npc);}
static void *lop_enemy_anim_native_weapon_owner(void *weapon){return ((void *(*)(void *))(lop_enemy_anim_image+0x150af24))(weapon);}
static const LOPEnemyAnimBindings lop_enemy_anim_native={lop_enemy_anim_native_kind,lop_enemy_anim_native_story,
    lop_damage_world,lop_damage_enemy,lop_damage_living,lop_damage_protected,
    lop_enemy_anim_native_mgr,lop_enemy_anim_native_weapon_owner};
__attribute__((used,naked,noinline)) static float lop_enemy_anim_outer_trampoline(void *mgr,float delta,void *actor){
    __asm__ volatile(".long 0xd102c3ff\n.long 0x6d032beb\n.long 0x6d0423e9\n.long 0xa9056ffc\n"
        "adrp x16, _lop_enemy_anim_outer_resume@PAGE\nldr x16,[x16,_lop_enemy_anim_outer_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,naked,noinline)) static float lop_enemy_anim_compose_trampoline(void *mgr,float delta,void *array){
    __asm__ volatile(".long 0xd103c3ff\n.long 0x6d0633ed\n.long 0x6d072beb\n.long 0x6d0823e9\n"
        "adrp x16, _lop_enemy_anim_compose_resume@PAGE\nldr x16,[x16,_lop_enemy_anim_compose_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,noinline)) static float lop_enemy_anim_outer_entry(void *manager,float delta,void *actor){
    if(!lop_enemy_anim_hooks_ready())return lop_enemy_anim_outer_trampoline(manager,delta,actor);
    return lop_enemy_anim_outer_dispatch(lop_enemy_anim_outer_trampoline,&lop_enemy_anim_native,lop_enemy_anim_image,
        (uintptr_t)__builtin_return_address(0),manager,delta,actor);
}
__attribute__((used,noinline)) static float lop_enemy_anim_compose_entry(void *manager,float delta,void *array){
    if(!lop_enemy_anim_hooks_ready())return lop_enemy_anim_compose_trampoline(manager,delta,array);
    return lop_enemy_anim_compose_dispatch(lop_enemy_anim_compose_trampoline,lop_enemy_anim_image,
        (uintptr_t)__builtin_return_address(0),manager,delta,array);
}
__attribute__((used)) static int lop_install_enemy_anim_entries(uintptr_t image,uint64_t deadline) {
    if(!MGT_MAILBOX_ON_GAME_THREAD()||!image||image!=resident_image||image>UINTPTR_MAX-0x64c9000||
       (lop_enemy_anim_image&&lop_enemy_anim_image!=image)||!lop_item_bind_native(image))return INSTALL_FAILURE;
    const uint32_t tick[]={0xaa1303e0,0x1e204100,0xaa1403e1,0x940004e1};
    const uint32_t global[]={0x9110c001,0x94000df8,0x1e204008};
    const uint32_t mesh[]={0x5298b588,0x72a6e4e8,0x1e270100,0x1e206908,0xf94007e8,0xbd08a108};
    const uint32_t weapon[]={0x52800021,0x1e204100,0x940a9ac9};
    const uint32_t montage[]={0xaa1303e0,0x1e204120,0xaa1603e1,0x94000d50};
    const uint32_t outer[]={0xd102c3ff,0x6d032beb,0x6d0423e9,0xa9056ffc};
    const uint32_t compose[]={0xd103c3ff,0x6d0633ed,0x6d072beb,0x6d0823e9};
    if(!lop_item_exact_words(image,0x126a9a4,tick,4)||!lop_item_exact_words(image,0x126bd68,global,3)||
       !lop_item_exact_words(image,0x126beb8,mesh,6)||!lop_item_exact_words(image,0x126bf08,weapon,3)||
       !lop_item_exact_words(image,0x126c000,montage,4))return INSTALL_RESTART_REQUIRED;
    lop_enemy_anim_image=image;
    int rc=lop_item_pinned_install(image,LOP_ENEMY_ANIM_OUTER_RVA,outer,(uintptr_t)lop_enemy_anim_outer_entry,
        &lop_enemy_anim_outer_resume,&lop_enemy_anim_outer_installed,deadline);
    if(rc)return rc;
    return lop_item_pinned_install(image,LOP_ENEMY_ANIM_COMPOSE_RVA,compose,(uintptr_t)lop_enemy_anim_compose_entry,
        &lop_enemy_anim_compose_resume,&lop_enemy_anim_compose_installed,deadline);
}
#endif
#endif
