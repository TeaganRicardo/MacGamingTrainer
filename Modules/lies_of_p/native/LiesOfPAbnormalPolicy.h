#ifndef MGT_LOP_ABNORMAL_POLICY_H
#define MGT_LOP_ABNORMAL_POLICY_H

#include <math.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include "LiesOfPOwnerFence.h"

// Unslid exact supported arm64 callsite continuations. Pure policy only;
// nothing here installs a hook, calls a UE method, modifies a durable/state,
// performs a timer or polls the game. The adapter must prove current local
// living loaded story owner, game thread, supported image, weak identities,
// exact current shared durable membership where applicable, epoch and lease.
#define LOP_ABNORMAL_IMMUNE_QUERY_RETURN UINT64_C(0x10124e968)
#define LOP_ABNORMAL_BUILDUP_BP_RETURN UINT64_C(0x10124e8ac)
#define LOP_ABNORMAL_BUILDUP_CARCASS_RETURN UINT64_C(0x101441b18)
#define LOP_ABNORMAL_BUILDUP_VOLUME_RETURN UINT64_C(0x101495aa4)
#define LOP_ABNORMAL_DURATION_RETURN UINT64_C(0x101243b44)

typedef struct {
    const void *player;
    const void *component;
    const void *action_manager;
    const void *save;
    LOPOwnerFence current;
} LOPAbnormalPolicyOwner;
typedef struct {
    const void *player;
    const void *component;
    const void *action_manager;
    const void *save;
    bool exact_supported_event;
    bool living_local_loaded_story;
} LOPAbnormalPolicyContext;

static inline bool lop_abnormal_policy_current(LOPAbnormalPolicyOwner o, LOPAbnormalPolicyContext c) {
    return c.exact_supported_event && c.living_local_loaded_story && o.current.current && o.player &&
        o.component && o.action_manager && o.save && c.player==o.player && c.component==o.component &&
        c.action_manager==o.action_manager && c.save==o.save && lop_owner_current(o.current);
}

// Exact stock AbnormalStateInfo/Common+details+native cure targets joined to
// ItemInfo. Derived evidence SHA256
// d67d92194811a93261d1ceac598e535f83d60e83c40115bc9b4e97b6335a94f6.
// 2618 Common rows, complete 7 tables verified. Scope is deliberately not
// every class/debuff or shared group. 15 named active/gauge harmful records
// are explicitly covered by native stock cure targets, no chain/exec/timeout
// or death/respawn/logout carry. Still require actual ordinary local source;
// direct script, cue, passive, mystery status and unverified grant pass through.
// Four positive self stat-only finite ordinary consume buffs have no tick,
// periodic/exec/attack/chain, moment/condition, weapon/fable/expiry modifier.
// Other buffs (Grindstone/enchant, Fable, death, passive etc.) remain unqualified.
typedef struct {
    const char *code;
    const char *self_source_item; // non-NULL only for qualified ordinary beneficial buff
    uint8_t classification, activation, buff_debuff;
    int32_t config_duration_ms, config_tick, default_buildup;
} LOPAbnormalStockRule;
static const LOPAbnormalStockRule lop_abnormal_harm_rules[] = {
    {"Elemental_Debuff_Fire", NULL, 1, 0, 1, 15000, 26, 100},
    {"Elemental_Debuff_Fire_PC", NULL, 1, 0, 1, 15000, 75, 100},
    {"Elemental_Debuff_Fire_PC_divAfterDef", NULL, 1, 0, 1, 15000, 50, 100},
    {"Elemental_Debuff_Electric", NULL, 2, 0, 1, 30000, 1, 100},
    {"Elemental_Debuff_Electric_PC", NULL, 2, 0, 1, 30000, 80, 100},
    {"Elemental_Debuff_Acid_Dot", NULL, 3, 0, 1, 20000, 23, 100},
    {"Elemental_Debuff_Acid_PC", NULL, 3, 0, 1, 20000, 75, 100},
    {"Elemental_Debuff_Impact", NULL, 6, 4, 1, 0, 0, 100},
    {"Elemental_Debuff_Break", NULL, 7, 4, 1, 0, 0, 100},
    {"pollution_Atk_Dot", NULL, 5, 0, 1, 60000, 240, 200},
    {"NPC_Spore_Debuff_Curse", NULL, 4, 0, 1, 10000, 0, 0},
    {"NPC_Spore_Debuff_Curse1", NULL, 4, 0, 1, 30000, 0, 0},
    {"NPC_Spore_Debuff_Curse2", NULL, 4, 0, 1, 30000, 0, 0},
    {"NPC_Spore_Debuff_Curse3", NULL, 4, 0, 1, 30000, 0, 0},
    {"Frozen_PC", NULL, 8, 0, 1, 15000, 29, 100},
};
static const LOPAbnormalStockRule lop_abnormal_buff_rules[] = {
    {"Consume_buff_all_elemental_resist", "Consume_Buff_Elemental", 0, 0, 0, 60000, 0, 0},
    {"Consume_buff_all_special_resist", "Consume_Buff_Special", 0, 0, 0, 60000, 0, 0},
    {"Consume_stamina_restore_buff", "Consume_Buff_stamina_regain", 0, 0, 0, 20000, 0, 0},
    {"Consume_Buff_Gain_Exp", "Consume_Buff_Gain_Exp", 0, 0, 0, 180000, 0, 0},
};

