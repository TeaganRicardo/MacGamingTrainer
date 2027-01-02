#ifndef MGT_LOP_RUNTIME_H
#define MGT_LOP_RUNTIME_H

#include <stdlib.h>
#include <stdio.h>
#include "Unreal/UnrealRuntime.h"
#include "LiesOfPWire.h"
#include "LiesOfPCombat.h"

_Static_assert(LOP_METRIC_COUNT - LOP_METRIC_VITALITY == LOP_ATTRIBUTE_COUNT, "one metric per attribute");

typedef struct LOPFunctions LOPFunctions;
typedef bool (*LOPAdmitOwner)(const LOPFunctions *,void *,void *,LOPStatsOwner *);
struct LOPFunctions {
    MGTUnrealAPI ue;
    LOPStatsAPI stats;
    LOPEconomyAPI economy;
    LOPCombatAPI combat;
    LOPAdmitOwner admit_owner; // production pre-sample layout/class validation
};
static inline void *lop_current_data_candidate(const LOPFunctions *api,void *player) {
    if(!player)return NULL;
    // In production the exact native subsystem candidate is validated with
    // mapped save fields/class/weak proof before any raw save identity.
    return api->admit_owner?api->combat.game_data():lop_live_game_data(&api->combat,player);
}
static inline bool lop_current_stat_owner(const LOPFunctions *api,void *player,void *data,LOPStatsOwner *out) {
    return api->admit_owner ? api->admit_owner(api,player,data,out):lop_stats_owner(&api->stats,player,out);
}

typedef struct {
    uint64_t world, player, save, component, list, token;
    bool sample_missing; // verified structural owner, temporarily unreadable vitals
} LOPSession;

typedef struct {
    void *world, *player, *data;
    LOPStats stats;
    LOPCombatReport combat;
    uint32_t active, capabilities, intent_capabilities;
    float speed,ergo_gain,damage,defense,movement,guard,attack_speed,enemy_anim;
    bool speed_owned,weight_armed,weight_pending,weight_active,weight_active_valid;
    bool durability_ordinary_verified,light_dash_observed,light_dash_observed_valid;
    int32_t ergo, critical_rate, ergo_target;
    uint32_t factor_locks;
    bool balance_supported;
    // Only explicit selected inventory command receipts populate these.
    bool selected_valid,selected_save_pending;
    uint64_t selected_nonce;
    unsigned selected_rule;
    int32_t selected_count,selected_cap,selected_stored;
    bool acq_humanity_valid,acq_humanity_pending,wheel_valid,wheel_pending;
    uint64_t acq_humanity_nonce,wheel_nonce;
    int32_t acq_humanity_points,acq_humanity_band,wheel_count,wheel_cap,wheel_stored;
} LOPScene;

static inline bool lop_bind(MGTUnrealImage image, LOPFunctions *api) {
    return mgt_unreal_bind(image, &api->ue) && lop_stats_bind(image, &api->stats)
        && lop_combat_bind(image, &api->combat) && lop_economy_bind(image, &api->economy);
}

static inline LOPPacket lop_defaults(void) {
    return (LOPPacket){.operation = LOP_APPLY, .speed = 1, .ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1};
}

