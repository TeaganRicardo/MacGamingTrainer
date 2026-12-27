#ifndef MGT_LOP_DAMAGE_HOOKS_H
#define MGT_LOP_DAMAGE_HOOKS_H

#include <string.h>
#include "LiesOfPDamagePolicy.h"

// Pinned stock FLReceiveDamageResults is 20 bytes, align4: native caller
// supplies hidden x8 result, copies 16 + 4 bytes. Return it unchanged.
typedef struct { uint32_t words[5]; } LOPNativeDamageResult;
_Static_assert(sizeof(LOPNativeDamageResult)==20,"native damage result ABI");
_Static_assert(_Alignof(LOPNativeDamageResult)==4,"native damage result ABI alignment");
typedef LOPNativeDamageResult (*LOPNativeReceive)(void *,const void *);
enum { LOP_DAMAGE_BASE_RVA=0x13d1414, LOP_DAMAGE_PC_BASE_LR=0x157b2dc,
       LOP_DAMAGE_NPC_BASE_LR=0x1529824, LOP_DAMAGE_FINAL_LR=0x13d1ae8,
       LOP_DAMAGE_NPC_PRE_REGAIN_LR=0x15297dc };

typedef struct {
    void *received_actor,*attacker,*context_attacker,*context_victim;
    uint64_t skill,context_skill,row_skill;
    uint8_t flags,skill_type,grade,npc_kind,npc_faction,respawn;
    uint16_t processed_guard;
    uint64_t npc_phase,npc_immune;
    bool protected_state;
} LOPOrdinaryHitWitness;

// Accept the proven native nonfatal weapon/arm/character/projectile hit
// path, regardless of NPC grade / respawn / faction metadata. Hostility
// and exact local ownership are independently established by the current
// damage policy. Native active protection and HP/death clamps still apply.
static inline bool lop_damage_native_ordinary(LOPOrdinaryHitWitness w) {
    if(!w.received_actor || !w.attacker || w.attacker==w.received_actor ||
       w.context_attacker!=w.attacker || w.context_victim!=w.received_actor || (w.processed_guard&0x78u) ||
       !w.skill || w.skill!=w.context_skill || w.skill!=w.row_skill || (w.flags&0x0fu) ||
       w.protected_state)return false;
    switch(w.skill_type) {
        case 1:case 2:case 3:case 5:case 7:case 8:case 9:case 13:return true;
        default:return false; // fatal/fatal end/dynamic volume/unknown
    }
}
// KeepHealth preserves an actual positive HP debit at the exact inner
// ConsumeStat call. It does not change native hit admission, hit reactions
// or death state. Known guard, skipUI, falling and regain-block flags are
// not death proofs; neither are guard break/reflect, invincibility bypass,
// static NPC metadata or an enemy category.
static inline bool lop_damage_native_health_hit(LOPOrdinaryHitWitness w){
    if(!w.received_actor||!w.attacker||w.context_attacker!=w.attacker||
       w.context_victim!=w.received_actor||!w.skill||w.skill!=w.context_skill||
       w.skill!=w.row_skill||(w.processed_guard&0x3u))return false;
    // Only independently proven direct-hit settlement routes here.
    // Actorless script death / KillZone and unknown skill paths must not
    // borrow a health ticket merely because their inner debit LR is shared.
    switch(w.skill_type){
        case 1:case 2:case 3:case 5:case 7:case 8:case 9:case 13:return true;
        default:return false;
    }
}
// The native ReceiveDamage final path loads receiver+ee0 into
// ConsumeStat's exception parameter. Nonzero keeps HP >=1 on the native
// exception path; the normal path clamps at zero. Both native stat
// calculation paths refuse with component+180 set. Never bypass either.
static inline bool lop_damage_native_defeat_possible(LOPOrdinaryHitWitness w,bool outgoing,
    uint64_t npc_code,uint8_t native_floor,uint8_t stat_blocked) {
    return outgoing&&npc_code&&!native_floor&&!stat_blocked&&lop_damage_native_ordinary(w);
}
static inline bool lop_damage_native_base_call(uintptr_t image,uintptr_t lr,bool npc) {
    return image && lr>=image && lr-image==(npc?LOP_DAMAGE_NPC_BASE_LR:LOP_DAMAGE_PC_BASE_LR);
}
static inline bool lop_damage_native_final_call(uintptr_t image,uintptr_t lr) {
    return image && lr>=image && lr-image==LOP_DAMAGE_FINAL_LR;
}
// Actorless health is not a broad ReceiveDamage/ConsumeStat caller allowlist.
// A separately verified PC virtual-entry source owns one exact
// DamageVolume/landing parameter packet through its native base call.
typedef struct {
    int32_t weak_index,weak_serial,amount;
    void *attacker,*component;
    uint64_t cause;
    uint8_t flags;
} LOPHealthActorlessParams;
static inline bool lop_health_actorless_shape(LOPHealthActorlessParams p){
    return p.weak_index==-1&&!p.weak_serial&&p.amount>0&&!p.attacker&&!p.component&&
        (uint32_t)p.cause&&((p.flags&0x0fu)==0||(p.flags&0x0fu)==4);
}
static inline bool lop_health_actorless_same(LOPHealthActorlessParams a,LOPHealthActorlessParams b){
    return lop_health_actorless_shape(a)&&lop_health_actorless_shape(b)&&
        a.amount==b.amount&&a.cause==b.cause&&(a.flags&0x0fu)==(b.flags&0x0fu);
}
static inline bool lop_health_actorless_claim_base(bool *claimed,uintptr_t image,uintptr_t lr,
    void *expected_actor,const void *expected_params,void *actor,const void *params){
    if(!claimed||*claimed||!actor||!params||actor!=expected_actor||params!=expected_params||
       !lop_damage_native_base_call(image,lr,false))return false;
    *claimed=true;return true;
}

