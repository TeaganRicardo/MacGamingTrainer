#ifndef MGT_LOP_ITEM_HOOKS_H
#define MGT_LOP_ITEM_HOOKS_H

#include "LiesOfPItemEventPolicy.h"

// Only pinned local game event adapters; installation/effect publication is
// owned by the resident capability path. No generic hook, remote setter,
// polling or game-state writes. Unqualified/unknown events execute original.
enum {
    LOP_ITEM_ENEMY_DROP_RVA=0x161b2fc, LOP_ITEM_APPROVAL_RVA=0x1625394,
    LOP_ITEM_CONSUME_RVA=0x16246d0, LOP_ITEM_ENEMY_RETURN_RVA=0x1527260,
    LOP_ITEM_APPROVAL_ANIM_RETURN_RVA=0x13ed8a0, LOP_ITEM_APPROVAL_DIRECT_RETURN_RVA=0x1624e44,
    LOP_ITEM_APPROVAL_DEBIT_RETURN_RVA=0x1625518
};

typedef enum {
    LOP_ITEM_KIND_DROP, LOP_ITEM_KIND_SYSTEM, LOP_ITEM_KIND_INVENTORY, LOP_ITEM_KIND_ITEM,
    LOP_ITEM_KIND_PULSE, LOP_ITEM_KIND_NPC, LOP_ITEM_KIND_DEATH_INFO, LOP_ITEM_KIND_OBJECT_MANAGER,
    LOP_ITEM_KIND_CHALLENGE, LOP_ITEM_KIND_BOSS_CHALLENGE, LOP_ITEM_KIND_BOSS_RUSH
} LOPItemHookKind;

typedef struct LOPItemHookBindings LOPItemHookBindings;
struct LOPItemHookBindings {
    bool (*kind)(void *,LOPItemHookKind);
    bool (*story)(const LOPItemHookBindings *);
    void *(*drop_system)(void);
    void *(*item_system)(void);
    void *(*object_manager)(void);
    void *(*local_player)(void *);
    void *(*actor_world)(const void *);
    void *(*death_info)(void *);
    void *(*challenge_mode)(void);
    bool (*challenge_active)(void *,uint8_t);
    bool (*inventory_has_item)(void *,void *);
    void *(*common_info)(const void *);
    void *(*consume_info)(const void *);
    void *(*altered_item)(void *);
    bool (*complex_use_main)(const void *);
    void *(*complex_unit)(const void *);
    void *(*pulse_item)(void *);
    int32_t (*max_recharge)(const void *);
    uint64_t (*find_name)(const char *);
};

// Float coefficient is lease/effect-gated by the resident. Merely setting
// the internal preference cannot activate an event or change game currency.
_Static_assert(sizeof(float)==sizeof(uint32_t), "LoP Ergo factor requires native Float bits");
static atomic_uint_least32_t lop_enemy_ergo_factor_bits=ATOMIC_VAR_INIT(UINT32_C(0x3f800000));
static inline bool lop_item_ergo_factor_set(float value) {
    if(!isfinite(value)||value<1.0f||value>10.0f) return false;
    uint32_t bits;memcpy(&bits,&value,sizeof bits);atomic_store(&lop_enemy_ergo_factor_bits,bits);
    return true;
}
static inline float lop_item_ergo_factor(void) {
    uint32_t bits=atomic_load(&lop_enemy_ergo_factor_bits);float value;memcpy(&value,&bits,sizeof value);
    return value;
}

static inline bool lop_item_field(const void *object,size_t offset,void *out,size_t size) {
    const uintptr_t base=(uintptr_t)object;
    return base && out && size && offset<=UINTPTR_MAX-base && size-1<=UINTPTR_MAX-base-offset &&
        readSelf(base+offset,out,size);
}

static inline bool lop_item_base_scope(LOPStatHookScope *scope,LOPEventOwner *owner) {
    const uint64_t epoch=atomic_load(&active_epoch);
    if(!lop_stat_lease_current(epoch)) return false;
    void *player=mgt_unreal_player(&api.ue,mgt_unreal_world(&api.ue),api.stats.player_class),*component=NULL;
    if(!lop_item_field(player,LOP_PAWN_STAT_COMPONENT_OFFSET,&component,sizeof component) || !component) return false;
    return lop_stat_hook_scope(scope,component,owner) && owner->player==player;
}

static inline bool lop_item_identity_is(void *object,uint64_t identity) {
    return identity && mgt_unreal_identity(&api.ue,object)==identity;
}
static inline bool lop_item_resolve_weak(const void *object,size_t offset,void *expected) {
    MGTUnrealWeakObject weak={-1,0};
    return expected && lop_item_field(object,offset,&weak,sizeof weak) && weak.index>=0 && weak.serial &&
        api.ue.weak_get(&weak)==expected;
}

