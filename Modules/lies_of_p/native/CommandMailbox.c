#include <mach-o/dyld.h>
#include <unistd.h>
#include <libproc.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/socket.h>
#include "SupportedBuildIdentity.h"
#include "Unreal/UnrealEventGate.h"
#include "LiesOfPReport.h"
#include "MailboxExports.h"
#include "Arm64BootstrapArgs.h"

static LOPFunctions api;
static MGTUnrealEventGate events;
static LOPSession session;
static uintptr_t resident_image; // published before event_service_enabled, immutable once started
static atomic_bool leased, event_service_enabled;
static void lop_query_retire(void);
static inline void lop_reinforce_invalidate(void);
static inline void lop_grindstone_invalidate(void);
static inline void lop_invulnerability_death_invalidate(void);
static inline void lop_inv_status_invalidate(void);

// The listener captures the authenticated peer's lifetime before publishing
// the rendezvous demand. This value is transferred under its work mutex.
typedef struct { uint32_t pid; uint64_t sec, usec; } LOPProducer;
static LOPProducer queued_producer;
static LOPProducer live_producer;
typedef struct { dispatch_source_t read, exit; uint64_t epoch; } LOPLeaseEvents;
static LOPLeaseEvents lease_events; // UE game thread only
static uint64_t next_epoch;       // UE game thread only
static atomic_uint_fast64_t active_epoch, exited_epoch, broken_epoch;
static void lop_note_epoch(atomic_uint_fast64_t *value, uint64_t epoch) {
    uint64_t prior = atomic_load(value);
    while (prior < epoch && !atomic_compare_exchange_weak(value, &prior, epoch)) {}
}

static LOPProducer lop_producer(uint32_t pid) {
    struct proc_bsdinfo info;
    if (!pid || proc_pidinfo((int)pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) != sizeof info ||
        info.pbi_pid != pid || !info.pbi_start_tvsec) return (LOPProducer){0};
    return (LOPProducer){pid, info.pbi_start_tvsec, info.pbi_start_tvusec};
}
static bool lop_producer_current(LOPProducer owner) {
    LOPProducer now = lop_producer(owner.pid);
    return owner.pid && owner.pid == now.pid && owner.sec == now.sec && owner.usec == now.usec;
}
static void lop_event_request(void) {
    if (atomic_load(&event_service_enabled)) (void)mgt_unreal_event_request(&events);
}
static void lop_rendezvous_queued(uint32_t peer_pid) {
    queued_producer = lop_producer(peer_pid);
    // Only enqueue; never inline-drain the rendezvous work mutex.
    lop_event_request();
}
static void lop_discard_events(LOPLeaseEvents watch, bool suspended) {
    if (watch.read) {
        dispatch_source_cancel(watch.read);
        if (suspended) dispatch_resume(watch.read);
        dispatch_release(watch.read);
    }
    if (watch.exit) {
        dispatch_source_cancel(watch.exit);
        if (suspended) dispatch_resume(watch.exit);
        dispatch_release(watch.exit);
    }
}
static void lop_retire_events(void) {
    lop_query_retire();lop_reinforce_invalidate();lop_grindstone_invalidate();
    lop_invulnerability_death_invalidate();lop_inv_status_invalidate();
    atomic_store(&active_epoch, 0);
    lop_discard_events(lease_events, false);
    lease_events = (LOPLeaseEvents){0};
    live_producer = (LOPProducer){0};
}
static bool lop_make_events(int fd, LOPProducer owner, LOPLeaseEvents *watch) {
    if (fd < 0 || !lop_producer_current(owner) || next_epoch == UINT64_MAX) return false;
    int read_fd = dup(fd);
    if (read_fd < 0) return false;
    if (fcntl(read_fd, F_SETFD, FD_CLOEXEC) != 0) { close(read_fd); return false; }
    uint64_t epoch = ++next_epoch;
    dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
    dispatch_source_t read = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)read_fd, 0, queue);
    if (!read) { close(read_fd); return false; }
    dispatch_source_set_cancel_handler(read, ^{ close(read_fd); });
    dispatch_source_set_event_handler(read, ^{
        // Capture only this source's fd and generation; never touch the
        // game-thread-owned active slot, session, or an old mapped pointer.
        bool wake = false;
        for (;;) {
            uint8_t byte = 0;
            ssize_t count = recv(read_fd, &byte, sizeof byte, MSG_DONTWAIT);
            if (count > 0) { if (byte == 1) wake = true; continue; }
            if (count < 0 && errno == EINTR) continue;
            if (count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) break;
            // Invalid/failed reverse endpoint is a real loss, not an idle
            // timer. Cancel this source so a persistent error cannot spam
            // the UE queue while its current generation is being retired.
            lop_note_epoch(&broken_epoch, epoch);
            dispatch_source_cancel(read);
            wake = true; break;
        }
        if (wake && atomic_load(&active_epoch) == epoch) lop_event_request();
    });
    dispatch_source_t exit = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, owner.pid, DISPATCH_PROC_EXIT, queue);
    if (!exit) { lop_discard_events((LOPLeaseEvents){read, NULL, epoch}, true); return false; }
    dispatch_source_set_event_handler(exit, ^{
        // A late old-generation event cannot erase a newer exit witness.
        lop_note_epoch(&exited_epoch, epoch);
        if (atomic_load(&active_epoch) == epoch) lop_event_request();
    });
    *watch = (LOPLeaseEvents){read, exit, epoch};
    if (!lop_producer_current(owner)) { lop_discard_events(*watch, true); *watch = (LOPLeaseEvents){0}; return false; }
    return true;
}
static void lop_activate_events(LOPLeaseEvents watch, LOPProducer owner) {
    lop_retire_events();
    lease_events = watch;
    live_producer = owner;
    atomic_store(&active_epoch, watch.epoch);
    dispatch_resume(watch.read);
    dispatch_resume(watch.exit);
    // Process exit before the watch was armed is also a demand.
    if (!lop_producer_current(owner)) lop_event_request();
}

#define MGT_MAILBOX_IMAGE_NAME "Lies of P"
#define MGT_MAILBOX_RENDEZVOUS_ENABLED 1
#define MGT_MAILBOX_RDV_WORK_QUEUED(peer_pid) lop_rendezvous_queued(peer_pid)
#define MGT_MAILBOX_RDV_WORK_EXCLUSIVE 1
#define MGT_MAILBOX_ON_GAME_THREAD() mgt_unreal_is_game_thread(&api.ue)
typedef struct {
    MGTMailboxSlot *slot;
    uint64_t hi, lo;
} MailboxLease;
#include "MailboxConsumer.h"

_Static_assert(LOP_REPORT_CAPACITY <= MGT_MAILBOX_RESULT_CAPACITY, "Lies of P report exceeds mailbox result capacity");

#include "LiesOfPStatHooks.h"
#include "LiesOfPStructural.h"
#include "LiesOfPStockComponents.h"
#define MGT_LOP_ABNORMAL_BRIDGE 1
#define MGT_LOP_GRINDSTONE_BRIDGE 1
static bool lop_abnormal_bridge_current(void);
#include "LiesOfPItemHooks.h"
// Negative-status adapter reuses the existing checked UObject header/weak
// helpers. Compile them also in the owned mailbox fixture; selected-item
// command dispatch remains explicitly bound to its synthetic ops below.
#include "LiesOfPSelectedItem.h"
// The native fixture already provides synthetic selected-item operations;
// its historical optional flags and generation use the exact pure gate.
#if defined(MGT_LOP_RUNTIME_FIXTURE) || defined(MGT_LOP_DIRECT_FIXTURE)
#define MGT_LOP_REINFORCEMENT_FIXTURE
#endif
#include "LiesOfPReinforcementHooks.h"
#if defined(MGT_LOP_RUNTIME_FIXTURE) || defined(MGT_LOP_DIRECT_FIXTURE)
#undef MGT_LOP_REINFORCEMENT_FIXTURE
static LOPReinforceGate lop_reinforce_gate={.generation=1};
static atomic_bool lop_reinforce_exec_installed,lop_reinforce_debit_installed;
static inline bool lop_reinforce_hooks_ready(void){
    return atomic_load(&lop_reinforce_exec_installed)&&atomic_load(&lop_reinforce_debit_installed)&&!process_tainted;
}
static inline void lop_reinforce_invalidate(void){lop_reinforce_gate_invalidate(&lop_reinforce_gate);}
#endif
#include "LiesOfPAcquisitionResident.h"
static LOPSelectedCache lop_selected_cache; // UE game thread only
typedef struct {uint64_t nonce;LOPAcqResidentHumanityQuery query;} LOPHumanityCache;
typedef struct {uint64_t nonce;LOPAcqResidentGrantQuery query;} LOPWheelCache;
static LOPHumanityCache lop_humanity_cache;
static LOPWheelCache lop_wheel_cache;
static uint64_t lop_query_nonce_counter; // process monotonic across all three explicit query types, never reset
static void lop_query_retire(void) {
    lop_selected_clear(&lop_selected_cache);
    lop_humanity_cache=(LOPHumanityCache){0};lop_wheel_cache=(LOPWheelCache){0};
}

#ifdef MGT_LOP_RUNTIME_FIXTURE
extern bool fixtureLopSelectedSupported(void);
extern const LOPSelectedOps *fixtureLopSelectedOps(void);
#endif
static inline bool lop_selected_native_supported(void) {
#if defined(MGT_LOP_RUNTIME_FIXTURE)
    return fixtureLopSelectedSupported();
#elif defined(MGT_LOP_DIRECT_FIXTURE)
    return false;
#elif defined(__arm64__) || defined(__aarch64__)
    return resident_image && atomic_load(&event_service_enabled) &&
        api.admit_owner==lop_admit_live_owner && lop_item_bind_native(resident_image);
#else
    return false;
#endif
}
static inline const LOPSelectedOps *lop_selected_ops(void) {
#if defined(MGT_LOP_RUNTIME_FIXTURE)
    (void)&lop_selected_native_ops; // compile-only native descriptor, never dispatched
    return fixtureLopSelectedOps();
#elif defined(MGT_LOP_DIRECT_FIXTURE)
    (void)&lop_selected_native_ops;
    return NULL;
#elif defined(__arm64__) || defined(__aarch64__)
    return &lop_selected_native_ops;
#else
    return NULL;
#endif
}

