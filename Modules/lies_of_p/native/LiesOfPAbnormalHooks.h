#ifndef MGT_LOP_ABNORMAL_HOOKS_H
#define MGT_LOP_ABNORMAL_HOOKS_H
#include "LiesOfPAbnormalPolicy.h"

// Exact ordinary environment buildup and four ordinary self-consumable
// duration adapters. No generic FindActionState patch, trainer timer, direct
// duration/status write or blanket removal. Native explicit cleanup remains
// entirely original; unique-ID manual clear is not admitted by this file.
enum {
    LOP_ABNORMAL_IMMUNITY_EFFECT_BIT=1u<<15, LOP_ABNORMAL_DURATION_EFFECT_BIT=1u<<16,
    LOP_ABNORMAL_COMPONENT_RVA=0x17af47c, LOP_ABNORMAL_MANAGER_RVA=0x17e85e0,
    LOP_ABNORMAL_CARCASS_RVA=0x14419b8, LOP_ABNORMAL_VOLUME_RVA=0x14958bc,
    LOP_ABNORMAL_CARCASS_CLASS=0x1824eac, LOP_ABNORMAL_VOLUME_CLASS=0x197d9a0,
    LOP_ABNORMAL_BUILD_RVA=0x124e8bc, LOP_ABNORMAL_CARCASS_RETURN_RVA=0x1441b18,
    LOP_ABNORMAL_VOLUME_RETURN_RVA=0x1495aa4, LOP_ABNORMAL_DYING_KEY_RVA=0x6615078,
    LOP_ABNORMAL_EMPTY_PAYLOAD_RVA=0x6614040,
    LOP_ABNORMAL_PUT_ON_RVA=0x1232538, LOP_ABNORMAL_PUT_ON_RETURN_RVA=0x16264c4,
    LOP_ABNORMAL_EMPTY_ABNORMAL_PAYLOAD_RVA=0x6614010, LOP_ABNORMAL_HANDLE_ITEM_RVA=0x1625a18,
    LOP_ABNORMAL_HANDLE_ITEM_RETURN_RVA=0x16254d0,
    LOP_ABNORMAL_COUNTDOWN_RVA=0x123aa68, LOP_ABNORMAL_COUNTDOWN_RETURN_RVA=0x1243b44,
};
typedef struct {uint32_t words[3];} LOPAbnormalBuildupPayload;
_Static_assert(sizeof(LOPAbnormalBuildupPayload)==12,"native FLBuildupPayload ABI");
typedef struct {
    bool (*read)(const void *,size_t,void *,size_t);
    bool (*kind)(void *,uintptr_t);
    bool (*story)(void);
    bool (*weak_is)(const void *,size_t,void *);
    void *(*resolve)(uint64_t);
    void *(*actor_world)(const void *);
    void *(*manager)(void *);
    uint64_t (*find_name)(const char *);
    void *(*common)(const uint64_t *);
    bool (*empty_payload)(LOPAbnormalBuildupPayload);
    bool (*default_abnormal_payload)(const void *);
    bool (*item_origin)(void *,void *,unsigned,uint64_t,LOPEventBinding *);
} LOPAbnormalBindings;
typedef struct {
    LOPStatHookScope stats;
    const LOPAbnormalBindings *b;
    void *component,*manager,*save;
    uint64_t component_id,manager_id;
    bool invincibility; // independent harmful-status owner, not story-only policy
} LOPAbnormalScope;
static inline bool lop_abnormal_bindings(const LOPAbnormalBindings *b) {
    return b&&b->read&&b->kind&&b->story&&b->weak_is&&b->resolve&&b->actor_world&&b->manager&&
        b->find_name&&b->common&&b->empty_payload&&b->default_abnormal_payload&&b->item_origin;
}
static inline bool lop_abnormal_component_owner(const LOPAbnormalBindings *b,void *p,uintptr_t clazz,
                                                  void *player,uint64_t id) {
    uint32_t flags=0;void *owner=NULL;
    return b->kind(p,clazz) && id && mgt_unreal_identity(&api.ue,p)==id &&
        b->read(p,LOP_STAT_COMPONENT_FLAGS_OFFSET,&flags,sizeof flags) &&
        (flags&((1u<<24)|(1u<<25)))==(1u<<24) &&
        b->read(p,LOP_STAT_COMPONENT_OWNER_OFFSET,&owner,sizeof owner) && owner==player;
}
static inline bool lop_abnormal_scope_current(void *raw) {
    LOPAbnormalScope *s=raw;const LOPAbnormalBindings *b=s->b;
    void *component=NULL,*manager=NULL,*save=NULL;
    void *player=s->stats.scope.player;
    return lop_stat_hook_current(&s->stats) && (s->invincibility||b->story()) &&
        b->read(player,0x8c8,&component,sizeof component) && component==s->component &&
        lop_abnormal_component_owner(b,component,LOP_ABNORMAL_COMPONENT_RVA,player,s->component_id) &&
        b->weak_is(component,0xc0,player) && b->read(player,0x900,&manager,sizeof manager) &&
        manager==s->manager && lop_abnormal_component_owner(b,manager,LOP_ABNORMAL_MANAGER_RVA,player,s->manager_id) &&
        b->manager(player)==manager && b->read(player,LOP_PAWN_SAVE_OFFSET,&save,sizeof save) &&
        save==s->save && mgt_unreal_identity(&api.ue,save)==s->stats.binding.save &&
        lop_stat_hook_current(&s->stats);
}
static inline bool lop_abnormal_scope_mode(const LOPAbnormalBindings *b,void *component,LOPAbnormalScope *s,bool invincibility) {
    if(!lop_abnormal_bindings(b)||!s||!MGT_MAILBOX_ON_GAME_THREAD())return false;
    *s=(LOPAbnormalScope){.b=b,.invincibility=invincibility};LOPEventOwner owner;
    if(!lop_item_base_scope(&s->stats,&owner)||(!invincibility&&!b->story()) ||
       !b->read(owner.player,0x8c8,&s->component,sizeof s->component) || !s->component ||
       (component && component!=s->component) || !b->kind(s->component,LOP_ABNORMAL_COMPONENT_RVA) ||
       !b->read(owner.player,0x900,&s->manager,sizeof s->manager) || !b->kind(s->manager,LOP_ABNORMAL_MANAGER_RVA) ||
       !b->read(owner.player,LOP_PAWN_SAVE_OFFSET,&s->save,sizeof s->save) || !s->save)return false;
    s->component_id=mgt_unreal_identity(&api.ue,s->component);
    s->manager_id=mgt_unreal_identity(&api.ue,s->manager);
    return lop_abnormal_scope_current(s);
}
static inline bool lop_abnormal_scope(const LOPAbnormalBindings *b,void *component,LOPAbnormalScope *s) {
    return lop_abnormal_scope_mode(b,component,s,false);
}
static inline LOPAbnormalPolicyOwner lop_abnormal_policy_owner(LOPAbnormalScope *s,LOPOwnerFence fence) {
    return (LOPAbnormalPolicyOwner){s->stats.scope.player,s->component,s->manager,s->save,fence};
}
static inline LOPAbnormalPolicyContext lop_abnormal_context(LOPAbnormalScope *s) {
    return (LOPAbnormalPolicyContext){s->stats.scope.player,s->component,s->manager,s->save,true,true};
}
static inline bool lop_abnormal_binding_same(LOPEventBinding a,LOPEventBinding b) {
    return a.token&&a.token==b.token&&a.epoch==b.epoch&&a.world==b.world&&a.pawn==b.pawn&&
        a.save==b.save&&a.component==b.component&&a.list==b.list;
}

