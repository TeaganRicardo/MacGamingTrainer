#ifndef MGT_LOP_DEATH_ERGO_HOOKS_H
#define MGT_LOP_DEATH_ERGO_HOOKS_H

#include "LiesOfPDeathErgoPolicy.h"

// One native death operation, never a retained dead-player capability.
// Central integration must call invalidate on EVERY lifecycle reset, capture
// immediately before the existing local-death reset, then run the original
// through run_original. Exactly that single reset may consume the ticket.
// Other resets, load/rebind, detach, closed lease and disabled intent refuse.
// No stat/Ergo/drop mutation or artificial death/respawn is performed here.
enum {
    LOP_DEATH_ERGO_EFFECT_BIT=1u<<12,
    LOP_DEATH_MAKE_RVA=0x15804ec, LOP_DEATH_QUERY_RVA=0x124729c,
    LOP_DEATH_MAKE_RETURN_RVA=0x1581f5c, LOP_DEATH_QUERY_RETURN_RVA=0x1580520,
    LOP_DEATH_IGNORE_KEY_RVA=0x66153b0, LOP_DEATH_MANAGER_RVA=0x17e85e0,
    LOP_DEATH_DATA_RVA=0x18be320, LOP_DEATH_SAVE_RVA=0x1987b6c,
    LOP_DEATH_STAT_RVA=0x19acdd4, LOP_DEATH_LIST_RVA=0x19ac364
};
typedef struct {
    bool (*read)(const void *,size_t,void *,size_t);
    bool (*kind)(void *,uintptr_t);
    bool (*story)(void);
    void *(*game_data)(void);
    void *(*manager)(void *);
    int32_t (*wallet)(void *);
    uint64_t (*state_key)(void);
    // Current lease-owned choice, not the ordinary live effects bit (which
    // is deliberately cleared by the required local-death lifecycle reset).
    bool (*desired)(void);
} LOPDeathErgoBindings;

typedef struct {
    LOPEventBinding owner;
    uint64_t serial,data,manager;
} LOPDeathErgoTicket;
typedef struct {
    void *world,*player,*data,*save,*manager;
} LOPDeathErgoPhysical;
typedef enum { LOP_DEATH_CLOSED,LOP_DEATH_ORIGINAL,LOP_DEATH_MAKE,LOP_DEATH_QUERY } LOPDeathErgoPhase;
typedef struct {
    LOPDeathErgoTicket ticket;
    const LOPDeathErgoBindings *bindings;
    uint64_t serial;
    LOPDeathErgoPhase phase;
} LOPDeathErgoActive;
// Only game thread may read/write these. Active stores weak identities,
// not raw UObject pointers, and is cleared before returning from original.
static uint64_t lop_death_ergo_serial,lop_death_ergo_consumed_serial;
static LOPDeathErgoActive lop_death_ergo_active;

static inline void lop_death_ergo_invalidate(void) {
    if(!MGT_MAILBOX_ON_GAME_THREAD())return;
    lop_death_ergo_active=(LOPDeathErgoActive){0};
    if(lop_death_ergo_serial!=UINT64_MAX)++lop_death_ergo_serial;
}
static inline bool lop_death_ergo_same_ticket(LOPDeathErgoTicket a,LOPDeathErgoTicket b) {
    return a.serial==b.serial && a.data==b.data && a.manager==b.manager &&
        a.owner.epoch==b.owner.epoch && a.owner.token==b.owner.token &&
        a.owner.world==b.owner.world && a.owner.pawn==b.owner.pawn &&
        a.owner.save==b.owner.save && a.owner.component==b.owner.component && a.owner.list==b.owner.list;
}
static inline bool lop_death_ergo_bindings_valid(const LOPDeathErgoBindings *b) {
    return b && b->read && b->kind && b->story && b->game_data && b->manager &&
        b->wallet && b->state_key && b->desired && api.stats.player_class && api.stats.is_dead;
}
static inline bool lop_death_ergo_component(const LOPDeathErgoBindings *b,void *component,
                                            uintptr_t kind,void *player,uint64_t identity) {
    void *owner=NULL;uint32_t flags=0;
    return b->kind(component,kind) && (!identity || mgt_unreal_identity(&api.ue,component)==identity) &&
        b->read(component,LOP_STAT_COMPONENT_FLAGS_OFFSET,&flags,sizeof flags) &&
        (flags&((1u<<24)|(1u<<25)))==(1u<<24) &&
        b->read(component,LOP_STAT_COMPONENT_OWNER_OFFSET,&owner,sizeof owner) && owner==player;
}