// The caller-specific NPC death proof uses native DeathInfo on that exact
// actor, not the old saved death-drop or a generic AcquireSoul call. The
// formal x2 is the actual NPC and x3 the final native difficulty-adjusted
// amount (after ordinary stat/buff/NGP math). Conservative direct local
// murderer only; ally/projectile/kill-zone/suicide/unknown owners stay native.
typedef struct {
    LOPStatHookScope stats;
    const LOPItemHookBindings *bindings;
    void *drop,*enemy,*death,*manager;
    uint64_t drop_id,enemy_id,death_id,manager_id;
} LOPEnemyErgoScope;
static inline bool lop_enemy_ergo_current(void *raw) {
    LOPEnemyErgoScope *s=raw;
    const LOPItemHookBindings *b=s->bindings;
    if(!lop_stat_hook_current(&s->stats) || !b->story(b) ||
       b->drop_system()!=s->drop || !lop_item_identity_is(s->drop,s->drop_id) ||
       b->object_manager()!=s->manager || !lop_item_identity_is(s->manager,s->manager_id) ||
       b->local_player(s->manager)!=s->stats.scope.player ||
       !lop_item_identity_is(s->enemy,s->enemy_id) || b->actor_world(s->enemy)!=s->stats.scope.world ||
       b->actor_world(s->stats.scope.player)!=s->stats.scope.world || !api.stats.is_dead(s->enemy) ||
       b->death_info(s->enemy)!=s->death || !lop_item_identity_is(s->death,s->death_id)) return false;
    uint8_t generate=0,suicide=1,killzone=1;
    // Reflected ULReasonForDeathInfo::DeadBody/Murderer weak fields,
    // GenerateExp gate used by DeadCharacter and exact bool setters.
    return lop_item_resolve_weak(s->death,0x28,s->enemy) &&
        lop_item_resolve_weak(s->death,0x1f0,s->stats.scope.player) &&
        lop_item_field(s->death,0x261,&generate,1) && generate==1 &&
        lop_item_field(s->death,0x253,&suicide,1) && suicide==0 &&
        lop_item_field(s->death,0x271,&killzone,1) && killzone==0 &&
        lop_stat_hook_current(&s->stats);
}
static inline bool lop_enemy_ergo_scope(const LOPItemHookBindings *b,void *drop,void *enemy,LOPEnemyErgoScope *s) {
    if(!b || !b->kind || !b->story || !b->drop_system || !b->object_manager || !b->local_player ||
       !b->actor_world || !b->death_info || !drop || !enemy || !api.stats.is_dead) return false;
    *s=(LOPEnemyErgoScope){.bindings=b};LOPEventOwner owner;
    if(!lop_item_base_scope(&s->stats,&owner) || owner.player==enemy || !b->story(b) ||
       drop!=b->drop_system() || !b->kind(drop,LOP_ITEM_KIND_DROP) || !b->kind(enemy,LOP_ITEM_KIND_NPC) ||
       b->actor_world(enemy)!=s->stats.scope.world || !api.stats.is_dead(enemy)) return false;
    s->drop=drop;s->enemy=enemy;s->manager=b->object_manager();
    if(!s->manager || !b->kind(s->manager,LOP_ITEM_KIND_OBJECT_MANAGER) || b->local_player(s->manager)!=owner.player) return false;
    s->death=b->death_info(enemy);
    if(!s->death || !b->kind(s->death,LOP_ITEM_KIND_DEATH_INFO)) return false;
    s->drop_id=mgt_unreal_identity(&api.ue,drop);s->enemy_id=mgt_unreal_identity(&api.ue,enemy);
    s->death_id=mgt_unreal_identity(&api.ue,s->death);s->manager_id=mgt_unreal_identity(&api.ue,s->manager);
    return lop_enemy_ergo_current(s);
}

typedef void (*LOPEnemyErgoOriginal)(void *,const void *,void *,int32_t);
static inline void lop_enemy_ergo_dispatch(LOPEnemyErgoOriginal original,const LOPItemHookBindings *b,
                                           uintptr_t image,uintptr_t lr,void *drop,const void *name,
                                           void *enemy,int32_t amount) {
    int32_t actual=amount;
    if(image && lr>=image && lr-image==LOP_ITEM_ENEMY_RETURN_RVA && name && amount>0 &&
       (atomic_load(&lop_stat_effects)&LOP_EFFECT_ERGO_GAIN)) {
        const float factor=lop_item_ergo_factor();
        LOPEnemyErgoScope s;
        if(isfinite(factor)&&factor>1.0f&&factor<=10.0f && lop_enemy_ergo_scope(b,drop,enemy,&s)) {
            LOPItemEventOwner owner={s.stats.scope.player,drop,{lop_enemy_ergo_current,&s}};
            LOPItemEventContext event={LOP_ITEM_EVENT_ENEMY_DROP,LOP_ENEMY_ERGO_DROP_RETURN,
                s.stats.scope.player,drop,enemy,true};
            int32_t proposed=lop_item_event_ergo_award(owner,event,true,factor,amount,NULL,0);
            if(proposed!=amount && lop_item_ergo_factor()==factor &&
               lop_stat_effect_current(s.stats.binding,LOP_EFFECT_ERGO_GAIN)) actual=proposed;
        }
    }
    original(drop,name,enemy,actual);
}

