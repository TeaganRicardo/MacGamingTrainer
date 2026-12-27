#ifndef MGT_LOP_ITEM_EVENT_POLICY_H
#define MGT_LOP_ITEM_EVENT_POLICY_H

#include <math.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include "LiesOfPOwnerFence.h"
#include "LiesOfPPercent.h"

// Pure, build-specific event admission. This is not a hook installation or an
// implementation of a feature. All return addresses are exact *unslid* call
// site continuations in the supported arm64 UUID 0F3CE7C1-0CBC-371B-99D6-28656270D8D7.
// The adapter must prove that image, current living player/game thread, the
// specific native system and same-event provenance. Its mandatory fence
// validates the weak world/pawn/save/object identities, epoch and mailbox lease.
// This policy never invokes game methods, holds a game pointer across events,
// changes item costs/rewards on the side, retries, or observes timers.
#define LOP_ITEM_APPROVAL_RETURN UINT64_C(0x101625518)
#define LOP_ENEMY_ERGO_DROP_RETURN UINT64_C(0x101527260)
#define LOP_ORDINARY_ERGO_BATCH_RETURN UINT64_C(0x101624230)
#define LOP_BLADE_MATERIAL_RETURN UINT64_C(0x10162a790)

enum { LOP_ITEM_ERGO_MAX = 999999999, LOP_ITEM_ERGO_BATCH_MAX = 64 };

typedef struct {
    const void *player;
    const void *system;
    LOPOwnerFence current;
} LOPItemEventOwner;

typedef enum {
    LOP_ITEM_EVENT_UNVERIFIED,
    LOP_ITEM_EVENT_ORDINARY_APPROVAL,
    LOP_ITEM_EVENT_ENEMY_DROP,
    LOP_ITEM_EVENT_ORDINARY_ERGO_BATCH,
    LOP_ITEM_EVENT_PULSE_APPROVAL,
    LOP_ITEM_EVENT_BLADE_MATERIAL
} LOPItemEventKind;

typedef struct {
    LOPItemEventKind kind;
    uint64_t caller;
    const void *player;
    const void *system;
    const void *origin_actor;
    bool verified_same_event;
} LOPItemEventContext;

static inline bool lop_item_event_owner(LOPItemEventOwner owner,
                                       LOPItemEventContext event) {
    return event.verified_same_event && owner.current.current && owner.player && owner.system &&
        owner.player == event.player && owner.system == event.system &&
        lop_owner_current(owner.current);
}

// Derived from the exact stock ItemInfo FItemConsumeInfo (120 rows) joined by
// code to FItemCommonInfo and native UEnum definitions. Receipt SHA256
// b87c37d5f3746d45818c7b8a6fbc6c9518bc74d8c743a9538e73ce1fea41382b.
// 29 simple ordinary quickslot inventory consumables: none is unconsumable,
// rechargeable, a complex/altered unit, forced, toggled, recall, currency,
// humanity/changed-code, or multi-stack-use item. Explicitly excludes the two
// death-drop effect codes. No classification from category/prefix alone.
// Stock base caps are conservative; a dynamic larger cap is not admitted.
typedef struct { const char *code; uint8_t second_category; int32_t stock_cap; } LOPOrdinaryItem;
static const LOPOrdinaryItem lop_ordinary_items[] = {
    {"Consume_Buff_stamina_regain", 4, 3},
    {"Consume_Buff_sharpness_regain", 4, 3},
    {"Consume_cat_dust", 4, 3},
    {"Consume_Buff_Frenzy", 4, 3},
    {"Consume_Buff_SlaveMagazine", 4, 3},
    {"Consume_Cancel_Elemental", 4, 5},
    {"Consume_Cancel_Special", 4, 5},
    {"Consume_CancelBuff_Frozen", 4, 5},
    {"Consume_Buff_Elemental", 4, 5},
    {"Consume_Buff_Special", 4, 5},
    {"Consume_Buff_Body_Enhance", 4, 1},
    {"Consume_Recovery_Full", 4, 1},
    {"Consume_Recovery_Grinder", 4, 1},
    {"Consume_Buff_Gain_Exp", 4, 1},
    {"Consume_Buff_sharpness_Fire", 4, 3},
    {"Consume_Buff_sharpness_Elec", 4, 3},
    {"Consume_Buff_sharpness_Acid", 4, 3},
    {"Consume_Throw_Gear", 5, 30},
    {"Consume_Throw_sawtooth", 5, 3},
    {"Consume_Throw_bignail", 5, 3},
    {"Consume_Throw_Granade_Cluster", 5, 3},
    {"Consume_Throw_shotput", 5, 3},
    {"Consume_Throw_Granade_Fire", 5, 5},
    {"Consume_Throw_Granade_Elec", 5, 5},
    {"Consume_Throw_Granade_Acid", 5, 5},
    {"Consume_Throw_toughness_break", 5, 3},
    {"Consume_Area_Fire", 5, 3},
    {"Consume_Area_Elec", 5, 3},
    {"Consume_Area_acid", 5, 3},
};