// This is deliberately not the living-stat GetStatInfo/HP fence. Native
// DeadCharacter accepts bit0 clear even if death processing has begun;
// base DeadCharacter sets bit0 before calling the exact MakeSoulExp route.
// Still require all preceding current admitted physical identities and
// the actual currently loaded same save/object, no raw address substitution.
static inline bool lop_death_ergo_physical(const LOPDeathErgoBindings *b,LOPDeathErgoTicket t,
                                           void *expected_player,bool dead,LOPDeathErgoPhysical *out) {
    if(!out || !lop_death_ergo_bindings_valid(b) || !MGT_MAILBOX_ON_GAME_THREAD() ||
       !t.owner.epoch || !t.owner.token || !t.owner.world || !t.owner.pawn || !t.owner.save ||
       !t.owner.component || !t.owner.list || !lop_stat_lease_current(t.owner.epoch) || !b->desired())return false;
    LOPDeathErgoPhysical s={0};
    s.world=mgt_unreal_world(&api.ue);
    if(!s.world || mgt_unreal_identity(&api.ue,s.world)!=t.owner.world)return false;
    s.player=mgt_unreal_player(&api.ue,s.world,api.stats.player_class);
    if(!s.player || (expected_player && s.player!=expected_player) ||
       mgt_unreal_identity(&api.ue,s.player)!=t.owner.pawn)return false;
    uint8_t death_flags=0;
    if(!b->read(s.player,0x490,&death_flags,1) || !!(death_flags&1)!=dead ||
       (dead && !api.stats.is_dead(s.player)) || !b->story())return false;
    s.data=b->game_data();
    if(!s.data || !b->kind(s.data,LOP_DEATH_DATA_RVA) ||
       (t.data && mgt_unreal_identity(&api.ue,s.data)!=t.data))return false;
    void *pawn_save=NULL,*data_save=NULL,*component=NULL,*list=NULL;
    if(!b->read(s.player,LOP_PAWN_SAVE_OFFSET,&pawn_save,sizeof pawn_save) ||
       !b->read(s.data,LOP_GAME_DATA_SAVE_OFFSET,&data_save,sizeof data_save) ||
       !pawn_save || data_save!=pawn_save || !b->kind(pawn_save,LOP_DEATH_SAVE_RVA) ||
       mgt_unreal_identity(&api.ue,pawn_save)!=t.owner.save)return false;
    s.save=pawn_save;
    if(!b->read(s.player,LOP_PAWN_STAT_COMPONENT_OFFSET,&component,sizeof component) ||
       !lop_death_ergo_component(b,component,LOP_DEATH_STAT_RVA,s.player,t.owner.component) ||
       !b->read(component,LOP_STAT_COMPONENT_LIST_OFFSET,&list,sizeof list) ||
       !b->kind(list,LOP_DEATH_LIST_RVA) || mgt_unreal_identity(&api.ue,list)!=t.owner.list)return false;
    if(!b->read(s.player,0x900,&s.manager,sizeof s.manager) ||
       !lop_death_ergo_component(b,s.manager,LOP_DEATH_MANAGER_RVA,s.player,t.manager) ||
       b->manager(s.player)!=s.manager)return false;
    // Native calls above may synchronously retire the lease/owner. Every
    // later admission also performs an independent full physical proof.
    if(!lop_stat_lease_flags_current(t.owner.epoch) || !b->desired())return false;
    *out=s;return true;
}