// UE-facing seam only; native command fixture supplies an owned synthetic
// resident while the actual adapter is independently compiled/tested.
typedef struct {
    bool (*begin)(LOPAcqResidentScope *);
    bool (*current)(void *);
    LOPAcqResidentOwnerValue (*owner)(const LOPAcqResidentScope *);
    bool (*humanity_query)(LOPAcqResidentScope *,LOPAcqResidentHumanityQuery *);
    bool (*wheel_query)(LOPAcqResidentScope *,LOPAcqResidentGrantQuery *);
    LOPAcqResult (*humanity)(LOPAcqResidentScope *,const LOPAcqResidentHumanityQuery *,const LOPHumanityRequest *,
        bool,LOPAcqClaim,void *,LOPHumanityValue *);
    LOPAcqResult (*wheel)(LOPAcqResidentScope *,const LOPAcqResidentGrantQuery *,const LOPGrantRequest *,
        bool,LOPAcqClaim,void *,LOPGrantValue *);
} LOPAcqCommandOps;
#ifdef MGT_LOP_RUNTIME_FIXTURE
extern bool fixtureLopAcquisitionSupported(void);
extern const LOPAcqCommandOps *fixtureLopAcquisitionOps(void);
#endif
static inline bool lop_acq_native_supported(void){
#if defined(MGT_LOP_RUNTIME_FIXTURE)
    return fixtureLopAcquisitionSupported();
#else
    return lop_selected_native_supported();
#endif
}
static inline const LOPAcqCommandOps *lop_acq_command_ops(void){
#if defined(MGT_LOP_RUNTIME_FIXTURE)
    return fixtureLopAcquisitionOps();
#elif defined(MGT_LOP_DIRECT_FIXTURE)
    return NULL;
#elif defined(__arm64__) || defined(__aarch64__)
    static const LOPAcqCommandOps ops={lop_acq_resident_begin,lop_acq_resident_current,lop_acq_resident_owner_value,
        lop_acq_resident_humanity_query,lop_acq_resident_grant_query,lop_acq_resident_humanity,lop_acq_resident_grant};
    return &ops;
#else
    return NULL;
#endif
}

#include "LiesOfPDurabilityHooks.h"
#include "LiesOfPDamageHooks.h"
#include "LiesOfPMovementHooks.h"
#include "LiesOfPAttackSpeedHooks.h"
#include "LiesOfPWeightHooks.h"
#include "LiesOfPPerceptionHooks.h"
#include "LiesOfPInvulnerabilityHooks.h"
#include "LiesOfPAbnormalInvulnerabilityHooks.h"
#include "LiesOfPInvulnerabilityDeathHooks.h"
#define MGT_LOP_ABNORMAL_INVUL_BRIDGE 1
#include "LiesOfPDeathErgoHooks.h"
#include "LiesOfPLightDashHooks.h"
#define MGT_LOP_INV_STATUS_BRIDGE 1
#include "LiesOfPAbnormalHooks.h"
#include "LiesOfPInvincibleStatus.h"
#include "LiesOfPGroggyHooks.h"
#include "LiesOfPEnemyAnimHooks.h"
#include "LiesOfPCriticalHooks.h"
#include "LiesOfPDropRateHooks.h"
#include "LiesOfPFlightHooks.h"
#if defined(MGT_LOP_RUNTIME_FIXTURE) || defined(MGT_LOP_DIRECT_FIXTURE)
#define MGT_LOP_GRINDSTONE_FIXTURE
#endif
#include "LiesOfPGrindstoneHooks.h"
#if defined(MGT_LOP_RUNTIME_FIXTURE) || defined(MGT_LOP_DIRECT_FIXTURE)
#undef MGT_LOP_GRINDSTONE_FIXTURE
static LOPGrindstoneGate lop_grindstone_gate={.generation=1};
static atomic_bool lop_grindstone_low_installed;
static inline bool lop_grindstone_hooks_ready(void){
    return atomic_load(&lop_grindstone_low_installed)&&lop_item_debit_hook_ready()&&!process_tainted;
}
static inline void lop_grindstone_invalidate(void){lop_grindstone_gate_invalidate(&lop_grindstone_gate);}
#endif