typedef struct {
    const char *code; // validated, bounded, NUL-terminated same-event code snapshot
    uint8_t first_category;
    uint8_t second_category;
    int32_t held_count;
    int32_t requested_count;
    const void *actual_item;
    const void *admitted_item;
    bool exact_inventory_member;
    bool ordinary_approved_use;
} LOPOrdinaryItemUse;

static inline const LOPOrdinaryItem *lop_ordinary_item(const char *code) {
    if (!code) return NULL;
    for (size_t i = 0; i < sizeof lop_ordinary_items / sizeof lop_ordinary_items[0]; ++i)
        if (!strcmp(code, lop_ordinary_items[i].code)) return &lop_ordinary_items[i];
    return NULL;
}

// This only decides whether the already-admitted ordinary single-unit cost
// may be preserved at UseItemApproval -> ConsumeConsumableItemCount, after its
// original native effect/event. It does not waive CheckItemCanUsed, synthesize
// effects, return a false success receipt, or admit force-use/quest/death
// recovery, Pulse Cells, complex Grindstone/Monad units, currency or upgrades.
// All other calls must execute the original cost path unchanged.
static inline bool lop_item_event_preserve_ordinary(LOPItemEventOwner owner,
                                                  LOPItemEventContext event,
                                                  bool enabled, LOPOrdinaryItemUse use) {
    if (!enabled || event.kind != LOP_ITEM_EVENT_ORDINARY_APPROVAL ||
        event.caller != LOP_ITEM_APPROVAL_RETURN || event.origin_actor != owner.player ||
        !use.ordinary_approved_use || !use.exact_inventory_member || !use.actual_item ||
        use.actual_item != use.admitted_item || use.first_category != 2 ||
        use.requested_count != 1 || use.held_count <= 0 ||
        !lop_item_event_owner(owner, event)) return false;
    const LOPOrdinaryItem *row = lop_ordinary_item(use.code);
    return row && row->second_category == use.second_category && use.held_count <= row->stock_cap &&
        lop_item_event_owner(owner, event);
}

// Pulse Cells are a distinct charge path, not general inventory consumables.
// Exact CommonConstantInfo row97 (uasset1466185/uexp1470531, bytes2007..2044)
// binds Pulse_item_code_name -> Consume_Rechargeable_1. GetPulseItem at
// 0x10136acd0 obtains the current inventory ULPulseItem class instance;
// GetPulseItemCodeName obtains the same native constant. The approved-use
// high-level call dispatches ULPulseItem::ConsumeConsumableCount (0x101377c8c),
// which alone does the charge debit/random retention and exhausted event. The
// high-level path already skips removal for the exact pulse constant. This
// pure decision applies only to that confirmed ordinary one-charge cost, not
// to the recharge/max/absence paths or an arbitrary rechargeable item.
#define LOP_PULSE_ITEM_CODE "Consume_Rechargeable_1"