// Only exact ordinary UseItemApproval and AnimNotify synchronous origin.
// This value contains no game pointer, mutable stock pointer or stack
// address. A nested approval always masks its parent (even if ineligible),
// and the previous value is restored after the original call. The only
// consumer is the exact inner BL return from the original approval. A stale
// value cannot manufacture a later admission; each real approval captures
// fresh current identities and every debit independently revalidates them.
// Unknown outer calls, force/torsion/currency/quest, altered/complex items,
// and failed native owner proof retain the original cost. No cost replay.
enum { LOP_ITEM_RULE_NONE=0, LOP_ITEM_RULE_PULSE=30 };
_Static_assert(sizeof lop_ordinary_items/sizeof lop_ordinary_items[0]+1==LOP_ITEM_RULE_PULSE, "LoP exact item rules changed");
typedef struct {
    LOPEventBinding binding;
    uint64_t system_id,inventory_id,item_id,code_id;
    unsigned rule;
    int32_t cost, observed_held;
} LOPItemApprovalWitness;
static LOPItemApprovalWitness lop_active_item_approval; // game-thread only, same synchronous call value
static inline void lop_restore_item_approval(LOPItemApprovalWitness *previous) { lop_active_item_approval=*previous; }

typedef struct {
    LOPStatHookScope stats;
    const LOPItemHookBindings *bindings;
    void *system,*inventory,*item,*common,*consume;
    uint64_t system_id,inventory_id,item_id,code_id;
    unsigned rule;
    uint8_t first,second;
    int32_t held,native_max;
} LOPItemUseScope;
static inline bool lop_item_rule_valid(unsigned rule) {
    return (rule>0 && rule<=sizeof lop_ordinary_items/sizeof lop_ordinary_items[0]) || rule==LOP_ITEM_RULE_PULSE;
}
static inline const char *lop_item_rule_code(unsigned rule) {
    return rule==LOP_ITEM_RULE_PULSE?LOP_PULSE_ITEM_CODE:
        lop_item_rule_valid(rule)?lop_ordinary_items[rule-1].code:NULL;
}
static inline uint32_t lop_item_rule_bit(unsigned rule) {
    return rule==LOP_ITEM_RULE_PULSE?LOP_EFFECT_PULSE:LOP_EFFECT_CONSUMABLE;
}
static inline bool lop_item_bindings_for_use(const LOPItemHookBindings *b) {
    return b && b->kind && b->story && b->item_system && b->inventory_has_item && b->common_info &&
        b->consume_info && b->altered_item && b->complex_use_main && b->complex_unit &&
        b->pulse_item && b->max_recharge && b->find_name;
}

static inline bool lop_item_stock_flags(LOPItemUseScope *s) {
    uint8_t quick=0,stack=0,once=1,humanity=1,change=1,unconsumable=1,recharge=0,
        recall=1,stack_use=1,force=1,toggle=1,inventory_use=1,helpmate=1,
        complex_type=1,complex_group=1,unit_type=1,target_type=1;
    int32_t cap=0,wealth=0,default_charge=0,charge_limit=0;
    uint64_t altered=0,consume_code=0,common_code=0;
    if(!lop_item_field(s->common,0x28,&common_code,8) || common_code!=s->code_id || !(uint32_t)common_code ||
       !lop_item_field(s->common,0x48,&s->first,1) || !lop_item_field(s->common,0x49,&s->second,1) ||
       !lop_item_field(s->common,0x12c,&quick,1) || quick!=1 ||
       !lop_item_field(s->common,0x134,&stack,1) || !lop_item_field(s->common,0x138,&cap,4) ||
       !lop_item_field(s->common,0x192,&once,1) || once ||
       !lop_item_field(s->common,0x1a9,&humanity,1) || humanity ||
       !lop_item_field(s->common,0x1aa,&change,1) || change ||
       !lop_item_field(s->consume,0x38,&consume_code,8) || consume_code!=s->code_id ||
       !lop_item_field(s->consume,0x40,&complex_type,1) || complex_type ||
       !lop_item_field(s->consume,0x41,&complex_group,1) || complex_group ||
       !lop_item_field(s->consume,0x42,&unit_type,1) || unit_type ||
       !lop_item_field(s->consume,0x9c,&unconsumable,1) || unconsumable ||
       !lop_item_field(s->consume,0x9d,&recharge,1) ||
       !lop_item_field(s->consume,0xa0,&default_charge,4) || !lop_item_field(s->consume,0xa4,&charge_limit,4) ||
       !lop_item_field(s->consume,0xb8,&recall,1) || recall ||
       !lop_item_field(s->consume,0xbc,&wealth,4) || wealth ||
       !lop_item_field(s->consume,0xc0,&stack_use,1) || stack_use ||
       !lop_item_field(s->consume,0xe8,&force,1) || force ||
       !lop_item_field(s->consume,0xf4,&toggle,1) || toggle ||
       !lop_item_field(s->consume,0xf8,&altered,8) || altered ||
       !lop_item_field(s->consume,0x100,&inventory_use,1) || inventory_use ||
       !lop_item_field(s->consume,0x101,&helpmate,1) || helpmate ||
       !lop_item_field(s->consume,0x102,&target_type,1) || target_type || !lop_item_field(s->item,0x40,&s->held,4) ||
       s->held<=0 || s->first!=2) return false;
    if(s->rule==LOP_ITEM_RULE_PULSE) return s->second==3 && stack==0 && cap==99 && recharge==1 && default_charge==0 && charge_limit==15;
    return lop_item_rule_valid(s->rule) && s->second==lop_ordinary_items[s->rule-1].second_category &&
        stack==1 && cap==lop_ordinary_items[s->rule-1].stock_cap && !recharge && default_charge==1 && charge_limit==1 && s->held<=cap;
}

