#ifndef MGT_LOP_LIFECYCLE_HOOKS_H
#define MGT_LOP_LIFECYCLE_HOOKS_H
// Included after stat hooks: lifecycle owns a lease-scoped identity, not
// an engine pointer or a periodically maintained effect.
static bool lop_waiting_ready_event; // game-thread only
static bool lop_ready_observed; // marker-only admission, not a native ready event
static bool lop_speed_cleanup_pending; // an observed retirement cannot execute a setter
static void lop_lifecycle_retire(bool hint, bool restore_speed) {
    lop_balance_release();
    if (lop_event_binding.token) lop_retire_unlocked_factors();
    lop_query_retire();
    lop_health_source_invalidate();lop_reinforce_invalidate();lop_grindstone_invalidate();
    lop_invulnerability_death_invalidate();lop_inv_status_invalidate();
    lop_death_ergo_invalidate(); // any reset invalidates a nested/outstanding native death ticket
    lop_light_dash_clear();
    atomic_store(&lop_stat_effects,0);
    (void)lop_weight_suspend(); // retain exact pending cleanup, no native dead/loading write
    (void)lop_item_ergo_factor_set(1);
    lop_damage_clear();lop_p1_clear();lop_p2_clear();
    if(restore_speed) {
        if(!lop_world_speed_restore())lop_speed_uncertain();
        lop_speed_cleanup_pending=false;
    } else if(lop_world_speed.owned) lop_speed_cleanup_pending=true;
    bool had_owner=lop_event_binding.token!=0;
    lop_event_binding=(LOPEventBinding){0};
    session=(LOPSession){0};
    lop_ready_observed=false;
    if(hint && had_owner && lop_stat_lease_current(atomic_load(&active_epoch)))
        (void)mgtMailboxSignalEvent(3);
}

static void lop_lifecycle_reset(bool hint) {lop_lifecycle_retire(hint,true);}
static void lop_lifecycle_invalidate(bool hint) {lop_lifecycle_retire(hint,false);}