// Runtime common row is looked up by the real FName with no insertion.
// Match pinned reflected fields and exclude current dangerous conditions/
// carry/enchant modifiers in addition to the verified stock table whitelist.
static inline const LOPAbnormalStockRule *lop_abnormal_row(const LOPAbnormalBindings *b,uint64_t key,
                                                          bool buff,void **config,LOPAbnormalStock *out) {
    if(!(uint32_t)key || !config || !out)return NULL;
    const LOPAbnormalStockRule *rules=buff?lop_abnormal_buff_rules:lop_abnormal_harm_rules;
    size_t n=buff?sizeof lop_abnormal_buff_rules/sizeof *rules:sizeof lop_abnormal_harm_rules/sizeof *rules;
    const LOPAbnormalStockRule *r=NULL;
    for(size_t i=0;i<n;++i)if(b->find_name(rules[i].code)==key){r=&rules[i];break;}
    if(!r)return NULL;
    void *p=b->common(&key);
    uint64_t row_key=0,none=1;uint8_t kind=255,activation=255,classification=255,flags[3]={1,1,1},weapon[2]={1,1};
    int32_t duration=0,tick=0,attack=0,frenzy=1;
    if(!p || !b->read(p,0x38,&row_key,8)||row_key!=key ||
       !b->read(p,0x84,&kind,1)|| !b->read(p,0x85,&activation,1)|| !b->read(p,0x86,&classification,1)||
       !b->read(p,0xa8,&duration,4)||!b->read(p,0xbc,&tick,4)||!b->read(p,0xfc,&attack,4)||
       !b->read(p,0xf8,flags,sizeof flags)||flags[0]||flags[1]||flags[2]||
       !b->read(p,0x78,weapon,sizeof weapon)||weapon[0]||weapon[1]||
       !b->read(p,0x1d4,&frenzy,4)||frenzy)return NULL;
    const size_t conditions[]={0x88,0x90,0x98,0xc0,0x1e0,0x1f8};
    for(size_t i=0;i<sizeof conditions/sizeof *conditions;++i)
        if(!b->read(p,conditions[i],&none,8)||none)return NULL;
    if(buff) {
        int32_t actions=-1,modify=1;
        if(!b->read(p,0x30,&actions,4)||actions || !b->read(p,0xac,&none,8)||none ||
           !b->read(p,0xb8,&modify,4)||modify)return NULL;
    }
    LOPAbnormalStock stock={r->code,kind,activation,classification,duration,tick,attack,true};
    const LOPAbnormalStockRule *matched=buff?lop_abnormal_buff(stock):lop_abnormal_harm(stock);
    if(matched!=r)return NULL;
    *out=stock;*config=p;return r;
}

// Actual native carcass/prop-volume source, not the generic Blueprint
// BuildupHitBP wrapper. Each native source callback masks nested scopes.
static uint64_t lop_abnormal_approval_generation; // lifecycle invalidation fence, never wraps
typedef struct {LOPEventBinding owner;uint64_t source,generation;uintptr_t kind,return_rva;} LOPAbnormalSource;
static LOPAbnormalSource lop_abnormal_source; // synchronous game-thread value, weak identity only
typedef void (*LOPAbnormalSourceOriginal)(void *);
typedef void (*LOPAbnormalBuildupOriginal)(void *,uint64_t,int32_t,float,LOPAbnormalBuildupPayload);
static inline bool lop_abnormal_source_current(const LOPAbnormalBindings *b,LOPAbnormalScope *s,LOPAbnormalSource w) {
    if(!w.source || w.generation==UINT64_MAX || w.generation!=lop_abnormal_approval_generation ||
       !lop_abnormal_binding_same(s->stats.binding,w.owner) ||
       !lop_abnormal_scope_current(s) || !lop_event_binding_current(w.owner))return false;
    void *source=b->resolve(w.source);float step=0;
    if(!source || !b->kind(source,w.kind)||mgt_unreal_identity(&api.ue,source)!=w.source ||
       b->actor_world(source)!=s->stats.scope.world || !b->read(source,0x98,&step,4) || !isfinite(step)||step<1)return false;
    if(w.kind==LOP_ABNORMAL_CARCASS_CLASS) {
        void *source_info=NULL;
        if(!b->read(source,0x298,&source_info,sizeof source_info)||!source_info)return false;
    } else if(w.kind==LOP_ABNORMAL_VOLUME_CLASS) {
        int32_t overlap=0;
        if(!b->read(source,0x378,&overlap,4)||overlap<=0)return false;
    } else return false;
    return lop_abnormal_scope_current(s)&&w.generation==lop_abnormal_approval_generation;
}
static inline void lop_abnormal_source_dispatch(LOPAbnormalSourceOriginal original,const LOPAbnormalBindings *b,
                                                 void *source,uintptr_t kind,uintptr_t return_rva) {
    if(!MGT_MAILBOX_ON_GAME_THREAD()){original(source);return;}
    uint64_t generation=lop_abnormal_approval_generation;
    LOPAbnormalSource previous=lop_abnormal_source;
    lop_abnormal_source=(LOPAbnormalSource){0};
    LOPAbnormalScope s;
    if(source && generation!=UINT64_MAX && (atomic_load(&lop_stat_effects)&LOP_ABNORMAL_IMMUNITY_EFFECT_BIT) &&
       lop_abnormal_scope(b,NULL,&s) && b->kind(source,kind) && source!=s.stats.scope.player) {
        LOPAbnormalSource w={s.stats.binding,mgt_unreal_identity(&api.ue,source),generation,kind,return_rva};
        if(lop_abnormal_source_current(b,&s,w) && lop_stat_effect_current(w.owner,LOP_ABNORMAL_IMMUNITY_EFFECT_BIT))
            lop_abnormal_source=w;
    }
    original(source);
    lop_abnormal_source=(generation!=UINT64_MAX&&generation==lop_abnormal_approval_generation)?previous:(LOPAbnormalSource){0};
}
typedef struct {LOPAbnormalScope s;LOPAbnormalSource source;uint64_t key;
    const LOPAbnormalStockRule *row;void *config;} LOPAbnormalBuildupScope;
