#ifndef MGT_LOP_METRIC_LOCKS_H
#define MGT_LOP_METRIC_LOCKS_H

// Game-thread state. A multiplier is an event policy. Locking it preserves
// that policy when the current scene retires, without multiplying it again.
static uint32_t lop_factor_locks;
static void lop_retire_unlocked_factors(void) {
    if (!(lop_factor_locks & LOP_CAP_ERGO_GAIN)) lop_ergo_desire(1);
    if (!(lop_factor_locks & LOP_CAP_DAMAGE)) lop_damage_desired = 1;
    if (!(lop_factor_locks & LOP_CAP_DEFENSE)) lop_defense_desired = 1;
    if (!(lop_factor_locks & LOP_CAP_MOVEMENT)) lop_movement_desired = 1;
    if (!(lop_factor_locks & LOP_CAP_GUARD)) lop_guard_desired = 1;
    if (!(lop_factor_locks & LOP_CAP_ATTACK_SPEED)) lop_attack_speed_desired = 1;
    if (!(lop_factor_locks & LOP_CAP_ENEMY_ANIMATION)) lop_enemy_anim_desired = 1;
}

// Unlike a non-consuming feature, the explicitly requested fixed balance
// offsets both gains and spending. No UObject pointer survives the callback.
// Only a live lock schedules a successor. A stale callback owns no new work.
static struct {
    LOPEventBinding owner;
    int32_t target;
} lop_balance_lock;
static atomic_uint_fast64_t lop_balance_generation;

static void lop_balance_release(void) {
    atomic_fetch_add(&lop_balance_generation, 1);
    lop_balance_lock.owner = (LOPEventBinding){0};
}

static bool lop_balance_maintain(uint64_t generation) {
    if (generation != atomic_load(&lop_balance_generation) || !MGT_MAILBOX_ON_GAME_THREAD()) return false;
    LOPEventBinding owner = lop_balance_lock.owner;
    if (!owner.token || !lop_event_binding_current(owner) || !lop_stat_lease_current(owner.epoch)) return false;
    if (in_pump || installing || *api.ue.collecting) return true;
    LOPScene scene;
    LOPSession sample = session;
    lop_resolve_scene(&api, &sample, &scene, false);
    if (sample.token != owner.token) return false;
    // An active explicit balance lock can wait for a temporarily
    // unreadable gauge of the exact same owner, without a write or a
    // replacement token. Actual owner loss still cancels it above.
    if (sample.sample_missing) return true;
    LOPStatHookScope scope = {owner.epoch, owner, lop_scope(&api, &session, &scene)};
    if (!lop_scope_stats(&scope.scope) || scope.scope.component_identity != owner.component ||
        scope.scope.list_identity != owner.list || !lop_stat_hook_current(&scope)) return false;
    const int32_t target = lop_balance_lock.target;
    bool attempted = false;
    LOPOwnerFence fence = {lop_stat_hook_current, &scope};
    if (lop_set_ergo_checked(&api.economy, scene.data, target, fence, &attempted) &&
        (!attempted || (api.economy.balance(scene.data) == target && lop_stat_hook_current(&scope))))
        return generation == atomic_load(&lop_balance_generation);
    // Never repeat an evaluated debit/credit without its exact readback.
    if (attempted && atomic_load(&active_epoch) == owner.epoch) {
        process_tainted = 1;
        if (active_lease.slot) (void)mgt_mailbox_poison(active_lease.slot, active_lease.hi, active_lease.lo);
        lop_event_request();
    }
    return false;
}

static void lop_balance_schedule(uint64_t generation) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC),
                   dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if (generation != atomic_load(&lop_balance_generation)) return;
        if (!mgt_unreal_enqueue(&api.ue, ^{
            if (generation != atomic_load(&lop_balance_generation) || !MGT_MAILBOX_ON_GAME_THREAD()) return;
            if (lop_balance_maintain(generation)) lop_balance_schedule(generation);
            else if (generation == atomic_load(&lop_balance_generation)) {
                lop_balance_release();
                (void)mgtMailboxSignalEvent(2);
            }
        }) && generation == atomic_load(&lop_balance_generation) && mgt_unreal_running(&api.ue)) {
            // No game-thread work was submitted. Retry only the wake.
            lop_balance_schedule(generation);
        }
    });
}

static int lop_balance_select(const LOPPacket *packet, const LOPScene *scene) {
    if (!lop_stat_lease_current(lop_event_binding.epoch) || !lop_event_binding_current(lop_event_binding) ||
        session.token != packet->binding || !lop_ergo_valid(scene->ergo) ||
        (packet->value && packet->value - 1 != scene->ergo)) return LOP_CHANGED;
    lop_balance_release();
    if (packet->value) {
        lop_balance_lock.owner = lop_event_binding;
        lop_balance_lock.target = scene->ergo;
        lop_balance_schedule(atomic_load(&lop_balance_generation));
    }
    return 0;
}
#endif