static inline bool lop_item_use_current(void *raw) {
    LOPItemUseScope *s=raw;const LOPItemHookBindings *b=s->bindings;
    void *inventory=NULL,*common=NULL;
    uint64_t code=0;int32_t held=0;
    if(!lop_stat_hook_current(&s->stats) || !b->story(b) || b->item_system()!=s->system ||
       !lop_item_identity_is(s->system,s->system_id) ||
       !lop_item_field(s->system,0x180,&inventory,sizeof inventory) || inventory!=s->inventory ||
       !lop_item_identity_is(s->inventory,s->inventory_id) || !lop_item_identity_is(s->item,s->item_id) ||
       !b->inventory_has_item(s->inventory,s->item) ||
       !lop_item_field(s->item,0x38,&common,sizeof common) || common!=s->common ||
       !lop_item_field(s->common,0x28,&code,sizeof code) || code!=s->code_id ||
       !lop_item_field(s->item,0x40,&held,sizeof held) || held!=s->held ||
       (s->rule==LOP_ITEM_RULE_PULSE && b->pulse_item(s->inventory)!=s->item) ||
       b->consume_info(s->item)!=s->consume) return false;
    // Current content row and stock semantics must survive the same event
    // fence too. Re-read into a local copy, never replace the admitted count.
    LOPItemUseScope current=*s;
    return lop_item_stock_flags(&current) && current.held==s->held && current.first==s->first &&
        current.second==s->second && lop_stat_hook_current(&s->stats);
}

static inline bool lop_item_use_scope(const LOPItemHookBindings *b,void *system,void *item,
                                      unsigned known_rule,LOPItemUseScope *s) {
    if(!lop_item_bindings_for_use(b) || !system || !item) return false;
    *s=(LOPItemUseScope){.bindings=b,.system=system,.item=item};LOPEventOwner owner;
    if(!lop_item_base_scope(&s->stats,&owner) || !b->story(b) || b->item_system()!=system ||
       !b->kind(system,LOP_ITEM_KIND_SYSTEM) || !b->kind(item,LOP_ITEM_KIND_ITEM) ||
       !lop_item_field(system,0x180,&s->inventory,sizeof s->inventory) || !s->inventory ||
       !b->kind(s->inventory,LOP_ITEM_KIND_INVENTORY) || !b->inventory_has_item(s->inventory,item) ||
       !lop_item_field(item,0x38,&s->common,sizeof s->common) || !s->common || b->common_info(item)!=s->common ||
       !lop_item_field(s->common,0x28,&s->code_id,sizeof s->code_id) || !(uint32_t)s->code_id) return false;
    s->system_id=mgt_unreal_identity(&api.ue,system);s->inventory_id=mgt_unreal_identity(&api.ue,s->inventory);
    s->item_id=mgt_unreal_identity(&api.ue,item);
    if(!s->system_id || !s->inventory_id || !s->item_id || !lop_stat_hook_current(&s->stats)) return false;
    if(lop_item_rule_valid(known_rule)) {
        if(b->find_name(lop_item_rule_code(known_rule))!=s->code_id) return false;
        s->rule=known_rule;
    } else {
        if((atomic_load(&lop_stat_effects)&LOP_EFFECT_PULSE) && b->find_name(LOP_PULSE_ITEM_CODE)==s->code_id)
            s->rule=LOP_ITEM_RULE_PULSE;
        if(!s->rule && (atomic_load(&lop_stat_effects)&LOP_EFFECT_CONSUMABLE)) {
            for(size_t i=0;i<sizeof lop_ordinary_items/sizeof lop_ordinary_items[0];++i) {
                if(b->find_name(lop_ordinary_items[i].code)==s->code_id){s->rule=(unsigned)i+1;break;}
            }
        }
    }
    if(!lop_item_rule_valid(s->rule) || !(atomic_load(&lop_stat_effects)&lop_item_rule_bit(s->rule))) return false;
    s->consume=b->consume_info(item);
    if(!s->consume || !lop_item_stock_flags(s) || b->altered_item(item) || b->complex_use_main(item) || b->complex_unit(item)) return false;
    if(s->rule==LOP_ITEM_RULE_PULSE) {
        if(!b->kind(item,LOP_ITEM_KIND_PULSE) || b->pulse_item(s->inventory)!=item) return false;
        s->native_max=b->max_recharge(item);
        if(s->native_max<=0 || s->held>s->native_max) return false;
    }
    return lop_item_use_current(s);
}