static atomic_uint_least32_t lop_ergo_desired_bits=ATOMIC_VAR_INIT(UINT32_C(0x3f800000));
// Historical resident installation flags are not proof of this authenticated
// lease's successful re-verification. These booleans are game-thread owned,
// cleared at lease retirement and populated only by this rendezvous result.
static bool lop_current_ergo_verified,lop_current_items_verified,lop_current_durability_verified,lop_current_damage_verified;
static float lop_damage_desired=1,lop_defense_desired=1; // game-thread lease intent only
static bool lop_current_movement_verified,lop_current_guard_verified,lop_current_attack_speed_verified,lop_current_weight_verified;
static bool lop_current_visual_verified,lop_current_death_verified,lop_current_light_dash_verified,lop_current_durability_bp_verified;
static bool lop_current_abnormal_immunity_verified,lop_current_abnormal_duration_verified,lop_current_groggy_verified,lop_current_enemy_anim_verified;
static bool lop_current_invul_verified,lop_current_abnormal_invul_verified,lop_current_invul_death_verified;
static bool lop_current_inv_status_verified;
static bool lop_current_reinforce_verified,lop_current_grindstone_verified;
static float lop_enemy_anim_desired=1;
static int32_t lop_critical_desired=-1;
static bool lop_current_critical_verified,lop_current_drop_rate_verified,lop_current_flight_verified;
static inline bool lop_inv_status_admitted(void) {
    // The old bit15 environmental and duration groups own their own
    // capabilities. Their exact current entry verification is reused,
    // but Invincibility does not enable either of those intent bits.
    return lop_current_inv_status_verified&&lop_current_invul_verified&&
        lop_current_abnormal_immunity_verified&&lop_current_abnormal_duration_verified&&
        lop_inv_status_hooks_ready()&&lop_inv_status_gate.generation!=UINT64_MAX;
}
static bool lop_inv_status_current_verified(void) {
    return MGT_MAILBOX_ON_GAME_THREAD()&&lop_inv_status_admitted()&&
        lop_stat_lease_current(atomic_load(&active_epoch));
}
static inline void lop_abnormal_source_with_inv_status(LOPAbnormalSourceOriginal original,const LOPAbnormalBindings *b,
    void *source,uintptr_t kind,uintptr_t lr) {
    LOPInvStatusNative witness;
    LOPInvStatusGuard guard=lop_inv_status_begin_environment(&witness,b,source,kind,lr,lop_inv_status_current_verified());
    // Old environmental scope and original run unchanged exactly once,
    // including disabled/unknown/nested/off-thread paths.
    lop_abnormal_source_dispatch(original,b,source,kind,lr);
    lop_inv_status_end(guard);
}
static inline void lop_abnormal_build_with_inv_status(LOPAbnormalBuildupOriginal original,const LOPAbnormalBindings *b,
    uintptr_t image,uintptr_t lr,void *component,uint64_t key,int32_t amount,float factor,LOPAbnormalBuildupPayload payload) {
    if(lop_invincible_status_buildup(b,image,lr,component,key,amount,factor,payload,lop_inv_status_current_verified()))return;
    lop_abnormal_buildup_dispatch(original,b,image,lr,component,key,amount,factor,payload);
}
static int64_t lop_inv_status_refused_put_on(void *component,const uint64_t *name,const void *payload) {
    (void)component;(void)name;(void)payload;
    return LOP_IVSTATUS_REFUSED_UID; // native refused grant, never a success/UID
}
static inline int64_t lop_abnormal_put_on_inv_status_result(LOPAbnormalPutOnOriginal original,const LOPAbnormalBindings *b,
    uintptr_t image,uintptr_t lr,void *component,const uint64_t *name,const void *payload,bool refused) {
    // Even a prevented harmful grant is a nested PutOn invocation. Preserve
    // the existing positive-buff serial/provenance fence, while calling no
    // actual native grant on a positively qualified status refusal.
    return lop_abnormal_put_on_dispatch(refused?lop_inv_status_refused_put_on:original,b,image,lr,component,name,payload);
}
static inline int64_t lop_abnormal_put_on_with_inv_status(LOPAbnormalPutOnOriginal original,const LOPAbnormalBindings *b,
    uintptr_t image,uintptr_t lr,void *component,const uint64_t *name,const void *payload) {
    bool refused=lop_invincible_status_put_on(b,image,lr,component,name,payload,lop_inv_status_current_verified());
    return lop_abnormal_put_on_inv_status_result(original,b,image,lr,component,name,payload,refused);
}
static bool lop_abnormal_bridge_current(void) {
    return lop_current_items_verified&&lop_current_abnormal_duration_verified&&lop_stat_lease_current(atomic_load(&active_epoch));
}
static bool lop_grindstone_bridge_current(void) {
    // Native callbacks can occur off-thread. Do not read game-thread-owned
    // verification or gate state until the UE thread predicate succeeds.
    return MGT_MAILBOX_ON_GAME_THREAD()&&lop_current_grindstone_verified&&lop_current_items_verified&&
        lop_stat_lease_current(atomic_load(&active_epoch));
}
static void lop_item_approval_with_grindstone(LOPItemApprovalOriginal original,const LOPItemHookBindings *b,
    uintptr_t image,uintptr_t lr,void *system,void *item,int32_t cost,void *actor,bool notify_ui) {
#if defined(MGT_LOP_RUNTIME_FIXTURE) || defined(MGT_LOP_DIRECT_FIXTURE)
    // Owned synthetic adapter tests have no native equipped UE objects.
    // Still run the exact synchronous mask around the existing bridge.
    LOPGrindstoneApproval admission={0};
    LOPGrindstoneGuard guard=lop_grindstone_gate_begin_approval(&lop_grindstone_gate,
        MGT_MAILBOX_ON_GAME_THREAD(),false,&admission,NULL,NULL);
#else
    LOPGrindstoneNativeApproval admission={0};
    LOPGrindstoneGuard guard=lop_grindstone_begin_approval(&admission,image,lr,system,item,cost,actor,notify_ui,
        lop_grindstone_bridge_current());
#endif
    // The previously integrated original abnormal/ordinary approval
    // pipeline runs exactly once, regardless of grinder qualification.
    lop_item_approval_with_abnormal(original,b,image,lr,system,item,cost,actor,notify_ui);
    lop_grindstone_gate_end(&lop_grindstone_gate,guard);
}
static void lop_item_consume_with_grindstone(LOPItemConsumeOriginal original,const LOPItemHookBindings *b,
    uintptr_t image,uintptr_t lr,void *system,void *item,int32_t cost) {
    LOPGrindstoneDebit debit={0};
#if defined(MGT_LOP_RUNTIME_FIXTURE) || defined(MGT_LOP_DIRECT_FIXTURE)
    LOPGrindstoneGuard guard=lop_grindstone_gate_begin_debit(&lop_grindstone_gate,
        MGT_MAILBOX_ON_GAME_THREAD(),lop_grindstone_bridge_current(),&debit,image,lr,system,item,cost);
#else
    LOPGrindstoneGuard guard=lop_grindstone_begin_debit(&debit,image,lr,system,item,cost,
        lop_grindstone_bridge_current());
#endif
    // Preserve existing high-level dispatcher and its original fallback
    // even when the grinder pair is absent, unverified or nested.
    if(!atomic_load(&lop_item_approval_installed)||!atomic_load(&lop_item_consume_installed))
        original(system,item,cost);
    else lop_item_consume_dispatch(original,b,image,lr,system,item,cost);
    lop_grindstone_gate_end(&lop_grindstone_gate,guard);
}
static inline void lop_p2_clear(void) {
    (void)lop_critical_rate_set(-1);
    (void)lop_enemy_anim_factor_set(1);lop_abnormal_invalidate();
}
static inline void lop_p2_forget(void) {lop_enemy_anim_desired=1;lop_critical_desired=-1;lop_p2_clear();}
// The exact death ticket may finish only the already-admitted native
// death operation across its one deliberate owner reset, never a new lease.
static bool lop_death_desired_current(void) {
    return lop_current_death_verified&&lop_death_ergo_hooks_ready()&&
        (atomic_load(&lop_stat_desired)&LOP_RETAIN_DEATH_ERGO)!=0;
}
static float lop_movement_desired=1,lop_guard_desired=1,lop_attack_speed_desired=1;
static inline void lop_p1_clear(void) {
    (void)lop_movement_factor_set(1);(void)lop_guard_factor_set(1);(void)lop_attack_speed_factor_set(1);
}
static inline void lop_p1_forget(void) {
    lop_movement_desired=lop_guard_desired=lop_attack_speed_desired=1;lop_p1_clear();
}
static inline void lop_clear_optional_admission(void) {
    lop_current_ergo_verified=lop_current_items_verified=lop_current_durability_verified=lop_current_damage_verified=false;
    lop_current_movement_verified=lop_current_guard_verified=lop_current_attack_speed_verified=lop_current_weight_verified=false;
    lop_current_visual_verified=lop_current_death_verified=lop_current_light_dash_verified=lop_current_durability_bp_verified=false;
    lop_current_abnormal_immunity_verified=lop_current_abnormal_duration_verified=lop_current_groggy_verified=lop_current_enemy_anim_verified=false;
    lop_current_invul_verified=lop_current_abnormal_invul_verified=lop_current_invul_death_verified=false;
    lop_current_critical_verified=lop_current_drop_rate_verified=lop_current_flight_verified=false;
    lop_current_inv_status_verified=false;
    lop_invulnerability_death_invalidate();lop_inv_status_invalidate();
    lop_current_reinforce_verified=false;lop_reinforce_invalidate();
    lop_current_grindstone_verified=false;lop_grindstone_invalidate();
}
static inline int lop_optional_install_result(int result,bool previously_installed,bool *ready) {
    *ready=result==0;
    if(result&&(previously_installed||process_tainted)) {
        // Losing exact verification of an already-patched resident is a
        // restart fence across future connects, never a stale capability.
        process_tainted=1;return INSTALL_RESTART_REQUIRED;
    }
    return 0; // initial known refusal: that optional feature is unavailable
}
static inline float lop_ergo_desired(void) {
    uint32_t bits=atomic_load(&lop_ergo_desired_bits);float f;memcpy(&f,&bits,sizeof f);return f;
}
static inline void lop_ergo_desire(float factor) {
    uint32_t bits;memcpy(&bits,&factor,sizeof bits);atomic_store(&lop_ergo_desired_bits,bits);
}
#ifdef MGT_LOP_RUNTIME_FIXTURE
extern bool fixtureLopKeepHealthVerified(void);
#endif
static inline bool lop_keep_health_verified(void){
    if(lop_health_source_generation==UINT64_MAX)return false;
#if defined(MGT_LOP_RUNTIME_FIXTURE)
    return fixtureLopKeepHealthVerified();
#elif defined(MGT_LOP_DIRECT_FIXTURE)
    return false;
#else
    return lop_current_damage_verified&&lop_damage_hook_ready()&&
        lop_current_abnormal_invul_verified&&lop_abnormal_invul_entry_ready();
#endif
}
// Installed, freshly verified pure policy support may accept explicit
// lease intent while no character is ready. It is not active capability.
static inline uint32_t lop_intent_capabilities(void) {
    if(!lop_hooks_installed())return 0;
    return (LOP_EVENT_MASK&~1u)|(lop_keep_health_verified()?1u:0u)|(lop_current_ergo_verified&&lop_enemy_ergo_hook_ready()?LOP_CAP_ERGO_GAIN:0)|
        (lop_current_items_verified&&lop_item_debit_hook_ready()?(LOP_ORDINARY_CONSUMABLES|LOP_PULSE_CELLS):0)|
        (lop_current_durability_verified&&lop_durability_direct_hook_ready()?LOP_REPAIR:0)|
        (lop_current_damage_verified&&lop_damage_hook_ready()?(LOP_CAP_DAMAGE|LOP_CAP_DEFENSE|LOP_ONE_HIT_ORDINARY):0)|
        (lop_current_movement_verified&&atomic_load(&lop_movement_apply_installed)&&atomic_load(&lop_movement_stat_installed)?LOP_CAP_MOVEMENT:0)|
        (lop_current_guard_verified&&atomic_load(&lop_guard_installed)?LOP_CAP_GUARD:0)|
        (lop_current_attack_speed_verified&&lop_attack_speed_hook_ready()?LOP_CAP_ATTACK_SPEED:0)|
        (lop_current_visual_verified&&lop_visual_hook_ready()?LOP_VISUAL_CONCEALMENT:0)|
        (lop_current_death_verified&&lop_death_ergo_hooks_ready()?LOP_RETAIN_DEATH_ERGO:0)|
        (lop_current_light_dash_verified&&lop_light_dash_hook_ready()?LOP_LIGHT_DASH:0)|
        (lop_current_abnormal_immunity_verified&&lop_abnormal_immunity_hooks_ready()?LOP_PREVENT_ENVIRONMENTAL_BUILDUP:0)|
        (lop_current_abnormal_duration_verified&&lop_current_items_verified&&lop_abnormal_duration_hooks_ready()?LOP_HOLD_CONSUMABLE_BUFFS:0)|
        (lop_current_critical_verified&&lop_critical_hooks_ready()?LOP_CAP_CRITICAL_RATE:0)|
        (lop_current_drop_rate_verified&&lop_drop_rate_hooks_ready()?LOP_DROP_RATE_100:0)|
        (lop_current_flight_verified&&lop_flight_hooks_ready()?LOP_FLIGHT:0)|
        (lop_current_groggy_verified&&lop_groggy_hooks_ready()?LOP_ORDINARY_STAGGER:0)|
        (lop_current_enemy_anim_verified&&lop_enemy_anim_hooks_ready()?LOP_CAP_ENEMY_ANIMATION:0)|
        (lop_current_reinforce_verified&&lop_reinforce_hooks_ready()&&
         lop_reinforce_gate.generation!=UINT64_MAX?LOP_KEEP_REINFORCEMENT_MATERIALS:0)|
        (lop_current_grindstone_verified&&lop_current_items_verified&&lop_grindstone_hooks_ready()&&
         lop_grindstone_gate.generation!=UINT64_MAX?LOP_KEEP_SPECIAL_GRINDSTONE:0)|
        (lop_current_invul_verified&&lop_current_abnormal_invul_verified&&lop_current_death_verified&&
         lop_current_invul_death_verified&&lop_invulnerability_death_ready()&&lop_inv_status_admitted()&&
         lop_invul_hook_ready()&&lop_abnormal_invul_entry_ready()&&lop_death_ergo_hooks_ready()?LOP_INVULNERABILITY:0);
}
static inline uint32_t lop_event_capabilities(void) {
    if(!lop_hooks_installed() || !atomic_load(&lop_structure_validated))return 0;
    return lop_intent_capabilities()|LOP_CAP_SPEED|
        (session.token&&lop_event_binding.token==session.token&&
         lop_stat_lease_flags_current(lop_event_binding.epoch)&&lop_selected_native_supported()?LOP_CAP_SELECTED_ITEM:0)|
        (session.token&&lop_event_binding.token==session.token&&
         lop_stat_lease_flags_current(lop_event_binding.epoch)&&lop_acq_native_supported()?(LOP_CAP_HUMANITY|LOP_CAP_WHEEL):0)|
        (lop_current_weight_verified&&lop_weight_hook_ready()&&!lop_weight_cleanup_pending()?LOP_CAP_WEIGHT:0);
}
static inline void lop_event_admit_policy(uint32_t mask,float factor,bool ready) {
    // Accepted policy application (including OFF -> ON) may not resurrect
    // an earlier fall or damage source witness on the same living pawn.
    lop_invulnerability_death_invalidate();lop_inv_status_invalidate();
    uint32_t effects=ready?lop_policy_effects(mask&lop_event_capabilities()):0;
    float admitted=(ready && (lop_event_capabilities()&LOP_CAP_ERGO_GAIN))?factor:1.0f;
    (void)lop_item_ergo_factor_set(admitted);
    if(ready && (lop_event_capabilities()&LOP_CAP_DAMAGE)) {
        (void)lop_damage_set_factors(lop_damage_desired,lop_defense_desired);
        (void)lop_damage_set_one_hit((mask&lop_event_capabilities()&LOP_ONE_HIT_ORDINARY)!=0);
    } else lop_damage_clear();
    if(admitted>1)effects|=LOP_EFFECT_ERGO_GAIN;
    const uint32_t caps=ready?lop_event_capabilities():0;
    const float move=(caps&LOP_CAP_MOVEMENT)?lop_movement_desired:1;
    const float guard=(caps&LOP_CAP_GUARD)?lop_guard_desired:1;
    const float attack=(caps&LOP_CAP_ATTACK_SPEED)?lop_attack_speed_desired:1;
    (void)lop_movement_factor_set(move);(void)lop_guard_factor_set(guard);(void)lop_attack_speed_factor_set(attack);
    if(move!=1)effects|=LOP_MOVEMENT_EFFECT_BIT;
    if(guard!=1)effects|=LOP_GUARD_EFFECT_BIT;
    if(attack!=1)effects|=LOP_ATTACK_SPEED_EFFECT_BIT;
    if(ready && (mask&caps&LOP_VISUAL_CONCEALMENT))effects|=LOP_VISUAL_PERCEPTION_EFFECT_BIT;
    if(ready && (mask&caps&LOP_RETAIN_DEATH_ERGO))effects|=LOP_DEATH_ERGO_EFFECT_BIT;
    if(ready && (mask&caps&LOP_LIGHT_DASH))effects|=LOP_LIGHT_DASH_EFFECT;
    else lop_light_dash_clear();
    if(ready && (mask&caps&LOP_PREVENT_ENVIRONMENTAL_BUILDUP))effects|=LOP_ABNORMAL_IMMUNITY_EFFECT_BIT;
    if(ready && (mask&caps&LOP_HOLD_CONSUMABLE_BUFFS))effects|=LOP_ABNORMAL_DURATION_EFFECT_BIT;
    else lop_abnormal_invalidate();
    if(ready && (mask&caps&LOP_ORDINARY_STAGGER))effects|=LOP_GROGGY_EFFECT_BIT;
    if(mask&caps&LOP_DROP_RATE_100)effects|=LOP_DROP_RATE_EFFECT_BIT;
    if(mask&caps&LOP_FLIGHT)effects|=LOP_FLIGHT_EFFECT_BIT;
    int32_t critical=(caps&LOP_CAP_CRITICAL_RATE)?lop_critical_desired:-1;
    if(lop_critical_rate_set(critical)&&critical>=0)effects|=LOP_CRITICAL_EFFECT_BIT;
    float enemy=(caps&LOP_CAP_ENEMY_ANIMATION)?lop_enemy_anim_desired:1;
    (void)lop_enemy_anim_factor_set(enemy);
    if(enemy!=1)effects|=LOP_ENEMY_ANIM_EFFECT_BIT;
    // Explicit policy application or genuine new-owner admission invalidates
    // any older in-flight native forge witness, even OFF -> ON within a turn.
    lop_reinforce_invalidate();
    if(ready&&(mask&caps&LOP_KEEP_REINFORCEMENT_MATERIALS)&&
       lop_reinforce_gate.generation!=UINT64_MAX)effects|=LOP_REINFORCE_BIT;
    lop_grindstone_invalidate();
    if(ready&&(mask&caps&LOP_KEEP_SPECIAL_GRINDSTONE)&&
       lop_grindstone_gate.generation!=UINT64_MAX)effects|=LOP_GRINDSTONE_BIT;
    // Disarm/rearm on the same physical owner cannot resurrect an old
    // synchronous source ticket. All actual activation passes here, even
    // after an error path immediately cleared the atomic effects.
    if((atomic_load(&lop_stat_effects)^effects)&LOP_EFFECT_KEEP_HEALTH)lop_health_source_invalidate();
    atomic_store(&lop_stat_effects,effects);
}
#include "LiesOfPWorldSpeed.h"
#include "LiesOfPMetricLocks.h"
#include "LiesOfPLifecycleHooks.h"