static inline LOPDeathErgoTicket lop_death_ergo_capture_for(const LOPDeathErgoBindings *b,
                                              void *self,bool feature_currently_verified) {
    if(!MGT_MAILBOX_ON_GAME_THREAD() || !feature_currently_verified || !self ||
       lop_death_ergo_serial==UINT64_MAX || lop_death_ergo_active.phase!=LOP_DEATH_CLOSED ||
       !(atomic_load(&lop_stat_effects)&LOP_DEATH_ERGO_EFFECT_BIT))return (LOPDeathErgoTicket){0};
    LOPDeathErgoTicket t={.owner=lop_event_binding,.serial=lop_death_ergo_serial};
    LOPDeathErgoPhysical p;
    if(!lop_event_binding_current(t.owner) || !lop_death_ergo_physical(b,t,self,false,&p))
        return (LOPDeathErgoTicket){0};
    t.data=mgt_unreal_identity(&api.ue,p.data);t.manager=mgt_unreal_identity(&api.ue,p.manager);
    // Capture cannot survive a reentrant reset, even if its physical
    // addresses return to their prior values before the native call.
    if(!t.data || !t.manager || t.serial!=lop_death_ergo_serial ||
       !lop_stat_effect_current(t.owner,LOP_DEATH_ERGO_EFFECT_BIT))
        return (LOPDeathErgoTicket){0};
    return t;
}

static inline bool lop_death_ergo_cleared_owner(void) {
    // The existing lifecycle reset owns this transition. Never reinstate
    // session.token or ordinary live effect bits to authorize a death.
    return !session.token && !lop_event_binding.token;
}
static inline bool lop_death_ergo_active_current(LOPDeathErgoTicket t,const LOPDeathErgoBindings *b,
                                                  LOPDeathErgoPhase phase) {
    return MGT_MAILBOX_ON_GAME_THREAD() && t.data && t.manager &&
        lop_death_ergo_active.phase==phase && lop_death_ergo_active.bindings==b &&
        lop_death_ergo_active.serial==lop_death_ergo_serial &&
        lop_death_ergo_same_ticket(t,lop_death_ergo_active.ticket) &&
        lop_death_ergo_cleared_owner() && b->desired() &&
        lop_stat_lease_flags_current(t.owner.epoch);
}

typedef void (*LOPDeathErgoOriginal)(void *);
typedef bool (*LOPDeathErgoQueryOriginal)(void *,uint64_t);

// Existing ALPCCharacter::DeadCharacter slot owner calls exactly this
// around its original after the one deliberate reset. No ticket restoration
// across nested native death operations (including a nonlocal one).
static inline void lop_death_ergo_run_original(const LOPDeathErgoBindings *b,LOPDeathErgoTicket t,
                                               void *self,LOPDeathErgoOriginal original) {
    if(!MGT_MAILBOX_ON_GAME_THREAD()){original(self);return;}
    lop_death_ergo_active=(LOPDeathErgoActive){0};
    LOPDeathErgoPhysical p;
    if(t.data && t.manager && t.serial<UINT64_MAX-1 && lop_death_ergo_serial==t.serial+1 &&
       lop_death_ergo_consumed_serial!=lop_death_ergo_serial) {
        // One attempt, even if a subsequent native observation refuses.
        // A copied ticket or same-address/flags ABA cannot offer it again.
        lop_death_ergo_consumed_serial=lop_death_ergo_serial;
        if(lop_death_ergo_cleared_owner() && lop_death_ergo_physical(b,t,self,false,&p) &&
           lop_death_ergo_serial==t.serial+1 && lop_death_ergo_cleared_owner())
            lop_death_ergo_active=(LOPDeathErgoActive){t,b,lop_death_ergo_serial,LOP_DEATH_ORIGINAL};
    }
    original(self);
    lop_death_ergo_active=(LOPDeathErgoActive){0};
}