static inline bool lop_abnormal_buildup_current(void *raw) {
    LOPAbnormalBuildupScope *c=raw;const LOPAbnormalBindings *b=c->s.b;
    void *config=NULL;LOPAbnormalStock stock;
    return c->source.generation==lop_abnormal_approval_generation&&
        lop_abnormal_source.generation==c->source.generation&&lop_abnormal_source.source==c->source.source &&
        lop_abnormal_source.kind==c->source.kind && lop_abnormal_source.return_rva==c->source.return_rva &&
        lop_abnormal_binding_same(lop_abnormal_source.owner,c->source.owner) &&
        lop_abnormal_source_current(b,&c->s,c->source) &&
        lop_abnormal_row(b,c->key,false,&config,&stock)==c->row && config==c->config &&
        lop_abnormal_scope_current(&c->s)&&c->source.generation==lop_abnormal_approval_generation;
}
static inline void lop_abnormal_buildup_dispatch(LOPAbnormalBuildupOriginal original,const LOPAbnormalBindings *b,
                            uintptr_t image,uintptr_t lr,void *component,uint64_t key,int32_t amount,
                            float factor,LOPAbnormalBuildupPayload payload) {
    if(MGT_MAILBOX_ON_GAME_THREAD() && (atomic_load(&lop_stat_effects)&LOP_ABNORMAL_IMMUNITY_EFFECT_BIT) &&
       image && lr>=image && lop_abnormal_source.source && lr-image==lop_abnormal_source.return_rva &&
       (lr-image==LOP_ABNORMAL_CARCASS_RETURN_RVA||lr-image==LOP_ABNORMAL_VOLUME_RETURN_RVA) &&
       amount>0 && factor==1 && b->empty_payload(payload)) {
        LOPAbnormalBuildupScope c={.source=lop_abnormal_source,.key=key};
        LOPAbnormalStock stock;
        if(lop_abnormal_scope(b,component,&c.s) &&
           (c.row=lop_abnormal_row(b,key,false,&c.config,&stock)) && lop_abnormal_buildup_current(&c)) {
            // Direct scoped void-event prevention, not an invented native
            // immunity action state. Exact instruction decode at 10124e958:
            // ADRP 106615000 + ADD #78 loads *Dying* (106615078), not
            // Immune_Abnormal_Fire_Point. Original pre-guard work is stack
            // saves and weak/class/GetActMgr/const action-state reads only;
            // its true branch reaches the epilogue before any status write.
            // Do not spoof or query Dying here. For our positively scoped
            // living local stock environment event, suppress only this
            // one BuildupHit void call; native outer callback and all its
            // following work still execute exactly as before.
            LOPAbnormalPolicyOwner owner=lop_abnormal_policy_owner(&c.s,(LOPOwnerFence){lop_abnormal_buildup_current,&c});
            if(lop_abnormal_harm(stock)==c.row && lop_abnormal_policy_current(owner,lop_abnormal_context(&c.s)) &&
               lop_abnormal_buildup_current(&c) && lop_stat_effect_current(c.s.stats.binding,LOP_ABNORMAL_IMMUNITY_EFFECT_BIT))
                return;
        }
    }
    original(component,key,amount,factor,payload);
}

// Native component +d0 is TArray<TSharedPtr<FLDurableAbnormal>> (16-byte
// slots, d8 count/dc capacity); Init creates native unique-ID at durable+80
// and stores owning component weak+44. Tick already owns the actual
// shared item for its current call. Never retain the raw durable pointer.
typedef struct {uintptr_t data;int32_t count,capacity;} LOPAbnormalArray;
typedef struct {uintptr_t durable,ownership;} LOPAbnormalShared;
_Static_assert(sizeof(LOPAbnormalArray)==16&&sizeof(LOPAbnormalShared)==16,"native shared-array layout");
enum { LOP_ABNORMAL_MAX_MEMBERS=512 };
static inline bool lop_abnormal_array(const LOPAbnormalBindings *b,void *component,LOPAbnormalArray *a) {
    return b->read(component,0xd0,a,sizeof *a) && a->count>=0 && a->count<=LOP_ABNORMAL_MAX_MEMBERS &&
        a->capacity>=a->count && a->capacity<=LOP_ABNORMAL_MAX_MEMBERS &&
        (!a->count || (a->data && a->data<=UINTPTR_MAX-(size_t)a->count*sizeof(LOPAbnormalShared)));
}
static inline bool lop_abnormal_member(const LOPAbnormalBindings *b,void *component,int64_t uid,
                                        uint64_t code,void *want,void **found) {
    LOPAbnormalArray a,after;
    if(!found || !lop_abnormal_array(b,component,&a))return false;
    *found=NULL;
    for(int i=0;i<a.count;++i) {
        LOPAbnormalShared e;int64_t id=0;uint64_t name=0;
        if(!b->read((void*)a.data,(size_t)i*sizeof e,&e,sizeof e))return false;
        if(!e.durable)continue;
        if(!e.ownership || !b->read((void*)e.durable,0x80,&id,8) || !b->read((void*)e.durable,0x10,&name,8))return false;
        if((uid>0?id==uid:name==code)) {
            if(*found || name!=code || (want && (void*)e.durable!=want) ||
               !b->weak_is((void*)e.durable,0x44,component))return false;
            *found=(void*)e.durable;
        }
    }
    return lop_abnormal_array(b,component,&after) &&
        a.data==after.data&&a.count==after.count&&a.capacity==after.capacity;
}

