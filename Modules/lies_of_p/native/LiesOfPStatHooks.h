#ifndef MGT_LOP_STAT_HOOKS_H
#define MGT_LOP_STAT_HOOKS_H

// Build-pinned stat settlement hooks (1.14.0 arm64). This file is included
// after the resident API, mailbox and lease state declarations. No patch is
// installed merely by building/loading the library or connecting a lease.
#include "LiesOfPEventPolicy.h"
#include "Unreal/Arm64EventEntry.h"

enum { LOP_CONSUME_RVA = 0x12fe3c8 };
typedef struct { uintptr_t lr; uint8_t stat; LOPStatEvent event; uintptr_t entry; } LOPConsumeSite;
// Each address is the return PC of an independently decoded arm64 BL to
// ConsumeStat or an independently verified inherited-LR tail chain, not
// an address guessed from an enclosing function. Explicit CheatManager::Die
// and unknown reflected routes pass through.
static const LOPConsumeSite lop_consume_sites[] = {
    {0x13d1c00, 1, LOP_STAT_ADMITTED_DAMAGE, LOP_CONSUME_RVA},
    {0x13d1e38, 1, LOP_STAT_ADMITTED_DAMAGE, LOP_CONSUME_RVA},
    {0x13dde30, 2, LOP_STAT_ADMITTED_SPEND, LOP_CONSUME_RVA},
    {0x13deb10, 2, LOP_STAT_ADMITTED_SPEND, LOP_CONSUME_RVA},
    {0x13e0274, 2, LOP_STAT_ADMITTED_SPEND, LOP_CONSUME_RVA},
    {0x13e1310, 2, LOP_STAT_ADMITTED_SPEND, LOP_CONSUME_RVA},
    // OnStaminaConsume and the sprint UpdatePlayerStat tail preserve LR.
    {0x123a35c, 2, LOP_STAT_ADMITTED_SPEND, 0x13cf9c8},
    {0x123a3ac, 2, LOP_STAT_ADMITTED_SPEND, 0x13cf9c8},
    {0x14d5d4c, 2, LOP_STAT_ADMITTED_SPEND, 0x13cf9c8},
    {0x15787f4, 2, LOP_STAT_ADMITTED_SPEND, 0x1578b70},
    {0x1580274, 3, LOP_STAT_ADMITTED_SPEND, LOP_CONSUME_RVA},
    {0x13e02c8, 5, LOP_STAT_ADMITTED_SPEND, LOP_CONSUME_RVA},
    {0x13e1364, 5, LOP_STAT_ADMITTED_SPEND, LOP_CONSUME_RVA},
    {0x15803c0, 5, LOP_STAT_ADMITTED_SPEND, LOP_CONSUME_RVA},
};
static atomic_uint_fast32_t lop_stat_effects,lop_stat_desired;
static atomic_bool lop_consume_installed,lop_lifecycle_installed,lop_load_installed,lop_structure_validated;
// Only identities from an actual completed owner event (or explicit
// initial ready witness) are retained. No UObject pointer survives a turn.
typedef struct { uint64_t epoch, world, pawn, save, component, list, token; } LOPEventBinding;
static LOPEventBinding lop_event_binding;
static uintptr_t lop_stat_image;
static inline uint32_t lop_policy_effects(uint32_t mask) {
    return ((mask&1)?LOP_EFFECT_KEEP_HEALTH:0)|((mask&LOP_INVULNERABILITY)?LOP_EFFECT_INVULNERABLE:0)|((mask&2)?LOP_EFFECT_STAMINA:0)|
        ((mask&4)?LOP_EFFECT_FABLE:0)|((mask&8)?LOP_EFFECT_LEGION:0)|
        ((mask&LOP_REPAIR)?LOP_EFFECT_DURABILITY:0)|((mask&LOP_ORDINARY_CONSUMABLES)?LOP_EFFECT_CONSUMABLE:0)|((mask&LOP_PULSE_CELLS)?LOP_EFFECT_PULSE:0);
}
static inline uint32_t lop_policy_mask(uint32_t effects) {
    return ((effects&LOP_EFFECT_KEEP_HEALTH)?1u:0)|((effects&LOP_EFFECT_INVULNERABLE)?LOP_INVULNERABILITY:0)|((effects&LOP_EFFECT_STAMINA)?2u:0)|
        ((effects&LOP_EFFECT_FABLE)?4u:0)|((effects&LOP_EFFECT_LEGION)?8u:0)|
        ((effects&LOP_EFFECT_DURABILITY)?LOP_REPAIR:0)|((effects&LOP_EFFECT_CONSUMABLE)?LOP_ORDINARY_CONSUMABLES:0)|((effects&LOP_EFFECT_PULSE)?LOP_PULSE_CELLS:0);
}
static inline bool lop_hooks_installed(void) {
    return atomic_load(&lop_consume_installed) && atomic_load(&lop_lifecycle_installed) &&
        atomic_load(&lop_load_installed) && !process_tainted;
}
static inline uint32_t lop_event_capabilities(void);
__attribute__((used)) static uintptr_t lop_stat_resume;