static int mgtMailboxIsReady(void) {
    // A bounded explicit bootstrap/readiness ping may request the first
    // game-thread turn if the previous submission was not accepted.
    if (!atomic_load(&events.ready) && !atomic_load(&events.queued)) lop_event_request();
    return atomic_load(&events.ready) && mgt_unreal_running(&api.ue);
}
static int mgtMailboxStatusProvesUnevaluated(int32_t status) {
    return status == LOP_INVALID || status == LOP_CHANGED || status == LOP_NOT_READY || status == LOP_EVENT_UNAVAILABLE;
}

#ifdef MGT_LOP_RUNTIME_FIXTURE
extern bool fixtureLopDurabilityObserve(LOPScene *);
#endif
// Use the SDK's existing single EXECUTING request claim. This is the
// selected transaction's final one-shot admission after nonce consumption,
// not a second SDK claim or a new operation identifier.
typedef struct {MailboxLease *lease;const MGTMailboxRequest *request;uint64_t epoch;bool claimed;} LOPSelectedCommandClaim;
static inline bool lop_selected_claim(void *raw,uint64_t sequence,uint64_t token) {
    LOPSelectedCommandClaim *c=raw;
    if(!c||c->claimed||!sequence||!token||!c->lease||!c->request||sequence!=c->request->sequence||
       !lop_stat_lease_current(c->epoch)||lop_event_binding.epoch!=c->epoch||
       session.token!=token||lop_event_binding.token!=token||
       c->lease->slot!=active_lease.slot||c->lease->hi!=active_lease.hi||c->lease->lo!=active_lease.lo||
       mgt_mailbox_state(c->lease->slot)!=MGT_MAILBOX_EXECUTING||
       c->lease->slot->sequence!=sequence||atomic_load(&c->lease->slot->highest_sequence)!=sequence||
       !lop_stat_lease_flags_current(c->epoch))return false;
    c->claimed=true;return true;
}
static inline bool lop_selected_bound_current(uint64_t epoch,uint64_t token,const LOPScene *scene) {
    LOPEventBinding b=lop_event_binding;
    if(!scene||!token||b.epoch!=epoch||b.token!=token||session.token!=token||
       !lop_stat_lease_current(epoch)||!atomic_load(&lop_structure_validated))return false;
    LOPExecutionScope scope=lop_scope(&api,&session,scene);
    return lop_scope_stats(&scope)&&scope.world_identity==b.world&&scope.player_identity==b.pawn&&
        scope.save_identity==b.save&&scope.component_identity==b.component&&scope.list_identity==b.list&&
        lop_event_binding_current(b)&&lop_stat_lease_flags_current(epoch);
}
static inline bool lop_selected_sample_owner(const LOPSelectedSample *s,uint64_t epoch,uint64_t token) {
    return lop_selected_valid(s)&&s->epoch==epoch&&s->session==token&&
        s->world==lop_event_binding.world&&s->player==lop_event_binding.pawn&&s->save==lop_event_binding.save;
}
static inline int lop_selected_command(MailboxLease *lease,const MGTMailboxRequest *request,
    const LOPPacket *p,uint64_t epoch,LOPScene *scene) {
    if(!lop_selected_bound_current(epoch,p->binding,scene))return LOP_CHANGED;
    if(!(scene->capabilities&LOP_CAP_SELECTED_ITEM))return LOP_EVENT_UNAVAILABLE;
    const LOPSelectedOps *ops=lop_selected_ops();
    LOPSelectedSample reading={0};
    uint64_t nonce=0;
    bool save_pending=false;
    if(p->operation==LOP_SELECTED_QUERY){
        if(lop_query_nonce_counter==UINT64_MAX)return LOP_EVENT_UNAVAILABLE;
        nonce=lop_query_nonce_counter+1;
        if(!lop_selected_query(ops,&lop_selected_cache,nonce))return LOP_NOT_READY;
        reading=lop_selected_cache.sample;
        if(!lop_selected_sample_owner(&reading,epoch,p->binding)||!lop_selected_bound_current(epoch,p->binding,scene)){
            lop_query_retire();return LOP_CHANGED;
        }
        lop_query_nonce_counter=nonce;
    } else {
        LOPSelectedCommandClaim claim={lease,request,epoch,false};
        if(!lop_selected_sample_owner(&lop_selected_cache.sample,epoch,p->binding)){
            lop_query_retire();return LOP_CHANGED;
        }
        LOPSelectedResult result=lop_selected_set(ops,&lop_selected_cache,p->binding,lop_selection_nonce(p),
            request->sequence,p->value,true,lop_selected_claim,&claim,&reading);
        switch(result){
            case LOP_SELECTED_LIVE_SAVE_PENDING:
                if(!claim.claimed||!lop_selected_sample_owner(&reading,epoch,p->binding)||
                   !lop_selected_bound_current(epoch,p->binding,scene))return LOP_UNCONFIRMED;
                save_pending=true;break;
            case LOP_SELECTED_UNKNOWN:return LOP_UNCONFIRMED;
            case LOP_SELECTED_STALE:case LOP_SELECTED_ALREADY_CLAIMED:return LOP_CHANGED;
            case LOP_SELECTED_REFUSED:return LOP_INVALID;
            default:return LOP_NOT_READY;
        }
    }
    scene->selected_valid=true;scene->selected_save_pending=save_pending;scene->selected_nonce=nonce;
    scene->selected_rule=reading.rule;scene->selected_count=reading.held;
    scene->selected_cap=reading.cap;scene->selected_stored=reading.stored;
    return 0;
}