typedef struct {
    const char *code; // same-event validated exact native FName, bounded NUL-terminated snapshot
    uint8_t classification, activation, buff_debuff;
    int32_t config_duration_ms, config_tick, default_buildup;
    bool exact_native_stock_config;
} LOPAbnormalStock;
static inline const LOPAbnormalStockRule *lop_abnormal_stock(const LOPAbnormalStockRule *rules,
                                                           size_t n, LOPAbnormalStock a) {
    if (!a.exact_native_stock_config || !a.code) return NULL;
    for (size_t i=0;i<n;++i) {
        const LOPAbnormalStockRule *r=&rules[i];
        if (!strcmp(r->code,a.code) && r->classification==a.classification && r->activation==a.activation &&
            r->buff_debuff==a.buff_debuff && r->config_duration_ms==a.config_duration_ms &&
            r->config_tick==a.config_tick && r->default_buildup==a.default_buildup) return r;
    }
    return NULL;
}
static inline const LOPAbnormalStockRule *lop_abnormal_harm(LOPAbnormalStock a) {
    return lop_abnormal_stock(lop_abnormal_harm_rules,sizeof lop_abnormal_harm_rules/sizeof lop_abnormal_harm_rules[0],a);
}
static inline const LOPAbnormalStockRule *lop_abnormal_buff(LOPAbnormalStock a) {
    return lop_abnormal_stock(lop_abnormal_buff_rules,sizeof lop_abnormal_buff_rules/sizeof lop_abnormal_buff_rules[0],a);
}

typedef struct {
    uint64_t buildup_caller, query_caller;
    uint64_t state_key, canonical_native_immunity_key;
    LOPAbnormalStock stock;
    int32_t requested_amount;
    float factor;
    bool native_default_buildup_payload;
    bool canonical_key_verified;
    bool ordinary_hit_or_environment_source_verified;
} LOPAbnormalBuildupEvent;

// BuildupHit native early guard: FindActionState(Immune_Abnormal_Fire_Point)
// BL0x10124e964, loaded global0x1066151f0. Native true returns BEFORE creating
// or touching the status. This is NOT a global action-state override, not a
// zero-cost BuildupHit (amount <=0 may load stock default), not a direct hit
// damage/HP or debuff removal hook. Exact BuildupHitBP, carcass/prop-volume
// outer caller alone does not prove ordinary source; adapter must independently
// establish actual normal attack/volume and exact stock code. ApplyDetail,
// ApplyModifies, ApplyExec, buildup heal and unknown/script routes pass through.
static inline bool lop_abnormal_immunity(LOPAbnormalPolicyOwner o, LOPAbnormalPolicyContext c,
                                        LOPAbnormalBuildupEvent e, bool enabled, bool native_result) {
    if (native_result || !enabled) return native_result;
    if (e.query_caller!=LOP_ABNORMAL_IMMUNE_QUERY_RETURN ||
        (e.buildup_caller!=LOP_ABNORMAL_BUILDUP_BP_RETURN && e.buildup_caller!=LOP_ABNORMAL_BUILDUP_CARCASS_RETURN &&
         e.buildup_caller!=LOP_ABNORMAL_BUILDUP_VOLUME_RETURN) ||
        !e.canonical_key_verified || !e.canonical_native_immunity_key || e.state_key!=e.canonical_native_immunity_key ||
        !e.ordinary_hit_or_environment_source_verified || !isfinite(e.factor) || e.factor<=0 ||
        (e.native_default_buildup_payload?e.stock.default_buildup<=0:e.requested_amount<=0) ||
        !lop_abnormal_policy_current(o,c)) return native_result;
    return lop_abnormal_harm(e.stock) && lop_abnormal_policy_current(o,c) ? true : native_result;
}

typedef struct {
    const void *actual_durable;
    const void *admitted_durable;
    int64_t actual_unique_id;
    int64_t admitted_unique_id;
    LOPAbnormalStock stock;
    bool exact_current_shared_membership;
    bool proven_ordinary_source;
    bool active_or_buildup;
    bool pending_removal;
} LOPAbnormalDurableWitness;
static inline bool lop_abnormal_durable(LOPAbnormalDurableWitness w) {
    return w.actual_durable && w.actual_durable==w.admitted_durable && w.actual_unique_id>0 &&
        w.actual_unique_id==w.admitted_unique_id && w.exact_current_shared_membership &&
        w.proven_ordinary_source && w.active_or_buildup && !w.pending_removal;
}