// An explicit observation can prove an already-ready owner. Only the real
// native ready event (or an explicit effect command) may execute activation
// or retained cleanup. Reading the marker does not recreate that event.
static inline bool lop_lifecycle_acquire(void *actor,bool verified_ready,bool hint,bool native_ready) {
    uint64_t epoch=atomic_load(&active_epoch);
    if(!verified_ready || !actor || !lop_stat_lease_current(epoch)) return false;
    void *world=mgt_unreal_world(&api.ue);
    if(actor!=mgt_unreal_player(&api.ue,world,api.stats.player_class)) return false;
    LOPScene scene;
    lop_resolve(&api,&session,&scene);
    if(session.sample_missing) return false;
    if(!session.token || scene.world!=world || scene.player!=actor) {lop_lifecycle_retire(hint,native_ready);return false;}
    LOPExecutionScope scope=lop_scope(&api,&session,&scene);
    if(!lop_scope_stats(&scope) || !lop_scope_current(&scope) || scope.component_identity!=session.component || scope.list_identity!=session.list || !lop_stat_lease_flags_current(epoch)) {lop_lifecycle_retire(hint,native_ready);return false;}
    LOPEventBinding next={epoch,scope.world_identity,scope.player_identity,scope.save_identity,
        scope.component_identity,scope.list_identity,session.token};
    bool same=lop_event_binding.epoch==next.epoch && lop_event_binding.world==next.world &&
        lop_event_binding.pawn==next.pawn && lop_event_binding.save==next.save &&
        lop_event_binding.component==next.component && lop_event_binding.list==next.list &&
        lop_event_binding.token==next.token;
    if(lop_hooks_installed() && (!same || !atomic_load(&lop_structure_validated)) && !lop_first_live_invariants(&scope)) {
        atomic_store(&lop_structure_validated,false);
        lop_lifecycle_retire(hint,native_ready);
        return false;
    }
    if(lop_hooks_installed()) atomic_store(&lop_structure_validated,true);
    if(same && (!native_ready || !lop_ready_observed)) return true;
    if(!same) {
        lop_balance_release();
        if (lop_event_binding.token) lop_retire_unlocked_factors();
        lop_query_retire();
        lop_health_source_invalidate();lop_reinforce_invalidate();lop_grindstone_invalidate();
        lop_invulnerability_death_invalidate();lop_inv_status_invalidate();
        lop_death_ergo_invalidate();lop_light_dash_clear();lop_p2_clear();
        if(lop_event_binding.token)(void)lop_weight_suspend();
        // The prior effect admission is no longer current. Never replay a
        // command or carry a prior object's ownership into a replacement.
        atomic_store(&lop_stat_effects,0);
        bool replaced=lop_event_binding.token!=0;
        if(hint && replaced) (void)mgtMailboxSignalEvent(3);
        lop_event_binding=next;
        if(replaced && lop_world_speed.owned)lop_speed_cleanup_pending=true;
    }
    if(!native_ready) {lop_ready_observed=true;return true;}
    lop_ready_observed=false;
    if(lop_speed_cleanup_pending) {
        if(!lop_world_speed_restore()) {lop_speed_uncertain();return false;}
        lop_speed_cleanup_pending=false;
        if(!lop_event_binding_current(next) || !lop_stat_lease_flags_current(epoch))return false;
    }
    // Only the proven event activates the dormant policy, once per owner.
    uint32_t caps=lop_event_capabilities(), desired=atomic_load(&lop_stat_desired);
    if(caps && lop_stat_lease_current(epoch)) {
        lop_event_admit_policy(desired,lop_ergo_desired(),true);
    }
    if(hint && lop_stat_lease_flags_current(epoch)) (void)mgtMailboxSignalEvent(2);
    return true;
}
static inline bool lop_lifecycle_ready(void *actor,bool verified_ready,bool hint) {
    return lop_lifecycle_acquire(actor,verified_ready,hint,true);
}
static inline bool lop_lifecycle_observe_ready(void *actor) {
    return lop_lifecycle_acquire(actor,true,false,false);
}
typedef void (*LOPEndPlay)(void *,uint32_t);
typedef void (*LOPLifecycleCall)(void *);
#if defined(__arm64__) || defined(__aarch64__)
enum { LOP_PC_VPTR_RVA=0x585e340, LOP_MAP_VPTR_RVA=0x586f7d0,
       LOP_PC_END_RVA=0x15765d8, LOP_PC_READY_RVA=0x1576540, LOP_MAP_PRELOAD_RVA=0x1662cc4,
       LOP_PC_DEATH_RVA=0x1581e80 };
static uintptr_t lop_lifecycle_image;

__attribute__((used)) static uintptr_t lop_load_resume;
typedef bool (*LOPLoadGame)(void *,const void *,bool,uint8_t,void *);
enum { LOP_LOAD_GAME_RVA=0x15dad98, LOP_CHAR_SAVE_CLASS_RVA=0x1987b6c };
static LOPEndPlay lop_pc_end_original;
static LOPLifecycleCall lop_pc_ready_original,lop_map_preload_original,lop_pc_death_original;