typedef struct {LOPEventBinding owner;uint64_t component,code,item;unsigned rule;bool notify,handling;} LOPAbnormalApproval;
typedef struct {LOPEventBinding owner;uint64_t component,code;int64_t unique;unsigned rule;} LOPAbnormalBuffWitness;
static uint64_t lop_abnormal_put_serial; // monotonically advances on every native payload grant
static LOPAbnormalApproval lop_abnormal_approval; // same synchronous ordinary item approval only
static LOPAbnormalBuffWitness lop_abnormal_buff_witness[4]; // one bounded identity per exact ordinary source
static inline void lop_abnormal_invalidate(void) {
    if(!MGT_MAILBOX_ON_GAME_THREAD())return;
    if(lop_abnormal_approval_generation!=UINT64_MAX)++lop_abnormal_approval_generation;
    lop_abnormal_source=(LOPAbnormalSource){0};lop_abnormal_approval=(LOPAbnormalApproval){0};
    memset(lop_abnormal_buff_witness,0,sizeof lop_abnormal_buff_witness);
}
static inline void lop_abnormal_restore_approval(const LOPAbnormalBindings *b,LOPAbnormalApproval previous,
                                                  uint64_t generation,bool current_lease_verified) {
    if(!MGT_MAILBOX_ON_GAME_THREAD())return;
    lop_abnormal_approval=(LOPAbnormalApproval){0};
    if(!current_lease_verified||generation==UINT64_MAX||generation!=lop_abnormal_approval_generation||
       !previous.rule||previous.rule>sizeof lop_abnormal_buff_rules/sizeof *lop_abnormal_buff_rules||
       !previous.item||!previous.code||!previous.component||!lop_abnormal_bindings(b))return;
    LOPAbnormalScope s;LOPEventBinding proof={0};
    if(!lop_abnormal_scope(b,NULL,&s)||s.component_id!=previous.component||
       !lop_abnormal_binding_same(previous.owner,s.stats.binding))return;
    void *item=b->resolve(previous.item);
    if(item&&mgt_unreal_identity(&api.ue,item)==previous.item&&
       b->item_origin(item,s.stats.scope.player,previous.rule,previous.code,&proof)&&
       lop_abnormal_binding_same(previous.owner,proof)&&lop_abnormal_scope_current(&s)&&
       generation==lop_abnormal_approval_generation&&
       lop_stat_effect_current(previous.owner,LOP_ABNORMAL_DURATION_EFFECT_BIT))lop_abnormal_approval=previous;
}
static inline LOPAbnormalApproval lop_abnormal_approval_record(const LOPAbnormalBindings *b,
                 LOPEventBinding binding,void *actor,void *item,unsigned rule,uint64_t code,bool notify,bool exact_ordinary) {
    LOPAbnormalApproval result={0};LOPAbnormalScope s;LOPEventBinding current;
    if(exact_ordinary && rule>0 && rule<=sizeof lop_abnormal_buff_rules/sizeof lop_abnormal_buff_rules[0] &&
       b->find_name(lop_abnormal_buff_rules[rule-1].code)==code && (uint32_t)code &&
       lop_abnormal_scope(b,NULL,&s) && actor==s.stats.scope.player && lop_abnormal_binding_same(binding,s.stats.binding) &&
       b->item_origin(item,actor,rule,code,&current)&&lop_abnormal_binding_same(binding,current)&&
       lop_stat_effect_current(binding,LOP_ABNORMAL_DURATION_EFFECT_BIT)) {
        uint64_t id=mgt_unreal_identity(&api.ue,item);
        if(id)result=(LOPAbnormalApproval){binding,s.component_id,code,id,rule,notify,false};
    }
    return result;
}
typedef void (*LOPAbnormalHandleOriginal)(void *,void *,int32_t,void *,bool);
static inline void lop_abnormal_handle_dispatch(LOPAbnormalHandleOriginal original,const LOPAbnormalBindings *b,
                         uintptr_t image,uintptr_t lr,void *opaque,void *item,int32_t cost,void *actor,bool notify) {
    if(!MGT_MAILBOX_ON_GAME_THREAD()){original(opaque,item,cost,actor,notify);return;}
    uint64_t generation=lop_abnormal_approval_generation;
    LOPAbnormalApproval a=lop_abnormal_approval;
    lop_abnormal_approval=(LOPAbnormalApproval){0};
    LOPEventBinding current={0};
    // UseItemApproval exact BL supplies actual item/actor/count/flag.
    // Native HandleItemEffect does not use x0; preserve it opaquely instead
    // of guessing the current ItemSystem from that optimized register.
    if(generation!=UINT64_MAX && a.rule && !a.handling && a.item && image&&lr>=image&&lr-image==LOP_ABNORMAL_HANDLE_ITEM_RETURN_RVA &&
       cost==1 && notify==a.notify && item && b->resolve(a.item)==item &&
       mgt_unreal_identity(&api.ue,item)==a.item &&
       b->item_origin(item,actor,a.rule,a.code,&current)&&lop_abnormal_binding_same(a.owner,current) &&
       generation==lop_abnormal_approval_generation&&lop_stat_effect_current(a.owner,LOP_ABNORMAL_DURATION_EFFECT_BIT)) {
        a.handling=true;lop_abnormal_approval=a;
    }
    original(opaque,item,cost,actor,notify);
    // One exact inner HandleItemEffect only. Any nested unrelated native
    // invocation masks/consumes this proof rather than restoring it.
    lop_abnormal_approval=(LOPAbnormalApproval){0};
}
typedef int64_t (*LOPAbnormalPutOnOriginal)(void *,const uint64_t *,const void *);
static inline int64_t lop_abnormal_put_on_dispatch(LOPAbnormalPutOnOriginal original,const LOPAbnormalBindings *b,
                                  uintptr_t image,uintptr_t lr,void *component,const uint64_t *name,const void *payload) {
    if(!MGT_MAILBOX_ON_GAME_THREAD())return original(component,name,payload);
    uint64_t generation=lop_abnormal_approval_generation;
    uint64_t serial=lop_abnormal_put_serial;
    if(serial!=UINT64_MAX)serial=++lop_abnormal_put_serial;
    LOPAbnormalApproval a=lop_abnormal_approval;
    bool candidate=generation!=UINT64_MAX && serial!=UINT64_MAX && image && lr>=image && lr-image==LOP_ABNORMAL_PUT_ON_RETURN_RVA &&
        b->default_abnormal_payload(payload) && a.handling &&
        a.rule && a.rule<=sizeof lop_abnormal_buff_rules/sizeof lop_abnormal_buff_rules[0] &&
        (atomic_load(&lop_stat_effects)&LOP_ABNORMAL_DURATION_EFFECT_BIT);
    uint64_t key=0;LOPAbnormalScope s;void *before=NULL,*config=NULL;LOPAbnormalStock stock;
    const LOPAbnormalStockRule *row=NULL;
    if(candidate) {
        lop_abnormal_approval=(LOPAbnormalApproval){0}; // one exact ordinary use/PutOn only
        candidate=name && b->read(name,0,&key,8) && key==a.code &&
            lop_abnormal_scope(b,component,&s) && lop_abnormal_binding_same(a.owner,s.stats.binding) &&
            s.component_id==a.component && (row=lop_abnormal_row(b,key,true,&config,&stock))==&lop_abnormal_buff_rules[a.rule-1] &&
            lop_abnormal_member(b,component,0,key,NULL,&before) && !before &&
            generation==lop_abnormal_approval_generation&&lop_stat_effect_current(a.owner,LOP_ABNORMAL_DURATION_EFFECT_BIT);
    }
    // Refuse to carry prior provenance across a later same-code grant from
    // this API. Unknown, refused, or existing-ID/reapply never earns a ticket.
    bool known=false;
    for(size_t i=0;i<sizeof lop_abnormal_buff_witness/sizeof *lop_abnormal_buff_witness;++i)
        known|=lop_abnormal_buff_witness[i].unique>0;
    if(known && name && b->read(name,0,&key,8) && b->kind(component,LOP_ABNORMAL_COMPONENT_RVA)) {
        uint64_t id=mgt_unreal_identity(&api.ue,component);
        for(size_t i=0;i<sizeof lop_abnormal_buff_witness/sizeof *lop_abnormal_buff_witness;++i)
            if(lop_abnormal_buff_witness[i].unique>0 && lop_abnormal_buff_witness[i].code==key &&
               id&&id==lop_abnormal_buff_witness[i].component)
                lop_abnormal_buff_witness[i]=(LOPAbnormalBuffWitness){0};
    }
    candidate=candidate&&generation==lop_abnormal_approval_generation&&serial==lop_abnormal_put_serial;
    int64_t native=original(component,name,payload);
    if(candidate && native>0 && generation==lop_abnormal_approval_generation&&serial==lop_abnormal_put_serial && lop_abnormal_scope_current(&s)) {
        void *actual=NULL,*now=NULL;LOPAbnormalStock current;
        if(lop_abnormal_row(b,a.code,true,&now,&current)==row && now==config &&
           lop_abnormal_member(b,component,native,a.code,NULL,&actual)&&actual &&
           generation==lop_abnormal_approval_generation&&serial==lop_abnormal_put_serial && lop_stat_effect_current(a.owner,LOP_ABNORMAL_DURATION_EFFECT_BIT))
            lop_abnormal_buff_witness[a.rule-1]=(LOPAbnormalBuffWitness){a.owner,a.component,a.code,native,a.rule};
    }
    return native; // exact native int64 ID/-1; never fake a successful buff
}