static inline bool lop_acq_owner_bound(LOPAcqResidentOwnerValue o,uint64_t epoch,uint64_t token){
    LOPEventBinding b=lop_event_binding;
    return o.epoch==epoch&&o.token==token&&o.world&&o.world==b.world&&o.player&&o.player==b.pawn&&
        o.save&&o.save==b.save&&o.component&&o.component==b.component&&o.list&&o.list==b.list&&
        o.data&&o.instance&&b.epoch==epoch&&b.token==token;
}
static inline bool lop_acq_humanity_receipt_valid(LOPHumanityValue v){
    return v.system&&v.db&&v.pc_info&&v.constants&&v.delegate&&v.listener_name&&
        v.points>=0&&v.points<=1800&&v.band==lop_acq_band(v.points);
}
static inline bool lop_acq_wheel_receipt_valid(LOPGrantValue v){
    return v.system&&v.inventory&&v.locker&&v.asset&&v.stack&&v.buffer&&v.name&&
        v.occupied>=1&&v.occupied<=v.capacity&&v.capacity<=30&&v.stored>=0;
}
static inline bool lop_acq_command_current(const LOPAcqCommandOps *ops,LOPAcqResidentScope *r,
    LOPAcqResidentOwnerValue expected,uint64_t epoch,uint64_t token,const LOPScene *scene){
    return ops->current(r)&&lop_acq_resident_owner_same(expected,ops->owner(r))&&
        lop_acq_owner_bound(expected,epoch,token)&&lop_selected_bound_current(epoch,token,scene)&&
        ops->current(r)&&lop_acq_resident_owner_same(expected,ops->owner(r));
}
static inline int lop_acq_refusal(LOPAcqResult result){
    switch(result){
        case LOP_ACQ_STALE:case LOP_ACQ_ALREADY_CLAIMED:return LOP_CHANGED;
        case LOP_ACQ_REFUSED:return LOP_INVALID;
        case LOP_ACQ_NOT_EVALUATED:return LOP_NOT_READY;
        default:return LOP_UNCONFIRMED;
    }
}
static inline int lop_acq_command(MailboxLease *lease,const MGTMailboxRequest *request,
    const LOPPacket *p,uint64_t epoch,LOPScene *scene){
    const bool humanity=p->operation==LOP_HUMANITY_QUERY||p->operation==LOP_HUMANITY_INCREASE;
    const bool query=p->operation==LOP_HUMANITY_QUERY||p->operation==LOP_WHEEL_QUERY;
    if(!lop_selected_bound_current(epoch,p->binding,scene))return LOP_CHANGED;
    if(!(scene->capabilities&(humanity?LOP_CAP_HUMANITY:LOP_CAP_WHEEL)))return LOP_EVENT_UNAVAILABLE;
    const LOPAcqCommandOps *ops=lop_acq_command_ops();
    if(!ops||!ops->begin||!ops->current||!ops->owner)return LOP_EVENT_UNAVAILABLE;
    LOPAcqResidentScope r={0};
    if(query){
        if(lop_query_nonce_counter==UINT64_MAX)return LOP_EVENT_UNAVAILABLE;
        uint64_t nonce=lop_query_nonce_counter+1;
        if(!ops->begin(&r))return LOP_NOT_READY;
        LOPAcqResidentOwnerValue owner=ops->owner(&r);
        if(!lop_acq_owner_bound(owner,epoch,p->binding))return LOP_CHANGED;
        if(humanity){
            LOPAcqResidentHumanityQuery reading={0};
            if(!ops->humanity_query||!ops->humanity_query(&r,&reading)||!lop_acq_humanity_receipt_valid(reading.value))
                return LOP_NOT_READY;
            if(!lop_acq_resident_owner_same(owner,reading.owner)||
               !lop_acq_command_current(ops,&r,owner,epoch,p->binding,scene))return LOP_CHANGED;
            lop_humanity_cache=(LOPHumanityCache){nonce,reading};
            scene->acq_humanity_valid=true;scene->acq_humanity_nonce=nonce;
            scene->acq_humanity_points=reading.value.points;scene->acq_humanity_band=reading.value.band;
            if(scene->combat.data_valid){scene->combat.humanity=reading.value.points;scene->combat.humanity_level=reading.value.band;}
        } else {
            LOPAcqResidentGrantQuery reading={0};
            if(!ops->wheel_query||!ops->wheel_query(&r,&reading)||!lop_acq_wheel_receipt_valid(reading.value))
                return LOP_NOT_READY;
            if(!lop_acq_resident_owner_same(owner,reading.owner)||
               !lop_acq_command_current(ops,&r,owner,epoch,p->binding,scene))return LOP_CHANGED;
            lop_wheel_cache=(LOPWheelCache){nonce,reading};
            scene->wheel_valid=true;scene->wheel_nonce=nonce;
            scene->wheel_count=reading.value.occupied;scene->wheel_cap=reading.value.capacity;scene->wheel_stored=reading.value.stored;
        }
        lop_query_nonce_counter=nonce;
        return 0;
    }
    uint64_t nonce=lop_selection_nonce(p);
    if(p->reserved!=1||!nonce)return LOP_INVALID;
    LOPSelectedCommandClaim claim={lease,request,epoch,false};
    if(humanity){
        if(lop_humanity_cache.nonce!=nonce)return LOP_CHANGED;
        LOPAcqResidentHumanityQuery expected=lop_humanity_cache.query;
        lop_query_retire(); // consume before any fresh native inspection or claim
        if(!ops->humanity||!lop_acq_humanity_receipt_valid(expected.value)||
           !lop_acq_owner_bound(expected.owner,epoch,p->binding)||!ops->begin(&r)||
           !lop_acq_command_current(ops,&r,expected.owner,epoch,p->binding,scene))return LOP_CHANGED;
        if(p->value<1||p->value>1800-expected.value.points)return LOP_INVALID;
        const int32_t target=expected.value.points+p->value,band=lop_acq_band(target);
        LOPHumanityRequest command={.token=p->binding,.request=request->sequence,
            .before_points=expected.value.points,.before_band=expected.value.band,.delta=p->value,.target_band=band,
            .accepted_band_change=p->reserved==1&&band!=expected.value.band};
        LOPHumanityValue reading={0};
        LOPAcqResult result=ops->humanity(&r,&expected,&command,true,lop_selected_claim,&claim,&reading);
        if(result!=LOP_ACQ_LIVE_DEFERRED_SAVE_PENDING)return lop_acq_refusal(result);
        LOPHumanityValue target_value=expected.value;
        target_value.points=target;target_value.band=band;target_value.timer=reading.timer;
        if(!claim.claimed||!reading.timer||reading.timer==expected.value.timer||
           !lop_acq_humanity_value_same(target_value,reading)||
           !lop_acq_command_current(ops,&r,expected.owner,epoch,p->binding,scene))return LOP_UNCONFIRMED;
        scene->acq_humanity_valid=true;scene->acq_humanity_pending=true;
        scene->acq_humanity_points=reading.points;scene->acq_humanity_band=reading.band;
        if(scene->combat.data_valid){scene->combat.humanity=reading.points;scene->combat.humanity_level=reading.band;}
    } else {
        if(lop_wheel_cache.nonce!=nonce)return LOP_CHANGED;
        LOPAcqResidentGrantQuery expected=lop_wheel_cache.query;
        lop_query_retire();
        if(!ops->wheel||!lop_acq_wheel_receipt_valid(expected.value)||
           !lop_acq_owner_bound(expected.owner,epoch,p->binding)||!ops->begin(&r)||
           !lop_acq_command_current(ops,&r,expected.owner,epoch,p->binding,scene))return LOP_CHANGED;
        if(p->value<1||p->value>expected.value.capacity-expected.value.occupied)return LOP_INVALID;
        LOPGrantRequest command={.token=p->binding,.request=request->sequence,.stack_identity=expected.value.stack,
            .occupied=expected.value.occupied,.stored=expected.value.stored,.capacity=expected.value.capacity,.amount=p->value};
        LOPGrantValue reading={0};
        LOPAcqResult result=ops->wheel(&r,&expected,&command,true,lop_selected_claim,&claim,&reading);
        if(result!=LOP_ACQ_LIVE_NORMAL_SAVE_PENDING)return lop_acq_refusal(result);
        LOPGrantValue target_value=expected.value;target_value.occupied+=p->value;
        if(!claim.claimed||!lop_acq_grant_value_same(target_value,reading)||
           !lop_acq_command_current(ops,&r,expected.owner,epoch,p->binding,scene))return LOP_UNCONFIRMED;
        scene->wheel_valid=true;scene->wheel_pending=true;
        scene->wheel_count=reading.occupied;scene->wheel_cap=reading.capacity;scene->wheel_stored=reading.stored;
    }
    return 0;
}