static inline bool lop_exact_vptr(void *self,uintptr_t rva) {
    uintptr_t pointer;
    return self && lop_lifecycle_image && readSelf((uintptr_t)self,&pointer,sizeof pointer) &&
        pointer==lop_lifecycle_image+rva;
}
static inline bool lop_pc_ready_marker(void *self) {
    uint8_t ready[2]={0},respawn=1;
    return lop_exact_vptr(self,LOP_PC_VPTR_RVA) && readSelf((uintptr_t)self+0xfb0,ready,sizeof ready) &&
        readSelf((uintptr_t)self+0x491,&respawn,sizeof respawn) && ready[0]==0 && ready[1]==1 && respawn==0;
}
__attribute__((used)) static void lop_pc_end_entry(void *self,uint32_t reason) {
    if(MGT_MAILBOX_ON_GAME_THREAD() && atomic_load(&lop_lifecycle_installed) && lop_exact_vptr(self,LOP_PC_VPTR_RVA)) {
        uint64_t identity=mgt_unreal_identity(&api.ue,self);
        // A dying previously admitted object can stop resolving weakly.
        // Exact native local-PC slot + unobservable identity retires rather
        // than preserves potentially stale effects.
        if(!identity || identity==lop_event_binding.pawn) {lop_waiting_ready_event=true;lop_lifecycle_reset(true);}
    }
    lop_pc_end_original(self,reason);
}
__attribute__((used)) static void lop_pc_ready_entry(void *self) {
    lop_pc_ready_original(self);
    if(MGT_MAILBOX_ON_GAME_THREAD() && atomic_load(&lop_lifecycle_installed) && lop_pc_ready_marker(self) &&
       self==mgt_unreal_player(&api.ue,mgt_unreal_world(&api.ue),api.stats.player_class)) {
        // This is a process-level lifecycle barrier, even while detached.
        lop_waiting_ready_event=false;
        (void)lop_lifecycle_ready(self,true,true);
        // A genuine completed native ready callback, even detached, may
        // prove exact retained-row cleanup. No ordinary read or old marker.
        if(lop_weight_cleanup_pending())(void)lop_weight_resume_cleanup(self);
    }
}
__attribute__((used)) static void lop_map_preload_entry(void *self) {
    if(MGT_MAILBOX_ON_GAME_THREAD() && atomic_load(&lop_lifecycle_installed) &&
       (uintptr_t)__builtin_return_address(0)==lop_lifecycle_image+0x16fe7f0 &&
       lop_exact_vptr(self,LOP_MAP_VPTR_RVA)) {lop_waiting_ready_event=true;lop_lifecycle_reset(true);}
    lop_map_preload_original(self);
}
__attribute__((used)) static void lop_pc_death_entry(void *self) {
    LOPDeathErgoTicket death={0};
    if(MGT_MAILBOX_ON_GAME_THREAD() && atomic_load(&lop_lifecycle_installed) && lop_exact_vptr(self,LOP_PC_VPTR_RVA)) {
        // A verified still-living local death request is intercepted before
        // any owner retirement or native death bookkeeping. Depleted/dead
        // or unknown requests retain the existing real death path.
        if(lop_current_invul_death_verified&&lop_invulnerability_live_death_admit(self))return;
        uint64_t identity=mgt_unreal_identity(&api.ue,self);
        void *local=mgt_unreal_player(&api.ue,mgt_unreal_world(&api.ue),api.stats.player_class);
        if(!identity || identity==lop_event_binding.pawn || self==local) {
            // Capture only the exact already-admitted local death operation,
            // before its deliberate reset clears the living owner. It must
            // not survive another reset, lease close, or nested death.
            death=lop_death_ergo_capture(self,lop_current_death_verified);
            // Native death may retain the physical pawn and old ready marker.
            // Invalidate before base/death delegates and wait for genuine
            // post-init; never synthesize a revive or continue old policy.
            lop_waiting_ready_event=true;
            lop_lifecycle_reset(true);
        }
    }
    lop_death_ergo_call_original(death,self,lop_pc_death_original);
}
// The engine stores even a same-object character reload before dispatching
// native delegates. Invalidate before original to prevent old owner admission
// during those delegates. Account/failed initial guard remains passthrough.
static inline bool lop_load_game_dispatch(LOPLoadGame original,void *self,const void *name,
                                           bool success,uint8_t type,void *save,bool character_event) {
    bool retire=character_event && MGT_MAILBOX_ON_GAME_THREAD();
    if(retire) {lop_waiting_ready_event=true;lop_lifecycle_reset(true);}
    // The old fb1 marker can remain 1 on a same-physical save load. It
    // cannot establish readiness after this event. Await the real native
    // post-init callback; never replay prior settings from this function.
    return original(self,name,success,type,save);
}
__attribute__((used,naked,noinline)) static bool lop_load_trampoline(void *self,const void *name,bool success,uint8_t type,void *save) {
    __asm__ volatile(".long 0xd10103ff\n" ".long 0xa90157f6\n" ".long 0xa9024ff4\n" ".long 0xa9037bfd\n"
                     "adrp x16, _lop_load_resume@PAGE\n" "ldr x16, [x16, _lop_load_resume@PAGEOFF]\n" "br x16\n");
}
__attribute__((used,noinline)) static bool lop_load_entry(void *self,const void *name,bool success,uint8_t type,void *save) {
    bool event=false;
    if(atomic_load(&lop_lifecycle_installed) && MGT_MAILBOX_ON_GAME_THREAD() && success && save &&
       lop_structural_class(&api,save,LOP_CHAR_SAVE_CLASS_RVA)) {
        void *actor=mgt_unreal_player(&api.ue,mgt_unreal_world(&api.ue),api.stats.player_class);
        if(!actor || lop_current_data_candidate(&api,actor)!=self)
            return lop_load_trampoline(self,name,success,type,save);
        uint8_t actual_type=0;
        if(readSelf((uintptr_t)save+0x3c,&actual_type,sizeof actual_type) && (actual_type==2 || actual_type==6)) {
            event=true;
        }
    }
    return lop_load_game_dispatch(lop_load_trampoline,self,name,success,type,save,event);
}
static inline int lop_install_load_entry(uintptr_t image,uint64_t deadline) {
    if(atomic_load(&lop_load_installed)) {
        uint8_t expected[16],observed[16];
        mgtArm64AbsoluteJump(expected,(uintptr_t)lop_load_entry);
        return lop_lifecycle_image==image && readSelf(image+LOP_LOAD_GAME_RVA,observed,sizeof observed) &&
            !memcmp(expected,observed,sizeof observed)?0:INSTALL_RESTART_REQUIRED;
    }
    const uint32_t words[]={UINT32_C(0xd10103ff),UINT32_C(0xa90157f6),UINT32_C(0xa9024ff4),UINT32_C(0xa9037bfd)};
    uint8_t original[16];memcpy(original,words,sizeof original);
    int result=lop_install_pinned_entry(image+LOP_LOAD_GAME_RVA,original,(uintptr_t)lop_load_entry,&lop_load_resume,deadline);
    if(!result) atomic_store(&lop_load_installed,true);
    return result;
}