// The stock BP_HitProcComponent default soft class path is
// /Game/Blueprints/BP_HitProcContext.BP_HitProcContext_C. Its native
// BeginPlay loads that class, verifies ULHitProcContext inheritance, and
// constructs the actual cached context (+128); the native class is the
// fallback. Admit those exact two live classes, not arbitrary derivatives.
static inline bool lop_damage_context_class_allowed(bool native_base,bool exact_native,
    bool generated_metaclass,bool package_class,bool live_identity,
    uint64_t class_name,uint64_t expected_class,uint64_t package_name,uint64_t expected_package) {
    return native_base&&live_identity&&(exact_native||
        (generated_metaclass&&package_class&&expected_class&&expected_package&&
         class_name==expected_class&&package_name==expected_package));
}

#if !defined(MGT_LOP_DAMAGE_ADAPTER_FIXTURE)
static inline LOPNativeDamageResult lop_health_direct_invoke(LOPHealthSourceTicket *ticket,
    LOPNativeReceive original,void *actor,const void *params){
    LOPHealthSourceTicket *prior=lop_health_source;lop_health_source=ticket;
    LOPNativeDamageResult result=original(actor,params);
    lop_health_source=prior;return result;
}
#endif

#if !defined(MGT_LOP_DAMAGE_ADAPTER_FIXTURE) && (defined(__arm64__) || defined(__aarch64__))
enum { LOP_DAMAGE_PC_VPTR=0x585e340, LOP_DAMAGE_NPC_VPTR=0x585b498,
       LOP_DAMAGE_PC_ORIGINAL=0x157b1b8, LOP_DAMAGE_NPC_ORIGINAL=0x13d073c };
typedef struct {
    LOPStatHookScope local;
    void *actor,*attacker,*instigator,*npc,*context;
    const void *params,*row,*npc_info;
    uint64_t actor_id,attacker_id,instigator_id,npc_id,context_id;
    uint32_t attack_bits,defense_bits;
    bool one_hit;
    void *defeat_component,*defeat_list;
    uint64_t defeat_component_id,defeat_list_id,defeat_npc_code;
    int32_t defeat_hp,defeat_max;
    bool defeat_hp_captured;
    LOPOrdinaryHitWitness witness;
} LOPNativeDamageScope;
static LOPNativeDamageScope *lop_damage_context; // only during the exact native game-thread original
static uintptr_t lop_damage_image;
static bool lop_damage_base_installed,lop_damage_slots_installed;
__attribute__((used)) static uintptr_t lop_damage_resume;
static LOPDamageOriginal lop_damage_pc_original,lop_damage_npc_original;
static atomic_uint_least32_t lop_damage_attack_bits=ATOMIC_VAR_INIT(UINT32_C(0x3f800000));
static atomic_uint_least32_t lop_damage_defense_bits=ATOMIC_VAR_INIT(UINT32_C(0x3f800000));
static atomic_bool lop_damage_one_hit=ATOMIC_VAR_INIT(false);

static inline uintptr_t lop_damage_bound_image(void) {
    return resident_image&&(!lop_damage_image||lop_damage_image==resident_image)?resident_image:0;
}
static inline bool lop_damage_hook_ready(void) {
    return lop_damage_base_installed&&lop_damage_slots_installed&&lop_damage_image&&
        lop_damage_bound_image()&&!process_tainted;
}
static inline void lop_damage_clear(void) {
    atomic_store(&lop_damage_attack_bits,UINT32_C(0x3f800000));
    atomic_store(&lop_damage_defense_bits,UINT32_C(0x3f800000));
    atomic_store(&lop_damage_one_hit,false);
}
static inline bool lop_damage_set_factors(float attack,float defense) {
    if(!lop_damage_factor_valid(attack)||!lop_damage_factor_valid(defense)||
       ((attack!=1||defense!=1)&&!lop_damage_hook_ready()))return false;
    uint32_t a,d;memcpy(&a,&attack,4);memcpy(&d,&defense,4);
    atomic_store(&lop_damage_attack_bits,a);atomic_store(&lop_damage_defense_bits,d);return true;
}
static inline bool lop_damage_set_one_hit(bool enabled) {
    if(enabled&&!lop_damage_hook_ready())return false;
    atomic_store(&lop_damage_one_hit,enabled);return true;
}
static inline bool lop_damage_one_hit_enabled(void) {return atomic_load(&lop_damage_one_hit);}