typedef struct {
    const char *code;
    uint8_t first_category;
    uint8_t second_category;
    const void *actual_item;
    const void *admitted_item;
    const void *current_inventory_pulse; // same-callback exact native GetPulseItem result
    int32_t held_charges;
    int32_t native_max_charges; // dynamically observed for that exact object, not a fixed cap
    int32_t requested_charges;
    bool verified_pulse_class_and_constant;
    bool exact_inventory_member;
    bool ordinary_approved_use;
} LOPPulseItemUse;

static inline bool lop_item_event_preserve_pulse(LOPItemEventOwner owner,
                                               LOPItemEventContext event,
                                               bool enabled, LOPPulseItemUse use) {
    if (!enabled || event.kind != LOP_ITEM_EVENT_PULSE_APPROVAL ||
        event.caller != LOP_ITEM_APPROVAL_RETURN || event.origin_actor != owner.player ||
        !use.ordinary_approved_use || !use.verified_pulse_class_and_constant ||
        !use.exact_inventory_member || !use.actual_item || use.actual_item != use.admitted_item ||
        use.actual_item != use.current_inventory_pulse || use.first_category != 2 ||
        use.second_category != 3 || use.requested_charges != 1 || use.native_max_charges <= 0 ||
        use.held_charges <= 0 || use.held_charges > use.native_max_charges ||
        !lop_item_event_owner(owner, event)) return false;
    return use.code && !strcmp(use.code, LOP_PULSE_ITEM_CODE) && lop_item_event_owner(owner, event);
}

// Exact stock reinforcement table (430 rows; 35 normal grade1..10 tables and
// 16 heroic grade1..5 tables). All rows in each cap/grade class agree on the
// required material, count and Ergo. This compact table is a strict guard on
// an independently verified current blade and actual next native grade row;
// it does not classify arbitrary weapon combinations from a guessed cap.
// Source derived metadata SHA256 0eb8266f80d23c9c91e9e8acb8315a972d43e6476666713b20b7a5eff88a08e7.
typedef struct { const char *code; int32_t count; int32_t ergo; } LOPBladeMaterialGrade;
static const LOPBladeMaterialGrade lop_blade_material_normal[] = {
    {"Reinforce_Blade_Common_G1", 1, 200},
    {"Reinforce_Blade_Common_G1", 2, 230},
    {"Reinforce_Blade_Common_G1", 4, 260},
    {"Reinforce_Blade_Common_G2", 1, 320},
    {"Reinforce_Blade_Common_G2", 2, 430},
    {"Reinforce_Blade_Common_G2", 4, 600},
    {"Reinforce_Blade_Common_G3", 1, 860},
    {"Reinforce_Blade_Common_G3", 2, 1160},
    {"Reinforce_Blade_Common_G3", 4, 1570},
    {"Reinforce_Blade_Common_G4", 1, 2100},
};
static const LOPBladeMaterialGrade lop_blade_material_hero[] = {
    {"Reinforce_Hero_G1", 1, 200},
    {"Reinforce_Hero_G1", 2, 230},
    {"Reinforce_Hero_G1", 4, 260},
    {"Reinforce_Hero_G2", 1, 320},
    {"Reinforce_Hero_G2", 2, 430},
};

typedef struct {
    const void *actual_blade_or_weapon;
    const void *admitted_blade_or_weapon;
    const void *actual_next_grade;
    const void *admitted_next_grade;
    int32_t current_grade;
    int32_t next_grade;
    int32_t stock_max_grade;
    const char *requested_material;
    const char *native_next_material;
    uint8_t material_first_category;
    uint8_t material_second_category;
    int32_t requested_count;
    int32_t native_next_count;
    int32_t owned_material_total;
    int32_t native_next_ergo;
    int32_t available_ergo;
    bool exact_current_inventory_member;
    bool verified_stock_blade_and_next_grade;
    bool native_affordability_passed;
} LOPBladeMaterialUse;

