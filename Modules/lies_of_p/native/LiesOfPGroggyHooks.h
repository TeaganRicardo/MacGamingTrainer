#ifndef MGT_LOP_GROGGY_HOOKS_H
#define MGT_LOP_GROGGY_HOOKS_H
#include <math.h>
#include <string.h>

// Exact stock actor-bearing ordinary outgoing ProcessHit -> cooked BP
// CalcGroggy_ConsumablePoint. Original native calculator runs once; only
// its positive finite resistance-point result may be raised to the actual
// ready local enemy remaining stat48. Original outDamage and all native
// FFloor, TryGroggy(checkOnly/settlement), protection, hit reaction and
// action eligibility remain untouched. This is resistance/readiness input,
// not a fabricated success, forced knockdown, death or direct stat write.
enum {LOP_GROGGY_EFFECT_BIT=1u<<18,LOP_GROGGY_HIT_RVA=0x18cb8e8,
      LOP_GROGGY_OUTGOING_LR=0x130b854,LOP_GROGGY_CALC_RVA=0x1335850,
      LOP_GROGGY_CALC_LR=0x1816418,LOP_GROGGY_PROCESSED_OFFSET=0x648,
      LOP_GROGGY_EXACT_FLOAT_INT=16777216};
typedef enum {LOP_GROGGY_NPC,LOP_GROGGY_HIT_PROC,LOP_GROGGY_CONTEXT} LOPGroggyKind;
typedef struct {
    bool (*kind)(void *,LOPGroggyKind),(*story)(void),(*world)(void *,void *),(*enemy)(void *,void *),
         (*living)(void *),(*protected_state)(void *),(*not_groggy)(void *);
    void *(*hit_proc)(void *);
    bool (*remaining)(void *,int32_t *,int32_t *);
} LOPGroggyBindings;
typedef struct {
    uint64_t skill,hit_skill,origin,causer;
    uint32_t action_id;
    int32_t group,index,multiple;
    void *attacker,*component;
} LOPGroggyHitKey;
typedef struct {
    LOPStatHookScope local;
    const LOPGroggyBindings *b;
    void *attacker,*victim,*component,*context;
    const void *info,*npc_row;
    uint64_t victim_id,component_id,context_id;
    LOPGroggyHitKey hit;
    bool used,invalidated;
} LOPGroggyScope;
static LOPGroggyScope *lop_groggy_scope; // synchronous original outgoing hit only
static inline bool lop_groggy_id(void *p,uint64_t id){
    MGTUnrealWeakObject w={(int32_t)(uint32_t)id,(int32_t)(id>>32)};
    return p&&id&&w.index>=0&&w.serial>0&&api.ue.weak_get(&w)==p;
}
static inline bool lop_groggy_bindings(const LOPGroggyBindings *b){
    return b&&b->kind&&b->story&&b->world&&b->enemy&&b->living&&b->protected_state&&b->not_groggy&&b->hit_proc&&b->remaining;
}
static inline bool lop_groggy_key(const void *info,LOPGroggyHitKey *key){
    uint8_t guard=1,perfect=1,paralyze=1,flags=3,crit=1,parts=1;
    *key=(LOPGroggyHitKey){0};
    return lop_item_field(info,0xb0,&key->skill,8)&&key->skill&&
      lop_item_field(info,0xb8,&key->hit_skill,8)&&key->hit_skill&&
      lop_item_field(info,0xc0,&key->origin,8)&&lop_item_field(info,0xd0,&key->causer,8)&&
      lop_item_field(info,0x74,&key->action_id,4)&&lop_item_field(info,0xc8,&key->group,4)&&
      lop_item_field(info,0xcc,&key->index,4)&&lop_item_field(info,0x190,&key->multiple,4)&&
      lop_item_field(info,0xd8,&key->attacker,sizeof key->attacker)&&key->attacker&&
      lop_item_field(info,0xe0,&key->component,sizeof key->component)&&
      lop_item_field(info,0x168,&guard,1)&&guard==0&&lop_item_field(info,0x169,&perfect,1)&&perfect==0&&
      lop_item_field(info,0x16a,&paralyze,1)&&paralyze==0&&lop_item_field(info,0x170,&flags,1)&&!(flags&3u)&&
      lop_item_field(info,0x171,&crit,1)&&crit==0&&lop_item_field(info,0x1b0,&parts,1)&&!(parts&1u);
}
static inline bool lop_groggy_key_equal(LOPGroggyHitKey a,LOPGroggyHitKey b){
    return a.skill==b.skill&&a.hit_skill==b.hit_skill&&a.origin==b.origin&&a.causer==b.causer&&
       a.action_id==b.action_id&&a.group==b.group&&a.index==b.index&&a.multiple==b.multiple&&
       a.attacker==b.attacker&&a.component==b.component;
}
static inline bool lop_groggy_npc(const LOPGroggyScope *s){
    const void *row=NULL,*stats=NULL;uint64_t immune=1,phase=1;int32_t native_groggy=0;
    uint8_t grade=0,faction=0,respawn=0,kind=0;
    return s->b->kind(s->victim,LOP_GROGGY_NPC)&&
      lop_item_field(s->victim,0xf38,&row,sizeof row)&&row&&row==s->npc_row&&
      lop_item_field(row,0x128,&grade,1)&&grade==1&&lop_item_field(row,0x129,&faction,1)&&
      lop_item_field(row,0x12a,&respawn,1)&&respawn==1&&lop_item_field(row,0x20d,&kind,1)&&
      ((kind==1&&faction==6)||(kind==2&&faction==7))&&
      lop_item_field(row,0x12c,&immune,8)&&!immune&&lop_item_field(s->victim,0x1334,&phase,8)&&!phase&&
      lop_item_field(s->victim,0xf40,&stats,sizeof stats)&&stats&&
      lop_item_field(stats,0xc8,&native_groggy,4)&&native_groggy>0;
}
static inline bool lop_groggy_component(const LOPGroggyScope *s){
    void *owner=NULL,*context=NULL,*native=NULL;uint32_t flags=0;uint8_t processing=0,parts=1;
    return s->b->kind(s->component,LOP_GROGGY_HIT_PROC)&&s->b->kind(s->context,LOP_GROGGY_CONTEXT)&&
       lop_item_field(s->component,LOP_STAT_COMPONENT_FLAGS_OFFSET,&flags,4)&&
       (flags&((1u<<24)|(1u<<25)))==(1u<<24)&&
       lop_item_field(s->component,LOP_STAT_COMPONENT_OWNER_OFFSET,&owner,sizeof owner)&&owner==s->attacker&&
       lop_item_field(s->attacker,0x908,&native,sizeof native)&&native==s->component&&s->b->hit_proc(s->attacker)==native&&
       lop_item_field(s->component,0x128,&context,sizeof context)&&context==s->context&&
       lop_item_field(s->component,0x304,&processing,1)&&processing==1&&
       lop_item_field(s->component,0x305,&parts,1)&&parts==0;
}
static inline bool lop_groggy_current(LOPGroggyScope *s){
    return lop_stat_hook_current(&s->local)&&s->attacker==s->local.scope.player&&s->victim!=s->attacker&&
       lop_groggy_id(s->victim,s->victim_id)&&lop_groggy_id(s->component,s->component_id)&&
       lop_groggy_id(s->context,s->context_id)&&lop_groggy_component(s)&&lop_groggy_npc(s)&&
       s->b->world(s->attacker,s->local.scope.world)&&s->b->world(s->victim,s->local.scope.world)&&
       s->b->story()&&s->b->enemy(s->attacker,s->victim)&&s->b->living(s->victim)&&
       !s->b->protected_state(s->attacker)&&!s->b->protected_state(s->victim)&&s->b->not_groggy(s->victim)&&
       lop_groggy_id(s->victim,s->victim_id)&&lop_groggy_id(s->component,s->component_id)&&
       lop_groggy_id(s->context,s->context_id)&&lop_stat_hook_current(&s->local);
}
static inline bool lop_groggy_processed(LOPGroggyScope *s,const void *info){
    void *attacker=NULL,*victim=NULL;const void *row=NULL;
    uint64_t key=0,row_key=0;uint8_t type=0;uint16_t guard=0;LOPGroggyHitKey fresh;
    // The actual cooked graph uses context.Processed_Victim_HitInfo, not
    // an arbitrary identical-sized caller packet. Reflective native wrapper
    // uses FFrame MostRecentPropertyAddress if non-null. A copied fallback
    // or a custom schema is deliberately not admitted.
    if((uintptr_t)s->context>UINTPTR_MAX-LOP_GROGGY_PROCESSED_OFFSET||
       (uintptr_t)info!=(uintptr_t)s->context+LOP_GROGGY_PROCESSED_OFFSET||
       !lop_item_field(s->context,0x28,&attacker,sizeof attacker)||attacker!=s->attacker||
       !lop_item_field(s->context,0x30,&victim,sizeof victim)||victim!=s->victim||
       !lop_item_field(s->context,0x2d8,&key,8)||key!=s->hit.hit_skill||
       !lop_item_field(s->context,0x2e0,&row,sizeof row)||!row||
       !lop_item_field(row,0x28,&row_key,8)||row_key!=key||!lop_item_field(row,0x30,&type,1)||
       !lop_item_field(s->context,0x800,&guard,2)||(guard&0x78u)||
       !lop_groggy_key(info,&fresh)||!lop_groggy_key_equal(fresh,s->hit))return false;
    switch(type){case 1:case 2:case 3:case 5:case 7:case 8:case 9:return true;default:return false;}
}
static inline bool lop_groggy_capture(const LOPGroggyBindings *b,void *component,void *attacker,void *victim,
                                      const void *hit_result,const void *info,LOPGroggyScope *s){
    LOPEventOwner owner;
    *s=(LOPGroggyScope){.b=b,.component=component,.attacker=attacker,.victim=victim,.info=info};
    if(!lop_groggy_bindings(b)||!component||!attacker||!victim||attacker==victim||!hit_result||!info||
       !lop_item_base_scope(&s->local,&owner)||owner.player!=attacker||!b->kind(victim,LOP_GROGGY_NPC)||
       !b->kind(component,LOP_GROGGY_HIT_PROC)||!lop_item_field(component,0x128,&s->context,sizeof s->context)||
       !b->kind(s->context,LOP_GROGGY_CONTEXT)||!lop_item_field(victim,0xf38,&s->npc_row,sizeof s->npc_row)||
       !lop_groggy_key(info,&s->hit)||s->hit.attacker!=attacker)return false;
    s->victim_id=mgt_unreal_identity(&api.ue,victim);s->component_id=mgt_unreal_identity(&api.ue,component);
    s->context_id=mgt_unreal_identity(&api.ue,s->context);
    return lop_groggy_current(s);
}
typedef void (*LOPGroggyHitOriginal)(void *,void *,void *,const void *,const void *);
typedef float (*LOPGroggyCalcOriginal)(void *,void *,const void *,float *,void *);
static inline void lop_groggy_hit_dispatch(LOPGroggyHitOriginal original,const LOPGroggyBindings *b,
    uintptr_t image,uintptr_t lr,void *component,void *a,void *v,const void *hit,const void *info){
    if(!MGT_MAILBOX_ON_GAME_THREAD()){original(component,a,v,hit,info);return;}
    LOPGroggyScope s,*previous=lop_groggy_scope;
    if(previous)previous->invalidated=true; // a reentrant hit cannot resume the old processed context
    lop_groggy_scope=NULL;
    if(image&&lr>=image&&lr-image==LOP_GROGGY_OUTGOING_LR&&
       (atomic_load(&lop_stat_effects)&LOP_GROGGY_EFFECT_BIT)&&
       lop_groggy_capture(b,component,a,v,hit,info,&s))lop_groggy_scope=&s;
    original(component,a,v,hit,info);
    lop_groggy_scope=previous;
}
static inline float lop_groggy_calc_dispatch(LOPGroggyCalcOriginal original,uintptr_t image,uintptr_t lr,
    void *a,void *v,const void *info,float *out_damage,void *parts){
    LOPGroggyScope *s=MGT_MAILBOX_ON_GAME_THREAD()?lop_groggy_scope:NULL;
    bool first=s&&!s->used&&!s->invalidated;
    if(s){if(!first)s->invalidated=true;s->used=true;} // consume before any native query
    bool candidate=first&&image&&lr>=image&&lr-image==LOP_GROGGY_CALC_LR&&a==s->attacker&&v==s->victim&&
       out_damage&&!parts&&lop_groggy_current(s)&&lop_groggy_processed(s,info);
    float native=original(a,v,info,out_damage,parts),attack_damage=0;
    if(!candidate||s->invalidated||!isfinite(native)||native<1.0f||native>LOP_GROGGY_EXACT_FLOAT_INT||
       !lop_item_field(out_damage,0,&attack_damage,sizeof attack_damage)||!isfinite(attack_damage)||attack_damage<=0||
       !lop_groggy_current(s)||!lop_groggy_processed(s,info))return native;
    int32_t current=0,maximum=0;
    if(!s->b->remaining(v,&current,&maximum)||current<=0||maximum<current||maximum>LOP_GROGGY_EXACT_FLOAT_INT||
       !lop_groggy_current(s)||!lop_groggy_processed(s,info))return native;
    float adjusted=(float)current;
    // FFloor receives an exactly representable positive int; never
    // shrink native amount or force a zero/invalid/overflow result.
    if(adjusted<=native||s->invalidated||!lop_stat_effect_current(s->local.binding,LOP_GROGGY_EFFECT_BIT))return native;
    return adjusted;
}
#if (defined(__arm64__) || defined(__aarch64__)) && !defined(MGT_LOP_GROGGY_FIXTURE)
static uintptr_t lop_groggy_image;
static atomic_bool lop_groggy_hit_installed,lop_groggy_calc_installed;
__attribute__((used)) static uintptr_t lop_groggy_hit_resume,lop_groggy_calc_resume;
static inline bool lop_groggy_partially_installed(void){return atomic_load(&lop_groggy_hit_installed)||atomic_load(&lop_groggy_calc_installed);}
static inline bool lop_groggy_hooks_ready(void){return atomic_load(&lop_groggy_hit_installed)&&atomic_load(&lop_groggy_calc_installed)&&
    lop_groggy_image&&lop_groggy_image==resident_image&&!process_tainted;}
