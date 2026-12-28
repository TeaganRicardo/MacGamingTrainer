#ifndef MGT_LOP_WORLD_SPEED_H
#define MGT_LOP_WORLD_SPEED_H
// An explicit native coefficient transaction, not a maintained setting.
// Store only verified world/settings weak identities and previous/observed
// values. No timers, periodic setters, or cross-owner automatic reapply.
typedef struct { uint64_t world,settings; float original,written; bool owned,unknown; } LOPWorldSpeed;
static LOPWorldSpeed lop_world_speed;
static bool lop_world_speed_busy; // game-thread reentrancy
static inline bool lop_speed_exact(void *world,uint64_t world_id,uint64_t settings_id) {
    return world && world==mgt_unreal_world(&api.ue) &&
        mgt_unreal_identity(&api.ue,world)==world_id &&
        mgt_unreal_settings_identity(&api.ue,world)==settings_id;
}
static inline void lop_speed_uncertain(void) {
    lop_world_speed.unknown=true;
    atomic_store(&lop_stat_effects,0);
    atomic_store(&lop_stat_desired,0);
    lop_ergo_desire(1);(void)lop_item_ergo_factor_set(1);
    lop_damage_desired=lop_defense_desired=1;lop_damage_clear();lop_p1_forget();lop_p2_forget();
    (void)lop_weight_suspend();lop_death_ergo_invalidate();lop_light_dash_clear();
    process_tainted=1;
    if(active_lease.slot)(void)mgt_mailbox_poison(active_lease.slot,active_lease.hi,active_lease.lo);
    lop_event_request();
}
// Cleanup may run after the producer has already closed the lease. It
// restores ONLY a witnessed value still owned by the exact current world.
static bool lop_world_speed_restore(void) {
    if(lop_world_speed_busy)return true; // original transaction owns readback
    if(lop_world_speed.unknown)return false;
    if(!lop_world_speed.owned)return true;
    if(process_tainted)return false;
    LOPWorldSpeed prior=lop_world_speed;
    void *world=mgt_unreal_world(&api.ue);
    uint64_t world_id=mgt_unreal_identity(&api.ue,world),settings_id=mgt_unreal_settings_identity(&api.ue,world);
    if(!world_id || !settings_id)return false; // temporarily unobservable is not proven retirement
    if(world_id!=prior.world || settings_id!=prior.settings) {
        lop_world_speed=(LOPWorldSpeed){0};return true; // verified different owner, never touch old pointer
    }
    float actual=mgt_unreal_speed(&api.ue,world);
    if(!isfinite(actual)||!lop_speed_exact(world,world_id,settings_id))return false;
    if(actual!=prior.written) {lop_world_speed=(LOPWorldSpeed){0};return true;}
    if(actual==prior.original) {lop_world_speed=(LOPWorldSpeed){0};return true;}
    lop_world_speed_busy=true;
    api.ue.set_dilation(world,prior.original);
    float readback=mgt_unreal_speed(&api.ue,world);
    bool restored=readback==prior.original && lop_speed_exact(world,world_id,settings_id);
    lop_world_speed_busy=false;
    if(!restored){lop_speed_uncertain();return false;}
    lop_world_speed=(LOPWorldSpeed){0};
    return true;
}
static int lop_world_speed_apply(float requested,uint64_t token) {
    if(!isfinite(requested)||requested<0.25f||requested>3.0f)return LOP_INVALID;
    if(lop_world_speed_busy||lop_world_speed.unknown)return LOP_UNCONFIRMED;
    if(requested==1) {
        if(lop_world_speed_restore())return 0;
        lop_speed_uncertain();return LOP_UNCONFIRMED;
    }
    if(!session.token)return 0; // menu: durable preference only, never a native setter
    LOPEventBinding binding=lop_event_binding;
    if(token!=binding.token||!lop_event_binding_current(binding)||!lop_stat_lease_current(binding.epoch))return LOP_CHANGED;
    void *world=mgt_unreal_world(&api.ue);
    uint64_t world_id=mgt_unreal_identity(&api.ue,world),settings_id=mgt_unreal_settings_identity(&api.ue,world);
    if(world_id!=binding.world||!settings_id)return LOP_NOT_READY;
    float current=mgt_unreal_speed(&api.ue,world);
    if(!isfinite(current)||!lop_speed_exact(world,world_id,settings_id))return LOP_NOT_READY;
    if(lop_world_speed.owned&&(world_id!=lop_world_speed.world||settings_id!=lop_world_speed.settings||current!=lop_world_speed.written))
        lop_world_speed=(LOPWorldSpeed){0};
    if(!lop_world_speed.owned&&current!=1)return LOP_NOT_READY; // scripted/game-owned coefficient
    if(!lop_event_binding_current(binding)||!lop_stat_lease_flags_current(binding.epoch))return LOP_CHANGED;
    float baseline=lop_world_speed.owned?lop_world_speed.original:current;
    if(current==requested) {
        return lop_world_speed.owned?0:LOP_NOT_READY;
    }
    lop_world_speed_busy=true;
    api.ue.set_dilation(world,requested);
    float readback=mgt_unreal_speed(&api.ue,world);
    bool observed=isfinite(readback) && lop_speed_exact(world,world_id,settings_id) &&
        lop_event_binding_current(binding)&&lop_stat_lease_flags_current(binding.epoch);
    lop_world_speed_busy=false;
    if(!observed){lop_speed_uncertain();return LOP_UNCONFIRMED;}
    // The native setter can clamp a coefficient. Exact current ownership
    // and a finite observed value preserve restoration evidence even though
    // the requested business result did not match. Never claim success.
    lop_world_speed=readback==baseline ? (LOPWorldSpeed){0} :
        (LOPWorldSpeed){world_id,settings_id,baseline,readback,true,false};
    return readback==requested ? 0 : LOP_UNCONFIRMED;
}
static inline bool lop_world_speed_observe(LOPScene *scene) {
    scene->speed_owned=false;
    if(scene->player && scene->world) {
        float fresh=mgt_unreal_speed(&api.ue,scene->world);
        scene->speed=isfinite(fresh)?fresh:0;
    }
    if(!lop_world_speed.owned)return !lop_world_speed.unknown;
    void *world=mgt_unreal_world(&api.ue);
    uint64_t world_id=mgt_unreal_identity(&api.ue,world),settings_id=mgt_unreal_settings_identity(&api.ue,world);
    if(!world_id||!settings_id)return false;
    if(world_id!=lop_world_speed.world||settings_id!=lop_world_speed.settings) {
        lop_world_speed=(LOPWorldSpeed){0};return true;
    }
    float actual=mgt_unreal_speed(&api.ue,world);
    if(!isfinite(actual)||!lop_speed_exact(world,world_id,settings_id))return false;
    if(actual!=lop_world_speed.written){lop_world_speed=(LOPWorldSpeed){0};return true;}
    // A retained restoration obligation is not an admitted live owner.
    // Only an explicit cleanup or genuine lifecycle callback may restore it.
    if(!scene->player || !session.token)return false;
    scene->speed=actual;scene->speed_owned=true;return true;
}
#endif