static bool lop_damage_read(const void *base,size_t off,void *value,size_t size) {
    return base&&(uintptr_t)base<=UINTPTR_MAX-off&&size<=UINTPTR_MAX-((uintptr_t)base+off)&&
        readSelf((uintptr_t)base+off,value,size);
}
static bool lop_damage_class(void *obj,uintptr_t cls) {
    uintptr_t image=lop_damage_bound_image(),header=0,raw_class=0,class_header=0;
    if(!image || !lop_damage_read(obj,0,&header,sizeof header)||!header||
       !lop_damage_read(obj,0x10,&raw_class,sizeof raw_class)||!raw_class||
       !lop_damage_read((const void*)raw_class,0,&class_header,sizeof class_header)||!class_header||
       !mgt_unreal_identity(&api.ue,obj))return false;
    void *actual=api.ue.get_class(obj),*expected=((void *(*)(void))(image+cls))();
    return (uintptr_t)actual==raw_class&&expected&&api.ue.is_child(actual,expected);
}
static bool lop_damage_context_class(void *context) {
    uintptr_t image=lop_damage_bound_image();
    if(!image||!lop_damage_class(context,0x18cdc44))return false;
    void *actual=api.ue.get_class(context),*native=((void *(*)(void))(image+0x18cdc44))();
    if(!actual||!native)return false;
    if(actual==native)return lop_damage_context_class_allowed(true,true,false,false,true,0,0,0,0);
    // A generated class is obtained from this already verified live
    // context, never from a name search or arbitrary external pointer.
    uint64_t class_name=0,package_name=0;
    void *package=NULL;
    if(!lop_damage_read(actual,0x18,&class_name,sizeof class_name)||
       !lop_damage_read(actual,0x20,&package,sizeof package)||
       !lop_structural_class(&api,actual,0x3eec63c)|| // UBlueprintGeneratedClass
       !lop_structural_class(&api,package,0x1db7550)|| // UPackage
       !lop_damage_read(package,0x18,&package_name,sizeof package_name))return false;
    static uint64_t expected_class,expected_package;
    if(!expected_class||!expected_package) {
        uint64_t cls=0,pkg=0;
        void (*find)(uint64_t*,const char*,uint32_t)=(void (*)(uint64_t*,const char*,uint32_t))(image+0x1c40c60);
        find(&cls,"BP_HitProcContext_C",0);find(&pkg,"/Game/Blueprints/BP_HitProcContext",0); // Find, not insert
        if(!cls||!pkg)return false;
        expected_class=cls;expected_package=pkg;
    }
    return lop_damage_context_class_allowed(api.ue.is_child(actual,native),false,true,true,
        mgt_unreal_identity(&api.ue,context)!=0&&api.ue.get_class(context)==actual,
        class_name,expected_class,package_name,expected_package);
}
static bool lop_damage_character(void *actor) {return lop_damage_class(actor,0x1829da0);}
static bool lop_damage_npc(void *actor) {return lop_damage_class(actor,0x192079c);}
static bool lop_damage_projectile(void *actor) {return lop_damage_class(actor,0x196d60c);}
static void *lop_damage_projectile_owner(void *actor) {
    void *owner=NULL;
    return lop_damage_projectile(actor)&&lop_damage_read(actor,0x208,&owner,sizeof owner)&&
        lop_damage_character(owner)?owner:NULL;
}
static bool lop_damage_world(void *actor,void *world) {
    uintptr_t image=lop_damage_bound_image();
    return image&&actor&&world&&((void *(*)(void *))(image+0x35edecc))(actor)==world;
}
static bool lop_damage_actor_component(void *actor,void *component,uintptr_t cls) {
    uint32_t flags=0;void *owner=NULL;
    if(cls==0x17ea3c8)return lop_stock_act_manager(actor,component);
    return lop_structural_class(&api,component,cls)&&
        lop_damage_read(component,LOP_STAT_COMPONENT_FLAGS_OFFSET,&flags,sizeof flags)&&
        lop_damage_read(component,LOP_STAT_COMPONENT_OWNER_OFFSET,&owner,sizeof owner)&&owner==actor&&
        (flags&((1u<<24)|(1u<<25)))==(1u<<24);
}
static bool lop_damage_hp(void *actor,int32_t *hp,int32_t *maximum) {
    void *component=NULL,*list=NULL;MGTUnrealWeakObject weak={-1,0};
    if(!hp||!maximum||!lop_damage_character(actor)||api.stats.is_dead(actor)||
       !lop_damage_read(actor,LOP_PAWN_STAT_COMPONENT_OFFSET,&component,sizeof component)||
       !lop_damage_actor_component(actor,component,0x19acdd4)||
       !lop_damage_read(component,0xb0,&weak,sizeof weak)||weak.index<0||!weak.serial||
       api.ue.weak_get(&weak)!=actor||api.stats.stat_component(actor)!=component||
       !lop_damage_read(component,LOP_STAT_COMPONENT_LIST_OFFSET,&list,sizeof list)||
       !lop_structural_class(&api,list,0x19ac364))return false;
    LOPStatValue current;LOPStatsOwner owner={component,list};
    uint64_t actor_id=mgt_unreal_identity(&api.ue,actor),component_id=mgt_unreal_identity(&api.ue,component),
        list_id=mgt_unreal_identity(&api.ue,list);
    if(!actor_id||!component_id||!list_id||!lop_stats_sample_one(&api.stats,owner,0,&current))return false;
    void *final_component=NULL,*final_list=NULL;
    MGTUnrealWeakObject wa={(int32_t)(uint32_t)actor_id,(int32_t)(actor_id>>32)},
        wc={(int32_t)(uint32_t)component_id,(int32_t)(component_id>>32)},
        wl={(int32_t)(uint32_t)list_id,(int32_t)(list_id>>32)};
    if(api.ue.weak_get(&wa)!=actor||api.ue.weak_get(&wc)!=component||api.ue.weak_get(&wl)!=list||
       !lop_damage_read(actor,LOP_PAWN_STAT_COMPONENT_OFFSET,&final_component,sizeof final_component)||
       final_component!=component||!lop_damage_actor_component(actor,component,0x19acdd4)||
       !lop_damage_read(component,LOP_STAT_COMPONENT_LIST_OFFSET,&final_list,sizeof final_list)||
       final_list!=list||api.stats.is_dead(actor))return false;
    *hp=current.current;*maximum=current.maximum;return true;
}
static bool lop_damage_living(void *actor) {
    int32_t hp,maximum;return lop_damage_hp(actor,&hp,&maximum);
}
static bool lop_damage_enemy(void *a,void *b) {
    uintptr_t image=lop_damage_bound_image();
    return image&&((bool (*)(void *,void *))(image+0x1322948))(a,b);
}
static bool lop_damage_protected(void *actor) {
    uintptr_t image=lop_damage_bound_image();
    if(!image||!actor)return true;
    void *act=((void *(*)(void *))(image+0x12eec20))(actor);
    if(!lop_damage_actor_component(actor,act,0x17ea3c8))return true;
    const uintptr_t states[]={0x66150a0,0x66151c8,0x66151d8,0x6614f10,0x66154d8,0x66154e0};
    for(unsigned i=0;i<sizeof states/sizeof states[0];++i) {
        uint64_t name=0;
        if(!readSelf(image+states[i],&name,sizeof name)||!name||
           ((bool (*)(void *,uint64_t))(image+0x124729c))(act,name))return true;
    }
    return false;
}
static bool lop_damage_read_witness_for(LOPNativeDamageScope *scope,LOPOrdinaryHitWitness *w,bool health) {
    MGTUnrealWeakObject weak={-1,0};
    const void *row=NULL,*npc_info=NULL;
    *w=(LOPOrdinaryHitWitness){.received_actor=scope->actor};
    if(!lop_damage_read(scope->params,0,&weak,sizeof weak)||weak.index<0||!weak.serial||
       api.ue.weak_get(&weak)!=scope->context||
       !lop_damage_context_class(scope->context)||
       !lop_damage_read(scope->params,0x10,&w->attacker,sizeof w->attacker)||
       !lop_damage_read(scope->params,0x18,&w->skill,sizeof w->skill)||
       !lop_damage_read(scope->params,0xc8,&w->flags,sizeof w->flags)||
       !lop_damage_read(scope->context,0x28,&w->context_attacker,sizeof w->context_attacker)||
       !lop_damage_read(scope->context,0x30,&w->context_victim,sizeof w->context_victim)||
       !lop_damage_read(scope->context,0x2d8,&w->context_skill,sizeof w->context_skill)||
       // The actual hit-context reflected SetBit writers at 18cdbc4,d4,e4,f4
       // set GuardSucceed/PerfectGuardSucceed/GuardBreak/GuardReflect here.
       // Params bIsGuarding alone is not a complete negative guard proof.
       !lop_damage_read(scope->context,0x800,&w->processed_guard,sizeof w->processed_guard)||
       !lop_damage_read(scope->context,0x2e0,&row,sizeof row)||row!=scope->row||
       !lop_damage_read(row,0x28,&w->row_skill,sizeof w->row_skill)||
       !lop_damage_read(row,0x30,&w->skill_type,sizeof w->skill_type)||
       w->attacker!=scope->attacker)return false;
    if(health)return lop_damage_native_health_hit(*w);
    if(!lop_damage_read(scope->npc,0xf38,&npc_info,sizeof npc_info)||npc_info!=scope->npc_info)return false;
    // Native damage protections belong to the actual receiver. An
    // invulnerable attacker can still deliver a valid positive hit.
    w->protected_state=lop_damage_protected(scope->actor);
    return lop_damage_native_ordinary(*w);
}
static bool lop_damage_read_witness(LOPNativeDamageScope *scope,LOPOrdinaryHitWitness *w){
    return lop_damage_read_witness_for(scope,w,false);
}
// Captured UE weak identity decodes without weak-assigning a stale
// pointer after a reentrant native delegate. Verify current lifetime first.
static bool lop_damage_identity_current(void *object,uint64_t id) {
    MGTUnrealWeakObject weak={(int32_t)(uint32_t)id,(int32_t)(id>>32)};
    return object&&id&&weak.index>=0&&weak.serial&&api.ue.weak_get(&weak)==object;
}
// Additional current transition states, independently pinned in the
// invulnerability adapter. Historical death records are not admission:
// the actual same-turn positive hit witness excludes actorless scripts.
static bool lop_health_no_transition(void *actor){
    uintptr_t image=lop_damage_bound_image();
    if(!image||!actor)return false;
    void *manager=((void *(*)(void *))(image+0x12eec20))(actor);
    if(!lop_stock_act_manager(actor,manager))return false;
    // Dying / TransitAnimation_Dead are actual death transitions.
    // Grab, grabbed and fatal-attack animation categories alone are not.
    const uintptr_t states[]={0x6615078,0x66151c0};
    for(unsigned i=0;i<sizeof states/sizeof states[0];++i){
        uint64_t state=0;if(!readSelf(image+states[i],&state,8)||!state||
            ((bool(*)(void*,uint64_t))(image+0x124729c))(manager,state))return false;
    }
    return lop_stock_act_manager(actor,manager)&&!api.stats.is_dead(actor);
}
typedef struct {
    LOPStatHookScope local;
    void *actor;
    const void *params;
    uint64_t actor_id,generation;
    LOPHealthActorlessParams expected;
    bool base_claimed;
} LOPHealthActorlessScope;
static LOPHealthActorlessScope *lop_health_actorless_active; // synchronous PC entry only
static inline bool lop_health_actorless_read(const void *params,LOPHealthActorlessParams *p){
    *p=(LOPHealthActorlessParams){0};
    return lop_damage_read(params,0,&p->weak_index,4)&&lop_damage_read(params,4,&p->weak_serial,4)&&
        lop_damage_read(params,8,&p->amount,4)&&lop_damage_read(params,0x10,&p->attacker,sizeof p->attacker)&&
        lop_damage_read(params,0x18,&p->cause,8)&&lop_damage_read(params,0x20,&p->component,sizeof p->component)&&
        lop_damage_read(params,0xc8,&p->flags,1)&&lop_health_actorless_shape(*p);
}
static inline bool lop_health_actorless_source_current(LOPHealthActorlessScope *s){
    LOPHealthActorlessParams now;LOPStatValue hp;uintptr_t vptr=0;
    return s&&s->generation!=UINT64_MAX&&s->generation==lop_health_source_generation&&
        lop_damage_hook_ready()&&lop_stat_hook_current(&s->local)&&s->actor==s->local.scope.player&&
        lop_damage_identity_current(s->actor,s->actor_id)&&
        lop_damage_read(s->actor,0,&vptr,sizeof vptr)&&vptr==lop_damage_image+LOP_DAMAGE_PC_VPTR&&
        lop_health_actorless_read(s->params,&now)&&lop_health_actorless_same(s->expected,now)&&
        lop_health_no_transition(s->actor)&&
        lop_stats_sample_one(&api.stats,s->local.scope.stat_owner,0,&hp)&&
        lop_stat_hook_current(&s->local)&&s->generation==lop_health_source_generation&&
        lop_stat_effect_current(s->local.binding,LOP_EFFECT_KEEP_HEALTH);
}
static bool lop_health_actorless_current(void *raw){
    LOPHealthActorlessScope *s=raw;
    return s&&s->base_claimed&&lop_health_actorless_source_current(s);
}
// Shared finite stack and claim mechanics; only the UE-facing source
// proof is supplied by the caller. Runtime fixtures exercise these exact
// functions and the real downstream ConsumeStat dispatcher.
static inline LOPNativeDamageResult lop_health_actorless_stack_invoke(LOPNativeReceive original,void *actor,
    const void *params,LOPHealthActorlessScope *source){
    LOPHealthActorlessScope *prior=lop_health_actorless_active;
    lop_health_actorless_active=source;
    LOPNativeDamageResult result=original(actor,params);
    lop_health_actorless_active=prior;
    return result;
}
static inline LOPHealthSourceTicket *lop_health_actorless_admit_base(LOPHealthActorlessScope *source,uintptr_t image,
    uintptr_t lr,void *actor,const void *params,LOPOwnerFence current,LOPHealthSourceTicket *ticket){
    if(!source||!ticket||!lop_health_actorless_claim_base(&source->base_claimed,image,lr,source->actor,
          source->params,actor,params)||!current.current||!lop_owner_current(current))return NULL;
    *ticket=lop_health_source_ticket(&source->local,0x13d1c00,source->generation,current);
    return ticket;
}
// Called for EVERY PC virtual entry invocation. verified_source is only
// supplied by the exact native DamageVolume/landing LR+cause validator.
// Original executes once; an unrelated/nested original cannot borrow a
// parent's actorless witness even if it reaches the same inner debit LR.
static inline LOPNativeDamageResult lop_health_actorless_invoke(LOPNativeReceive original,void *actor,
    const void *params,bool verified_source){
    if(!MGT_MAILBOX_ON_GAME_THREAD())return original(actor,params);
    LOPHealthActorlessScope s,*prior=lop_health_actorless_active;
    lop_health_actorless_active=NULL;
    if(verified_source&&actor&&params&&lop_damage_hook_ready()&&
       (atomic_load(&lop_stat_effects)&LOP_EFFECT_KEEP_HEALTH)){
        LOPEventOwner owner;void *component=NULL;
        s=(LOPHealthActorlessScope){.actor=actor,.params=params,.generation=lop_health_source_generation};
        if(lop_health_actorless_read(params,&s.expected)&&
           (s.actor_id=mgt_unreal_identity(&api.ue,actor))&&
           lop_damage_read(actor,LOP_PAWN_STAT_COMPONENT_OFFSET,&component,sizeof component)&&
           lop_stat_hook_scope(&s.local,component,&owner)&&owner.player==actor&&
           lop_health_actorless_source_current(&s))lop_health_actorless_active=&s;
    }
    LOPNativeDamageResult result=lop_health_actorless_stack_invoke(original,actor,params,lop_health_actorless_active);
    lop_health_actorless_active=prior;
    return result;
}
static bool lop_damage_scope_current_for(LOPNativeDamageScope *s,bool health) {
    if(!lop_stat_hook_current(&s->local)||
       (!health&&(atomic_load(&lop_damage_attack_bits)!=s->attack_bits||
       atomic_load(&lop_damage_defense_bits)!=s->defense_bits||
       lop_damage_one_hit_enabled()!=s->one_hit))||
       !lop_damage_identity_current(s->actor,s->actor_id)||
       !lop_damage_identity_current(s->attacker,s->attacker_id)||
       !lop_damage_identity_current(s->instigator,s->instigator_id)||
       (!health&&!lop_damage_identity_current(s->npc,s->npc_id))||
       !lop_damage_identity_current(s->context,s->context_id))return false;
    void *world=s->local.scope.world;
    if(!lop_damage_world(s->actor,world)||!lop_damage_world(s->attacker,world)||
       !lop_damage_world(s->instigator,world))return false;
    void *source=lop_damage_character(s->attacker)?s->attacker:lop_damage_projectile_owner(s->attacker);
    if(source!=s->instigator)return false;
    LOPOrdinaryHitWitness now;
    if(!lop_damage_read_witness_for(s,&now,health)||now.skill!=s->witness.skill||
       now.skill_type!=s->witness.skill_type||!lop_stat_hook_current(&s->local))return false;
    if(health){
        // Source identity is required, not hostility, source grade or an
        // alive character at the other end of a still-live projectile.
        return s->actor==s->local.scope.player&&
            (now.flags&0x0fu)==(s->witness.flags&0x0fu)&&
            lop_health_no_transition(s->actor)&&
            lop_stat_hook_current(&s->local)&&lop_stat_effect_current(s->local.binding,LOP_EFFECT_KEEP_HEALTH);
    }
    return atomic_load(&lop_damage_attack_bits)==s->attack_bits&&atomic_load(&lop_damage_defense_bits)==s->defense_bits&&
        lop_damage_one_hit_enabled()==s->one_hit;
}
static bool lop_damage_scope_current(void *raw){return lop_damage_scope_current_for(raw,false);}
static bool lop_damage_health_current(void *raw){return lop_damage_scope_current_for(raw,true);}
static bool lop_damage_capture_for(void *actor,const void *params,uintptr_t lr,LOPNativeDamageScope *scope,bool health) {
    if(!actor||!params||!lop_damage_hook_ready())return false;
    uintptr_t image=lop_damage_image,vptr=0;
    if(!lop_damage_read(actor,0,&vptr,sizeof vptr))return false;
    bool npc=vptr==image+LOP_DAMAGE_NPC_VPTR;
    if(!npc&&vptr!=image+LOP_DAMAGE_PC_VPTR)return false;
    if(!lop_damage_native_base_call(image,lr,npc)||
       (health&&(npc||!(atomic_load(&lop_stat_effects)&LOP_EFFECT_KEEP_HEALTH))))return false;
    *scope=(LOPNativeDamageScope){.actor=actor,.params=params,
        .attack_bits=atomic_load(&lop_damage_attack_bits),.defense_bits=atomic_load(&lop_damage_defense_bits),
        .one_hit=lop_damage_one_hit_enabled()};
    if(!health&&scope->attack_bits==UINT32_C(0x3f800000)&&scope->defense_bits==UINT32_C(0x3f800000)&&
       (!scope->one_hit||!npc))return false;
    // For KeepHealth the exact inner ConsumeStat call proves the actual
    // positive debit. Do not use the precursor amount as a debit verdict.
    void *local=mgt_unreal_player(&api.ue,mgt_unreal_world(&api.ue),api.stats.player_class);
    LOPEventOwner owner;
    if(!local||!lop_stat_hook_scope(&scope->local,api.stats.stat_component(local),&owner))return false;
    if(!lop_damage_read(params,0x10,&scope->attacker,sizeof scope->attacker)||!scope->attacker)return false;
    scope->instigator=lop_damage_character(scope->attacker)?scope->attacker:
        lop_damage_projectile_owner(scope->attacker);
    if(!scope->instigator||!lop_damage_character(actor))return false;
    if(health){if(actor!=local)return false;}
    else if(scope->instigator==actor)return false;
    else if(npc&&scope->instigator==local&&lop_damage_npc(actor))scope->npc=actor;
    else if(!npc&&actor==local&&lop_damage_npc(scope->instigator))scope->npc=scope->instigator;
    else return false;
    MGTUnrealWeakObject weak={-1,0};
    if(!lop_damage_read(params,0,&weak,sizeof weak)||weak.index<0||!weak.serial)return false;
    scope->context=api.ue.weak_get(&weak);
    if(!lop_damage_context_class(scope->context)||
       !lop_damage_read(scope->context,0x2e0,&scope->row,sizeof scope->row)||!scope->row||
       (!health&&(!lop_damage_read(scope->npc,0xf38,&scope->npc_info,sizeof scope->npc_info)||!scope->npc_info)))return false;
    scope->actor_id=mgt_unreal_identity(&api.ue,actor);
    scope->attacker_id=mgt_unreal_identity(&api.ue,scope->attacker);
    scope->instigator_id=mgt_unreal_identity(&api.ue,scope->instigator);
    if(!health)scope->npc_id=mgt_unreal_identity(&api.ue,scope->npc);
    scope->context_id=mgt_unreal_identity(&api.ue,scope->context);
    if(!scope->actor_id||!scope->attacker_id||!scope->instigator_id||(!health&&!scope->npc_id)||!scope->context_id||
       !lop_damage_read_witness_for(scope,&scope->witness,health))return false;
    return lop_damage_scope_current_for(scope,health);
}
static bool lop_damage_capture(void *actor,const void *params,uintptr_t lr,LOPNativeDamageScope *scope){
    return lop_damage_capture_for(actor,params,lr,scope,false);
}
static bool lop_damage_ordinary_context(void *attacker,void *source,void *victim) {
    LOPNativeDamageScope *s=lop_damage_context;
    return s&&s->attacker==attacker&&s->instigator==source&&s->actor==victim&&lop_damage_scope_current(s);
}
// Only the actual currently settling outgoing positive ordinary hit may
// obtain a defeat witness. The game's own scripted/phase HP floor is
// already applied before the final Modifier and will be read again by
// native ConsumeStat after the original returns. We never clear it.
static bool lop_damage_defeat_context(void *attacker,void *source,void *victim) {
    LOPNativeDamageScope *s=lop_damage_context;
    if(!s||!s->one_hit||s->attacker!=attacker||s->instigator!=source||s->actor!=victim||
       s->npc!=victim||source!=s->local.scope.player||!lop_damage_scope_current(s))return false;
    LOPOrdinaryHitWitness current;
    void *component=NULL,*list=NULL;MGTUnrealWeakObject weak={-1,0};
    uint8_t floor=1,blocked=1;uint64_t code=0;
    if(!lop_damage_read_witness(s,&current)||
       !lop_damage_read(victim,0xee0,&floor,sizeof floor)||floor||
       !lop_damage_read(s->npc_info,0x98,&code,sizeof code)||!code||
       !lop_damage_read(victim,LOP_PAWN_STAT_COMPONENT_OFFSET,&component,sizeof component)||
       !lop_damage_actor_component(victim,component,0x19acdd4)||api.stats.stat_component(victim)!=component||
       !lop_damage_read(component,0xb0,&weak,sizeof weak)||weak.index<0||!weak.serial||api.ue.weak_get(&weak)!=victim||
       !lop_damage_read(component,0x180,&blocked,sizeof blocked)||
       !lop_damage_read(component,LOP_STAT_COMPONENT_LIST_OFFSET,&list,sizeof list)||!lop_structural_class(&api,list,0x19ac364)||
       !lop_damage_native_defeat_possible(current,true,code,floor,blocked))return false;
    if(!s->defeat_component_id) {
        uint64_t ci=mgt_unreal_identity(&api.ue,component),li=mgt_unreal_identity(&api.ue,list);
        if(!ci||!li)return false;
        s->defeat_component=component;s->defeat_list=list;
        s->defeat_component_id=ci;s->defeat_list_id=li;s->defeat_npc_code=code;
    }
    if(s->defeat_component!=component||s->defeat_list!=list||s->defeat_npc_code!=code||
       !lop_damage_identity_current(component,s->defeat_component_id)||!lop_damage_identity_current(list,s->defeat_list_id)||
       !lop_damage_enemy(source,victim)||!lop_damage_scope_current(s))return false;
    // Recheck the protected floor and blocked stat after all other native
    // lookups, not just a previously captured hit witness.
    void *final_component=NULL,*final_list=NULL;uint64_t final_code=0;
    return lop_damage_read(victim,LOP_PAWN_STAT_COMPONENT_OFFSET,&final_component,sizeof final_component)&&final_component==component&&
        lop_damage_read(component,LOP_STAT_COMPONENT_LIST_OFFSET,&final_list,sizeof final_list)&&final_list==list&&
        lop_damage_read(s->npc_info,0x98,&final_code,sizeof final_code)&&final_code==s->defeat_npc_code&&
        lop_damage_read(victim,0xee0,&floor,sizeof floor)&&!floor&&
        lop_damage_read(component,0x180,&blocked,sizeof blocked)&&!blocked&&
        lop_damage_identity_current(component,s->defeat_component_id)&&
        lop_damage_identity_current(list,s->defeat_list_id);
}
static bool lop_damage_defeat_hp(void *victim,int32_t *hp,int32_t *maximum) {
    LOPNativeDamageScope *s=lop_damage_context;
    if(!s||s->actor!=victim||!hp||!maximum||!lop_damage_defeat_context(s->attacker,s->instigator,victim)||
       !lop_damage_hp(victim,hp,maximum)||*hp<=0||*hp>*maximum||
       !lop_damage_defeat_context(s->attacker,s->instigator,victim))return false;
    if(!s->defeat_hp_captured) {
        s->defeat_hp=*hp;s->defeat_max=*maximum;s->defeat_hp_captured=true;
    }
    return *hp==s->defeat_hp&&*maximum==s->defeat_max;
}
static const LOPDamagePolicyAPI lop_native_damage_policy={
    lop_damage_character,lop_damage_npc,lop_damage_projectile,lop_damage_projectile_owner,
    lop_damage_living,lop_damage_enemy,lop_damage_ordinary_context,
    lop_damage_defeat_context,lop_damage_defeat_hp
};
__attribute__((used,naked,noinline)) static LOPNativeDamageResult lop_damage_receive_trampoline(void *actor,const void *params) {
    __asm__ volatile(".long 0xd104c3ff\n" ".long 0xa90d6ffc\n" ".long 0xa90e67fa\n" ".long 0xa90f5ff8\n"
                     "adrp x16, _lop_damage_resume@PAGE\n" "ldr x16, [x16, _lop_damage_resume@PAGEOFF]\n" "br x16\n");
}
__attribute__((used,noinline)) static LOPNativeDamageResult lop_damage_receive_entry(void *actor,const void *params) {
    if(!MGT_MAILBOX_ON_GAME_THREAD())return lop_damage_receive_trampoline(actor,params);
    LOPNativeDamageScope current,health,*prior=lop_damage_context;
    LOPHealthSourceTicket ticket,*old_health=lop_health_source,*admission=NULL;
    LOPHealthActorlessScope *actorless=lop_health_actorless_active;
    const uintptr_t lr=(uintptr_t)__builtin_return_address(0);
    const uint64_t generation=lop_health_source_generation;
    // A nested unrelated ReceiveDamage must not inherit any prior scope.
    lop_damage_context=NULL;lop_health_source=NULL;lop_health_actorless_active=NULL;
    admission=lop_health_actorless_admit_base(actorless,lop_damage_image,lr,actor,params,
        (LOPOwnerFence){lop_health_actorless_current,actorless},&ticket);
    if(!admission&&lop_damage_capture_for(actor,params,lr,&health,true)){
        ticket=lop_health_source_ticket(&health.local,0x13d1c00,generation,(LOPOwnerFence){lop_damage_health_current,&health});
        admission=&ticket;
    }
    if(lop_damage_capture(actor,params,lr,&current))lop_damage_context=&current;
    LOPNativeDamageResult original=lop_health_direct_invoke(admission,lop_damage_receive_trampoline,actor,params);
    lop_damage_context=prior;lop_health_source=old_health;lop_health_actorless_active=actorless;
    return original; // exact original sret, no post-hit write
}
static inline void lop_damage_total_entry(LOPDamageOriginal original,uintptr_t lr,void *self,void *a,void *v,int32_t *total) {
    // Native PC/NPC side effects and ordinary final calculation run once,
    // before any scoped transform; NPC pre-RegainHP remains untouched.
    original(self,a,v,total);
    if(!total||!MGT_MAILBOX_ON_GAME_THREAD()||!lop_damage_native_final_call(lop_damage_image,lr))return;
    LOPNativeDamageScope *s=lop_damage_context;
    if(!s||s->actor!=self||s->actor!=v||s->attacker!=a||!lop_damage_scope_current(s))return;
    float attack,defense;memcpy(&attack,&s->attack_bits,4);memcpy(&defense,&s->defense_bits,4);
    LOPDamageOwner owner={s->local.scope.player,a,s->instigator,v,{lop_damage_scope_current,s}};
    int32_t native=*total;
    // Existing ordinary factors are composed exactly once. Only a
    // separately verified outgoing defeat context can raise the scaled
    // positive amount to actual current HP (never an arbitrary max).
    bool defeat=native>0&&s->one_hit&&lop_damage_defeat_context(a,s->instigator,v);
    int32_t changed=lop_damage_transform(&lop_native_damage_policy,owner,
        defeat?LOP_DAMAGE_ORDINARY_DEFEAT_TOTAL:LOP_DAMAGE_ORDINARY_TOTAL,self,a,v,native,attack,defense,defeat);
    // Preserve the exact original value if any native callback altered
    // ownership, protected floor, or this result. Final short lease check
    // is the same current-producer admission as scoped resources. Native
    // itself retains HP floor, actual settlement and death processing.
    int32_t hp=0,maximum=0;
    if(changed!=native&&*total==native&&lop_damage_scope_current(s)&&
       (!defeat||(s->defeat_hp_captured&&lop_damage_defeat_hp(v,&hp,&maximum)))&&
       lop_stat_lease_current(s->local.epoch)&&*total==native)*total=changed;
}
__attribute__((used,noinline)) static void lop_damage_pc_entry(void *self,void *a,void *v,int32_t *total) {
    lop_damage_total_entry(lop_damage_pc_original,(uintptr_t)__builtin_return_address(0),self,a,v,total);
}
__attribute__((used,noinline)) static void lop_damage_npc_entry(void *self,void *a,void *v,int32_t *total) {
    lop_damage_total_entry(lop_damage_npc_original,(uintptr_t)__builtin_return_address(0),self,a,v,total);
}
__attribute__((used)) static int lop_install_damage_entries(uintptr_t image,uint64_t deadline) {
    if(!MGT_MAILBOX_ON_GAME_THREAD()||!image||image!=resident_image||
       (lop_damage_image&&lop_damage_image!=image))return INSTALL_FAILURE;
    const uintptr_t calls[]={LOP_DAMAGE_PC_BASE_LR-4,LOP_DAMAGE_NPC_BASE_LR-4};
    for(unsigned i=0;i<2;++i) {
        uint32_t word,expected=UINT32_C(0x94000000)|
            ((uint32_t)(((int64_t)LOP_DAMAGE_BASE_RVA-(int64_t)calls[i])/4)&UINT32_C(0x03ffffff));
        if(!readSelf(image+calls[i],&word,sizeof word)||word!=expected)return INSTALL_RESTART_REQUIRED;
    }
    uint32_t final;
    if(!readSelf(image+LOP_DAMAGE_FINAL_LR-4,&final,sizeof final)||final!=UINT32_C(0xd63f0100))
        return INSTALL_RESTART_REQUIRED;
    LOPPinnedSlot slots[]={
        {image+LOP_DAMAGE_PC_VPTR+0x998,image+LOP_DAMAGE_PC_ORIGINAL,(uintptr_t)lop_damage_pc_entry},
        {image+LOP_DAMAGE_NPC_VPTR+0x998,image+LOP_DAMAGE_NPC_ORIGINAL,(uintptr_t)lop_damage_npc_entry},
    };
    lop_damage_image=image;
    lop_damage_pc_original=(LOPDamageOriginal)slots[0].original;
    lop_damage_npc_original=(LOPDamageOriginal)slots[1].original;
    uint8_t original[16],expected[16],observed[16];
    if(!lop_damage_base_installed) {
        const uint32_t words[]={UINT32_C(0xd104c3ff),UINT32_C(0xa90d6ffc),UINT32_C(0xa90e67fa),UINT32_C(0xa90f5ff8)};
        memcpy(original,words,sizeof original);
        int result=lop_install_pinned_entry(image+LOP_DAMAGE_BASE_RVA,original,(uintptr_t)lop_damage_receive_entry,&lop_damage_resume,deadline);
        if(result)return result;
        lop_damage_base_installed=true;
    } else {
        mgtArm64AbsoluteJump(expected,(uintptr_t)lop_damage_receive_entry);
        if(!readSelf(image+LOP_DAMAGE_BASE_RVA,observed,sizeof observed)||memcmp(expected,observed,sizeof observed))
            return INSTALL_RESTART_REQUIRED;
    }
    if(lop_damage_slots_installed) {
        for(unsigned i=0;i<2;++i){uintptr_t p;if(!readSelf(slots[i].slot,&p,sizeof p)||p!=slots[i].wrapper)return INSTALL_RESTART_REQUIRED;}
        return 0;
    }
    int result=lop_install_pinned_slots(slots,2,deadline);
    if(!result)lop_damage_slots_installed=true;
    return result;
}
#endif
#endif