typedef void (*LOPItemApprovalOriginal)(void *,void *,int32_t,void *,bool);
typedef void (*LOPItemConsumeOriginal)(void *,void *,int32_t);
static inline void lop_item_approval_dispatch(LOPItemApprovalOriginal original,const LOPItemHookBindings *b,
                                              uintptr_t image,uintptr_t lr,void *system,void *item,
                                              int32_t cost,void *actor,bool notify_ui) {
    if(!MGT_MAILBOX_ON_GAME_THREAD()) {original(system,item,cost,actor,notify_ui);return;}
    LOPItemApprovalWitness previous __attribute__((cleanup(lop_restore_item_approval)))=lop_active_item_approval;
    lop_active_item_approval=(LOPItemApprovalWitness){0};
    // Every invocation masks its parent. Only direct ordinary approval (UI
    // flag true) and actual animation notify (false) can capture a witness.
    const bool ordinary=image && lr>=image &&
        ((lr-image==LOP_ITEM_APPROVAL_DIRECT_RETURN_RVA && notify_ui) ||
         (lr-image==LOP_ITEM_APPROVAL_ANIM_RETURN_RVA && !notify_ui));
    if(ordinary && cost==1 && actor && (atomic_load(&lop_stat_effects)&(LOP_EFFECT_CONSUMABLE|LOP_EFFECT_PULSE))) {
        LOPItemUseScope s;
        if(lop_item_use_scope(b,system,item,0,&s) && actor==s.stats.scope.player &&
           lop_stat_effect_current(s.stats.binding,lop_item_rule_bit(s.rule))) {
            lop_active_item_approval=(LOPItemApprovalWitness){s.stats.binding,s.system_id,s.inventory_id,
                s.item_id,s.code_id,s.rule,cost,s.held};
        }
    }
    original(system,item,cost,actor,notify_ui);
}
static inline void lop_item_consume_dispatch(LOPItemConsumeOriginal original,const LOPItemHookBindings *b,
                                             uintptr_t image,uintptr_t lr,void *system,void *item,int32_t cost) {
    if(MGT_MAILBOX_ON_GAME_THREAD() && image && lr>=image && lr-image==LOP_ITEM_APPROVAL_DEBIT_RETURN_RVA && cost==1) {
        const LOPItemApprovalWitness captured=lop_active_item_approval;
        // Consume the one-shot proof before any possible native callback.
        // A repeated debit in the same original approval has no witness.
        lop_active_item_approval=(LOPItemApprovalWitness){0};
        if(lop_item_rule_valid(captured.rule) && captured.cost==cost && captured.binding.token &&
           lop_event_binding_current(captured.binding) && (atomic_load(&lop_stat_effects)&lop_item_rule_bit(captured.rule))) {
            LOPItemUseScope s;
            if(lop_item_use_scope(b,system,item,captured.rule,&s) &&
               captured.binding.token==s.stats.binding.token && captured.binding.epoch==s.stats.binding.epoch &&
               captured.system_id==s.system_id && captured.inventory_id==s.inventory_id &&
               captured.item_id==s.item_id && captured.code_id==s.code_id && captured.observed_held==s.held) {
                LOPItemEventOwner owner={s.stats.scope.player,system,{lop_item_use_current,&s}};
                LOPItemEventContext event={s.rule==LOP_ITEM_RULE_PULSE?LOP_ITEM_EVENT_PULSE_APPROVAL:LOP_ITEM_EVENT_ORDINARY_APPROVAL,
                    LOP_ITEM_APPROVAL_RETURN,s.stats.scope.player,system,s.stats.scope.player,true};
                bool preserve=false;
                if(s.rule==LOP_ITEM_RULE_PULSE) {
                    LOPPulseItemUse u={LOP_PULSE_ITEM_CODE,s.first,s.second,item,item,item,s.held,s.native_max,cost,true,true,true};
                    preserve=lop_item_event_preserve_pulse(owner,event,true,u);
                } else {
                    LOPOrdinaryItemUse u={lop_item_rule_code(s.rule),s.first,s.second,s.held,cost,item,item,true,true};
                    preserve=lop_item_event_preserve_ordinary(owner,event,true,u);
                }
                // Void native cost routine is the only suppressed call.
                // Original effect, event/HUD and approved outer path already ran.
                if(preserve && lop_stat_effect_current(s.stats.binding,lop_item_rule_bit(s.rule))) return;
            }
        }
    }
    original(system,item,cost);
}

