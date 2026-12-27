#ifndef MGT_LOP_WIRE_H
#define MGT_LOP_WIRE_H
#include <math.h>
#include <string.h>
#include "LiesOfPEconomy.h"
#include "LiesOfPStats.h"

enum { LOP_READ = 1, LOP_APPLY, LOP_REFILL, LOP_ERGO, LOP_WEIGHT, LOP_DISABLE_ALL, LOP_SELECTED_QUERY, LOP_SELECTED_SET, LOP_HUMANITY_QUERY, LOP_HUMANITY_INCREASE, LOP_WHEEL_QUERY, LOP_WHEEL_GRANT };
enum { LOP_INVALID = -41, LOP_CHANGED = -42, LOP_UNCONFIRMED = -43, LOP_NOT_READY = -44, LOP_EVENT_UNAVAILABLE = -45, LOP_WEIGHT_PENDING = -46 };
enum { LOP_REPAIR = 1u << 4, LOP_INVULNERABILITY = 1u << 5, LOP_EVENT_MASK = LOP_ALL_STATS, LOP_CAP_SPEED = 1u << 6, LOP_CAP_ERGO_GAIN = 1u << 8, LOP_ORDINARY_CONSUMABLES = 1u << 9, LOP_PULSE_CELLS = 1u << 10, LOP_CAP_WEIGHT = 1u << 11, LOP_CAP_DAMAGE = 1u << 12, LOP_CAP_DEFENSE = 1u << 13, LOP_CAP_MOVEMENT = 1u << 14, LOP_CAP_GUARD = 1u << 15, LOP_CAP_ATTACK_SPEED = 1u << 16, LOP_VISUAL_CONCEALMENT = 1u << 17, LOP_RETAIN_DEATH_ERGO = 1u << 18, LOP_ONE_HIT_ORDINARY = 1u << 19, LOP_LIGHT_DASH = 1u << 20, LOP_PREVENT_ENVIRONMENTAL_BUILDUP = 1u << 21, LOP_HOLD_CONSUMABLE_BUFFS = 1u << 22, LOP_ORDINARY_STAGGER = 1u << 23, LOP_CAP_ENEMY_ANIMATION = 1u << 24, LOP_CAP_SELECTED_ITEM = 1u << 25, LOP_CAP_HUMANITY = 1u << 26, LOP_CAP_WHEEL = 1u << 27, LOP_KEEP_REINFORCEMENT_MATERIALS = 1u << 28, LOP_KEEP_SPECIAL_GRINDSTONE = 1u << 29 };

typedef struct {
    uint32_t operation;
    uint32_t mask;
    float speed;
    int32_t value;
    uint64_t binding;
    int32_t boosts[6]; // old fields only support typed unavailable refusal
    float ergo_gain; // independently declared enemy-earned multiplier
    float damage, defense; // independent ordinary native settlement factors
    float movement, guard, attack_speed, enemy_anim; // independent native event factors
    uint32_t reserved, reserved_tail, reserved_end; // word19 confirmation only for two acquisitions; 20/21 nonce low/high only for three explicit mutations
} LOPPacket;
_Static_assert(sizeof(LOPPacket) == 88, "LiesOfPWire word count");

static inline uint64_t lop_selection_nonce(const LOPPacket *p) {
    return (uint64_t)p->reserved_tail|((uint64_t)p->reserved_end<<32);
}

static inline bool lop_decode(const void *bytes, size_t count, LOPPacket *out) {
    if (!bytes || count != sizeof(*out)) return false;
    memcpy(out, bytes, count);
    bool acquisition_write=out->operation==LOP_HUMANITY_INCREASE||out->operation==LOP_WHEEL_GRANT;
    bool nonce_write=out->operation==LOP_SELECTED_SET||acquisition_write;
    if(out->reserved!=(acquisition_write?1u:0u) || (!nonce_write && lop_selection_nonce(out)) || !isfinite(out->ergo_gain) || out->ergo_gain<1 || out->ergo_gain>10 ||
       roundf(out->ergo_gain*100)/100!=out->ergo_gain ||
       !isfinite(out->damage)||out->damage<.25f||out->damage>3||roundf(out->damage*100)/100!=out->damage ||
       !isfinite(out->defense)||out->defense<.25f||out->defense>3||roundf(out->defense*100)/100!=out->defense ||
       !isfinite(out->movement)||out->movement<.25f||out->movement>3||roundf(out->movement*100)/100!=out->movement ||
       !isfinite(out->guard)||out->guard<.25f||out->guard>3||roundf(out->guard*100)/100!=out->guard ||
       !isfinite(out->attack_speed)||out->attack_speed<.25f||out->attack_speed>3||roundf(out->attack_speed*100)/100!=out->attack_speed ||
       !isfinite(out->enemy_anim)||out->enemy_anim<.25f||out->enemy_anim>1||roundf(out->enemy_anim*100)/100!=out->enemy_anim)return false;
    if (out->operation == LOP_APPLY) {
        for (int i = 0; i < 6; ++i) if (out->boosts[i] < 0 || out->boosts[i] > 100) return false;
        return !(out->mask & ~(LOP_EVENT_MASK | LOP_REPAIR | LOP_INVULNERABILITY | LOP_ORDINARY_CONSUMABLES | LOP_PULSE_CELLS | LOP_VISUAL_CONCEALMENT | LOP_RETAIN_DEATH_ERGO | LOP_ONE_HIT_ORDINARY | LOP_LIGHT_DASH | LOP_PREVENT_ENVIRONMENTAL_BUILDUP | LOP_HOLD_CONSUMABLE_BUFFS | LOP_ORDINARY_STAGGER | LOP_KEEP_REINFORCEMENT_MATERIALS | LOP_KEEP_SPECIAL_GRINDSTONE)) && !out->value
            && isfinite(out->speed) && out->speed >= 0.25f && out->speed <= 3;
    }
    for (int i = 0; i < 6; ++i) if (out->boosts[i]) return false;
    if (out->mask || out->speed != 1 || out->ergo_gain!=1 || out->damage!=1 || out->defense!=1 || out->movement!=1 || out->guard!=1 || out->attack_speed!=1 || out->enemy_anim!=1) return false;
    switch (out->operation) {
        case LOP_READ: return !out->binding && !out->value;
        case LOP_REFILL: return out->binding && !out->value;
        case LOP_ERGO: return out->binding && lop_ergo_valid(out->value);
        case LOP_WEIGHT: return out->binding && (out->value==0||out->value==1);
        case LOP_DISABLE_ALL: return !out->binding && !out->value;
        case LOP_SELECTED_QUERY: return out->binding && !out->value;
        case LOP_SELECTED_SET: return out->binding && out->value>=1 && out->value<=30 && lop_selection_nonce(out);
        case LOP_HUMANITY_QUERY:case LOP_WHEEL_QUERY: return out->binding && !out->value;
        case LOP_HUMANITY_INCREASE: return out->binding && out->value>=1 && out->value<=1800 && lop_selection_nonce(out);
        case LOP_WHEEL_GRANT: return out->binding && out->value>=1 && out->value<=30 && lop_selection_nonce(out);
        default: return false;
    }
}
#endif