// Every pointer is scoped to the current frame. A new world, pawn or
// character save retires the token, even if an address has been recycled.
static inline void lop_resolve_scene(const LOPFunctions *api, LOPSession *session,
                                     LOPScene *scene, bool full_sample) {
    *scene = (LOPScene){.ergo = -1};
    scene->world = mgt_unreal_world(&api->ue);
    uint64_t world = mgt_unreal_identity(&api->ue, scene->world);
    void *player = mgt_unreal_player(&api->ue, scene->world, api->stats.player_class);
    uint64_t pawn = mgt_unreal_identity(&api->ue, player);
    void *data=lop_current_data_candidate(api,pawn?player:NULL);
    uint64_t save=0,component=0,list=0;
    LOPStatsOwner stats_owner;
    if(data && lop_current_stat_owner(api,player,data,&stats_owner)) {
        save=mgt_unreal_identity(&api->ue,lop_combat_pointer(data,LOP_GAME_DATA_SAVE_OFFSET));
        component=mgt_unreal_identity(&api->ue,stats_owner.component);
        list=mgt_unreal_identity(&api->ue,stats_owner.list);
    }
    bool sampled=false, same_structure=false;
    if(save && component && list) {
        if(full_sample) sampled=lop_stats_sample(&api->stats,stats_owner,&scene->stats);
        else if(lop_stats_sample_one(&api->stats,stats_owner,0,&scene->stats.values[0])) {
            scene->stats.valid=1;
            sampled=true;
        }
        same_structure=lop_stats_same_owner(&api->stats,player,stats_owner) &&
            mgt_unreal_identity(&api->ue,stats_owner.component)==component &&
            mgt_unreal_identity(&api->ue,stats_owner.list)==list &&
            mgt_unreal_identity(&api->ue,lop_combat_pointer(data,LOP_GAME_DATA_SAVE_OFFSET))==save;
        sampled=sampled && same_structure;
    }
    session->sample_missing=!sampled && same_structure && session->token &&
        session->world==world && session->player==pawn && session->save==save &&
        session->component==component && session->list==list &&
        scene->world==mgt_unreal_world(&api->ue) &&
        mgt_unreal_identity(&api->ue,scene->world)==world &&
        player==mgt_unreal_player(&api->ue,scene->world,api->stats.player_class) &&
        mgt_unreal_identity(&api->ue,player)==pawn &&
        lop_current_data_candidate(api,player)==data;
    if(session->sample_missing) {
        // No readings or edits until a fresh usable HP sample, but this is
        // not a different save or a native end/ready event.
        scene->stats=(LOPStats){0};
        return;
    }
    if(sampled) {
        scene->player=player;
        scene->data=data;
    } else {
        // A raw gauge sample cannot authorize a complete owner without
        // current weak component/list identities. Retire the visible token,
        // retaining any independent historical cleanup evidence separately.
        pawn=save=component=list=0;
        scene->stats=(LOPStats){0};
    }
    bool replaced=world!=session->world || pawn!=session->player || save!=session->save;
    bool stats_replaced=component && list && (component!=session->component || list!=session->list);
    // Unobservable identity is not proof of physical replacement, but it
    // invalidates the action token. Old queued actions cannot target a new
    // or formerly unobservable list.
    if (replaced || stats_replaced) {
        session->world = world;
        session->player = pawn;
        session->save = save;
        session->component=component;
        session->list=list;
        session->token = 0;
        if (pawn) {
            do { arc4random_buf(&session->token, sizeof(session->token)); } while (!session->token);
        }
    }
}

static inline void lop_resolve(const LOPFunctions *api, LOPSession *session, LOPScene *scene) {
    lop_resolve_scene(api, session, scene, true);
}

typedef struct {
    const LOPFunctions *api;
    const LOPSession *session;
    uint64_t token;
    void *world, *player, *data;
    uint64_t world_identity, player_identity, save_identity;
    // Optional exact stat scope scoped only to the current game-thread call.
    LOPStatsOwner stat_owner;
    uint64_t component_identity, list_identity;
} LOPExecutionScope;

static inline LOPExecutionScope lop_scope(const LOPFunctions *api, const LOPSession *session,
                                           const LOPScene *scene) {
    return (LOPExecutionScope){.api = api, .session=session, .token=session->token, .world = scene->world, .player = scene->player, .data = scene->data,
        .world_identity = session->world, .player_identity = session->player, .save_identity = session->save};
}

static inline bool lop_scope_current(void *context) {
    const LOPExecutionScope *scope = context;
    const LOPFunctions *api = scope->api;
    if (!scope->world_identity || !scope->player_identity || !scope->save_identity ||
        !scope->session || !scope->token || scope->session->token!=scope->token) return false;
    void *world = mgt_unreal_world(&api->ue);
    if (world != scope->world || mgt_unreal_identity(&api->ue, world) != scope->world_identity) return false;
    void *player = mgt_unreal_player(&api->ue, world, api->stats.player_class);
    if (player != scope->player || mgt_unreal_identity(&api->ue, player) != scope->player_identity) return false;
    void *data=lop_current_data_candidate(api,player);
    LOPStatsOwner current;
    if (!data || data != scope->data || !lop_current_stat_owner(api,player,data,&current) ||
        mgt_unreal_identity(&api->ue, lop_combat_pointer(data, LOP_GAME_DATA_SAVE_OFFSET)) != scope->save_identity) return false;
    if (scope->component_identity || scope->list_identity) {
        if (!scope->component_identity || !scope->list_identity ||
            current.component != scope->stat_owner.component || current.list != scope->stat_owner.list ||
            mgt_unreal_identity(&api->ue, current.component) != scope->component_identity ||
            mgt_unreal_identity(&api->ue, current.list) != scope->list_identity) return false;
    }
    return scope->session->token==scope->token;
}