static void mgtMailboxExecute(MailboxLease *lease, const MGTMailboxRequest *request, uint64_t started) {
    LOPPacket packet;
    LOPScene scene;
    char reply[LOP_REPORT_CAPACITY];
    int status = LOP_INVALID;
    if (lop_decode(request->source, request->length, &packet)) {
        // Explicit Apply owns event policies; ordinary reads never activate them.
        const bool disable=packet.operation==LOP_DISABLE_ALL;
        const bool apply=packet.operation==LOP_APPLY||disable;
        const bool preserve_speed=packet.operation==LOP_APPLY&&(packet.reserved&LOP_APPLY_PRESERVE_SPEED);
        const uint32_t factor_locks=packet.reserved&LOP_FACTOR_LOCKS;
        const bool balance = packet.operation == LOP_ERGO_LOCK;
        const bool weight=packet.operation==LOP_WEIGHT;
        const bool selected=packet.operation==LOP_SELECTED_QUERY||packet.operation==LOP_SELECTED_SET;
        const bool acquisition=packet.operation==LOP_HUMANITY_QUERY||packet.operation==LOP_HUMANITY_INCREASE||
            packet.operation==LOP_WHEEL_QUERY||packet.operation==LOP_WHEEL_GRANT;
        const bool query=packet.operation==LOP_SELECTED_QUERY||packet.operation==LOP_HUMANITY_QUERY||packet.operation==LOP_WHEEL_QUERY;
        const bool one_shot=selected||acquisition;
        if(disable||query)lop_query_retire();
        uint64_t epoch=atomic_load(&active_epoch);
        uint32_t caps=packet.binding?lop_event_capabilities():lop_intent_capabilities();
        bool hooks=lop_hooks_installed();
        if(apply && (!lop_stat_lease_current(epoch) || (packet.mask&~caps) || (factor_locks & ~caps) || (packet.speed!=1 && !(caps&LOP_CAP_SPEED)) ||
        (packet.ergo_gain!=1 && !(caps&LOP_CAP_ERGO_GAIN)) ||
        (packet.damage!=1 && !(caps&LOP_CAP_DAMAGE)) || (packet.defense!=1 && !(caps&LOP_CAP_DEFENSE)) ||
        (packet.movement!=1 && !(caps&LOP_CAP_MOVEMENT)) || (packet.guard!=1 && !(caps&LOP_CAP_GUARD)) ||
        (packet.attack_speed!=1 && !(caps&LOP_CAP_ATTACK_SPEED)) || (packet.enemy_anim!=1 && !(caps&LOP_CAP_ENEMY_ANIMATION)) ||
        (packet.value && !(caps&LOP_CAP_CRITICAL_RATE)) || lop_combat_requested(&packet))) {
            status=LOP_EVENT_UNAVAILABLE;
        } else {
#if defined(__arm64__) || defined(__aarch64__)
            // A fresh lease can attach mid-game. After a load or replacement,
            // the previous owner's marker is stale until a genuine ready event.
            if(!lop_waiting_ready_event && hooks && !lop_event_binding.token) {
                void *actor=mgt_unreal_player(&api.ue,mgt_unreal_world(&api.ue),api.stats.player_class);
                if(actor && lop_pc_ready_marker(actor)) (void)lop_lifecycle_observe_ready(actor);
            }
#endif
            if(lop_waiting_ready_event || (hooks && !lop_event_binding.token)) {
                // A pawn and its gauges can be visible before post-init.
                // Never cache those identities with a discarded token. The
                // first verified ready callback may see the same objects.
                session=(LOPSession){0};
                scene=(LOPScene){.ergo=-1};
                status=(apply || packet.operation==LOP_READ)?0:LOP_NOT_READY;
            } else {
                LOPPacket command=packet;
                if(apply || balance || weight || one_shot) {
                    command=lop_defaults();
                    command.operation=LOP_READ;
                    command.binding=(one_shot || balance)?packet.binding:0;
                }
                status=lop_command(&api,&session,&command,&scene);
                if(session.sample_missing) {
                    lop_query_retire();
                    if(disable) {
                        // Explicit cleanup can still act on retained exact
                        // ownership even without a readable combat sample.
                        lop_lifecycle_invalidate(true);
                        scene=(LOPScene){.ergo=-1};
                        status=0;
                    }
                } else if(lop_event_binding.token && session.token!=lop_event_binding.token) {
                    lop_waiting_ready_event=true;
                    lop_lifecycle_invalidate(true);
                    if(one_shot || balance)status=LOP_CHANGED;
                    else if(!status && !apply && packet.operation!=LOP_READ) status=LOP_UNCONFIRMED;
                    else if(!status) scene=(LOPScene){.ergo=-1,.speed=0};
                }
            }
            if(!status && apply) {
                if((packet.mask || factor_locks || packet.value || packet.speed!=1 || packet.ergo_gain!=1 || packet.damage!=1 || packet.defense!=1 || packet.movement!=1 || packet.guard!=1 || packet.attack_speed!=1 || packet.enemy_anim!=1) && (packet.binding!=session.token ||
                    (session.token && lop_event_binding.token!=session.token))) status=LOP_CHANGED;
                else {
                    if(disable) {
                        lop_balance_release();
                        // User explicitly requests all restoration. Known
                        // pending weight is an evaluated partial receipt,
                        // not an unevaluated error or ambiguous native write.
                        lop_health_source_invalidate();lop_reinforce_invalidate();lop_grindstone_invalidate();
                        lop_invulnerability_death_invalidate();lop_inv_status_invalidate();
                        atomic_store(&lop_stat_effects,0);atomic_store(&lop_stat_desired,0);
                        lop_ergo_desire(1);(void)lop_item_ergo_factor_set(1);
                        lop_damage_desired=lop_defense_desired=1;lop_damage_clear();lop_p1_forget();lop_p2_forget();
                        if(lop_weight_restore_result()==LOP_WEIGHT_UNKNOWN) {lop_weight_uncertain();status=LOP_UNCONFIRMED;}
                    }
                    if(!status && !preserve_speed)status=lop_world_speed_apply(packet.speed,packet.binding);
                    if(!status) {
                    lop_factor_locks = factor_locks;
                    atomic_store(&lop_stat_desired,packet.mask);
                    lop_ergo_desire(packet.ergo_gain);
                    lop_critical_desired=packet.value-1;
                    lop_damage_desired=packet.damage;lop_defense_desired=packet.defense;
                    lop_movement_desired=packet.movement;lop_guard_desired=packet.guard;lop_attack_speed_desired=packet.attack_speed;lop_enemy_anim_desired=packet.enemy_anim;
                    bool ready=lop_event_binding.epoch==epoch && lop_event_binding.token &&
                        lop_event_binding.token==session.token && lop_stat_lease_current(epoch);
                    lop_event_admit_policy(packet.mask,packet.ergo_gain,ready);
                    if(ready)lop_ready_observed=false; // explicit command performed activation
                    }
                }
            }
            if (!status && balance) status = lop_balance_select(&packet, &scene);
            if (!status && packet.operation == LOP_ERGO && lop_event_binding_current(lop_balance_lock.owner))
                lop_balance_lock.target = scene.ergo;
            if(!status && weight) {
                if(!lop_stat_lease_current(epoch) || !session.token || packet.binding!=session.token ||
                    lop_event_binding.token!=session.token)status=LOP_CHANGED;
                else if(packet.value && !(lop_event_capabilities()&LOP_CAP_WEIGHT))status=LOP_EVENT_UNAVAILABLE;
                else {
                    status=lop_weight_apply(packet.value!=0,packet.binding);
                    if(status==LOP_WEIGHT_PENDING)status=0; // explicit known disarm, cleanup still pending
                }
            }
            // All selected/acquisition operations are still in preflight.
            // Preserve the process fence only for a potentially evaluated edit.
            if(!status && !lop_world_speed_observe(&scene)) {
                if(preserve_speed && !process_tainted && !lop_world_speed.unknown) {
                    // An unrelated policy has no speed write to confirm.
                    // Omit the unobservable coefficient, retain native
                    // cleanup ownership internally, and report the policy.
                    scene.speed=0;scene.speed_owned=false;
                } else status=(packet.operation==LOP_READ || one_shot)?LOP_NOT_READY:LOP_UNCONFIRMED;
            }
            if(!status) {
                scene.intent_capabilities=lop_stat_lease_flags_current(epoch)?lop_intent_capabilities():0;
                scene.capabilities=session.token && lop_event_binding.token==session.token
                    ? lop_event_capabilities():0;
                if(session.token && lop_event_binding.token==session.token) {
#ifdef MGT_LOP_RUNTIME_FIXTURE
                    (void)fixtureLopDurabilityObserve(&scene);
#else
                    (void)lop_durability_observe(&scene);
#endif
                }
                scene.factor_locks = lop_factor_locks;
                scene.balance_supported = session.token && lop_event_binding.token == session.token && lop_ergo_valid(scene.ergo);
                scene.ergo_target = lop_event_binding_current(lop_balance_lock.owner) ? lop_balance_lock.target : -1;
                scene.ergo_gain=(scene.capabilities&LOP_CAP_ERGO_GAIN) && session.token &&
                    lop_event_binding.token==session.token?lop_item_ergo_factor():0;
                if(scene.capabilities&LOP_CAP_DAMAGE) {
                    uint32_t a=atomic_load(&lop_damage_attack_bits),d=atomic_load(&lop_damage_defense_bits);
                    memcpy(&scene.damage,&a,4);memcpy(&scene.defense,&d,4);
                }
                if(scene.capabilities&LOP_CAP_MOVEMENT)scene.movement=lop_movement_factor();
                if(scene.capabilities&LOP_CAP_GUARD)scene.guard=lop_guard_factor();
                if(scene.capabilities&LOP_CAP_ATTACK_SPEED)scene.attack_speed=lop_attack_speed_factor();
                if(scene.capabilities&LOP_CAP_CRITICAL_RATE)scene.critical_rate=lop_critical_rate();
                if(scene.capabilities&LOP_CAP_ENEMY_ANIMATION)scene.enemy_anim=lop_enemy_anim_factor_from(atomic_load(&lop_enemy_anim_factor_bits));
                scene.durability_ordinary_verified=(scene.capabilities&LOP_REPAIR)&&lop_current_durability_bp_verified&&lop_durability_bp_hook_ready();
                if(scene.capabilities&LOP_LIGHT_DASH) {
                    scene.light_dash_observed_valid=true;
                    scene.light_dash_observed=lop_light_dash_readback();
                }
                scene.weight_pending=lop_weight_cleanup_pending();
                scene.weight_armed=lop_weight_owner.armed && !scene.weight_pending && session.token && lop_event_binding.token==session.token;
                if(scene.capabilities&LOP_CAP_WEIGHT) {
                    scene.weight_active_valid=lop_weight_observe(&scene.weight_active);
                    if(weight&&packet.value&&(!scene.weight_armed||!scene.weight_active_valid)) {lop_weight_uncertain();status=LOP_UNCONFIRMED;}
                }
                uint32_t valid=scene.stats.valid;
                if(session.token && lop_event_binding.token==session.token)
                    valid|=(LOP_ORDINARY_CONSUMABLES|LOP_PULSE_CELLS|LOP_VISUAL_CONCEALMENT|LOP_RETAIN_DEATH_ERGO|LOP_ONE_HIT_ORDINARY|LOP_LIGHT_DASH|LOP_PREVENT_ENVIRONMENTAL_BUILDUP|LOP_HOLD_CONSUMABLE_BUFFS|LOP_ORDINARY_STAGGER|LOP_KEEP_REINFORCEMENT_MATERIALS|LOP_KEEP_SPECIAL_GRINDSTONE|LOP_DROP_RATE_100|LOP_FLIGHT);
                if(scene.stats.valid&1)valid|=LOP_INVULNERABILITY;
                if(scene.combat.can_repair && scene.combat.sharpness>0)valid|=LOP_REPAIR;
                uint32_t effects=atomic_load(&lop_stat_effects);
                uint32_t mask=lop_policy_mask(effects)|((effects&LOP_VISUAL_PERCEPTION_EFFECT_BIT)?LOP_VISUAL_CONCEALMENT:0)|
                    ((effects&LOP_DEATH_ERGO_EFFECT_BIT)?LOP_RETAIN_DEATH_ERGO:0)|
                    (lop_damage_one_hit_enabled()?LOP_ONE_HIT_ORDINARY:0)|((effects&LOP_LIGHT_DASH_EFFECT)?LOP_LIGHT_DASH:0)|
                    ((effects&LOP_ABNORMAL_IMMUNITY_EFFECT_BIT)?LOP_PREVENT_ENVIRONMENTAL_BUILDUP:0)|
                    ((effects&LOP_ABNORMAL_DURATION_EFFECT_BIT)?LOP_HOLD_CONSUMABLE_BUFFS:0)|((effects&LOP_GROGGY_EFFECT_BIT)?LOP_ORDINARY_STAGGER:0)|
                    ((effects&LOP_REINFORCE_BIT)?LOP_KEEP_REINFORCEMENT_MATERIALS:0)|
                    ((effects&LOP_DROP_RATE_EFFECT_BIT)?LOP_DROP_RATE_100:0)|
                    ((effects&LOP_FLIGHT_EFFECT_BIT)?LOP_FLIGHT:0)|
                    ((effects&LOP_GRINDSTONE_BIT)?LOP_KEEP_SPECIAL_GRINDSTONE:0);
                scene.active=lop_event_binding.token==session.token && session.token ? mask&valid:0;
            }
        }
        // All ordinary status reads have finished before the one selected
        // native mutation. Do not perform any selected capture on status.
        if(!status&&selected)status=lop_selected_command(lease,request,&packet,epoch,&scene);
        if(!status&&acquisition)status=lop_acq_command(lease,request,&packet,epoch,&scene);
        if (!status && !lop_report(&session, &scene, reply, sizeof reply)) {
            if(query)lop_query_retire();
            status=(query || packet.operation==LOP_READ)?LOP_NOT_READY:LOP_UNCONFIRMED;
        }
    }
    if (!status) {
        finishRequest(lease, request, MGT_MAILBOX_SUCCESS, 0, reply, strlen(reply), started);
    } else {
        const char *message = status == LOP_INVALID ? "Invalid command" :
                              status == LOP_CHANGED ? "Character changed" :
                              status == LOP_NOT_READY ? "One or more gauges are not ready" :
                              status == LOP_EVENT_UNAVAILABLE ? "Event effect is not verified" : "Unconfirmed result";
        // This exact game-thread invocation has returned. An inconclusive
        // business readback is a terminal ERROR envelope, not a lost
        // transport. Genuine unsafe resident ownership paths (speed/weight,
        // invalid lease) explicitly taint before reaching this dispatch.
        if(status==LOP_UNCONFIRMED)lop_query_retire();
        const bool terminal=mgtMailboxStatusProvesUnevaluated(status) ||
            (status==LOP_UNCONFIRMED && !process_tainted);
        finishRequest(lease, request, terminal ? MGT_MAILBOX_ERROR : MGT_MAILBOX_UNKNOWN,
                      status, message, strlen(message), started);
    }
}