static bool lop_groggy_exact_bp(void *object,uintptr_t base,const char *cls_name,const char *pkg_name){
    if(!lop_damage_class(object,base))return false;
    void *cls=api.ue.get_class(object),*pkg=NULL;uint64_t actual_cls=0,actual_pkg=0;
    uint64_t expected_cls=lop_item_native_find(cls_name),expected_pkg=lop_item_native_find(pkg_name);
    return expected_cls&&expected_pkg&&lop_structural_class(&api,cls,0x3eec63c)&&
      lop_item_field(cls,0x18,&actual_cls,8)&&actual_cls==expected_cls&&
      lop_item_field(cls,0x20,&pkg,sizeof pkg)&&lop_structural_class(&api,pkg,0x1db7550)&&
      lop_item_field(pkg,0x18,&actual_pkg,8)&&actual_pkg==expected_pkg;
}
static bool lop_groggy_native_kind(void *p,LOPGroggyKind k){
    if(k==LOP_GROGGY_NPC)return lop_damage_npc(p);
    if(k==LOP_GROGGY_HIT_PROC)return lop_groggy_exact_bp(p,0x18cbbe4,"BP_HitProcComponent_C","/Game/Blueprints/BP_HitProcComponent");
    if(k==LOP_GROGGY_CONTEXT)return lop_groggy_exact_bp(p,0x18cd518,"BP_HitProcContext_C","/Game/Blueprints/BP_HitProcContext");
    return false;
}
static bool lop_groggy_native_story(void){return lop_item_native_story(&lop_item_native_bindings);}
static void *lop_groggy_native_hitproc(void *actor){return ((void *(*)(void *))(lop_groggy_image+0x13020cc))(actor);}
static bool lop_groggy_native_not_groggy(void *npc){
    void *act=((void *(*)(void *))(lop_groggy_image+0x12eec20))(npc);
    if(!lop_damage_actor_component(npc,act,0x17ea3c8))return false;
    const uintptr_t states[]={0x66150d8,0x66150d0,0x6615228};
    for(unsigned i=0;i<sizeof states/sizeof states[0];i++){
        uint64_t name=0;if(!readSelf(lop_groggy_image+states[i],&name,8)||!name||
          ((bool (*)(void *,uint64_t))(lop_groggy_image+0x124729c))(act,name))return false;
    }
    return true;
}
static bool lop_groggy_native_remaining(void *npc,int32_t *current,int32_t *maximum){
    void *component=NULL,*list=NULL,*again=NULL;MGTUnrealWeakObject owner={-1,0};float ratio=0;
    if(!current||!maximum||!lop_damage_npc(npc)||api.stats.is_dead(npc)||
       !lop_item_field(npc,LOP_PAWN_STAT_COMPONENT_OFFSET,&component,sizeof component)||
       !lop_damage_actor_component(npc,component,0x19acdd4)||
       !lop_item_field(component,0xb0,&owner,sizeof owner)||owner.index<0||owner.serial<=0||api.ue.weak_get(&owner)!=npc||
       api.stats.stat_component(npc)!=component||!lop_item_field(component,LOP_STAT_COMPONENT_LIST_OFFSET,&list,sizeof list)||
       !lop_structural_class(&api,list,0x19ac364))return false;
    uint64_t n=mgt_unreal_identity(&api.ue,npc),c=mgt_unreal_identity(&api.ue,component),l=mgt_unreal_identity(&api.ue,list);
    if(!lop_groggy_id(npc,n)||!lop_groggy_id(component,c)||!lop_groggy_id(list,l))return false;
    *current=INT32_MIN;*maximum=0;api.stats.get_stat_info(component,48,current,maximum,&ratio);
    if(!lop_groggy_id(npc,n)||!lop_groggy_id(component,c)||!lop_groggy_id(list,l)||
       !lop_item_field(npc,LOP_PAWN_STAT_COMPONENT_OFFSET,&again,sizeof again)||again!=component||
       !lop_item_field(component,LOP_STAT_COMPONENT_LIST_OFFSET,&again,sizeof again)||again!=list||
       !lop_damage_actor_component(npc,component,0x19acdd4)||api.stats.is_dead(npc)||
       *current<=0||*maximum<*current||!isfinite(ratio))return false;
    // The actual native check-only function calls this same GetCharacterStat.
    int32_t native=((int32_t (*)(void *,uint8_t))(lop_groggy_image+0x12fc900))(component,48);
    return native==*current&&lop_groggy_id(npc,n)&&lop_groggy_id(component,c)&&lop_groggy_id(list,l)&&
      lop_item_field(npc,LOP_PAWN_STAT_COMPONENT_OFFSET,&again,sizeof again)&&again==component&&
      lop_item_field(component,LOP_STAT_COMPONENT_LIST_OFFSET,&again,sizeof again)&&again==list;
}
static const LOPGroggyBindings lop_groggy_native={lop_groggy_native_kind,lop_groggy_native_story,lop_damage_world,
    lop_damage_enemy,lop_damage_living,lop_damage_protected,lop_groggy_native_not_groggy,
    lop_groggy_native_hitproc,lop_groggy_native_remaining};