// Only ReinforceBlade -> ConsumeItemStackCount at the exact ordinary blade
// material debit call after CanReinforce and the owned material + Ergo checks.
// No free eligibility, grade change, material grant or global stack debit.
// The next stock material must exactly match the actual call and owned item,
// including rank count and price; native separate ConsumeSoul is untouched.
// Combine/divide/handle-correction/P-Organ/quest/other caller paths pass through.
static inline bool lop_item_event_preserve_blade_material(LOPItemEventOwner owner,
                                                        LOPItemEventContext event,
                                                        bool enabled, LOPBladeMaterialUse use) {
    if (!enabled || event.kind != LOP_ITEM_EVENT_BLADE_MATERIAL ||
        event.caller != LOP_BLADE_MATERIAL_RETURN || event.origin_actor != owner.player ||
        !use.actual_blade_or_weapon || use.actual_blade_or_weapon != use.admitted_blade_or_weapon ||
        !use.actual_next_grade || use.actual_next_grade != use.admitted_next_grade ||
        !use.exact_current_inventory_member || !use.verified_stock_blade_and_next_grade ||
        !use.native_affordability_passed || (use.stock_max_grade != 5 && use.stock_max_grade != 10) ||
        use.current_grade < 0 || use.current_grade >= use.stock_max_grade ||
        use.next_grade != use.current_grade + 1 || !use.requested_material || !use.native_next_material ||
        use.material_first_category != 3 || use.material_second_category != 8 ||
        use.requested_count <= 0 || use.native_next_count != use.requested_count ||
        use.owned_material_total < use.requested_count || use.native_next_ergo <= 0 ||
        use.available_ergo < use.native_next_ergo || !lop_item_event_owner(owner, event)) return false;
    const LOPBladeMaterialGrade *row = (use.stock_max_grade == 5 ? lop_blade_material_hero :
                                       lop_blade_material_normal) + use.current_grade;
    return !strcmp(row->code, use.requested_material) && !strcmp(row->code, use.native_next_material) &&
        row->count == use.requested_count && row->ergo == use.native_next_ergo &&
        lop_item_event_owner(owner, event);
}

// Only the exact ordinary E_ERGO=6 conversion table, NOT CORE_ERGO=46 boss,
// special/event or death-recovery items. Stock amount field is ConsumeInfo+0xbc.
typedef struct { const char *code; int32_t amount; int32_t stock_cap; } LOPOrdinaryErgoItem;
static const LOPOrdinaryErgoItem lop_ordinary_ergo_items[] = {
    {"Consume_ProtectDropErgo_1", 100, 99},
    {"Consume_ProtectDropErgo_2", 300, 99},
    {"Consume_ProtectDropErgo_3", 500, 99},
    {"Consume_ProtectDropErgo_4", 700, 99},
    {"Consume_ProtectDropErgo_1M", 1000, 99},
    {"Consume_ProtectDropErgo_1MP", 1500, 99},
    {"Consume_ProtectDropErgo_2M", 2000, 99},
    {"Consume_ProtectDropErgo_3M", 3000, 99},
    {"Consume_ProtectDropErgo_1L", 5000, 99},
    {"Consume_ProtectDropErgo_2L", 7000, 99},
    {"Consume_ProtectDropErgo_3L", 10000, 99},
    {"Consume_ProtectDropErgo_4L", 15000, 99},
    {"Consume_ProtectDropErgo_5L", 25000, 99},
    {"Consume_ProtectDropErgo_6L", 35000, 99},
    {"Consume_ProtectDropErgo_7L", 50000, 99},
};

typedef struct {
    const void *item; // same-operation ephemeral identity; never dereferenced or persisted
    const char *code;
    uint8_t first_category;
    uint8_t second_category;
    int32_t native_unit_award;
    int32_t requested_count;
    int32_t prior_count;
    int32_t observed_after_count;
    bool confirmed_native_cost; // exact same-operation native consumption/absence on depletion
} LOPOrdinaryErgoLine;

