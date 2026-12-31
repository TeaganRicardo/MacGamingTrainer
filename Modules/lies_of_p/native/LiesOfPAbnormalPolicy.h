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