#if defined(__arm64__) || defined(__aarch64__)
static uintptr_t lop_item_hooks_image;
static LOPItemHookBindings lop_item_native_bindings;
static atomic_bool lop_enemy_ergo_installed,lop_item_approval_installed,lop_item_consume_installed;
__attribute__((used)) static uintptr_t lop_enemy_ergo_resume,lop_item_approval_resume,lop_item_consume_resume;

static inline bool lop_item_native_kind(void *object,LOPItemHookKind kind) {
    uintptr_t rva=0,raw=0,vptr=0;
    switch(kind) {
        case LOP_ITEM_KIND_DROP:rva=0x18e9ca8;break;
        case LOP_ITEM_KIND_SYSTEM:rva=0x18ed748;break;
        case LOP_ITEM_KIND_INVENTORY:rva=0x18dc1d0;break;
        case LOP_ITEM_KIND_ITEM:rva=0x18e2cb0;break;
        case LOP_ITEM_KIND_PULSE:rva=0x18e5a54;break;
        case LOP_ITEM_KIND_NPC:rva=0x192079c;break;
        case LOP_ITEM_KIND_DEATH_INFO:rva=0x1899700;break;
        case LOP_ITEM_KIND_OBJECT_MANAGER:rva=0x193275c;break;
        case LOP_ITEM_KIND_CHALLENGE:rva=0x18115d4;break;
        case LOP_ITEM_KIND_BOSS_CHALLENGE:rva=0x1810148;break;
        case LOP_ITEM_KIND_BOSS_RUSH:rva=0x18103e8;break;
        default:return false;
    }
    if(!lop_item_hooks_image || !object || !lop_item_field(object,0,&vptr,sizeof vptr) || !vptr ||
       !lop_item_field(object,0x10,&raw,sizeof raw) || !raw || !mgt_unreal_identity(&api.ue,object)) return false;
    void *expected=((void *(*)(void))mgt_unreal_address(lop_item_hooks_image,rva))();
    void *actual=api.ue.get_class(object);
    return expected && actual==(void *)raw && (actual==expected || api.ue.is_child(actual,expected));
}
static inline bool lop_item_native_story(const LOPItemHookBindings *b) {
    void *challenge=b->challenge_mode(),*rush=NULL,*boss=NULL;
    uint8_t rush_state=UINT8_MAX,boss_state=UINT8_MAX;
    // Reflected ULBossBossRushData and ULBossChallengeData fields
    // ChallengeModeSystem+0x78/0x80 and ELChallengeStateType+0x28. Both
    // real data objects must be present/valid E_NONE, not merely false
    // from IsChallengeMode(AUTO) on an uninitialized/loading object.
    return challenge && b->kind(challenge,LOP_ITEM_KIND_CHALLENGE) &&
        lop_item_field(challenge,0x78,&rush,sizeof rush) && b->kind(rush,LOP_ITEM_KIND_BOSS_RUSH) &&
        lop_item_field(challenge,0x80,&boss,sizeof boss) && b->kind(boss,LOP_ITEM_KIND_BOSS_CHALLENGE) &&
        lop_item_field(rush,0x28,&rush_state,1) && rush_state==0 &&
        lop_item_field(boss,0x28,&boss_state,1) && boss_state==0 && !b->challenge_active(challenge,3);
}
static inline uint64_t lop_item_native_find(const char *code) {
    uint8_t ready=0;uint64_t result=0;
    // Exact FNameHelper::Make mode0 goes through FNamePoolShard::Find;
    // modes1/2 Store/create. Require initialized pool beforehand and only
    // our finite static known code strings. Never convert an arbitrary name.
    if(!lop_item_hooks_image || !code || !readSelf(lop_item_hooks_image+0x64c9000,&ready,1) || !(ready&1)) return 0;
    ((void (*)(uint64_t *,const char *,uint32_t))mgt_unreal_address(lop_item_hooks_image,0x1c40c60))(&result,code,0);
    return (uint32_t)result?result:0;
}
static inline bool lop_item_bind_native(uintptr_t image) {
    if(!image || image!=resident_image || image>UINTPTR_MAX-0x64c9000 ||
       (lop_item_hooks_image && lop_item_hooks_image!=image)) return false;
    if(lop_item_hooks_image) return true;
    lop_item_native_bindings=(LOPItemHookBindings){.kind=lop_item_native_kind,.story=lop_item_native_story,
        .drop_system=(void *(*)(void))(image+0x16ff7a0),.item_system=(void *(*)(void))(image+0x16e24e4),
        .object_manager=(void *(*)(void))(image+0x16dd324),.local_player=(void *(*)(void *))(image+0x165fa44),
        .actor_world=(void *(*)(const void *))(image+0x35edecc),.death_info=(void *(*)(void *))(image+0x130f78c),
        .challenge_mode=(void *(*)(void))(image+0x1700334),.challenge_active=(bool (*)(void *,uint8_t))(image+0x15addcc),
        .inventory_has_item=(bool (*)(void *,void *))(image+0x1368954),
        .common_info=(void *(*)(const void *))(image+0x1362198),.consume_info=(void *(*)(const void *))(image+0x13643b8),
        .altered_item=(void *(*)(void *))(image+0x1372020),.complex_use_main=(bool (*)(const void *))(image+0x1372014),
        .complex_unit=(void *(*)(const void *))(image+0x1371648),.pulse_item=(void *(*)(void *))(image+0x136acd0),
        .max_recharge=(int32_t (*)(const void *))(image+0x136edc4),.find_name=lop_item_native_find};
    lop_item_hooks_image=image;
    return true;
}