// The pinned ULStatComponent is a UActorComponent. Its ready +e0 list is
// constructed by StaticConstructObject_Internal with ULStatList's UClass.
// See supportedBuild.referenceDirectory/stats.md; both are UObjects, not arbitrary raw storage. Only
// capture their weak identities from the current verified living scope.
static inline bool lop_scope_stats(LOPExecutionScope *scope) {
    const LOPFunctions *api = scope->api;
    LOPStatsOwner owner;
    if (!lop_scope_current(scope) || !lop_current_stat_owner(api,scope->player,scope->data,&owner)) return false;
    uint64_t component = mgt_unreal_identity(&api->ue, owner.component);
    if (!component || !lop_scope_current(scope) || !lop_stats_same_owner(&api->stats, scope->player, owner)) return false;
    uint64_t list = mgt_unreal_identity(&api->ue, owner.list);
    if (!list) return false;
    scope->stat_owner = owner;
    scope->component_identity = component;
    scope->list_identity = list;
    return lop_scope_current(scope);
}

static inline bool lop_combat_requested(const LOPPacket *settings) {
    for (int i = 0; i < LOP_ATTRIBUTE_COUNT; ++i) if (settings->boosts[i]) return true;
    return false; // former repair bit is qualified direct debit prevention, not automatic repair
}

// Production report is strictly read-only. No old temporary Buff/repair,
// periodic health or maintained settings path is compiled into the resident.
// Weapon reading is withheld until its current equipment/item/slot structure
// has an independently qualified native adapter.
static inline bool lop_update(const LOPFunctions *api,LOPSession *session,LOPScene *scene,bool apply,bool report) {
    if(apply) return false;
    if(!report || !scene->player) return true;
    LOPExecutionScope scope=lop_scope(api,session,scene);
    if(!lop_scope_stats(&scope)) return false;
    scene->speed=mgt_unreal_speed(&api->ue,scene->world);
    if(!isfinite(scene->speed)) scene->speed=0;
    LOPCombatReport *out=&scene->combat;
    out->level=api->combat.level(scene->data);
    if(!lop_scope_current(&scope))return false;
    out->humanity=api->combat.humanity(scene->data);
    if(!lop_scope_current(&scope))return false;
    out->humanity_level=api->combat.humanity_level(scene->data);
    if(!lop_scope_current(&scope))return false;
    out->data_valid=out->level>0 && out->level<INT32_MAX && out->humanity>=0 && out->humanity_level>=0;
    if(out->data_valid) out->next_level_ergo=api->combat.level_cost(scene->data,out->level+1);
    if(!lop_scope_current(&scope))return false;
    (void)lop_combat_attributes(&api->combat,scene->player,scope.stat_owner,out);
    if(!lop_scope_current(&scope))return false;
    LOPProgression progression;
    out->progression_valid=out->data_valid && out->attributes_valid &&
        lop_progression_read(&api->combat,scene->player,scope.stat_owner,out->level,&progression);
    if(out->progression_valid) lop_progression_ranges(&progression,out);
    if(!lop_scope_current(&scope))return false;
    scene->ergo=api->economy.balance(scene->data);
    return lop_scope_current(&scope);
}

// Weapon durability and Humanity have their own owners in the mailbox.
static inline bool lop_metric_is_command(uint32_t metric) {
    return metric<LOP_METRIC_COUNT && (metric<LOP_STAT_COUNT || metric>LOP_METRIC_HUMANITY_LEVEL) &&
        metric!=LOP_METRIC_MAX_DURABILITY;
}
// What one of the other metrics reads in a fresh scene, or -1.
static inline int32_t lop_metric_reading(const LOPScene *scene,uint32_t metric) {
    const bool maximum=metric>=LOP_METRIC_MAX_HEALTH && metric<LOP_METRIC_MAX_DURABILITY;
    if(maximum || metric<LOP_STAT_COUNT) {
        const unsigned index=maximum?metric-LOP_METRIC_MAX_HEALTH:metric;
        if(!(scene->stats.valid&(1u<<index)))return -1;
        return maximum?scene->stats.values[index].maximum:scene->stats.values[index].current;
    }
    if(!scene->combat.data_valid || !scene->combat.attributes_valid)return -1;
    return metric==LOP_METRIC_LEVEL?scene->combat.level:scene->combat.attributes[metric-LOP_METRIC_VITALITY];
}