static inline void lop_death_ergo_make_dispatch(LOPDeathErgoOriginal original,const LOPDeathErgoBindings *b,
                                                uintptr_t image,uintptr_t lr,void *player) {
    if(!MGT_MAILBOX_ON_GAME_THREAD()){original(player);return;}
    LOPDeathErgoTicket t=lop_death_ergo_active.ticket;LOPDeathErgoPhysical p;
    if(image && lr>=image && lr-image==LOP_DEATH_MAKE_RETURN_RVA &&
       lop_death_ergo_active_current(t,b,LOP_DEATH_ORIGINAL) &&
       lop_death_ergo_physical(b,t,player,true,&p) &&
       lop_death_ergo_active_current(t,b,LOP_DEATH_ORIGINAL))
        lop_death_ergo_active.phase=LOP_DEATH_MAKE;
    else lop_death_ergo_active=(LOPDeathErgoActive){0};
    original(player);
    lop_death_ergo_active=(LOPDeathErgoActive){0};
}

typedef struct {
    LOPDeathErgoTicket t;
    const LOPDeathErgoBindings *b;
    LOPDeathErgoPhysical p; // synchronously scoped only during this query
    uint64_t state_key;
    int32_t wallet;
} LOPDeathErgoQueryScope;
static inline bool lop_death_ergo_query_current(void *raw) {
    LOPDeathErgoQueryScope *s=raw;LOPDeathErgoPhysical fresh;
    return lop_death_ergo_active_current(s->t,s->b,LOP_DEATH_QUERY) &&
        lop_death_ergo_physical(s->b,s->t,s->p.player,true,&fresh) &&
        fresh.world==s->p.world && fresh.player==s->p.player && fresh.data==s->p.data &&
        fresh.save==s->p.save && fresh.manager==s->p.manager &&
        s->b->state_key()==s->state_key && s->b->wallet(fresh.data)==s->wallet &&
        lop_death_ergo_physical(s->b,s->t,s->p.player,true,&fresh) &&
        fresh.world==s->p.world && fresh.player==s->p.player && fresh.data==s->p.data &&
        fresh.save==s->p.save && fresh.manager==s->p.manager &&
        lop_death_ergo_active_current(s->t,s->b,LOP_DEATH_QUERY);
}

// FindActionState always executes its native original and preserves true.
// A false result may change only for the one currently nested exact query
// on the local player during native death. No global action-state override.
static inline bool lop_death_ergo_query_dispatch(LOPDeathErgoQueryOriginal original,const LOPDeathErgoBindings *b,
                                          uintptr_t image,uintptr_t lr,void *manager,uint64_t key) {
    if(!MGT_MAILBOX_ON_GAME_THREAD())return original(manager,key);
    LOPDeathErgoTicket t=lop_death_ergo_active.ticket;
    bool candidate=image && lr>=image && lr-image==LOP_DEATH_QUERY_RETURN_RVA &&
        lop_death_ergo_active_current(t,b,LOP_DEATH_MAKE);
    if(candidate)lop_death_ergo_active.phase=LOP_DEATH_QUERY; // claim before native original, no nested/replayed query
    bool native=original(manager,key);
    if(!candidate)return native;
    bool protect=native;LOPDeathErgoPhysical p;
    if(!native && lop_death_ergo_active_current(t,b,LOP_DEATH_QUERY) &&
       lop_death_ergo_physical(b,t,NULL,true,&p) && p.manager==manager) {
        uint64_t canonical=b->state_key();
        int32_t wallet=b->wallet(p.data);
        if((uint32_t)canonical && key==canonical && wallet>0 && wallet<=LOP_DEATH_ERGO_WALLET_MAX) {
            LOPDeathErgoQueryScope scope={t,b,p,canonical,wallet};
            LOPDeathErgoOwner owner={p.player,p.manager,p.data,p.save,{lop_death_ergo_query_current,&scope}};
            LOPDeathErgoContext event={.death_caller=LOP_DEATH_MAKE_SOUL_RETURN,
                .query_caller=LOP_DEATH_IGNORE_ERGO_QUERY_RETURN,.player=p.player,.action_manager=p.manager,
                .game_data=p.data,.pawn_save=p.save,.game_data_save=p.save,.state_key=key,
                .canonical_ignore_ergo_state_key=canonical,.observed_wallet=wallet,
                .exact_supported_death_scope=true,.canonical_key_verified=true,.native_death_confirmed=true,
                .loaded_story_save_confirmed=true,.challenge_mode_verified=true,.challenge_mode_active=false};
            // Last lease/current-choice/one-shot fence immediately precedes
            // choice of native result. The original wallet/drop/respawn route
            // is not reimplemented, skipped or repeated by this adapter.
            protect=lop_death_ergo_protection(owner,event,true,false) &&
                lop_death_ergo_query_current(&scope) && lop_stat_lease_current(t.owner.epoch) &&
                lop_death_ergo_active_current(t,b,LOP_DEATH_QUERY);
        }
    }
    lop_death_ergo_active=(LOPDeathErgoActive){0};
    return protect;
}