__attribute__((used,naked,noinline)) static void lop_enemy_ergo_trampoline(void *drop,const void *name,void *enemy,int32_t amount) {
    __asm__ volatile(".long 0xd10203ff\n" ".long 0xa90367fa\n" ".long 0xa9045ff8\n" ".long 0xa90557f6\n"
                     "adrp x16, _lop_enemy_ergo_resume@PAGE\n" "ldr x16,[x16,_lop_enemy_ergo_resume@PAGEOFF]\n" "br x16\n");
}
__attribute__((used,naked,noinline)) static void lop_item_approval_trampoline(void *system,void *item,int32_t cost,void *actor,bool notify_ui) {
    __asm__ volatile(".long 0xd10403ff\n" ".long 0xa90b67fa\n" ".long 0xa90c5ff8\n" ".long 0xa90d57f6\n"
                     "adrp x16, _lop_item_approval_resume@PAGE\n" "ldr x16,[x16,_lop_item_approval_resume@PAGEOFF]\n" "br x16\n");
}
__attribute__((used,naked,noinline)) static void lop_item_consume_trampoline(void *system,void *item,int32_t cost) {
    __asm__ volatile(".long 0xa9bd57f6\n" ".long 0xa9014ff4\n" ".long 0xa9027bfd\n" ".long 0x910083fd\n"
                     "adrp x16, _lop_item_consume_resume@PAGE\n" "ldr x16,[x16,_lop_item_consume_resume@PAGEOFF]\n" "br x16\n");
}
__attribute__((used,noinline)) static void lop_enemy_ergo_entry(void *drop,const void *name,void *enemy,int32_t amount) {
    if(!atomic_load(&lop_enemy_ergo_installed)) {lop_enemy_ergo_trampoline(drop,name,enemy,amount);return;}
    lop_enemy_ergo_dispatch(lop_enemy_ergo_trampoline,&lop_item_native_bindings,lop_item_hooks_image,
        (uintptr_t)__builtin_return_address(0),drop,name,enemy,amount);
}
#if defined(MGT_LOP_ABNORMAL_BRIDGE)
// Game-specific direct bridge; AbnormalHooks defines it after ItemHooks.
// The existing installed entry still owns every native approval invocation.
static void lop_item_approval_with_abnormal(LOPItemApprovalOriginal,const LOPItemHookBindings *,
    uintptr_t,uintptr_t,void *,void *,int32_t,void *,bool);
#endif
#if defined(MGT_LOP_GRINDSTONE_BRIDGE)
// One direct game-specific bridge, after the existing abnormal and item
// adapters. Both entries are unchanged pinned originals; this adds only
// synchronous provenance around EVERY invocation, including fallback.
static void lop_item_approval_with_grindstone(LOPItemApprovalOriginal,const LOPItemHookBindings *,
    uintptr_t,uintptr_t,void *,void *,int32_t,void *,bool);
static void lop_item_consume_with_grindstone(LOPItemConsumeOriginal,const LOPItemHookBindings *,
    uintptr_t,uintptr_t,void *,void *,int32_t);
#endif
__attribute__((used,noinline)) static void lop_item_approval_entry(void *system,void *item,int32_t cost,void *actor,bool notify_ui) {
    // Even a partially installed pair must mask its parent on the game
    // thread. If consume entry is not installed the original cost runs.
#if defined(MGT_LOP_GRINDSTONE_BRIDGE)
    lop_item_approval_with_grindstone(lop_item_approval_trampoline,&lop_item_native_bindings,lop_item_hooks_image,
        (uintptr_t)__builtin_return_address(0),system,item,cost,actor,notify_ui);
#elif defined(MGT_LOP_ABNORMAL_BRIDGE)
    lop_item_approval_with_abnormal(lop_item_approval_trampoline,&lop_item_native_bindings,lop_item_hooks_image,
        (uintptr_t)__builtin_return_address(0),system,item,cost,actor,notify_ui);
#else
    lop_item_approval_dispatch(lop_item_approval_trampoline,&lop_item_native_bindings,lop_item_hooks_image,
        (uintptr_t)__builtin_return_address(0),system,item,cost,actor,notify_ui);
#endif
}
__attribute__((used,noinline)) static void lop_item_consume_entry(void *system,void *item,int32_t cost) {
#if defined(MGT_LOP_GRINDSTONE_BRIDGE)
    lop_item_consume_with_grindstone(lop_item_consume_trampoline,&lop_item_native_bindings,lop_item_hooks_image,
        (uintptr_t)__builtin_return_address(0),system,item,cost);
#else
    if(!atomic_load(&lop_item_approval_installed) || !atomic_load(&lop_item_consume_installed)) {
        lop_item_consume_trampoline(system,item,cost);return;
    }
    lop_item_consume_dispatch(lop_item_consume_trampoline,&lop_item_native_bindings,lop_item_hooks_image,
        (uintptr_t)__builtin_return_address(0),system,item,cost);
#endif
}