// Exact four stock virtual pointers, installed as a single bounded
// transaction. No game operation calls this until the capability gate is
// integrated. Failed/partial/foreign installation never reports ready;
// initialized originals remain resident pass-through on any uncertainty.
__attribute__((used)) static int lop_install_lifecycle_entries(uintptr_t image,uint64_t deadline) {
    if(!MGT_MAILBOX_ON_GAME_THREAD() || !image || image>UINTPTR_MAX-(LOP_MAP_VPTR_RVA+0x2d0)) return INSTALL_FAILURE;
    LOPPinnedSlot slots[]={
        {image+LOP_PC_VPTR_RVA+0x348,image+LOP_PC_END_RVA,(uintptr_t)lop_pc_end_entry},
        {image+LOP_PC_VPTR_RVA+0x8c8,image+LOP_PC_READY_RVA,(uintptr_t)lop_pc_ready_entry},
        {image+LOP_MAP_VPTR_RVA+0x2d0,image+LOP_MAP_PRELOAD_RVA,(uintptr_t)lop_map_preload_entry},
        {image+LOP_PC_VPTR_RVA+0x948,image+LOP_PC_DEATH_RVA,(uintptr_t)lop_pc_death_entry},
    };
    if(atomic_load(&lop_lifecycle_installed)) {
        if(lop_lifecycle_image!=image || lop_install_load_entry(image,deadline)!=0) return INSTALL_RESTART_REQUIRED;
        for(size_t i=0;i<sizeof slots/sizeof slots[0];++i) {
            uintptr_t value;
            if(!readSelf(slots[i].slot,&value,sizeof value) || value!=slots[i].wrapper) return INSTALL_RESTART_REQUIRED;
        }
        return 0;
    }
    if(lop_lifecycle_image && lop_lifecycle_image!=image) return INSTALL_RESTART_REQUIRED;
    lop_lifecycle_image=image;
    lop_pc_end_original=(LOPEndPlay)slots[0].original;
    lop_pc_ready_original=(LOPLifecycleCall)slots[1].original;
    lop_map_preload_original=(LOPLifecycleCall)slots[2].original;
    lop_pc_death_original=(LOPLifecycleCall)slots[3].original;
    int result=lop_install_load_entry(image,deadline);
    if(!result) result=lop_install_pinned_slots(slots,sizeof slots/sizeof slots[0],deadline);
    if(!result) atomic_store(&lop_lifecycle_installed,true);
    return result;
}
#endif
#endif
