#ifndef MGT_LOP_INVINCIBLE_STATUS_H
#define MGT_LOP_INVINCIBLE_STATUS_H
#include "LiesOfPAbnormalPolicy.h"

// Invincible negative-status admission, completely separate from KeepHealth
// and the bit15 ordinary environmental-only toggle. No fake Dying/state,
// gauge write, blanket clear, direct arbitrary script or positive buff edit.
// Ordinary native hit/environment effect entry may be refused, never replayed.
enum { LOP_IVSTATUS_BP_EXEC=0x17ae190, LOP_IVSTATUS_BP_RETURN=0x124e8ac,
       LOP_IVSTATUS_CARCASS_BEGIN=0x1440d58, LOP_IVSTATUS_CARCASS_PUT_RETURN=0x124716c,
       LOP_IVSTATUS_PROP_PUT_RETURN=0x1494340, LOP_IVSTATUS_INVOKE_RETURN=0x1cef898 };
typedef enum {LOP_IVSTATUS_NONE,LOP_IVSTATUS_BP,LOP_IVSTATUS_ENV,LOP_IVSTATUS_CARCASS} LOPInvStatusKind;
typedef struct {uint32_t key_lo,key_hi;int32_t amount;float factor;uint16_t flags,padding;int32_t index,serial;} LOPInvStatusCalc;
_Static_assert(sizeof(LOPInvStatusCalc)==28,"pinned FLCalcBuildupData ABI");
typedef struct {
    LOPInvStatusKind kind;
    void *component;
    uint64_t key,generation;
    uintptr_t caller;
    bool claimed;
} LOPInvStatusTicket;
typedef struct {uint64_t generation;LOPInvStatusTicket *active;} LOPInvStatusGate;
typedef struct {uint64_t generation;LOPInvStatusTicket *previous;bool game_thread;} LOPInvStatusGuard;
static inline void lop_inv_status_gate_invalidate(LOPInvStatusGate *g){
    g->active=NULL;if(g->generation<UINT64_MAX)++g->generation;
}
static inline LOPInvStatusGuard lop_inv_status_gate_begin(LOPInvStatusGate *g,bool game){
    LOPInvStatusGuard prior={0};if(!game)return prior;
    prior=(LOPInvStatusGuard){g->generation,g->active,true};g->active=NULL;return prior;
}
static inline bool lop_inv_status_gate_activate(LOPInvStatusGate *g,LOPInvStatusGuard prior,LOPInvStatusTicket *t){
    if(!prior.game_thread||prior.generation==UINT64_MAX||prior.generation!=g->generation||
       !t||t->kind==LOP_IVSTATUS_NONE||!t->component)return false;
    t->generation=prior.generation;g->active=t;return true;
}
static inline void lop_inv_status_gate_end(LOPInvStatusGate *g,LOPInvStatusGuard prior){
    if(prior.game_thread)g->active=prior.generation==g->generation?prior.previous:NULL;
}
static inline uint64_t lop_inv_status_calc_key(LOPInvStatusCalc a){return ((uint64_t)a.key_hi<<32)|a.key_lo;}
static inline uint64_t lop_inv_status_calc_source(LOPInvStatusCalc a){
    return a.index>=0&&a.serial>0?((uint64_t)(uint32_t)a.serial<<32)|(uint32_t)a.index:0;
}
static inline bool lop_inv_status_calc_same(LOPInvStatusCalc a,LOPInvStatusCalc b){
    return a.key_lo==b.key_lo&&a.key_hi==b.key_hi&&a.amount==b.amount&&
       !memcmp(&a.factor,&b.factor,sizeof a.factor)&&a.flags==b.flags&&a.index==b.index&&a.serial==b.serial;
}
static inline bool lop_inv_status_calc_positive(LOPInvStatusCalc a,LOPAbnormalStock stock){
    return lop_inv_status_calc_key(a)&&lop_inv_status_calc_source(a)&&
       (a.flags&~UINT16_C(0x0101))==0&&isfinite(a.factor)&&a.factor>0&&
       ((a.flags&1)?stock.default_buildup>0:a.amount>0)&&lop_abnormal_harm(stock);
}
static inline bool lop_inv_status_claim(LOPInvStatusGate *g,LOPInvStatusKind kind,void *component,uintptr_t caller,
    uint64_t key,LOPAbnormalStock stock,bool enabled){
    LOPInvStatusTicket *t=g->active;
    if(!enabled||!t||t->generation!=g->generation||t->kind!=kind||t->component!=component||
       t->caller!=caller||t->claimed)return false;
    // Consume the one reflected BP/carcass direct event before checking
    // stock/actual values, including refusal. A reentrant later call cannot
    // borrow that original witness. Periodic source may enumerate targets.
    if(kind!=LOP_IVSTATUS_ENV)t->claimed=true;
    return key&&(!t->key||t->key==key)&&lop_abnormal_harm(stock);
}
typedef struct {uintptr_t arg;const char *local,*index;} LOPInvStatusSite;
// Full stock BP_HitProcComponent ExecuteUbergraph parsed (636785 archived,
// 408429 native bytes): these four Array_Get(Processed_CalcDamageData.
// BuildupDatas[index])->victim.AbnormalComponent.BuildupHitBP only.
static const LOPInvStatusSite lop_inv_status_sites[]={
    {0x81ec,"CallFunc_Array_Get_Item","___int_Array_Index_Variable"},
    {0xeb8e,"CallFunc_Array_Get_Item_3","___int_Array_Index_Variable_1"},
    {0x2777a,"CallFunc_Array_Get_Item_6","___int_Array_Index_Variable_4"},
    {0x39be7,"CallFunc_Array_Get_Item_1","___int_Array_Index_Variable_10"}
};