static inline LOPStatEvent lop_consume_event(uintptr_t image, uintptr_t lr, uint32_t stat) {
    if (!image || lr < image) return LOP_STAT_UNVERIFIED_EVENT;
    uintptr_t relative = lr - image;
    for (size_t i = 0; i < sizeof lop_consume_sites / sizeof lop_consume_sites[0]; ++i)
        if (lop_consume_sites[i].lr == relative && lop_consume_sites[i].stat == stat)
            return lop_consume_sites[i].event;
    return LOP_STAT_UNVERIFIED_EVENT;
}

static inline bool lop_stat_lease_flags_current(uint64_t epoch) {
    // The game-thread predicate comes before accessing the game-owned slot.
    // Off-thread calls, retired/poisoned leases and disabled effects always
    // run the original. No pending command can manufacture an effect owner.
    if (!MGT_MAILBOX_ON_GAME_THREAD() || !epoch || !atomic_load(&leased) ||
        atomic_load(&active_epoch) != epoch || atomic_load(&process_tainted) ||
        atomic_load(&exited_epoch) >= epoch || atomic_load(&broken_epoch) >= epoch) return false;
    MGTMailboxSlot *slot = active_lease.slot;
    return slot && mgt_mailbox_validate(slot,active_lease.hi,active_lease.lo)==MGT_MAILBOX_OK &&
        slot->producer_pid==live_producer.pid && slot->target_pid==(uint32_t)getpid() &&
        !mgt_mailbox_flags(slot);
}
static inline bool lop_stat_lease_current(uint64_t epoch) {
    return lop_stat_lease_flags_current(epoch) && lop_producer_current(live_producer);
}
static inline uint32_t lop_stat_effect_bit(uint32_t stat) {
    switch (stat) {
        case 1: return LOP_EFFECT_KEEP_HEALTH;
        case 2: return LOP_EFFECT_STAMINA;
        case 3: return LOP_EFFECT_FABLE;
        case 5: return LOP_EFFECT_LEGION;
        default: return 0;
    }
}
static inline bool lop_event_binding_current(LOPEventBinding b) {
    return b.token && session.token==b.token && lop_event_binding.token==b.token &&
        lop_event_binding.epoch==b.epoch && lop_event_binding.world==b.world &&
        lop_event_binding.pawn==b.pawn && lop_event_binding.save==b.save &&
        lop_event_binding.component==b.component && lop_event_binding.list==b.list;
}
static inline bool lop_stat_effect_current(LOPEventBinding binding, uint32_t bit) {
    // No UE/native work follows this final admission. Producer liveness
    // query precedes the final short flag check; that check is the logical
    // linearization point for permitting this event's modification.
    return lop_producer_current(live_producer) && (atomic_load(&lop_stat_effects)&bit) &&
        lop_event_binding_current(binding) && lop_stat_lease_flags_current(binding.epoch);
}