typedef enum {
    LOP_ABNORMAL_CLEAR_UNVERIFIED, LOP_ABNORMAL_CLEAR_NEW, LOP_ABNORMAL_CLEAR_ATTEMPTED,
    LOP_ABNORMAL_CLEAR_UNKNOWN, LOP_ABNORMAL_CLEAR_CONFIRMED
} LOPAbnormalClearState;
typedef struct {
    uint64_t operation;
    int64_t unique_id;
    LOPAbnormalClearState state;
    bool explicitly_requested;
    bool safe_outside_native_iteration_or_reentry;
    bool linked_native_cleanup_bounded;
} LOPAbnormalClearTicket;

// Exact native TakeOffByUniqueId(comp,int64 uniqueId,bool Immediately),
// 0x10124b9a0 matches durable+0x80 and forwards to TakeOffByPredicate.
// Native Immediately=true marks removal, restores frozen material where
// appropriate and invokes ordinary TakeOffImpl. That may clean linked UIDs,
// so unknown/unrelated links or an unsafe native iteration/reentry are NOT
// admitted. Never TakeOffAll, blanket group clear, stale pointer or spell
// synthesis. Native clear is void: actual selected effect/gauge absence must
// be re-observed after dispatch, not presumed. Ticket is consumed BEFORE
// dispatch (one call maximum); attempted or unknown can NEVER replay.
static inline bool lop_abnormal_admit_clear(LOPAbnormalPolicyOwner o, LOPAbnormalPolicyContext c,
                                           LOPAbnormalDurableWitness w, LOPAbnormalClearTicket *ticket) {
    if (!ticket || !ticket->operation || ticket->state!=LOP_ABNORMAL_CLEAR_NEW ||
        !ticket->explicitly_requested || !ticket->safe_outside_native_iteration_or_reentry ||
        !ticket->linked_native_cleanup_bounded || ticket->unique_id!=w.actual_unique_id ||
        !lop_abnormal_durable(w) || !lop_abnormal_policy_current(o,c) || !lop_abnormal_harm(w.stock) ||
        !lop_abnormal_policy_current(o,c)) return false;
    ticket->state=LOP_ABNORMAL_CLEAR_ATTEMPTED;
    return true;
}
static inline bool lop_abnormal_finish_clear(LOPAbnormalClearTicket *ticket, uint64_t operation,
                                            bool exact_same_owner_operation_observed, bool effect_and_gauge_absent) {
    if (!ticket || !operation || ticket->operation!=operation || ticket->state!=LOP_ABNORMAL_CLEAR_ATTEMPTED)
        return false;
    ticket->state=exact_same_owner_operation_observed&&effect_and_gauge_absent?
        LOP_ABNORMAL_CLEAR_CONFIRMED:LOP_ABNORMAL_CLEAR_UNKNOWN;
    return ticket->state==LOP_ABNORMAL_CLEAR_CONFIRMED;
}

typedef struct {
    uint64_t caller;
    LOPAbnormalDurableWitness durable;
    const char *verified_self_consumable_code;
    float native_delta_seconds;
    int32_t remaining_ms, native_max_duration_ms;
    bool exact_ordinary_self_use_origin;
    bool active_timed_effect;
    bool forced_expiry_or_release;
} LOPAbnormalDurationEvent;
// Native TickComponent invokes TickCalcRemainDuration at BL0x101243b40.
// The admitted ordinary class0/active0 duration path subtracts elapsed
// milliseconds from +0x74 with fractional native accumulator +0x290. Skip
// ONLY that existing native countdown for an active positive supported self
// buff. Never suppress capture/release/running/expiry/cleanup, mutate duration
// or emit a new state. No timer/poll; disable means native countdown resumes
// from its current remaining duration without restoring stale data. Removed,
// expired, owner-replaced, script/debuff, weapon or unknown effects pass through.
static inline bool lop_abnormal_skip_countdown(LOPAbnormalPolicyOwner o, LOPAbnormalPolicyContext c,
                                              LOPAbnormalDurationEvent e, bool enabled) {
    if (!enabled || e.caller!=LOP_ABNORMAL_DURATION_RETURN || !e.exact_ordinary_self_use_origin ||
        !e.active_timed_effect || e.forced_expiry_or_release || !e.verified_self_consumable_code ||
        !isfinite(e.native_delta_seconds) || e.native_delta_seconds<=0 || e.remaining_ms<=0 ||
        e.native_max_duration_ms<=0 || e.remaining_ms>e.native_max_duration_ms ||
        !lop_abnormal_durable(e.durable) || !lop_abnormal_policy_current(o,c)) return false;
    const LOPAbnormalStockRule *row=lop_abnormal_buff(e.durable.stock);
    return row && row->self_source_item && !strcmp(e.verified_self_consumable_code,row->self_source_item) &&
        lop_abnormal_policy_current(o,c);
}

#endif
