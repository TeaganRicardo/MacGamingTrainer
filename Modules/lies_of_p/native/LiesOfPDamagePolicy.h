#ifndef MGT_LOP_DAMAGE_POLICY_H
#define MGT_LOP_DAMAGE_POLICY_H

#include <limits.h>
#include <math.h>
#include <stdint.h>
#include "LiesOfPOwnerFence.h"

// Only a proven ordinary physical+elemental settlement is eligible. The
// distinct native NPC pre-RegainHP calculation is not the final HP total;
// unknown callers, damage volumes, scripted/fatal paths and preview reads
// must retain the native amount.
typedef enum {
    LOP_DAMAGE_UNVERIFIED,
    LOP_DAMAGE_NPC_REGAIN_BOOKKEEPING,
    LOP_DAMAGE_ORDINARY_TOTAL,
    LOP_DAMAGE_ORDINARY_DEFEAT_TOTAL
} LOPDamageAdmission;

typedef enum {
    LOP_DAMAGE_NO_DIRECTION,
    LOP_DAMAGE_OUTGOING,
    LOP_DAMAGE_INCOMING
} LOPDamageDirection;

typedef struct {
    void *player;      // exact current locally controlled player
    void *attacker;    // original native character or projectile
    void *instigator;  // exact actual character owner, not a fallback
    void *victim;
    // Mandatory game-thread/lease + weak world, pawn, save, original
    // attacker, instigator and victim lifetime proof. No cached owner only.
    LOPOwnerFence current;
} LOPDamageOwner;

typedef struct {
    bool (*is_character)(void *);
    bool (*is_npc)(void *);
    bool (*is_projectile)(void *);
    void *(*projectile_owner)(void *);
    bool (*is_living)(void *); // verified positive live HP, not !null only
    bool (*is_enemy)(void *, void *); // native relation of resolved owner to victim
    bool (*npc_grade)(void *, uint8_t *); // actual NPC metadata, no default row
    // Positive current native ordinary-hit admission, including exclusion
    // of story/phase/fatal/kill-volume/unknown paths. No guess from grade,
    // native class, or shared return-address alone.
    bool (*ordinary_context)(void *, void *, void *);
    // Stronger optional evidence of a current ordinary, unguarded,
    // non-scripted, non-phase-locked native defeat-eligible hit. It must
    // reject native HP-floor protection too. Leave unbound/false until
    // separately proven; grade1 and positive HP alone are insufficient.
    bool (*defeat_context)(void *, void *, void *);
    bool (*read_hp)(void *, int32_t *, int32_t *);
} LOPDamagePolicyAPI;

static inline bool lop_damage_owner_current(LOPDamageOwner owner) {
    return owner.player && owner.attacker && owner.instigator && owner.victim &&
        owner.current.current && lop_owner_current(owner.current);
}

static inline LOPDamageDirection lop_damage_direction(const LOPDamagePolicyAPI *api,
                                                       LOPDamageOwner owner,
                                                       void *receiver, void *attacker, void *victim,
                                                       uint8_t *npc_grade) {
    if (!api || !api->is_character || !api->is_npc || !api->is_projectile ||
        !api->projectile_owner || !api->is_living || !api->is_enemy ||
        !api->npc_grade || !api->ordinary_context || !npc_grade ||
        !lop_damage_owner_current(owner) || receiver != owner.victim ||
        attacker != owner.attacker || victim != owner.victim) return LOP_DAMAGE_NO_DIRECTION;

    void *source;
    bool character = api->is_character(attacker);
    if (!lop_damage_owner_current(owner)) return LOP_DAMAGE_NO_DIRECTION;
    if (character) {
        source = attacker;
    } else {
        if (!api->is_projectile(attacker) ||
            !lop_damage_owner_current(owner)) return LOP_DAMAGE_NO_DIRECTION;
        source = api->projectile_owner(attacker);
        if (!lop_damage_owner_current(owner)) return LOP_DAMAGE_NO_DIRECTION;
    }
    if (!source || source != owner.instigator || source == victim ||
        !api->is_character(source) || !lop_damage_owner_current(owner) ||
        !api->is_character(victim) || !lop_damage_owner_current(owner))
        return LOP_DAMAGE_NO_DIRECTION;

    LOPDamageDirection direction;
    void *opponent;
    if (source == owner.player && victim != owner.player) {
        direction = LOP_DAMAGE_OUTGOING;
        opponent = victim;
    } else if (victim == owner.player && source != owner.player) {
        direction = LOP_DAMAGE_INCOMING;
        opponent = source;
    } else {
        return LOP_DAMAGE_NO_DIRECTION;
    }

    uint8_t grade = 0;
    if (!api->is_npc(opponent) || !lop_damage_owner_current(owner) ||
        !api->npc_grade(opponent, &grade) || !lop_damage_owner_current(owner) ||
        (grade != 1 && grade != 2) || // normal/elite with further explicit context proof
        !api->is_living(source) || !lop_damage_owner_current(owner) ||
        !api->is_living(victim) || !lop_damage_owner_current(owner) ||
        !api->is_enemy(source, victim) || !lop_damage_owner_current(owner) ||
        !api->ordinary_context(attacker, source, victim) ||
        !lop_damage_owner_current(owner)) return LOP_DAMAGE_NO_DIRECTION;
    *npc_grade = grade;
    return direction;
}