typedef struct {
    LOPAbnormalScope s;LOPAbnormalBuffWitness w;
    void *durable,*config;
    LOPAbnormalStock stock;
    int32_t remaining,maximum;
    uint64_t generation;
} LOPAbnormalDurationScope;
static inline bool lop_abnormal_duration_current(void *raw) {
    LOPAbnormalDurationScope *d=raw;const LOPAbnormalBindings *b=d->s.b;
    if(d->generation==UINT64_MAX||d->generation!=lop_abnormal_approval_generation||!d->w.rule||d->w.rule>sizeof lop_abnormal_buff_witness/sizeof *lop_abnormal_buff_witness||
       !lop_abnormal_scope_current(&d->s))return false;
    LOPAbnormalBuffWitness live=lop_abnormal_buff_witness[d->w.rule-1];
    void *found=NULL,*config=NULL,*native_config=NULL;LOPAbnormalStock stock;
    uint8_t disposed=1,removed=1,special=1,active=0;
    int64_t uid=0;uint64_t code=0;int32_t remain=0,maximum=0;
    return live.rule==d->w.rule&&live.unique==d->w.unique&&live.code==d->w.code&&live.component==d->w.component&&
        lop_abnormal_binding_same(live.owner,d->w.owner) &&
        lop_abnormal_binding_same(live.owner,d->s.stats.binding) && live.component==d->s.component_id &&
        lop_abnormal_member(b,d->s.component,live.unique,live.code,d->durable,&found)&&found==d->durable &&
        b->read(found,0x80,&uid,8)&&uid==live.unique&&b->read(found,0x10,&code,8)&&code==live.code &&
        b->read(found,0x8,&native_config,sizeof native_config)&&native_config==d->config &&
        lop_abnormal_row(b,code,true,&config,&stock)==&lop_abnormal_buff_rules[live.rule-1]&&config==native_config &&
        b->read(found,0x34,&disposed,1)&&!disposed&&b->read(found,0x4c,&removed,1)&&!removed &&
        b->read(found,0x7c,&special,1)&&!special&&b->read(found,0x18,&active,1)&&active==1 &&
        b->read(found,0x74,&remain,4)&&remain==d->remaining && b->read(found,0x78,&maximum,4)&&maximum==d->maximum &&
        remain>0&&remain<=maximum&&maximum==stock.config_duration_ms &&
        lop_abnormal_scope_current(&d->s)&&d->generation==lop_abnormal_approval_generation;
}
typedef void (*LOPAbnormalDurationOriginal)(void *,float);
static inline void lop_abnormal_duration_dispatch(LOPAbnormalDurationOriginal original,const LOPAbnormalBindings *b,
                                                  uintptr_t image,uintptr_t lr,void *durable,float delta) {
    if(MGT_MAILBOX_ON_GAME_THREAD() && (atomic_load(&lop_stat_effects)&LOP_ABNORMAL_DURATION_EFFECT_BIT) &&
       image && lr>=image && lr-image==LOP_ABNORMAL_COUNTDOWN_RETURN_RVA && durable && isfinite(delta)&&delta>0) {
        int64_t uid=0;uint64_t code=0;
        if(b->read(durable,0x80,&uid,8)&&uid>0&&b->read(durable,0x10,&code,8)) {
            for(size_t i=0;i<sizeof lop_abnormal_buff_witness/sizeof *lop_abnormal_buff_witness;++i) {
                LOPAbnormalBuffWitness w=lop_abnormal_buff_witness[i];
                if(w.unique!=uid||w.code!=code||w.rule!=i+1||!lop_event_binding_current(w.owner))continue;
                LOPAbnormalDurationScope d={.w=w,.durable=durable,.generation=lop_abnormal_approval_generation};
                if(lop_abnormal_scope(b,NULL,&d.s) &&
                   b->read(durable,0x8,&d.config,sizeof d.config) &&
                   b->read(durable,0x74,&d.remaining,4) && b->read(durable,0x78,&d.maximum,4)) {
                    void *cfg=NULL;
                    if(lop_abnormal_row(b,code,true,&cfg,&d.stock)==&lop_abnormal_buff_rules[i] &&
                       cfg==d.config && lop_abnormal_duration_current(&d)) {
                        LOPAbnormalPolicyOwner owner=lop_abnormal_policy_owner(&d.s,(LOPOwnerFence){lop_abnormal_duration_current,&d});
                        LOPAbnormalDurationEvent event={.caller=LOP_ABNORMAL_DURATION_RETURN,
                            .durable={durable,durable,uid,uid,d.stock,true,true,true,false},
                            .verified_self_consumable_code=lop_abnormal_buff_rules[i].self_source_item,
                            .native_delta_seconds=delta,.remaining_ms=d.remaining,.native_max_duration_ms=d.maximum,
                            .exact_ordinary_self_use_origin=true,.active_timed_effect=true,.forced_expiry_or_release=false};
                        if(lop_abnormal_skip_countdown(owner,lop_abnormal_context(&d.s),event,true) &&
                           lop_abnormal_duration_current(&d) && lop_stat_effect_current(w.owner,LOP_ABNORMAL_DURATION_EFFECT_BIT))
                            return; // only positive native countdown; native capture/release/expiry/cleanup still runs
                    }
                }
                break;
            }
        }
    }
    original(durable,delta);
}

#if !defined(MGT_LOP_ABNORMAL_FIXTURE) && (defined(__arm64__) || defined(__aarch64__))
static uintptr_t lop_abnormal_image;
static LOPAbnormalBindings lop_abnormal_native;
static atomic_bool lop_abnormal_carcass_installed,lop_abnormal_volume_installed,lop_abnormal_build_installed,
                   lop_abnormal_handle_installed,lop_abnormal_put_on_installed,lop_abnormal_countdown_installed;
__attribute__((used)) static uintptr_t lop_abnormal_carcass_resume,lop_abnormal_volume_resume,lop_abnormal_build_resume,
                                      lop_abnormal_handle_resume,lop_abnormal_put_on_resume,lop_abnormal_countdown_resume;