#if !defined(MGT_LOP_DEATH_ERGO_FIXTURE) && (defined(__arm64__) || defined(__aarch64__))
static atomic_bool lop_death_make_installed,lop_death_query_installed;
static uintptr_t lop_death_ergo_image;
static LOPDeathErgoBindings lop_death_ergo_bindings;
__attribute__((used)) static uintptr_t lop_death_make_resume,lop_death_query_resume;

static bool lop_death_native_kind(void *object,uintptr_t rva) {
    if(rva==LOP_DEATH_MANAGER_RVA) {
        void *player=mgt_unreal_player(&api.ue,mgt_unreal_world(&api.ue),api.stats.player_class);
        return lop_stock_act_manager(player,object);
    }
    return lop_structural_class(&api,object,rva);
}
static bool lop_death_native_story(void) {
    return lop_item_native_story(&lop_item_native_bindings);
}
static void *lop_death_native_data(void) {return api.combat.game_data();}
static void *lop_death_native_manager(void *player) {
    return ((void *(*)(void *))(lop_death_ergo_image+0x12eec20))(player);
}
static int32_t lop_death_native_wallet(void *data) {return api.economy.balance(data);}
static uint64_t lop_death_native_key(void) {
    uint64_t key=0;
    return lop_death_ergo_image && readSelf(lop_death_ergo_image+LOP_DEATH_IGNORE_KEY_RVA,&key,sizeof key) &&
        (uint32_t)key?key:0;
}