typedef struct { uint64_t epoch; LOPEventBinding binding; LOPExecutionScope scope; } LOPStatHookScope;
static inline bool lop_stat_hook_current(void *raw) {
    LOPStatHookScope *context = raw;
    return lop_stat_lease_flags_current(context->epoch) && lop_event_binding_current(context->binding) &&
        lop_scope_current(&context->scope) && lop_event_binding_current(context->binding) &&
        lop_stat_lease_flags_current(context->epoch);
}
static inline bool lop_stat_hook_scope(LOPStatHookScope *context, void *component, LOPEventOwner *owner) {
    context->epoch = atomic_load(&active_epoch);
    if (!lop_stat_lease_current(context->epoch) || !session.token || lop_event_binding.epoch!=context->epoch || lop_event_binding.token!=session.token) return false;
    context->binding=lop_event_binding;
    void *world = mgt_unreal_world(&api.ue);
    void *player = mgt_unreal_player(&api.ue, world, api.stats.player_class);
    void *data=lop_current_data_candidate(&api,player);
    // Only a previously observed current scene owner is eligible. A new
    // pawn/save must obtain its own verified event/read before admission.
    context->scope = (LOPExecutionScope){.api = &api, .session=&session,.token=context->binding.token,.world = world, .player = player, .data = data,
        .world_identity = session.world, .player_identity = session.player, .save_identity = session.save};
    if (!lop_stat_hook_current(context) || !lop_scope_stats(&context->scope) ||
        context->scope.stat_owner.component != component ||
        context->scope.world_identity!=lop_event_binding.world ||
        context->scope.player_identity!=lop_event_binding.pawn ||
        context->scope.save_identity!=lop_event_binding.save ||
        context->scope.component_identity!=lop_event_binding.component ||
        context->scope.list_identity!=lop_event_binding.list ||
        !lop_stat_hook_current(context)) return false;
    *owner = (LOPEventOwner){.player=player, .owner=context->scope.stat_owner,
        .current={lop_stat_hook_current,context}};
    return true;
}

// KeepHealth is not a blanket LR policy: both native HP debit callers
// are shared by ordinary combat AND actorless/scripted death. A finite
// stack-owned ticket exists only during the already installed original
// ReceiveDamage / OnDamagedByAbnormal call. No pointer survives the turn.
typedef struct {
    LOPEventBinding binding;
    void *component;
    uintptr_t inner_lr;
    uint64_t generation;
    LOPOwnerFence source;
    bool claimed;
} LOPHealthSourceTicket;
static LOPHealthSourceTicket *lop_health_source; // UE game thread only
static uint64_t lop_health_source_generation=1; // process monotonic, never wraps
static inline void lop_health_source_invalidate(void){
    if(lop_health_source_generation!=UINT64_MAX)++lop_health_source_generation;
}
static inline LOPHealthSourceTicket lop_health_source_ticket(const LOPStatHookScope *s,uintptr_t lr,
    uint64_t generation,LOPOwnerFence source){
    return (LOPHealthSourceTicket){.binding=s->binding,.component=s->scope.stat_owner.component,
        .inner_lr=lr,.generation=generation,.source=source};
}
static inline bool lop_health_source_claim(uintptr_t image,uintptr_t lr,const LOPStatHookScope *scope,void *component){
    LOPHealthSourceTicket *t=lop_health_source;
    if(!t||t->claimed||!image||lr<image||lr-image!=t->inner_lr||t->component!=component||
       t->binding.epoch!=scope->epoch||t->binding.token!=scope->binding.token||
       t->generation!=lop_health_source_generation||t->generation==UINT64_MAX||
       !lop_event_binding_current(t->binding)||!t->source.current)return false;
    t->claimed=true; // exact native settlement may be admitted once
    return lop_owner_current(t->source)&&lop_health_source==t&&t->generation==lop_health_source_generation&&lop_event_binding_current(t->binding)&&
        lop_stat_effect_current(t->binding,LOP_EFFECT_KEEP_HEALTH);
}

typedef bool (*LOPConsumeOriginal)(void *,uint32_t,int32_t,bool);
static inline bool lop_consume_dispatch(LOPConsumeOriginal original, uintptr_t image, uintptr_t lr,
                                       void *component, uint32_t stat, int32_t amount, bool exceptional) {
    uint32_t effects = atomic_load(&lop_stat_effects);
    LOPStatEvent event = effects ? lop_consume_event(image,lr,stat) : LOP_STAT_UNVERIFIED_EVENT;
    if(stat==1&&(!MGT_MAILBOX_ON_GAME_THREAD()||!lop_health_source))return original(component,stat,amount,exceptional);
    if (event != LOP_STAT_UNVERIFIED_EVENT && amount > 0) {
        LOPStatHookScope context;
        LOPEventOwner owner;
        if (lop_stat_hook_scope(&context,component,&owner) &&
            lop_event_skip_consumption(&api.stats,effects,owner,component,(uint8_t)stat,amount,event) &&
            (stat!=1||lop_health_source_claim(image,lr,&context,component)) &&
            lop_stat_effect_current(context.binding,lop_stat_effect_bit(stat))) return true;
    }
    return original(component,stat,amount,exceptional);
}