static bool lop_abnormal_native_kind(void *object,uintptr_t rva) {
    uintptr_t raw=0,vptr=0;
    if(!object||!lop_abnormal_image||!lop_item_field(object,0,&vptr,sizeof vptr)||!vptr ||
       !lop_item_field(object,0x10,&raw,sizeof raw)||!raw||!mgt_unreal_identity(&api.ue,object))return false;
    void *expected=((void *(*)(void))(lop_abnormal_image+rva))(),*actual=api.ue.get_class(object);
    return expected&&actual==(void*)raw&&(actual==expected||api.ue.is_child(actual,expected));
}
static bool lop_abnormal_native_story(void){return lop_item_native_story(&lop_item_native_bindings);}
static void *lop_abnormal_native_resolve(uint64_t id) {
    MGTUnrealWeakObject weak={(int32_t)id,(int32_t)(id>>32)};
    return weak.index>=0&&weak.serial?api.ue.weak_get(&weak):NULL;
}
static void *lop_abnormal_native_world(const void *p) {return lop_item_native_bindings.actor_world(p);}
static void *lop_abnormal_native_manager(void *p) {return ((void *(*)(void*))(lop_abnormal_image+0x12eec20))(p);}
static void *lop_abnormal_native_common(const uint64_t *name){return ((void *(*)(const uint64_t*))(lop_abnormal_image+0x1231370))(name);}
static bool lop_abnormal_native_empty(LOPAbnormalBuildupPayload payload){
    LOPAbnormalBuildupPayload empty;return readSelf(lop_abnormal_image+LOP_ABNORMAL_EMPTY_PAYLOAD_RVA,&empty,sizeof empty)&&
        !memcmp(&empty,&payload,sizeof empty);
}
static bool lop_abnormal_native_default_payload(const void *payload) {
    return payload==(const void *)(lop_abnormal_image+LOP_ABNORMAL_EMPTY_ABNORMAL_PAYLOAD_RVA);
}
static bool lop_abnormal_native_item_origin(void *item,void *actor,unsigned row,uint64_t code,LOPEventBinding *proof);
static inline bool lop_abnormal_bind_native(uintptr_t image) {
    if(!image || image!=resident_image || image>UINTPTR_MAX-LOP_ABNORMAL_EMPTY_PAYLOAD_RVA ||
       (lop_abnormal_image&&lop_abnormal_image!=image)||!lop_item_bind_native(image))return false;
    lop_abnormal_image=image;
    lop_abnormal_native=(LOPAbnormalBindings){lop_item_field,lop_abnormal_native_kind,lop_abnormal_native_story,
        lop_item_resolve_weak,lop_abnormal_native_resolve,lop_abnormal_native_world,lop_abnormal_native_manager,
        lop_item_native_find,lop_abnormal_native_common,lop_abnormal_native_empty,lop_abnormal_native_default_payload,lop_abnormal_native_item_origin};
    return true;
}
static inline bool lop_abnormal_immunity_hooks_ready(void) {
    return !process_tainted&&atomic_load(&lop_abnormal_carcass_installed)&&atomic_load(&lop_abnormal_volume_installed)&&atomic_load(&lop_abnormal_build_installed);
}
static inline bool lop_abnormal_immunity_partially_installed(void) {
    return atomic_load(&lop_abnormal_carcass_installed)||atomic_load(&lop_abnormal_volume_installed)||atomic_load(&lop_abnormal_build_installed);
}
static inline bool lop_abnormal_duration_hooks_ready(void) {
    return !process_tainted&&atomic_load(&lop_abnormal_handle_installed)&&atomic_load(&lop_abnormal_put_on_installed)&&atomic_load(&lop_abnormal_countdown_installed);
}
static inline bool lop_abnormal_duration_partially_installed(void) {
    return atomic_load(&lop_abnormal_handle_installed)||atomic_load(&lop_abnormal_put_on_installed)||atomic_load(&lop_abnormal_countdown_installed);
}
// Actual independent ordinary item proof (does not enable/require cost
// preservation). Re-used at approval and the exact inner HandleItemEffect.
static bool lop_abnormal_native_item_origin(void *item,void *actor,unsigned row,uint64_t code,LOPEventBinding *proof) {
    if(!proof||!row||row>sizeof lop_abnormal_buff_rules/sizeof *lop_abnormal_buff_rules)return false;
    const LOPItemHookBindings *b=&lop_item_native_bindings;
    void *system=b->item_system();
    LOPItemUseScope s={.bindings=b,.system=system,.item=item};LOPEventOwner owner;
    if(!lop_item_base_scope(&s.stats,&owner)||actor!=owner.player||!b->story(b)||
       !b->kind(system,LOP_ITEM_KIND_SYSTEM)||!b->kind(item,LOP_ITEM_KIND_ITEM)||
       !lop_item_field(system,0x180,&s.inventory,sizeof s.inventory)||!b->kind(s.inventory,LOP_ITEM_KIND_INVENTORY)||
       !b->inventory_has_item(s.inventory,item)||!lop_item_field(item,0x38,&s.common,sizeof s.common)||
       s.common!=b->common_info(item)||!lop_item_field(s.common,0x28,&s.code_id,8)||!(uint32_t)s.code_id)return false;
    uint64_t source_buff=0;
    if(b->find_name(lop_abnormal_buff_rules[row-1].self_source_item)!=s.code_id ||
       !(uint32_t)code || b->find_name(lop_abnormal_buff_rules[row-1].code)!=code)return false;
    for(size_t i=0;i<sizeof lop_ordinary_items/sizeof *lop_ordinary_items;++i)
        if(b->find_name(lop_ordinary_items[i].code)==s.code_id){s.rule=(unsigned)i+1;break;}
    if(!s.rule)return false;
    s.system_id=mgt_unreal_identity(&api.ue,system);s.inventory_id=mgt_unreal_identity(&api.ue,s.inventory);s.item_id=mgt_unreal_identity(&api.ue,item);
    s.consume=b->consume_info(item);
    if(!s.system_id||!s.inventory_id||!s.item_id||!s.consume||
       !lop_item_field(s.consume,0xa8,&source_buff,8)||source_buff!=code||
       !lop_item_stock_flags(&s)||b->altered_item(item)||b->complex_use_main(item)||b->complex_unit(item)||
       !lop_item_use_current(&s)||!lop_item_field(s.consume,0xa8,&source_buff,8)||source_buff!=code||
       !lop_stat_effect_current(s.stats.binding,LOP_ABNORMAL_DURATION_EFFECT_BIT))return false;
    *proof=s.stats.binding;return true;
}
// Existing UseItemApproval entry owner calls for EVERY ordinary/unknown/
// foreign approval to mask nested sources; restore predecessor after its
// original. This does not install a competing item-approval entry.
static inline LOPAbnormalApproval lop_abnormal_begin_item_approval(uintptr_t image,uintptr_t lr,void *system,void *item,
                                      int32_t cost,void *actor,bool notify_ui,bool current_lease_verified) {
    LOPAbnormalApproval previous={0};
    if(!MGT_MAILBOX_ON_GAME_THREAD())return previous;
    previous=lop_abnormal_approval;lop_abnormal_approval=(LOPAbnormalApproval){0};
    if(!current_lease_verified || lop_abnormal_approval_generation==UINT64_MAX || !lop_abnormal_duration_hooks_ready() ||
       !(atomic_load(&lop_stat_effects)&LOP_ABNORMAL_DURATION_EFFECT_BIT) ||
       image!=lop_abnormal_image||!image||lr<image||cost!=1||!actor||
       !((lr-image==LOP_ITEM_APPROVAL_DIRECT_RETURN_RVA&&notify_ui)||
         (lr-image==LOP_ITEM_APPROVAL_ANIM_RETURN_RVA&&!notify_ui)))return previous;
    const LOPItemHookBindings *b=&lop_item_native_bindings;
    void *common=NULL;uint64_t source=0;
    if(b->item_system()!=system||!b->kind(item,LOP_ITEM_KIND_ITEM)||
       !lop_item_field(item,0x38,&common,sizeof common)||common!=b->common_info(item)||
       !lop_item_field(common,0x28,&source,8)||!(uint32_t)source)return previous;
    for(size_t i=0;i<sizeof lop_abnormal_buff_rules/sizeof *lop_abnormal_buff_rules;++i)
        if(b->find_name(lop_abnormal_buff_rules[i].self_source_item)==source) {
            uint64_t expected=b->find_name(lop_abnormal_buff_rules[i].code);
            LOPEventBinding proof={0};
            if(lop_abnormal_native_item_origin(item,actor,(unsigned)i+1,expected,&proof))
                lop_abnormal_approval=lop_abnormal_approval_record(&lop_abnormal_native,proof,actor,item,
                    (unsigned)i+1,expected,notify_ui,true);
            break;
        }
    return previous;
}
#if defined(MGT_LOP_ABNORMAL_BRIDGE)
static void lop_item_approval_with_abnormal(LOPItemApprovalOriginal original,const LOPItemHookBindings *b,
    uintptr_t image,uintptr_t lr,void *system,void *item,int32_t cost,void *actor,bool notify_ui) {
    if(!MGT_MAILBOX_ON_GAME_THREAD()) {
        lop_item_approval_dispatch(original,b,image,lr,system,item,cost,actor,notify_ui);return;
    }
    uint64_t generation=lop_abnormal_approval_generation;
    // Every entry masks outer provenance, including unknown, foreign and
    // unverified approvals; existing item-debit dispatcher remains intact.
    LOPAbnormalApproval previous=lop_abnormal_begin_item_approval(image,lr,system,item,cost,actor,notify_ui,
        lop_abnormal_bridge_current());
    if(generation==UINT64_MAX||generation!=lop_abnormal_approval_generation||!lop_abnormal_bridge_current())
        lop_abnormal_approval=(LOPAbnormalApproval){0};
    lop_item_approval_dispatch(original,b,image,lr,system,item,cost,actor,notify_ui);
    // Unconditional clear of the inner frame. A retired lease/owner or an
    // invalidation (including disable/re-enable in the same owner) must
    // never resurrect the saved parent, even if the native original reenters.
    lop_abnormal_restore_approval(&lop_abnormal_native,previous,generation,lop_abnormal_bridge_current());
}
#endif
__attribute__((used,naked,noinline)) static void lop_abnormal_carcass_trampoline(void *p){
    __asm__ volatile(".long 0xd10203ff\n" ".long 0xa9026ffc\n" ".long 0xa90367fa\n" ".long 0xa9045ff8\n"
        "adrp x16,_lop_abnormal_carcass_resume@PAGE\n" "ldr x16,[x16,_lop_abnormal_carcass_resume@PAGEOFF]\n" "br x16\n");
}
__attribute__((used,naked,noinline)) static void lop_abnormal_volume_trampoline(void *p){
    __asm__ volatile(".long 0xd101c3ff\n" ".long 0xa9016ffc\n" ".long 0xa90267fa\n" ".long 0xa9035ff8\n"
        "adrp x16,_lop_abnormal_volume_resume@PAGE\n" "ldr x16,[x16,_lop_abnormal_volume_resume@PAGEOFF]\n" "br x16\n");
}
__attribute__((used,naked,noinline)) static void lop_abnormal_build_trampoline(void *p,uint64_t name,int32_t amount,float factor,LOPAbnormalBuildupPayload payload){
    __asm__ volatile(".long 0xd10383ff\n" ".long 0x6d0823e9\n" ".long 0xa90967fa\n" ".long 0xa90a5ff8\n"
        "adrp x16,_lop_abnormal_build_resume@PAGE\n" "ldr x16,[x16,_lop_abnormal_build_resume@PAGEOFF]\n" "br x16\n");
}
__attribute__((used,naked,noinline)) static void lop_abnormal_handle_trampoline(void *opaque,void *item,int32_t cost,void *actor,bool notify){
    __asm__ volatile(".long 0x6db733ed\n" ".long 0x6d012beb\n" ".long 0x6d0223e9\n" ".long 0xa9036ffc\n"
        "adrp x16,_lop_abnormal_handle_resume@PAGE\n" "ldr x16,[x16,_lop_abnormal_handle_resume@PAGEOFF]\n" "br x16\n");
}
__attribute__((used,naked,noinline)) static int64_t lop_abnormal_put_on_trampoline(void *p,const uint64_t *name,const void *payload){
    __asm__ volatile(".long 0xd10183ff\n" ".long 0xa9025ff8\n" ".long 0xa90357f6\n" ".long 0xa9044ff4\n"
        "adrp x16,_lop_abnormal_put_on_resume@PAGE\n" "ldr x16,[x16,_lop_abnormal_put_on_resume@PAGEOFF]\n" "br x16\n");
}
__attribute__((used,naked,noinline)) static void lop_abnormal_countdown_trampoline(void *p,float delta){
    __asm__ volatile(".long 0x6dbd23e9\n" ".long 0xa9014ff4\n" ".long 0xa9027bfd\n" ".long 0x910083fd\n"
        "adrp x16,_lop_abnormal_countdown_resume@PAGE\n" "ldr x16,[x16,_lop_abnormal_countdown_resume@PAGEOFF]\n" "br x16\n");
}
#ifdef MGT_LOP_INV_STATUS_BRIDGE
static inline void lop_abnormal_source_with_inv_status(LOPAbnormalSourceOriginal,const LOPAbnormalBindings *,void *,uintptr_t,uintptr_t);
static inline void lop_abnormal_build_with_inv_status(LOPAbnormalBuildupOriginal,const LOPAbnormalBindings *,uintptr_t,uintptr_t,void *,uint64_t,int32_t,float,LOPAbnormalBuildupPayload);
static inline int64_t lop_abnormal_put_on_with_inv_status(LOPAbnormalPutOnOriginal,const LOPAbnormalBindings *,uintptr_t,uintptr_t,void *,const uint64_t *,const void *);
#endif
__attribute__((used,noinline)) static void lop_abnormal_carcass_entry(void *p){
#ifdef MGT_LOP_INV_STATUS_BRIDGE
    lop_abnormal_source_with_inv_status(lop_abnormal_carcass_trampoline,&lop_abnormal_native,p,LOP_ABNORMAL_CARCASS_CLASS,LOP_ABNORMAL_CARCASS_RETURN_RVA);
#else
    lop_abnormal_source_dispatch(lop_abnormal_carcass_trampoline,&lop_abnormal_native,p,LOP_ABNORMAL_CARCASS_CLASS,LOP_ABNORMAL_CARCASS_RETURN_RVA);
#endif
}
__attribute__((used,noinline)) static void lop_abnormal_volume_entry(void *p){
#ifdef MGT_LOP_INV_STATUS_BRIDGE
    lop_abnormal_source_with_inv_status(lop_abnormal_volume_trampoline,&lop_abnormal_native,p,LOP_ABNORMAL_VOLUME_CLASS,LOP_ABNORMAL_VOLUME_RETURN_RVA);
#else
    lop_abnormal_source_dispatch(lop_abnormal_volume_trampoline,&lop_abnormal_native,p,LOP_ABNORMAL_VOLUME_CLASS,LOP_ABNORMAL_VOLUME_RETURN_RVA);
#endif
}
__attribute__((used,noinline)) static void lop_abnormal_build_entry(void *p,uint64_t key,int32_t amount,float factor,LOPAbnormalBuildupPayload payload){
#ifdef MGT_LOP_INV_STATUS_BRIDGE
    lop_abnormal_build_with_inv_status(lop_abnormal_build_trampoline,&lop_abnormal_native,lop_abnormal_image,
        (uintptr_t)__builtin_return_address(0),p,key,amount,factor,payload);
#else
    lop_abnormal_buildup_dispatch(lop_abnormal_build_trampoline,&lop_abnormal_native,lop_abnormal_image,
        (uintptr_t)__builtin_return_address(0),p,key,amount,factor,payload);
#endif
}
__attribute__((used,noinline)) static void lop_abnormal_handle_entry(void *opaque,void *item,int32_t cost,void *actor,bool notify){
    lop_abnormal_handle_dispatch(lop_abnormal_handle_trampoline,&lop_abnormal_native,lop_abnormal_image,
        (uintptr_t)__builtin_return_address(0),opaque,item,cost,actor,notify);
}
__attribute__((used,noinline)) static int64_t lop_abnormal_put_on_entry(void *p,const uint64_t *key,const void *payload){
#ifdef MGT_LOP_INV_STATUS_BRIDGE
    return lop_abnormal_put_on_with_inv_status(lop_abnormal_put_on_trampoline,&lop_abnormal_native,lop_abnormal_image,
        (uintptr_t)__builtin_return_address(0),p,key,payload);
#else
    return lop_abnormal_put_on_dispatch(lop_abnormal_put_on_trampoline,&lop_abnormal_native,lop_abnormal_image,
        (uintptr_t)__builtin_return_address(0),p,key,payload);
#endif
}
__attribute__((used,noinline)) static void lop_abnormal_countdown_entry(void *p,float delta){
    lop_abnormal_duration_dispatch(lop_abnormal_countdown_trampoline,&lop_abnormal_native,lop_abnormal_image,
        (uintptr_t)__builtin_return_address(0),p,delta);
}
__attribute__((used)) static int lop_install_abnormal_immunity_entries(uintptr_t image,uint64_t deadline){
    if(!MGT_MAILBOX_ON_GAME_THREAD()||!lop_abnormal_bind_native(image))return INSTALL_FAILURE;
    const uint32_t carcass[]={0x1e2e1000,0xaa1603e2,0xf9000be4,0x97f8336a};
    const uint32_t volume[]={0x1e2e1000,0xaa1303e1,0xaa1503e2,0xaa1403e4,0x97f6e387};
    const uint32_t dying_guard[]={0xf0029e28,0x9101e108,0xf9400101,0x97ffe24e,0x37003f00};
    if(!lop_item_exact_words(image,0x1441b08,carcass,4)||!lop_item_exact_words(image,0x1495a90,volume,5)||
       !lop_item_exact_words(image,0x124e958,dying_guard,5))return INSTALL_RESTART_REQUIRED;
    const uint32_t cw[]={0xd10203ff,0xa9026ffc,0xa90367fa,0xa9045ff8},vw[]={0xd101c3ff,0xa9016ffc,0xa90267fa,0xa9035ff8},
        bw[]={0xd10383ff,0x6d0823e9,0xa90967fa,0xa90a5ff8};
    int result=lop_item_pinned_install(image,LOP_ABNORMAL_CARCASS_RVA,cw,(uintptr_t)lop_abnormal_carcass_entry,
        &lop_abnormal_carcass_resume,&lop_abnormal_carcass_installed,deadline);
    if(!result)result=lop_item_pinned_install(image,LOP_ABNORMAL_VOLUME_RVA,vw,(uintptr_t)lop_abnormal_volume_entry,
        &lop_abnormal_volume_resume,&lop_abnormal_volume_installed,deadline);
    if(!result)result=lop_item_pinned_install(image,LOP_ABNORMAL_BUILD_RVA,bw,(uintptr_t)lop_abnormal_build_entry,
        &lop_abnormal_build_resume,&lop_abnormal_build_installed,deadline);
    return result;
}
__attribute__((used)) static int lop_install_abnormal_duration_entries(uintptr_t image,uint64_t deadline){
    if(!MGT_MAILBOX_ON_GAME_THREAD()||!lop_abnormal_bind_native(image))return INSTALL_FAILURE;
    const uint32_t approval[]={0xaa1803e1,0xaa1503e2,0xaa1703e3,0xaa1303e4,0x94000153};
    const uint32_t normal_effect[]={0x39410403,0x9100a3e1,0xaa1303e0,0x14000019};
    const uint32_t direct_lambda[]={0xaa1703e2,0x94000208};
    const uint32_t put[]={0xaa1503e0,0xaa1303e1,0x52800002,0x97f082f0};
    const uint32_t default_payload[]={0xb0029e62,0x91004042,0xaa1403e0,0xaa1303e1};
    const uint32_t tail[]={0xa9447bfd,0xa9434ff4,0x910143ff,0x17ffad0d};
    const uint32_t tick[]={0xaa1503e0,0x1e204100,0x97ffdbca};
    if(!lop_item_exact_words(image,0x16254bc,approval,5)||!lop_item_exact_words(image,0x1625b6c,normal_effect,4)||
       !lop_item_exact_words(image,0x1625bdc,direct_lambda,2)||!lop_item_exact_words(image,0x16264b4,put,4)||
       !lop_item_exact_words(image,0x12470e8,default_payload,4)||!lop_item_exact_words(image,0x12470f8,tail,4)||
       !lop_item_exact_words(image,0x1243b38,tick,3))return INSTALL_RESTART_REQUIRED;
    const uint32_t hw[]={0x6db733ed,0x6d012beb,0x6d0223e9,0xa9036ffc},pw[]={0xd10183ff,0xa9025ff8,0xa90357f6,0xa9044ff4},
        tw[]={0x6dbd23e9,0xa9014ff4,0xa9027bfd,0x910083fd};
    int result=lop_item_pinned_install(image,LOP_ABNORMAL_HANDLE_ITEM_RVA,hw,(uintptr_t)lop_abnormal_handle_entry,
        &lop_abnormal_handle_resume,&lop_abnormal_handle_installed,deadline);
    if(!result)result=lop_item_pinned_install(image,LOP_ABNORMAL_PUT_ON_RVA,pw,(uintptr_t)lop_abnormal_put_on_entry,
        &lop_abnormal_put_on_resume,&lop_abnormal_put_on_installed,deadline);
    if(!result)result=lop_item_pinned_install(image,LOP_ABNORMAL_COUNTDOWN_RVA,tw,(uintptr_t)lop_abnormal_countdown_entry,
        &lop_abnormal_countdown_resume,&lop_abnormal_countdown_installed,deadline);
    return result;
}
#endif
#endif