static inline int lop_command(const LOPFunctions *api, LOPSession *session,
                              const LOPPacket *packet, LOPScene *scene) {
    lop_resolve(api, session, scene);
    if (session->sample_missing) return LOP_NOT_READY;
    if (packet->binding && packet->binding != session->token) return LOP_CHANGED;
    LOPExecutionScope scope = lop_scope(api, session, scene);
    LOPOwnerFence fence = {lop_scope_current, &scope};
    // Losing an observation before a setter runs is a known refusal.
    // Once a mutation starts, every missing readback is uncertain.
    bool attempted = false;
    const bool metric = packet->operation == LOP_METRIC && lop_metric_is_command(packet->mask);
    int32_t reached = packet->value; // a maximum can settle just below its target
    if(packet->binding && (packet->operation==LOP_ERGO || metric) &&
        (!lop_scope_stats(&scope) || scope.component_identity!=session->component ||
         scope.list_identity!=session->list)) return LOP_NOT_READY;
    switch (packet->operation) {
        case LOP_READ: break;
        case LOP_APPLY:
            return LOP_EVENT_UNAVAILABLE; // event policy handled solely by mailbox dispatcher
        case LOP_ERGO:
            if (!lop_set_ergo_checked(&api->economy, scene->data, packet->value, fence, &attempted))
                return attempted ? LOP_UNCONFIRMED : LOP_NOT_READY;
            break;
        case LOP_METRIC: {
            if (!metric) return LOP_INVALID;
            if (packet->mask >= LOP_METRIC_LEVEL) {
                LOPProgression now, next;
                if (!lop_progression_read(&api->combat, scene->player, scope.stat_owner,
                                          api->combat.level(scene->data), &now)) return LOP_NOT_READY;
                next = now;
                if (!(packet->mask == LOP_METRIC_LEVEL ? lop_plan_level(&next, packet->value) :
                      lop_plan_attribute(&next, packet->mask - LOP_METRIC_VITALITY, packet->value))) return LOP_INVALID;
                if (!lop_set_progression_checked(&api->combat, scene->player, scene->data, scope.stat_owner,
                                                 &now, &next, fence, &attempted))
                    return attempted ? LOP_UNCONFIRMED : LOP_NOT_READY;
                break;
            }
            if (packet->mask >= LOP_METRIC_MAX_HEALTH) {
                if (!lop_set_maximum_checked(&api->stats, scope.stat_owner, packet->mask - LOP_METRIC_MAX_HEALTH,
                                             packet->value, fence, &reached, &attempted))
                    return attempted ? LOP_UNCONFIRMED : LOP_NOT_READY;
                break;
            }
            const uint32_t bit = 1u << packet->mask;
            if (!(scene->stats.valid & bit)) return LOP_NOT_READY;
            if (packet->value > scene->stats.values[packet->mask].maximum) return LOP_INVALID;
            if (!lop_set_gauge_checked(&api->stats, scope.stat_owner, packet->mask, packet->value, fence, &attempted))
                return attempted ? LOP_UNCONFIRMED : LOP_NOT_READY;
            break;
        }
        default: return LOP_INVALID;
    }
    if (packet->binding) {
        lop_resolve(api, session, scene);
        if(session->sample_missing)return attempted ? LOP_UNCONFIRMED : LOP_NOT_READY;
        if (packet->binding != session->token) return attempted ? LOP_UNCONFIRMED : LOP_CHANGED;
    }
    if (!lop_update(api, session, scene, false, true) ||
        (packet->operation == LOP_ERGO && scene->ergo != packet->value) ||
        (metric && lop_metric_reading(scene, packet->mask) != reached))
        return attempted ? LOP_UNCONFIRMED : LOP_NOT_READY;
    return 0;
}
#endif