#if defined(__arm64__) || defined(__aarch64__)
__attribute__((used,naked,noinline)) static bool lop_consume_trampoline(void *component,uint32_t stat,int32_t amount,bool exceptional) {
    __asm__ volatile(
        ".long 0xa9bc5ff8\n" ".long 0xa90157f6\n" ".long 0xa9024ff4\n" ".long 0xa9037bfd\n"
        "adrp x16, _lop_stat_resume@PAGE\n" "ldr x16, [x16, _lop_stat_resume@PAGEOFF]\n" "br x16\n");
}
__attribute__((used,noinline)) static bool lop_consume_entry(void *component,uint32_t stat,int32_t amount,bool exceptional) {
    uintptr_t lr = (uintptr_t)__builtin_return_address(0);
    return lop_consume_dispatch(lop_consume_trampoline,lop_stat_image,lr,component,stat,amount,exceptional);
}

// Exact initial admission for the pinned static trampoline. Not connected to
// a product command until live hook qualification and capability projection.
__attribute__((used)) static int lop_install_consume_entry(uintptr_t image,uint64_t deadline) {
    if (!MGT_MAILBOX_ON_GAME_THREAD() || !image || image > UINTPTR_MAX - 0x15803c0u) return INSTALL_FAILURE;
    uint8_t expected_patch[16], observed[16];
    mgtArm64AbsoluteJump(expected_patch,(uintptr_t)lop_consume_entry);
    if (atomic_load(&lop_consume_installed)) {
        return lop_stat_image == image && readSelf(image+LOP_CONSUME_RVA,observed,sizeof observed) &&
            !memcmp(expected_patch,observed,sizeof observed) ? 0 : INSTALL_RESTART_REQUIRED;
    }
    // Require each exact branch to point to the same known function. No
    // custom-address hook requests, retargeting or unchecked prologue copy.
    for (size_t i=0; i<sizeof lop_consume_sites/sizeof lop_consume_sites[0]; ++i) {
        const uintptr_t call = lop_consume_sites[i].lr-4;
        const int64_t difference = (int64_t)lop_consume_sites[i].entry-(int64_t)call;
        uint32_t instruction;
        const uint32_t branch = UINT32_C(0x94000000) | ((uint32_t)(difference/4)&UINT32_C(0x03ffffff));
        if (!readSelf(image+call,&instruction,sizeof instruction) || instruction != branch) return INSTALL_RESTART_REQUIRED;
    }
    const uintptr_t tails[][2]={{0x13cf9dc,LOP_CONSUME_RVA},{0x1578c90,0x13cf9c8}};
    for(size_t i=0;i<sizeof tails/sizeof tails[0];++i) {
        uint32_t instruction;
        const int64_t difference=(int64_t)tails[i][1]-(int64_t)tails[i][0];
        const uint32_t branch=UINT32_C(0x14000000)|((uint32_t)(difference/4)&UINT32_C(0x03ffffff));
        if(!readSelf(image+tails[i][0],&instruction,sizeof instruction) || instruction!=branch)
            return INSTALL_RESTART_REQUIRED;
    }
    const uint32_t words[4]={UINT32_C(0xa9bc5ff8),UINT32_C(0xa90157f6),UINT32_C(0xa9024ff4),UINT32_C(0xa9037bfd)};
    uint8_t original[16]; memcpy(original,words,sizeof original);
    // Hook installation is separate from effect enable. An uncertain patch
    // retains the initialized original continuation; all flags stay off.
    atomic_store(&lop_stat_effects,0);
    lop_stat_image=image;
    int result=lop_install_pinned_entry(image+LOP_CONSUME_RVA,original,(uintptr_t)lop_consume_entry,&lop_stat_resume,deadline);
    if (!result) atomic_store(&lop_consume_installed,true);
    return result;
}
#endif
#endif