__attribute__((used,naked,noinline)) static void lop_groggy_hit_trampoline(void *self,void *a,void *v,const void *hit,const void *info){
    __asm__ volatile(".long 0xa9bb6ffc\n.long 0xa9015ff8\n.long 0xa90257f6\n.long 0xa9034ff4\n"
        "adrp x16, _lop_groggy_hit_resume@PAGE\nldr x16,[x16,_lop_groggy_hit_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,naked,noinline)) static float lop_groggy_calc_trampoline(void *a,void *v,const void *info,float *damage,void *parts){
    __asm__ volatile(".long 0xd10303ff\n.long 0x6d0523e9\n.long 0xa9066ffc\n.long 0xa90767fa\n"
        "adrp x16, _lop_groggy_calc_resume@PAGE\nldr x16,[x16,_lop_groggy_calc_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,noinline)) static void lop_groggy_hit_entry(void *self,void *a,void *v,const void *hit,const void *info){
    if(!lop_groggy_hooks_ready()){lop_groggy_hit_trampoline(self,a,v,hit,info);return;}
    lop_groggy_hit_dispatch(lop_groggy_hit_trampoline,&lop_groggy_native,lop_groggy_image,(uintptr_t)__builtin_return_address(0),self,a,v,hit,info);
}
__attribute__((used,noinline)) static float lop_groggy_calc_entry(void *a,void *v,const void *info,float *d,void *parts){
    if(!lop_groggy_hooks_ready())return lop_groggy_calc_trampoline(a,v,info,d,parts);
    return lop_groggy_calc_dispatch(lop_groggy_calc_trampoline,lop_groggy_image,(uintptr_t)__builtin_return_address(0),a,v,info,d,parts);
}
__attribute__((used)) static int lop_install_groggy_entries(uintptr_t image,uint64_t deadline){
    if(!MGT_MAILBOX_ON_GAME_THREAD()||!image||image!=resident_image||image>UINTPTR_MAX-0x64c9000||
       (lop_groggy_image&&lop_groggy_image!=image)||!lop_item_bind_native(image))return INSTALL_FAILURE;
    const uint32_t allowed[]={0x97ff22a3,0x34000ae0,0x394c1308,0x35000b88,0x52800028,0x390c1308};
    const uint32_t hitcall[]={0x910003e4,0xaa1803e0,0xaa1503e1,0xaa1403e2,0xaa1303e3,0x94170026};
    const uint32_t calc[]={0xa97c03a1,0xf94007e4,0xaa1503e2,0xaa1603e3,0x97ec7d0f,0xbd000260};
    const uint32_t check[]={0x52800601,0x97f73859,0x52800015,0x6b14001f,0x1a9fc7f3};
    const uint32_t settle[]={0x52800601,0xaa1403e2,0x52800003,0x97f73f01,0xf9446260,0x52800601};
    const uint32_t hitwords[]={0xa9bb6ffc,0xa9015ff8,0xa90257f6,0xa9034ff4};
    const uint32_t calcwords[]={0xd10303ff,0x6d0523e9,0xa9066ffc,0xa90767fa};
    if(!lop_item_exact_words(image,0x130b824,allowed,6)||!lop_item_exact_words(image,0x130b83c,hitcall,6)||
       !lop_item_exact_words(image,0x1816404,calc,6)||!lop_item_exact_words(image,0x152e798,check,5)||
       !lop_item_exact_words(image,0x152e7b8,settle,6))return INSTALL_RESTART_REQUIRED;
    lop_groggy_image=image;
    int rc=lop_item_pinned_install(image,LOP_GROGGY_HIT_RVA,hitwords,(uintptr_t)lop_groggy_hit_entry,&lop_groggy_hit_resume,&lop_groggy_hit_installed,deadline);
    if(rc)return rc;
    return lop_item_pinned_install(image,LOP_GROGGY_CALC_RVA,calcwords,(uintptr_t)lop_groggy_calc_entry,&lop_groggy_calc_resume,&lop_groggy_calc_installed,deadline);
}
#endif
#endif