static bool releaseSettings(void) {
    lop_factor_locks = 0;
    lop_balance_release();
    lop_clear_optional_admission();
    lop_health_source_invalidate();
    atomic_store(&lop_stat_effects,0);
    atomic_store(&lop_stat_desired,0);
    lop_ergo_desire(1);lop_damage_desired=lop_defense_desired=1;lop_damage_clear();lop_p1_forget();lop_p2_forget();
    (void)lop_item_ergo_factor_set(1);
    atomic_store(&lop_structure_validated,false);
    // Lease retirement is safe even when exact known weight cleanup must
    // await a genuine native ready event. It is retained separately and
    // never reported to the user as a completed restoration.
    LOPWeightCleanupResult weight=lop_weight_restore_result();
    if(weight==LOP_WEIGHT_UNKNOWN)lop_weight_uncertain();
    bool restored=weight!=LOP_WEIGHT_UNKNOWN && lop_world_speed_restore();
    if(restored) session=(LOPSession){0};
    lop_lifecycle_reset(false);
    atomic_store(&leased, false);
    return restored;
}

static int mgtMailboxRendezvousInstallSlot(int fd, int wake, uint64_t hi, uint64_t lo,
                                           uint32_t owner, char *output, size_t size) {
    int rc = mgtMailboxBeginInstall(output, size);
    if (rc) {
        close(fd);
        if (wake >= 0) close(wake);
        return rc;
    }
    MGTMailboxSlot *slot = NULL;
    rc = mgtMailboxMapSlotFd(fd, hi, lo, owner, &slot, output, size);
    if (rc) {
        if (wake >= 0) close(wake);
        return rc;
    }
    installing = 1;
    MailboxLease candidate = {slot, hi, lo};
    LOPProducer owner_identity = queued_producer;
    LOPLeaseEvents watch = {0};
    if (owner_identity.pid != owner || !lop_make_events(wake, owner_identity, &watch))
        return mgtMailboxFinishInstallWithWake(&candidate, wake,
            failure(output, size, INSTALL_FAILURE, "Cannot watch the authenticated mailbox producer lifetime"));
    if (atomic_load(&leased) && !releaseSettings()) {
        process_tainted = 1;
        lop_retire_events();
        lop_discard_events(watch, true);
        return mgtMailboxFinishInstallWithWake(&candidate, wake, INSTALL_RESTART_REQUIRED);
    }
    lop_clear_optional_admission();
#if (defined(__arm64__) || defined(__aarch64__)) && !defined(MGT_LOP_DIRECT_FIXTURE)
    if(resident_image) {
        // The rendezvous already owns the game thread and the authenticated
        // explicit connect. Bounded to its 2s server budget, never idle/read.
        uint64_t deadline=mgt_mailbox_monotonic_ns()+UINT64_C(1500000000);
        int hooks=lop_install_lifecycle_entries(resident_image,deadline);
        if(!hooks) hooks=lop_install_consume_entry(resident_image,deadline);
        if(!hooks) {
            bool previous=atomic_load(&lop_enemy_ergo_installed);
            int optional=lop_install_enemy_ergo_entry(resident_image,deadline);
            hooks=lop_optional_install_result(optional,previous,&lop_current_ergo_verified);
        }
        if(!hooks) {
            bool previous=atomic_load(&lop_item_approval_installed)||atomic_load(&lop_item_consume_installed);
            int optional=lop_install_item_debit_entries(resident_image,deadline);
            hooks=lop_optional_install_result(optional,previous,&lop_current_items_verified);
        }
        if(!hooks) {
            bool previous=lop_durability_normal_installed||lop_durability_abnormal_installed;
            int optional=lop_install_durability_direct_entries(resident_image,deadline);
            hooks=lop_optional_install_result(optional,previous,&lop_current_durability_verified);
        }
        if(!hooks&&lop_current_durability_verified) {
            bool previous=lop_durability_bp_installed;
            int optional=lop_install_durability_bp_entry(resident_image,deadline);
            hooks=lop_optional_install_result(optional,previous,&lop_current_durability_bp_verified);
        }
        if(!hooks) {
            bool previous=lop_damage_base_installed||lop_damage_slots_installed;
            int optional=lop_install_damage_entries(resident_image,deadline);
            hooks=lop_optional_install_result(optional,previous,&lop_current_damage_verified);
        }
        if(!hooks) {
            bool previous=atomic_load(&lop_movement_apply_installed)||atomic_load(&lop_movement_stat_installed);
            int optional=lop_install_movement_entries(resident_image,deadline);
            hooks=lop_optional_install_result(optional,previous,&lop_current_movement_verified);
        }
        if(!hooks) {
            bool previous=atomic_load(&lop_guard_installed);
            int optional=lop_install_guard_entry(resident_image,deadline);
            hooks=lop_optional_install_result(optional,previous,&lop_current_guard_verified);
        }
        if(!hooks) {
            bool previous=atomic_load(&lop_attack_start_installed)||atomic_load(&lop_attack_add_installed);
            int optional=lop_install_attack_speed_entries(resident_image,deadline);
            hooks=lop_optional_install_result(optional,previous,&lop_current_attack_speed_verified);
        }
        if(!hooks) {
            bool previous=lop_weight_installed;
            int optional=lop_install_weight_entry(resident_image,deadline);
            hooks=lop_optional_install_result(optional,previous,&lop_current_weight_verified);
        }
        if(!hooks) {
            bool previous=atomic_load(&lop_visual_installed);
            int optional=lop_install_visual_entry(resident_image,deadline);
            hooks=lop_optional_install_result(optional,previous,&lop_current_visual_verified);
        }
        if(!hooks) {
            bool previous=lop_death_ergo_partially_installed();
            int optional=lop_install_death_ergo_entries(resident_image,deadline,lop_death_desired_current);
            hooks=lop_optional_install_result(optional,previous,&lop_current_death_verified);
        }
        if(!hooks) {
            bool previous=lop_invul_installed;
            int optional=lop_install_invul_entry(resident_image,deadline);
            hooks=lop_optional_install_result(optional,previous,&lop_current_invul_verified);
        }
        if(!hooks&&lop_current_invul_verified&&lop_current_death_verified) {
            bool previous=lop_abnormal_invul_installed;
            int optional=lop_install_abnormal_invul_entry(resident_image,deadline);
            hooks=lop_optional_install_result(optional,previous,&lop_current_abnormal_invul_verified);
        }
        if(!hooks&&lop_current_invul_verified&&lop_current_abnormal_invul_verified&&lop_current_death_verified) {
            bool previous=lop_invulnerability_death_partially_installed();
            int optional=lop_install_invulnerability_death_entries(resident_image,deadline);
            hooks=lop_optional_install_result(optional,previous||lop_invulnerability_death_partially_installed(),&lop_current_invul_death_verified);
        }
        if(!hooks) {
            bool previous=lop_light_dash_select_installed||lop_light_dash_start_installed;
            int optional=lop_install_light_dash_entries(resident_image,deadline);
            hooks=lop_optional_install_result(optional,previous,&lop_current_light_dash_verified);
        }
        if(!hooks) {
            bool previous=lop_abnormal_immunity_partially_installed();
            int optional=lop_install_abnormal_immunity_entries(resident_image,deadline);
            hooks=lop_optional_install_result(optional,previous,&lop_current_abnormal_immunity_verified);
        }
        if(!hooks&&lop_current_items_verified) {
            bool previous=lop_abnormal_duration_partially_installed();
            int optional=lop_install_abnormal_duration_entries(resident_image,deadline);
            hooks=lop_optional_install_result(optional,previous,&lop_current_abnormal_duration_verified);
        }
        if(!hooks) {
            bool dependencies=lop_current_invul_verified&&lop_current_abnormal_invul_verified&&
                lop_current_death_verified&&lop_current_invul_death_verified&&
                lop_current_abnormal_immunity_verified&&lop_current_abnormal_duration_verified;
            bool previous=lop_inv_status_partially_installed();
            if(dependencies||previous) {
                int optional=dependencies?lop_install_invincible_status_entries(resident_image,deadline):INSTALL_RESTART_REQUIRED;
                hooks=lop_optional_install_result(optional,previous||lop_inv_status_partially_installed(),&lop_current_inv_status_verified);
            }
        }
        if(!hooks) {
            bool previous=lop_groggy_partially_installed();
            int optional=lop_install_groggy_entries(resident_image,deadline);
            hooks=lop_optional_install_result(optional,previous,&lop_current_groggy_verified);
        }
        if(!hooks) {
            bool previous=lop_critical_partially_installed();
            int optional=lop_install_critical_entries(resident_image,deadline);
            hooks=lop_optional_install_result(optional,previous||lop_critical_partially_installed(),&lop_current_critical_verified);
        }
        if(!hooks) {
            bool previous=lop_drop_rate_partially_installed();
            int optional=lop_install_drop_rate_entries(resident_image,deadline);
            hooks=lop_optional_install_result(optional,previous||lop_drop_rate_partially_installed(),&lop_current_drop_rate_verified);
        }
        if(!hooks) {
            bool previous=lop_flight_partially_installed();
            int optional=lop_install_flight_entries(resident_image,deadline);
            hooks=lop_optional_install_result(optional,previous||lop_flight_partially_installed(),&lop_current_flight_verified);
        }
        if(!hooks) {
            bool previous=lop_enemy_anim_partially_installed();
            int optional=lop_install_enemy_anim_entries(resident_image,deadline);
            hooks=lop_optional_install_result(optional,previous,&lop_current_enemy_anim_verified);
        }
#if !defined(MGT_LOP_RUNTIME_FIXTURE)
        if(!hooks) {
            bool previous=lop_reinforce_partially_installed();
            int optional=lop_install_reinforcement_entries(resident_image,deadline);
            hooks=lop_optional_install_result(optional,previous||lop_reinforce_partially_installed(),&lop_current_reinforce_verified);
        }
        if(!hooks&&(lop_current_items_verified||lop_grindstone_partially_installed())) {
            bool previous=lop_grindstone_partially_installed();
            int optional=lop_current_items_verified?lop_install_grindstone_entry(resident_image,deadline):INSTALL_RESTART_REQUIRED;
            hooks=lop_optional_install_result(optional,previous||lop_grindstone_partially_installed(),&lop_current_grindstone_verified);
        }
#endif
        if(hooks) {
            lop_clear_optional_admission();
            atomic_store(&lop_stat_effects,0);
            atomic_store(&lop_stat_desired,0);
    lop_ergo_desire(1);lop_damage_desired=lop_defense_desired=1;lop_damage_clear();lop_p1_forget();lop_p2_forget();
    (void)lop_item_ergo_factor_set(1);
            lop_discard_events(watch,true);
            lop_retire_events();
            return mgtMailboxFinishInstallWithWake(&candidate,wake,hooks);
        }
    }
#endif
    session = (LOPSession){0};
    atomic_store(&lop_structure_validated,false);
    atomic_store(&lop_stat_desired,0);
    lop_ergo_desire(1);lop_damage_desired=lop_defense_desired=1;lop_damage_clear();lop_p1_forget();lop_p2_forget();
    (void)lop_item_ergo_factor_set(1);
    lop_lifecycle_reset(false);
    atomic_store(&leased, true);
    int installed = mgtMailboxFinishInstallWithWake(&candidate, wake, 0);
    lop_activate_events(watch, owner_identity);
    return installed;
}