// Use the resident's existing pinned installer, not a new patch mechanism.
// All three entry signatures and each admitted callsite's complete argument
// moves/BL are static for this exact supported build. Install does not enable.
static inline bool lop_item_exact_words(uintptr_t image,uintptr_t rva,const uint32_t *words,size_t n) {
    uint32_t actual[6];return n>0&&n<=sizeof actual/sizeof actual[0] &&
        readSelf(image+rva,actual,n*sizeof *words) && !memcmp(actual,words,n*sizeof *words);
}
static inline int lop_item_pinned_install(uintptr_t image,uintptr_t rva,const uint32_t words[4],uintptr_t wrapper,
                                         uintptr_t *resume,atomic_bool *installed,uint64_t deadline) {
    uint8_t original[16],expected[16],observed[16];
    if(atomic_load(installed)) {
        mgtArm64AbsoluteJump(expected,wrapper);
        return readSelf(image+rva,observed,sizeof observed)&&!memcmp(expected,observed,sizeof observed)?0:INSTALL_RESTART_REQUIRED;
    }
    memcpy(original,words,sizeof original);
    int result=lop_install_pinned_entry(image+rva,original,wrapper,resume,deadline);
    if(!result) atomic_store(installed,true);
    return result;
}
__attribute__((used)) static int lop_install_enemy_ergo_entry(uintptr_t image,uint64_t deadline) {
    if(!MGT_MAILBOX_ON_GAME_THREAD() || !lop_item_bind_native(image)) return INSTALL_FAILURE;
    const uint32_t call[]={0x9100c3e1,0xaa1703e0,0xaa1303e2,0xaa1603e3,0x9403d028};
    const uint32_t words[]={0xd10203ff,0xa90367fa,0xa9045ff8,0xa90557f6};
    if(!lop_item_exact_words(image,0x152724c,call,5)) return INSTALL_RESTART_REQUIRED;
    return lop_item_pinned_install(image,LOP_ITEM_ENEMY_DROP_RVA,words,(uintptr_t)lop_enemy_ergo_entry,
        &lop_enemy_ergo_resume,&lop_enemy_ergo_installed,deadline);
}
__attribute__((used)) static int lop_install_item_debit_entries(uintptr_t image,uint64_t deadline) {
    if(!MGT_MAILBOX_ON_GAME_THREAD() || !lop_item_bind_native(image)) return INSTALL_FAILURE;
    const uint32_t anim[]={0xb9400fe2,0xaa1503e1,0xaa1303e3,0x52800004,0x9408debe};
    const uint32_t direct[]={0xaa1403e1,0xaa1303e2,0xaa1603e3,0x52800024,0x94000155};
    const uint32_t debit[]={0xaa1603e0,0xaa1403e1,0xaa1503e2,0x97fffc6f};
    const uint32_t approval_words[]={0xd10403ff,0xa90b67fa,0xa90c5ff8,0xa90d57f6};
    const uint32_t debit_words[]={0xa9bd57f6,0xa9014ff4,0xa9027bfd,0x910083fd};
    if(!lop_item_exact_words(image,0x13ed88c,anim,5) || !lop_item_exact_words(image,0x1624e30,direct,5) ||
       !lop_item_exact_words(image,0x1625508,debit,4)) return INSTALL_RESTART_REQUIRED;
    int result=lop_item_pinned_install(image,LOP_ITEM_APPROVAL_RVA,approval_words,(uintptr_t)lop_item_approval_entry,
        &lop_item_approval_resume,&lop_item_approval_installed,deadline);
    if(result) return result;
    return lop_item_pinned_install(image,LOP_ITEM_CONSUME_RVA,debit_words,(uintptr_t)lop_item_consume_entry,
        &lop_item_consume_resume,&lop_item_consume_installed,deadline);
}
static inline bool lop_enemy_ergo_hook_ready(void) {return atomic_load(&lop_enemy_ergo_installed)&&!process_tainted;}
static inline bool lop_item_debit_hook_ready(void) {return atomic_load(&lop_item_approval_installed)&&atomic_load(&lop_item_consume_installed)&&!process_tainted;}
#endif
#endif