static inline const LOPInvStatusSite *lop_inv_status_site(uintptr_t relative,bool after){
    for(size_t i=0;i<sizeof lop_inv_status_sites/sizeof *lop_inv_status_sites;++i)
        if(relative==lop_inv_status_sites[i].arg+(after?10:0))return &lop_inv_status_sites[i];
    return NULL;
}
static inline bool lop_inv_status_prop_route(uintptr_t image,uintptr_t lr,bool exact_source,bool current_local,LOPAbnormalStock stock){
    return image&&lr>=image&&lr-image==LOP_IVSTATUS_PROP_PUT_RETURN&&exact_source&&current_local&&lop_abnormal_harm(stock);
}
#define LOP_IVSTATUS_REFUSED_UID INT64_C(-1)
#if !defined(MGT_LOP_INVINCIBLE_STATUS_FIXTURE) && (defined(__arm64__) || defined(__aarch64__))
// Include after shared AbnormalHooks and existing game-specific Invulnerability/
// Damage helpers. New distinct BP exec/source outer proofs only; existing
// BuildupHit and PutOnByPayload entry owners use the named helpers below.
static LOPInvStatusGate lop_inv_status_gate={.generation=1};
static atomic_bool lop_inv_status_bp_installed,lop_inv_status_carcass_installed;
__attribute__((used)) static uintptr_t lop_inv_status_bp_resume,lop_inv_status_carcass_resume;
static inline bool lop_inv_status_hooks_ready(void){
    return !process_tainted&&atomic_load(&lop_inv_status_bp_installed)&&atomic_load(&lop_inv_status_carcass_installed)&&
        lop_abnormal_immunity_hooks_ready()&&atomic_load(&lop_abnormal_put_on_installed)&&lop_invul_hook_ready();
}
static inline bool lop_inv_status_partially_installed(void){
    return atomic_load(&lop_inv_status_bp_installed)||atomic_load(&lop_inv_status_carcass_installed);
}
static inline void lop_inv_status_invalidate(void){lop_inv_status_gate_invalidate(&lop_inv_status_gate);}
static inline bool lop_inv_status_enabled(bool verified){
    return verified&&lop_inv_status_hooks_ready()&&(atomic_load(&lop_stat_effects)&LOP_EFFECT_INVULNERABLE);
}
// Source entries also require central's current-rendezvous verification.
// Without the explicit direct bridge this private adapter can compile but
// never admits source. Physical installation bits alone are insufficient.
#if defined(MGT_LOP_INV_STATUS_BRIDGE)
static bool lop_inv_status_current_verified(void);
static inline bool lop_inv_status_source_verified(void){return lop_inv_status_current_verified();}
#else
static inline bool lop_inv_status_source_verified(void){return false;}
#endif
typedef struct {uintptr_t data;int32_t count,capacity;} LOPInvStatusArray;
typedef enum {LOP_IV_BP_NODE,LOP_IV_BP_FN,LOP_IV_BP_COMPONENT,LOP_IV_BP_CONTEXT,LOP_IV_BP_ATTACKER,
    LOP_IV_BP_AHIT,LOP_IV_BP_VHIT,LOP_IV_BP_N} LOPInvStatusObject;