// The SDK also defines mgtRdvStart for startup-based modules. This pack
// intentionally uses only mgtRdvStartDirect; keep the shared header unchanged.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunused-function"
#include "MailboxRendezvous.h"
#pragma clang diagnostic pop

// The slot, owner identity, and game state are examined only on UE's
// game thread, in response to a real external demand. Unknown/poisoned
// outcomes immediately withdraw ownership; never attempt a compensating write.
static void retireClosedLease(void) {
    if (!atomic_load(&leased)) return;
    MGTMailboxSlot *slot = active_lease.slot;
    bool lost = lease_events.epoch && (atomic_load(&exited_epoch) >= lease_events.epoch ||
                                       atomic_load(&broken_epoch) >= lease_events.epoch ||
                                       !lop_producer_current(live_producer));
    if (slot && lost) (void)mgt_mailbox_close(slot, active_lease.hi, active_lease.lo);
    if (slot && !process_tainted && !mgt_mailbox_flags(slot)) return;
    lop_clear_optional_admission();
    lop_health_source_invalidate();
    atomic_store(&lop_stat_effects,0);
    atomic_store(&lop_stat_desired,0);
    lop_ergo_desire(1);lop_damage_desired=lop_defense_desired=1;lop_damage_clear();lop_p1_forget();lop_p2_forget();
    (void)lop_item_ergo_factor_set(1);
    char diagnostic[128];
    if (!slot || process_tainted || canRetireLease(diagnostic, sizeof diagnostic) != 0) {
        process_tainted = 1;
        atomic_store(&leased, false);
    } else if (!releaseSettings()) {
        process_tainted = 1;
    }
    lop_lifecycle_reset(false);
    lop_retire_events();
}

static void gameFrame(void) {
    if (in_pump || installing || !MGT_MAILBOX_ON_GAME_THREAD()) return;
    retireClosedLease();
    mgtCommandMailboxPump();
    retireClosedLease();
    // Even an explicit balance lock has its own owner-bound turn. No idle scan.
}

// Same simple arm64 layout as DaveDirect: the shared Core loader hands a
// validated executable base, helper UUID, fixed private endpoint and deadline.
// Nothing in a dylib constructor starts a listener, engine task or environment
// mutation: this library is also opened by the Worker's producer side.
typedef struct {
    MGTArm64BootstrapHeader header;
    char socket_path[MGT_ARM64_BOOTSTRAP_SOCKET_CAPACITY];
    char output[MGT_ARM64_BOOTSTRAP_OUTPUT_CAPACITY];
} MGTDirectBootstrapArgs;

_Static_assert(offsetof(MGTDirectBootstrapArgs, socket_path) == 48, "socket path offset mismatch");
_Static_assert(offsetof(MGTDirectBootstrapArgs, output) == 304, "output offset mismatch");
_Static_assert(sizeof(MGTDirectBootstrapArgs) == 4400, "direct bootstrap argument size mismatch");

static pthread_mutex_t lop_bootstrap_lock = PTHREAD_MUTEX_INITIALIZER;
static void unlockLopBootstrap(int *locked) {
    if (*locked) pthread_mutex_unlock(&lop_bootstrap_lock);
}

#ifdef MGT_LOP_DIRECT_FIXTURE
// Owned synthetic target only. Exercises the real entry, listener, timer and
// UE task predicate with an in-memory exact-shape header and stub functions.
extern bool fixtureLopBind(MGTUnrealImage image, LOPFunctions *bound);
#else
static inline bool lopDirectBind(MGTUnrealImage image, LOPFunctions *bound) {
    // Core already verified the running main executable path and UUID. Also
    // require its base to name a real local loaded image, not arbitrary data.
    for (uint32_t index = 0; index < _dyld_image_count(); ++index) {
        if ((uintptr_t)_dyld_get_image_header(index) == image) return lop_bind(image, bound);
    }
    return false;
}
#endif

static int lopDirectBootstrap(MGTDirectBootstrapArgs *args, char *output, size_t capacity) {
    int locked __attribute__((cleanup(unlockLopBootstrap))) =
        pthread_mutex_trylock(&lop_bootstrap_lock) == 0;
    if (!locked) return failure(output, capacity, INSTALL_NOT_READY, "Another mailbox start is underway");
    if (atomic_load_explicit(&process_tainted, memory_order_acquire))
        return failure(output, capacity, INSTALL_RESTART_REQUIRED, "The game's previous command outcome is unknown");
    if (args->header.reserved != 0 || args->socket_path[0] != '/' ||
        memchr(args->socket_path, 0, sizeof(args->socket_path)) == NULL)
        return failure(output, capacity, INSTALL_FAILURE, "Direct bootstrap arguments are invalid");
    char expected_name[64];
    const char *name = strrchr(args->socket_path, '/');
    if (!name || !mgtRdvSocketName(expected_name, sizeof expected_name, "lop", getpid()) ||
        strcmp(name + 1, expected_name) != 0 || strlen(args->socket_path) >= sizeof(((struct sockaddr_un *)0)->sun_path))
        return failure(output, capacity, INSTALL_FAILURE, "Direct bootstrap socket does not match this target");
    if (mgt_mailbox_monotonic_ns() >= args->header.deadline_ns)
        return failure(output, capacity, INSTALL_NOT_READY, "Direct bootstrap expired before starting");

    uintptr_t image = (uintptr_t)args->header.image_base;
    int verified = mgtMailboxVerifyImage(image, CPU_TYPE_ARM64, UE_WORLD, mgt_rdv_game_uuid,
                                         MGT_SUPPORTED_GAME_DESCRIPTION, output, capacity);
    if (verified) return verified;
    // Matching resident is reused, even while its first UE turn is pending.
    // Never create two listeners/timers, reset settings or change a lease.
    if (atomic_load(&event_service_enabled) || mgt_rdv_socket_path[0] != 0) {
        if (!atomic_load(&event_service_enabled) || resident_image != image || strcmp(mgt_rdv_socket_path, args->socket_path) != 0 ||
            memcmp(mgt_rdv_self_uuid, args->header.expected_mailbox_uuid, sizeof mgt_rdv_self_uuid) != 0)
            return failure(output, capacity, INSTALL_RESTART_REQUIRED, "A different mailbox resident is already active");
        return 0;
    }
    if (!mgtRdvEnsureUuids() || memcmp(mgt_rdv_self_uuid, args->header.expected_mailbox_uuid, sizeof mgt_rdv_self_uuid) != 0)
        return failure(output, capacity, INSTALL_FAILURE, "Loaded mailbox library UUID does not match the package");
    LOPFunctions bound;
#ifdef MGT_LOP_DIRECT_FIXTURE
    if (!fixtureLopBind(image, &bound))
#else
    if (!lopDirectBind(image, &bound))
#endif
        return failure(output, capacity, INSTALL_FAILURE, "Cannot bind the verified Unreal executable");
#ifndef MGT_LOP_DIRECT_FIXTURE
    bound.admit_owner=lop_admit_live_owner;
#endif
    // Binding computes addresses, not engine calls. Prove the pinned readiness
    // flag bytes are currently readable before observing them.
    uint8_t readable;
    if (!readSelf((uintptr_t)bound.ue.running, &readable, sizeof readable) ||
        !readSelf((uintptr_t)bound.ue.exit_requested, &readable, sizeof readable) ||
        !readSelf((uintptr_t)bound.ue.thread_initialized, &readable, sizeof readable))
        return failure(output, capacity, INSTALL_FAILURE, "Cannot read verified Unreal readiness flags");
    if (!mgt_unreal_running(&bound.ue) || !__atomic_load_n(bound.ue.thread_initialized, __ATOMIC_ACQUIRE))
        return failure(output, capacity, INSTALL_NOT_READY, "Unreal game thread is not initialized");

    if (mgt_mailbox_monotonic_ns() >= args->header.deadline_ns)
        return failure(output, capacity, INSTALL_NOT_READY, "Direct bootstrap expired before starting");
    api = bound;
    // The listener queues installs; an explicit notification requests their
    // game-thread task. A failed listener leaves no task or timer running.
    int result = mgtRdvStartDirect(args->socket_path, output, capacity);
    if (result) {
        api = (LOPFunctions){0};
        return result; // preserve the shared failure/unknown classification
    }
    resident_image = image;
    events.api = &api.ue;
    events.service = gameFrame;
    atomic_store(&event_service_enabled, true);
    lop_event_request();
    // Resident installed, not necessarily ready yet. Only its first verified
    // UE callback sets ready; bounded explicit Worker pings can request it.
    return 0;
}

EXPORT void *MGTCommandMailboxDirectEntry(void *raw_arg) {
    MGTDirectBootstrapArgs *args = raw_arg;
    (void)pthread_detach(pthread_self());
    if (!args) return NULL;
    args->output[0] = 0;
    args->header.status = args->header.version == MGT_ARM64_BOOTSTRAP_VERSION
        ? lopDirectBootstrap(args, args->output, sizeof args->output)
        : failure(args->output, sizeof args->output, INSTALL_FAILURE, "Direct bootstrap version mismatch");
    atomic_store_explicit(&args->header.done, 1u, memory_order_release);
    return NULL; // caller owns the block again; do not access args after done
}
