#ifndef MGT_LOP_DEATH_ERGO_POLICY_H
#define MGT_LOP_DEATH_ERGO_POLICY_H

#include <stdint.h>
#include "LiesOfPOwnerFence.h"

// Pure selection of the already-existing death protection branch. No action
// states, stats, currency, drop records or death flags are changed here. The
// adapter must prove the exact supported arm64 image and current game thread,
// local dead story player/save and exact nested native death operation. The
// return addresses below are unslid for UUID 0F3CE7C1-0CBC-371B-99D6-28656270D8D7.
#define LOP_DEATH_MAKE_SOUL_RETURN UINT64_C(0x101581f5c)
#define LOP_DEATH_IGNORE_ERGO_QUERY_RETURN UINT64_C(0x101580520)
enum { LOP_DEATH_ERGO_WALLET_MAX = 999999999 };

typedef struct {
    const void *player;
    const void *action_manager;
    const void *game_data;
    const void *save;
    // Mandatory: current weak world, local pawn, ActMgr and game/save identity,
    // exact death scope (not a reusable living-owner witness), thread, epoch,
    // lease and same native death operation. No retained raw UObject pointer.
    LOPOwnerFence current;
} LOPDeathErgoOwner;

typedef struct {
    uint64_t death_caller;
    uint64_t query_caller;
    const void *player;
    const void *action_manager;
    const void *game_data;
    const void *pawn_save;
    const void *game_data_save;
    uint64_t state_key;
    uint64_t canonical_ignore_ergo_state_key;
    int32_t observed_wallet;
    bool exact_supported_death_scope;
    bool canonical_key_verified;
    bool native_death_confirmed;
    bool loaded_story_save_confirmed;
    bool challenge_mode_verified;
    bool challenge_mode_active;
} LOPDeathErgoContext;

static inline bool lop_death_ergo_current(LOPDeathErgoOwner owner, LOPDeathErgoContext event) {
    return owner.current.current && owner.player && owner.action_manager && owner.game_data && owner.save &&
        event.player == owner.player && event.action_manager == owner.action_manager &&
        event.game_data == owner.game_data && event.pawn_save == owner.save && event.game_data_save == owner.save &&
        lop_owner_current(owner.current);
}

// ALPCCharacter::DeadCharacter -> MakeSoulExp (BL 0x101581f58) runs AFTER
// the original base death and native IsChallengeMode(AUTO=3) check. AUTO
// checks both boss challenge and boss rush; a false result due to unready
// objects is NOT a positive loaded-story witness. MakeSoulExp obtains the
// player's exact ActMgr and calls FindActionState(FName) at BL 0x10158051c
// using the loaded ULActionState::Ignore_Drop_Ergo key (global 0x1066153b0).
// Native x0 ActMgr, x1 FName, w0 bool. A true result sets w23=1. This bypasses
// only the original wallet-zeroing and wallet contribution to the new drop;
// the original amulet/ignore behavior already gives this state precedence.
// Never globally return true for FindActionState or synthesize a state/death.
// Always preserve an original true even when the trainer is disabled/stale.
static inline bool lop_death_ergo_protection(LOPDeathErgoOwner owner,
                                            LOPDeathErgoContext event,
                                            bool enabled, bool native_result) {
    if (native_result || !enabled) return native_result;
    if (event.death_caller != LOP_DEATH_MAKE_SOUL_RETURN ||
        event.query_caller != LOP_DEATH_IGNORE_ERGO_QUERY_RETURN ||
        !event.exact_supported_death_scope || !event.canonical_key_verified ||
        !event.canonical_ignore_ergo_state_key || event.state_key != event.canonical_ignore_ergo_state_key ||
        !event.native_death_confirmed || !event.loaded_story_save_confirmed ||
        !event.challenge_mode_verified || event.challenge_mode_active ||
        event.observed_wallet <= 0 || event.observed_wallet > LOP_DEATH_ERGO_WALLET_MAX ||
        !lop_death_ergo_current(owner,event)) return native_result;
    return lop_death_ergo_current(owner,event) ? true : native_result;
}

// Future observed-receipt criterion, not a synthetic death and not proof of
// real qualification. The protected branch still executes native
// ForceAcquisitionDropErgo and SetPlayerErgoDropData, validated location, HUD,
// original death count/world/respawn events. At 0x1015807b4 w23=true selects
// zero CURRENT wallet contribution; pending native drops (w20) still pass to
// SetPlayerErgoDropData. Existing marker is natively transformed (minimum 1
// when prior amount >0) and combined with that pending amount. Do NOT force
// old marker to zero, replay pickup, manually restore currency or guess its
// native decay. No absolute no-drop promise if pending/old marker exists.
// Inputs must be independent observations of the SAME completed death/save,
// including the actual old-marker remainder BEFORE addition (not inferred
// from marker_after). No state is written by this criterion.
typedef struct {
    int32_t wallet_before;
    int32_t wallet_after;
    int32_t pending_native_amount;
    int32_t native_new_drop_input;
    int32_t marker_before;
    int32_t native_marker_remainder;
    int32_t marker_after;
    bool confirmed_same_death_and_save;
    bool original_normal_death_completed;
} LOPDeathErgoObservation;

static inline bool lop_death_ergo_observation_matches(LOPDeathErgoObservation o) {
    if (!o.confirmed_same_death_and_save || !o.original_normal_death_completed ||
        o.wallet_before <= 0 || o.wallet_before > LOP_DEATH_ERGO_WALLET_MAX ||
        o.wallet_after != o.wallet_before || o.pending_native_amount < 0 ||
        o.native_new_drop_input != o.pending_native_amount || o.marker_before < 0 ||
        (o.marker_before == 0 ? o.native_marker_remainder != 0 : o.native_marker_remainder <= 0)) return false;
    int64_t marker = (int64_t)o.native_marker_remainder + o.pending_native_amount;
    return marker >= 0 && marker <= INT32_MAX && o.marker_after == marker;
}

#endif