typedef struct {
    const LOPInvStatusSite *site;
    void *locals,*arg_field,*index_field,*cached_field;
    uintptr_t script;
    LOPInvStatusArray array;
    int32_t index;
    LOPInvStatusCalc calc;
    void *objects[LOP_IV_BP_N];
    uint64_t ids[LOP_IV_BP_N];
} LOPInvStatusBP;
typedef struct {
    LOPInvStatusTicket ticket; // first: only synchronous stack pointer in gate
    LOPAbnormalScope owner;
    const LOPAbnormalBindings *b;
    void *frame,*overlap,*source_info;
    uint64_t source;
    LOPAbnormalSource env;
    const LOPAbnormalStockRule *row;
    void *config;
    LOPInvStatusBP bp;
} LOPInvStatusNative;
static inline uint64_t lop_inv_status_id(void *obj){
    void *cls=NULL;if(!lop_sel_header(obj,&cls))return 0;
    uint64_t id=mgt_unreal_identity(&api.ue,obj);
    return id&&lop_sel_resolve_identity(id)==obj&&api.ue.get_class(obj)==cls?id:0;
}
static inline bool lop_inv_status_final(LOPInvStatusNative *s){
    return s->ticket.generation==lop_inv_status_gate.generation&&
        lop_stat_effect_current(s->owner.stats.binding,LOP_EFFECT_INVULNERABLE);
}
static inline bool lop_inv_status_fn_name(const LOPAbnormalBindings *b,void *obj,const char *text){
    uint64_t actual=0,want=b->find_name(text);return want&&b->read(obj,0x18,&actual,8)&&actual==want;
}
static inline bool lop_inv_status_bp_capture(LOPInvStatusNative *s,bool after,LOPInvStatusBP *o){
    *o=(LOPInvStatusBP){0};
    const LOPAbnormalBindings *b=s->b;
    void *node=NULL,*fn=NULL,*comp=NULL,*cls=NULL,*outer=NULL,*context=NULL,*cached=NULL,
         *attacker=NULL,*victim=NULL,*ahit=NULL,*vhit=NULL,*owner=NULL,*native_fn=NULL,*script_struct=NULL,*struct_type=NULL;
    uintptr_t code=0,entry=0;LOPInvStatusArray script={0};uint8_t op=0,end=0;
    int32_t arg_off=0,index_off=0,cache_off=0;uint32_t native_flags=0;
    if(!lop_abnormal_scope_current(&s->owner)||
       !b->read(s->frame,0x10,&node,8)||!lop_sel_native(node,0x1cf09bc)||
       !lop_inv_status_fn_name(b,node,"ExecuteUbergraph_BP_HitProcComponent")||
       !b->read(s->frame,0x18,&comp,8)||!lop_invul_class(comp,0x18cc174,"BP_HitProcComponent_C","/Game/Blueprints/BP_HitProcComponent")||
       !lop_sel_header(comp,&cls)||!lop_sel_ptr(node,0x20,cls)||
       !b->read(s->frame,0x20,&code,8)||!b->read(s->frame,0x28,&o->locals,8)||!o->locals||
       !b->read(s->frame,0x88,&fn,8)||!lop_sel_native(fn,0x1cf09bc)||!lop_inv_status_fn_name(b,fn,"BuildupHitBP")||
       !b->read(fn,0x20,&outer,8)||!outer||
       outer!=((void*(*)(void))(resident_image+LOP_ABNORMAL_COMPONENT_RVA))()||
       !api.ue.is_child(api.ue.get_class(s->owner.component),outer)||
       !b->read(fn,0xb0,&native_flags,4)||!(native_flags&0x400u)||!b->read(fn,0xd8,&entry,8)||
       entry!=resident_image+LOP_IVSTATUS_BP_EXEC||
       !b->read(node,0x60,&script,sizeof script)||!script.data||script.count!=408429||
       script.capacity<script.count||script.capacity>4194304||script.data>UINTPTR_MAX-(uintptr_t)script.capacity||code<script.data||code-script.data>=(uintptr_t)script.count)return false;
    uintptr_t rel=code-script.data;
    o->site=lop_inv_status_site(rel,after);
    if(!o->site)return false;
    uintptr_t argpc=script.data+o->site->arg;
    o->arg_field=lop_invul_property(node,o->site->local,0x1df3160,sizeof(LOPInvStatusCalc),&arg_off);
    o->index_field=lop_invul_property(node,o->site->index,0x1dd0b10,4,&index_off);
    o->cached_field=lop_invul_property(cls,"Cached_BP_HitProcContext",0x1dc4414,8,&cache_off);
    void *actual_field=NULL;
    if(!o->arg_field||!o->index_field||!o->cached_field||
       !readSelf(argpc-9,&op,1)||op!=0x1c||!readSelf(argpc-8,&native_fn,8)||native_fn!=fn||
       !readSelf(argpc,&op,1)||op!=0||!readSelf(argpc+1,&actual_field,8)||actual_field!=o->arg_field||
       !readSelf(argpc+9,&end,1)||end!=0x16||
       !readSelf(resident_image+0x645dc08,&script_struct,8)||!script_struct||
       !b->read(o->arg_field,0x78,&struct_type,8)||struct_type!=script_struct||
       !b->read(o->locals,(size_t)arg_off,&o->calc,sizeof o->calc)||!b->read(o->locals,(size_t)index_off,&o->index,4)||
       !b->read(comp,0x128,&context,8)||!lop_invul_class(context,0x18cdc44,"BP_HitProcContext_C","/Game/Blueprints/BP_HitProcContext")||
       !b->read(comp,(size_t)cache_off,&cached,8)||cached!=context||!lop_sel_ptr(context,0x20,comp)||
       !b->read(context,0x28,&attacker,8)||!lop_damage_npc(attacker)||!b->read(context,0x30,&victim,8)||
       victim!=s->owner.stats.scope.player||attacker==victim||
       !b->read(context,0x2e8,&ahit,8)||!b->read(context,0x310,&vhit,8)||
       !lop_invul_component(attacker,ahit,LOP_INVUL_HIT_PROC)||!lop_invul_component(victim,vhit,LOP_INVUL_HIT_PROC)||
       !b->read(comp,LOP_STAT_COMPONENT_OWNER_OFFSET,&owner,8)||
       !((owner==attacker&&comp==ahit)||(owner==victim&&comp==vhit))||
       !lop_damage_world(attacker,s->owner.stats.scope.world)||!lop_damage_world(victim,s->owner.stats.scope.world)||
       !lop_damage_enemy(victim,attacker)||!lop_damage_enemy(attacker,victim))return false;
    // Native CalcBuildupHit and CalcBuildupElementalHit set actual source
    // weak+14 in their 28-byte returned struct. The current stock BP's
    // processed damage struct at context+900 has TArray BuildupDatas+f8.
    // Authenticate the exact current indexed row, not any generic BP payload.
    LOPInvStatusCalc member;
    uint64_t source=lop_inv_status_calc_source(o->calc);
    if(!source||lop_sel_resolve_identity(source)!=attacker||
       !b->read(context,0x9f8,&o->array,sizeof o->array)||!o->array.data||o->array.count<1||o->array.count>128||
       o->array.capacity<o->array.count||o->array.capacity>256||o->index<0||o->index>=o->array.count||
       o->array.data>UINTPTR_MAX-(size_t)o->array.count*sizeof member||
       !readSelf(o->array.data+(size_t)o->index*sizeof member,&member,sizeof member)||!lop_inv_status_calc_same(o->calc,member))return false;
    o->script=script.data;o->objects[LOP_IV_BP_NODE]=node;o->objects[LOP_IV_BP_FN]=fn;o->objects[LOP_IV_BP_COMPONENT]=comp;
    o->objects[LOP_IV_BP_CONTEXT]=context;o->objects[LOP_IV_BP_ATTACKER]=attacker;
    o->objects[LOP_IV_BP_AHIT]=ahit;o->objects[LOP_IV_BP_VHIT]=vhit;
    for(size_t i=0;i<LOP_IV_BP_N;++i)if(!(o->ids[i]=lop_inv_status_id(o->objects[i])))return false;
    return lop_abnormal_scope_current(&s->owner);
}
static inline bool lop_inv_status_bp_same(const LOPInvStatusBP *a,const LOPInvStatusBP *b){
    return a->site==b->site&&a->locals==b->locals&&a->arg_field==b->arg_field&&a->index_field==b->index_field&&
       a->cached_field==b->cached_field&&a->script==b->script&&a->array.data==b->array.data&&
       a->array.count==b->array.count&&a->array.capacity==b->array.capacity&&a->index==b->index&&
       lop_inv_status_calc_same(a->calc,b->calc)&&!memcmp(a->objects,b->objects,sizeof a->objects)&&
       !memcmp(a->ids,b->ids,sizeof a->ids);
}
static inline bool lop_inv_status_bp_begin(LOPInvStatusNative *s,void *component,void *frame){
    *s=(LOPInvStatusNative){.b=&lop_abnormal_native,.frame=frame};
    LOPAbnormalStock stock;
    if(!lop_abnormal_scope_mode(s->b,component,&s->owner,true)||!lop_inv_status_bp_capture(s,false,&s->bp))return false;
    uint64_t key=lop_inv_status_calc_key(s->bp.calc);
    if(!(s->row=lop_abnormal_row(s->b,key,false,&s->config,&stock))||!lop_inv_status_calc_positive(s->bp.calc,stock))return false;
    s->ticket=(LOPInvStatusTicket){LOP_IVSTATUS_BP,component,key,0,LOP_IVSTATUS_BP_RETURN,false};
    return true;
}
static inline bool lop_inv_status_bp_fresh(LOPInvStatusNative *s){
    for(size_t i=0;i<LOP_IV_BP_N;++i)if(lop_sel_resolve_identity(s->bp.ids[i])!=s->bp.objects[i])return false;
    LOPInvStatusBP now;void *config=NULL;LOPAbnormalStock stock;
    return lop_inv_status_bp_capture(s,true,&now)&&lop_inv_status_bp_same(&s->bp,&now)&&
       lop_abnormal_row(s->b,s->ticket.key,false,&config,&stock)==s->row&&config==s->config&&
       lop_inv_status_calc_positive(now.calc,stock);
}
// Central wraps every existing native periodic environment source invocation
// with this stack-only independent guard, so bit1 need not set bit15. Keep
// the original bit15 source/dispatch path untouched and execute it once.
static inline LOPInvStatusGuard lop_inv_status_begin_environment(LOPInvStatusNative *s,const LOPAbnormalBindings *b,
    void *source,uintptr_t kind,uintptr_t caller,bool verified){
    LOPInvStatusGuard g=lop_inv_status_gate_begin(&lop_inv_status_gate,MGT_MAILBOX_ON_GAME_THREAD());
    *s=(LOPInvStatusNative){.b=b};
    if(g.game_thread&&lop_inv_status_enabled(verified)&&source&&
       ((kind==LOP_ABNORMAL_CARCASS_CLASS&&caller==LOP_ABNORMAL_CARCASS_RETURN_RVA)||
        (kind==LOP_ABNORMAL_VOLUME_CLASS&&caller==LOP_ABNORMAL_VOLUME_RETURN_RVA))&&
       lop_abnormal_scope_mode(b,NULL,&s->owner,true)&&b->kind(source,kind)&&source!=s->owner.stats.scope.player){
        s->env=(LOPAbnormalSource){s->owner.stats.binding,lop_inv_status_id(source),lop_abnormal_approval_generation,kind,caller};
        if(lop_abnormal_source_current(b,&s->owner,s->env)){
            s->ticket=(LOPInvStatusTicket){LOP_IVSTATUS_ENV,s->owner.component,0,0,caller,false};
            lop_inv_status_gate_activate(&lop_inv_status_gate,g,&s->ticket);
        }
    }
    return g;
}
static inline void lop_inv_status_end(LOPInvStatusGuard g){lop_inv_status_gate_end(&lop_inv_status_gate,g);}
static inline bool lop_invincible_status_buildup(const LOPAbnormalBindings *b,uintptr_t image,uintptr_t lr,
    void *component,uint64_t key,int32_t amount,float factor,LOPAbnormalBuildupPayload payload,bool verified){
    if(!MGT_MAILBOX_ON_GAME_THREAD()||!lop_inv_status_enabled(verified)||image!=resident_image||!image||lr<image||
       !lop_inv_status_gate.active)return false;
    LOPInvStatusNative *s=(LOPInvStatusNative*)lop_inv_status_gate.active;
    void *config=NULL;LOPAbnormalStock stock={0};
    if(s->b!=b||s->ticket.component!=component||s->ticket.caller!=lr-image||
       s->ticket.generation!=lop_inv_status_gate.generation)return false;
    const LOPAbnormalStockRule *matched=lop_abnormal_row(b,key,false,&config,&stock);
    if(!lop_inv_status_claim(&lop_inv_status_gate,s->ticket.kind,component,lr-image,key,stock,true)||!matched)return false;
    bool admitted=false;
    if(s->ticket.kind==LOP_IVSTATUS_BP&&lr-image==LOP_IVSTATUS_BP_RETURN){
        LOPInvStatusCalc actual=s->bp.calc;actual.key_lo=(uint32_t)key;actual.key_hi=(uint32_t)(key>>32);
        actual.amount=amount;actual.factor=factor;actual.flags=(uint16_t)payload.words[0];
        actual.index=(int32_t)payload.words[1];actual.serial=(int32_t)payload.words[2];
        if(config==s->config&&lop_inv_status_calc_same(actual,s->bp.calc)&&lop_inv_status_calc_positive(actual,stock))
            admitted=lop_inv_status_bp_fresh(s);
    }else if(s->ticket.kind==LOP_IVSTATUS_ENV&&amount>0&&factor==1&&b->empty_payload(payload)){
        void *now=NULL;LOPAbnormalStock again;
        admitted=lop_abnormal_source_current(b,&s->owner,s->env)&&
           lop_abnormal_row(b,key,false,&now,&again)&&now==config;
    }
    return admitted&&lop_inv_status_gate.active==&s->ticket&&lop_inv_status_final(s);
}
// Carcass direct mode2 source passes target weak in overlap+0, exact
// FPropVolumeInfo* at source+298, apply type+60, code+64. Original outer
// event runs once and ignores the native PutOn failure UID.
static inline bool lop_inv_status_carcass_current(LOPInvStatusNative *s){
    const LOPAbnormalBindings *b=s->b;void *actor=b->resolve(s->source),*info=NULL;
    uint8_t mode=0;uint64_t key=0;LOPAbnormalStock stock;void *config=NULL;
    return actor&&lop_inv_status_id(actor)==s->source&&b->kind(actor,LOP_ABNORMAL_CARCASS_CLASS)&&
       b->actor_world(actor)==s->owner.stats.scope.world&&b->weak_is(s->overlap,0,s->owner.stats.scope.player)&&
       b->read(actor,0x298,&info,8)&&info==s->source_info&&b->read(info,0x60,&mode,1)&&mode==2&&
       b->read(info,0x64,&key,8)&&key==s->ticket.key&&
       lop_abnormal_row(b,key,false,&config,&stock)==s->row&&config==s->config&&lop_abnormal_scope_current(&s->owner);
}
static inline bool lop_inv_status_carcass_begin(LOPInvStatusNative *s,void *source,void *overlap){
    *s=(LOPInvStatusNative){.b=&lop_abnormal_native,.overlap=overlap};
    const LOPAbnormalBindings *b=s->b;uint8_t mode=0;uint64_t key=0;LOPAbnormalStock stock;
    if(!lop_abnormal_scope_mode(b,NULL,&s->owner,true)||!b->kind(source,LOP_ABNORMAL_CARCASS_CLASS)||
       !(s->source=lop_inv_status_id(source))||
       !b->read(source,0x298,&s->source_info,8)||!s->source_info||
       !b->read(s->source_info,0x60,&mode,1)||mode!=2||!b->read(s->source_info,0x64,&key,8)||
       !(s->row=lop_abnormal_row(b,key,false,&s->config,&stock)))return false;
    s->ticket=(LOPInvStatusTicket){LOP_IVSTATUS_CARCASS,s->owner.component,key,0,LOP_IVSTATUS_CARCASS_PUT_RETURN,false};
    return lop_inv_status_carcass_current(s);
}
// Actual native FLAbnormalPayload has size48, reason+10, weak instigator+28.
// Both stock direct environment callsites construct unforced ordinary payload;
// no raw UID/override/action manipulation, no generic PutOnWithInstigator.
static inline bool lop_inv_status_payload(const LOPAbnormalBindings *b,const void *payload,const char *reason,
    MGTUnrealWeakObject *weak){
    uint8_t force=1;uint16_t flags=1;uint64_t field=1,key=0,want=b->find_name(reason);
    int64_t target=0;
    return want&&b->read(payload,0,&force,1)&&!force&&b->read(payload,8,&field,8)&&!field&&
       b->read(payload,0x10,&key,8)&&key==want&&b->read(payload,0x18,&flags,2)&&!flags&&
       b->read(payload,0x20,&target,8)&&target==-1&&b->read(payload,0x28,weak,sizeof *weak);
}
static inline bool lop_invincible_status_put_on(const LOPAbnormalBindings *b,uintptr_t image,uintptr_t lr,
    void *component,const uint64_t *name,const void *payload,bool verified){
    if(!MGT_MAILBOX_ON_GAME_THREAD()||!lop_inv_status_enabled(verified)||image!=resident_image||!image||lr<image||
       (lr-image!=LOP_IVSTATUS_PROP_PUT_RETURN&&lr-image!=LOP_IVSTATUS_CARCASS_PUT_RETURN))return false;
    uint64_t key=0;void *config=NULL;LOPAbnormalStock stock={0};MGTUnrealWeakObject weak={-1,0};
    const LOPAbnormalStockRule *matched=name&&b->read(name,0,&key,8)?lop_abnormal_row(b,key,false,&config,&stock):NULL;
    if(lr-image==LOP_IVSTATUS_CARCASS_PUT_RETURN){
        LOPInvStatusNative *s=(LOPInvStatusNative*)lop_inv_status_gate.active;
        return s&&s->b==b&&lop_inv_status_claim(&lop_inv_status_gate,LOP_IVSTATUS_CARCASS,component,lr-image,key,stock,true)&&
           matched&&s->config==config&&lop_inv_status_payload(b,payload,"CarcassBodyObject",&weak)&&
           weak.index==-1&&weak.serial==0&&lop_inv_status_carcass_current(s)&&
           lop_inv_status_gate.active==&s->ticket&&lop_inv_status_final(s);
    }
    if(!matched)return false;
    // Exact PropVolume native direct grant has its real volume instigator.
    // Native caller ignores failure ID and keeps its timer/overlap work.
    LOPAbnormalScope owner;void *source=NULL;uint64_t id=0,generation=lop_inv_status_gate.generation;
    if(generation==UINT64_MAX||!lop_inv_status_payload(b,payload,"PropVolumeSpot",&weak)||
       weak.index<0||weak.serial<=0||!(source=api.ue.weak_get(&weak))||!b->kind(source,LOP_ABNORMAL_VOLUME_CLASS)||
       !(id=lop_inv_status_id(source))||!lop_abnormal_scope_mode(b,component,&owner,true)||
       !lop_inv_status_prop_route(image,lr,b->actor_world(source)==owner.stats.scope.world,
          component==owner.component,stock))return false;
    MGTUnrealWeakObject now={-1,0};void *again=NULL;LOPAbnormalStock current;
    return lop_abnormal_scope_current(&owner)&&lop_inv_status_payload(b,payload,"PropVolumeSpot",&now)&&
       now.index==weak.index&&now.serial==weak.serial&&api.ue.weak_get(&now)==source&&lop_inv_status_id(source)==id&&
       lop_abnormal_row(b,key,false,&again,&current)&&again==config&&
       generation==lop_inv_status_gate.generation&&lop_stat_effect_current(owner.stats.binding,LOP_EFFECT_INVULNERABLE);
}
__attribute__((used,naked,noinline)) static void lop_inv_status_bp_original(void *component,void *frame,void *result){
    __asm__ volatile(".long 0xd10183ff\n.long 0xa9044ff4\n.long 0xa9057bfd\n.long 0x910143fd\n"
       "adrp x16,_lop_inv_status_bp_resume@PAGE\nldr x16,[x16,_lop_inv_status_bp_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,naked,noinline)) static void lop_inv_status_carcass_original(void *source,void *overlap){
    __asm__ volatile(".long 0xd101c3ff\n.long 0xa90267fa\n.long 0xa9035ff8\n.long 0xa90457f6\n"
       "adrp x16,_lop_inv_status_carcass_resume@PAGE\nldr x16,[x16,_lop_inv_status_carcass_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,noinline)) static void lop_inv_status_bp_entry(void *component,void *frame,void *result){
    uintptr_t lr=(uintptr_t)__builtin_return_address(0);
    LOPInvStatusGuard g=lop_inv_status_gate_begin(&lop_inv_status_gate,MGT_MAILBOX_ON_GAME_THREAD());LOPInvStatusNative s;
    if(g.game_thread&&lop_inv_status_enabled(lop_inv_status_source_verified())&&lr>=resident_image&&lr-resident_image==LOP_IVSTATUS_INVOKE_RETURN&&
       lop_inv_status_bp_begin(&s,component,frame))lop_inv_status_gate_activate(&lop_inv_status_gate,g,&s.ticket);
    lop_inv_status_bp_original(component,frame,result);lop_inv_status_end(g);
}
__attribute__((used,noinline)) static void lop_inv_status_carcass_entry(void *source,void *overlap){
    LOPInvStatusGuard g=lop_inv_status_gate_begin(&lop_inv_status_gate,MGT_MAILBOX_ON_GAME_THREAD());LOPInvStatusNative s;
    if(g.game_thread&&lop_inv_status_enabled(lop_inv_status_source_verified())&&lop_inv_status_carcass_begin(&s,source,overlap))
        lop_inv_status_gate_activate(&lop_inv_status_gate,g,&s.ticket);
    lop_inv_status_carcass_original(source,overlap);lop_inv_status_end(g);
}
__attribute__((used)) static int lop_install_invincible_status_entries(uintptr_t image,uint64_t deadline){
    if(!MGT_MAILBOX_ON_GAME_THREAD()||!lop_abnormal_bind_native(image)||!lop_abnormal_immunity_hooks_ready()||
       !atomic_load(&lop_abnormal_put_on_installed)||!lop_invul_hook_ready())return INSTALL_FAILURE;
    const uint32_t bp[]={0xd10183ff,0xa9044ff4,0xa9057bfd,0x910143fd};
    const uint32_t carcass[]={0xd101c3ff,0xa90267fa,0xa9035ff8,0xa90457f6};
    const uint32_t reflected[]={0x910003e1,0xaa1303e0,0x97ea818d};
    const uint32_t build[]={0xf9400261,0xb9400a62,0xbd400e60,0xf94003e3,0xd360fd04,0xaa1403e0};
    const uint32_t buildcall[]={0x94000005};
    const uint32_t native_carcass[]={0x910023e1,0x910003e2,0xaa1603e0,0x97f81870};
    const uint32_t reason[]={0x910003e2,0xaa1403e0,0xaa1303e1,0x97ffacf4};
    const uint32_t prop[]={0xf9446660,0x9100e3e1,0x910023e2,0x97f6787f};
    const uint32_t failure[]={0x92800013,0xaa1303e0};
    const uint32_t invoke[]={0xf9406ea8,0xaa1603e0,0xaa1303e1,0xaa1403e2,0xd63f0100};
    if(!lop_item_exact_words(image,0x17ae218,reflected,3)||!lop_item_exact_words(image,0x124e890,build,6)||
       !lop_item_exact_words(image,0x124e8a8,buildcall,1)||!lop_item_exact_words(image,0x1440f3c,native_carcass,4)||
       !lop_item_exact_words(image,0x124715c,reason,4)||!lop_item_exact_words(image,0x1494330,prop,4)||
       !lop_item_exact_words(image,0x1232700,failure,2)||!lop_item_exact_words(image,0x1cef884,invoke,5))
        return INSTALL_RESTART_REQUIRED;
    int r=lop_item_pinned_install(image,LOP_IVSTATUS_BP_EXEC,bp,(uintptr_t)lop_inv_status_bp_entry,
      &lop_inv_status_bp_resume,&lop_inv_status_bp_installed,deadline);
    if(r)return r;
    return lop_item_pinned_install(image,LOP_IVSTATUS_CARCASS_BEGIN,carcass,(uintptr_t)lop_inv_status_carcass_entry,
       &lop_inv_status_carcass_resume,&lop_inv_status_carcass_installed,deadline);
}
#endif
#endif