__attribute__((used,naked,noinline)) static void lop_death_make_trampoline(void *player) {
    __asm__ volatile(".long 0xd10243ff\n" ".long 0xa9055ff8\n" ".long 0xa90657f6\n" ".long 0xa9074ff4\n"
        "adrp x16, _lop_death_make_resume@PAGE\n" "ldr x16,[x16,_lop_death_make_resume@PAGEOFF]\n" "br x16\n");
}
__attribute__((used,naked,noinline)) static bool lop_death_query_trampoline(void *manager,uint64_t key) {
    __asm__ volatile(".long 0x6dbc23e9\n" ".long 0xa90157f6\n" ".long 0xa9024ff4\n" ".long 0xa9037bfd\n"
        "adrp x16, _lop_death_query_resume@PAGE\n" "ldr x16,[x16,_lop_death_query_resume@PAGEOFF]\n" "br x16\n");
}
__attribute__((used,noinline)) static void lop_death_make_entry(void *player) {
    lop_death_ergo_make_dispatch(lop_death_make_trampoline,&lop_death_ergo_bindings,
        lop_death_ergo_image,(uintptr_t)__builtin_return_address(0),player);
}
__attribute__((used,noinline)) static bool lop_death_query_entry(void *manager,uint64_t key) {
    const uintptr_t lr=(uintptr_t)__builtin_return_address(0);
    bool native=lop_death_ergo_query_dispatch(lop_death_query_trampoline,&lop_death_ergo_bindings,
        lop_death_ergo_image,lr,manager,key);
#if defined(MGT_LOP_ABNORMAL_INVUL_BRIDGE)
    // This is the already installed native query; native original executes once.
    // The separate positively captured abnormal HP caller may consume its own
    // exact ticket only, never the death-Ergo query or another native caller.
    return lop_abnormal_invul_query_after_native(lr,manager,key,native);
#else
    return native;
#endif
}
static inline bool lop_death_ergo_hooks_ready(void) {
    return lop_death_ergo_image && atomic_load(&lop_death_make_installed) &&
        atomic_load(&lop_death_query_installed) && !process_tainted;
}
static inline bool lop_death_ergo_partially_installed(void) {
    return atomic_load(&lop_death_make_installed)||atomic_load(&lop_death_query_installed);
}
static inline LOPDeathErgoTicket lop_death_ergo_capture(void *self,bool current_lease_verified) {
    return lop_death_ergo_capture_for(&lop_death_ergo_bindings,self,
        current_lease_verified && lop_death_ergo_hooks_ready());
}
static inline void lop_death_ergo_call_original(LOPDeathErgoTicket t,void *self,LOPDeathErgoOriginal original) {
    lop_death_ergo_run_original(&lop_death_ergo_bindings,t,self,original);
}

// Registration belongs to the owning resident. The existing exact pinned
// entry installer is reused; no generic patch/instruction-relocator or
// runtime installation by this header. Initial optional failure stays off;
// central current-lease verification must fence a failed prior installation.
__attribute__((used)) static int lop_install_death_ergo_entries(uintptr_t image,uint64_t deadline,
                                                                 bool (*desired)(void)) {
    if(!MGT_MAILBOX_ON_GAME_THREAD() || !desired || !image || image!=resident_image ||
       image>UINTPTR_MAX-LOP_DEATH_IGNORE_KEY_RVA ||
       (lop_death_ergo_image && (lop_death_ergo_image!=image || lop_death_ergo_bindings.desired!=desired)) ||
       !lop_item_bind_native(image))return INSTALL_FAILURE;
    // Exact outer base-death/story branch and nested ActMgr/FName query.
    const uint32_t death_call[]={0x9405f8fc,0x52800061,0x9400afa0,0x37000060,0xaa1303e0,0x97fff965};
    const uint32_t query_call[]={0x97f5b9c6,0xb4000100,0xb00284a8,0x910ec108,0xf9400101,0x97f31b60};
    const uint32_t make_words[]={0xd10243ff,0xa9055ff8,0xa90657f6,0xa9074ff4};
    const uint32_t query_words[]={0x6dbc23e9,0xa90157f6,0xa9024ff4,0xa9037bfd};
    if(!lop_item_exact_words(image,0x1581f44,death_call,6) ||
       !lop_item_exact_words(image,0x1580508,query_call,6))return INSTALL_RESTART_REQUIRED;
    lop_death_ergo_image=image;
    lop_death_ergo_bindings=(LOPDeathErgoBindings){lop_item_field,lop_death_native_kind,lop_death_native_story,
        lop_death_native_data,lop_death_native_manager,lop_death_native_wallet,lop_death_native_key,desired};
    int result=lop_item_pinned_install(image,LOP_DEATH_MAKE_RVA,make_words,(uintptr_t)lop_death_make_entry,
        &lop_death_make_resume,&lop_death_make_installed,deadline);
    if(result)return result;
    return lop_item_pinned_install(image,LOP_DEATH_QUERY_RVA,query_words,(uintptr_t)lop_death_query_entry,
        &lop_death_query_resume,&lop_death_query_installed,deadline);
}
#endif
#endif