static inline const LOPOrdinaryErgoItem *lop_ordinary_ergo_item(const char *code) {
    if (!code) return NULL;
    for (size_t i = 0; i < sizeof lop_ordinary_ergo_items / sizeof lop_ordinary_ergo_items[0]; ++i)
        if (!strcmp(code, lop_ordinary_ergo_items[i].code)) return &lop_ordinary_ergo_items[i];
    return NULL;
}

static inline bool lop_ordinary_ergo_batch(const LOPOrdinaryErgoLine *lines,
                                           size_t count, int32_t original_award) {
    // Bounded proof only; not a product inventory limit. Unknown, aliased,
    // duplicated, incomplete or overflowed source accounting is passthrough.
    if (!lines || !count || count > LOP_ITEM_ERGO_BATCH_MAX || original_award <= 0) return false;
    int64_t total = 0;
    for (size_t i = 0; i < count; ++i) {
        const LOPOrdinaryErgoLine *line = &lines[i];
        if (!line->item || !line->confirmed_native_cost || line->first_category != 2 ||
            line->second_category != 6 || line->requested_count <= 0 ||
            line->prior_count < line->requested_count ||
            line->observed_after_count != line->prior_count - line->requested_count) return false;
        for (size_t j = 0; j < i; ++j)
            if (lines[j].item == line->item) return false;
        const LOPOrdinaryErgoItem *row = lop_ordinary_ergo_item(line->code);
        if (!row || line->native_unit_award != row->amount || line->prior_count > row->stock_cap) return false;
        total += (int64_t)row->amount * line->requested_count;
        if (total > LOP_ITEM_ERGO_MAX || total > original_award) return false;
    }
    return total == original_award;
}

// Enemy generation is the already-rounded, difficulty-adjusted amount at
// ALNPCCharacter::DeadCharacter -> AddDropErgoData_Actor, not the pickup or
// generic AcquireSoul path. That native drop stores the signed amount (+0x24)
// and native AddAcquisitionSoul independently checks overflow and clamps the
// eventual balance to [0,999999999]. The conversion batch is at UseErgoItems ->
// AcquireSoul AFTER verified stock ordinary costs. Never scale both generation
// and pickup; keep all original costs. Shared HandleItemEffect single-item
// acquisition precedes consumption and has no E_ERGO vs CORE_ERGO check, so it
// is deliberately NOT admitted by this policy. No recovery, quest/world event,
// manual set/sell, currency item no-consume, Pulse or upgrade path is admitted.
// Factor >= 1 is a conservative policy, not the shipped UI range. Do not round
// a result up, saturate a requested excess, or produce a zero/negative delta.
static inline int32_t lop_item_event_ergo_award(LOPItemEventOwner owner,
                                              LOPItemEventContext event,
                                              bool enabled, double factor,
                                              int32_t original_award,
                                              const LOPOrdinaryErgoLine *lines,
                                              size_t line_count) {
    if (!enabled || !isfinite(factor) || factor <= 1.0 || original_award <= 0 ||
        original_award > LOP_ITEM_ERGO_MAX) return original_award;
    if (event.kind == LOP_ITEM_EVENT_ENEMY_DROP) {
        if (event.caller != LOP_ENEMY_ERGO_DROP_RETURN || !event.origin_actor ||
            event.origin_actor == owner.player || lines || line_count) return original_award;
    } else if (event.kind == LOP_ITEM_EVENT_ORDINARY_ERGO_BATCH) {
        if (event.caller != LOP_ORDINARY_ERGO_BATCH_RETURN || event.origin_actor != owner.player)
            return original_award;
    } else return original_award;
    if (!lop_item_event_owner(owner, event)) return original_award;
    if (event.kind == LOP_ITEM_EVENT_ORDINARY_ERGO_BATCH &&
        !lop_ordinary_ergo_batch(lines, line_count, original_award)) return original_award;
    int64_t scaled = original_award * lop_factor_percent(factor);
    if (scaled < 100 || scaled > LOP_ITEM_ERGO_MAX * INT64_C(100)) return original_award;
    int32_t result = (int32_t)(scaled / 100);
    return result > 0 && lop_item_event_owner(owner, event) ? result : original_award;
}

#endif