// Conservative provisional policy qualification range, not a promise that
// all factors are a shipped workbench feature. Native developer multiplier
// uses positive floating multiplication followed by FCVTZS. Preserve an
// existing positive hit at >=1 (defense is not invulnerability), leave
// native 0/negative untouched, and refuse unrepresentable arithmetic instead
// of synthesizing INT_MAX. Defense >1 means less incoming damage.
static inline bool lop_damage_factor_valid(double factor) {
    return isfinite(factor) && factor >= 0.25 && factor <= 3.0;
}

static inline int32_t lop_damage_transform(const LOPDamagePolicyAPI *api,
                                           LOPDamageOwner owner, LOPDamageAdmission admission,
                                           void *receiver, void *attacker, void *victim,
                                           int32_t native_total, double attack_factor,
                                           double defense_factor, bool one_hit) {
    if (native_total <= 0 ||
        (admission != LOP_DAMAGE_ORDINARY_TOTAL && admission != LOP_DAMAGE_ORDINARY_DEFEAT_TOTAL))
        return native_total;
    if (attack_factor == 1.0 && defense_factor == 1.0 && !one_hit) return native_total;

    uint8_t grade = 0;
    LOPDamageDirection direction = lop_damage_direction(api, owner, receiver, attacker, victim, &grade);
    if (direction == LOP_DAMAGE_NO_DIRECTION) return native_total;
    double factor = direction == LOP_DAMAGE_OUTGOING ? attack_factor : defense_factor;
    if (!lop_damage_factor_valid(factor)) return native_total;
    double scaled = direction == LOP_DAMAGE_OUTGOING ?
        (double)native_total * factor : (double)native_total / factor;
    if (!isfinite(scaled) || scaled > INT32_MAX || scaled <= 0) return native_total;
    int32_t result = scaled < 1.0 ? 1 : (int32_t)scaled;

    bool defeat = false;
    int32_t defeat_hp = 0, defeat_max = 0;
    if (one_hit && direction == LOP_DAMAGE_OUTGOING && grade == 1 &&
        admission == LOP_DAMAGE_ORDINARY_DEFEAT_TOTAL &&
        api->defeat_context && api->read_hp &&
        lop_damage_owner_current(owner) &&
        api->defeat_context(attacker, owner.instigator, victim) &&
        lop_damage_owner_current(owner)) {
        int32_t hp = 0, max_hp = 0;
        if (api->read_hp(victim, &hp, &max_hp) && hp > 0 && hp <= max_hp &&
            lop_damage_owner_current(owner) &&
            api->defeat_context(attacker, owner.instigator, victim) &&
            lop_damage_owner_current(owner)) {
            // Raise only an already admitted positive hit to actual current
            // HP if necessary, not max HP, not a direct HP/Death mutation.
            if (hp > result) {
                result = hp; defeat = true;
                defeat_hp = hp; defeat_max = max_hp;
            }
        }
    }

    // A native read/notification may retire previously valid class, owner,
    // allegiance, phase or health evidence. Recheck the real direction/
    // opponent before returning any changed amount, and the stronger
    // defeat context again if it contributed. No idle poll or saved state.
    uint8_t final_grade = 0;
    if (lop_damage_direction(api, owner, receiver, attacker, victim, &final_grade) != direction ||
        final_grade != grade) return native_total;
    if (defeat) {
        int32_t confirmed_hp = 0, confirmed_max = 0;
        // Same object identity alone is not unchanged health. If another
        // native action changed the amount, do not chase it or retry.
        if (!lop_damage_owner_current(owner) ||
            !api->defeat_context(attacker, owner.instigator, victim) ||
            !lop_damage_owner_current(owner) ||
            !api->read_hp(victim, &confirmed_hp, &confirmed_max) ||
            confirmed_hp != defeat_hp || confirmed_max != defeat_max ||
            !lop_damage_owner_current(owner)) return native_total;
        if (lop_damage_direction(api, owner, receiver, attacker, victim, &final_grade) != direction ||
            final_grade != grade ||
            !api->defeat_context(attacker, owner.instigator, victim) ||
            !lop_damage_owner_current(owner)) return native_total;
    }
    return lop_damage_owner_current(owner) ? result : native_total;
}

// Native original is void (receiver, original attacker, victim, int&).
// Forward once, and preserve its result and business side effects before
// any admitted transform. Do not hook the shared PC/base original both or
// combine this aggregate transform with individual component multipliers.
typedef void (*LOPDamageOriginal)(void *, void *, void *, int32_t *);

static inline void lop_damage_dispatch_total(LOPDamageOriginal original,
                                               const LOPDamagePolicyAPI *api,
                                               LOPDamageOwner owner, LOPDamageAdmission admission,
                                               void *receiver, void *attacker, void *victim,
                                               int32_t *total, double attack_factor,
                                               double defense_factor, bool one_hit) {
    original(receiver, attacker, victim, total);
    if (total) *total = lop_damage_transform(api, owner, admission, receiver, attacker, victim,
                                            *total, attack_factor, defense_factor, one_hit);
}

#endif
