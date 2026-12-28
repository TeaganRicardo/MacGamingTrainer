#include "../../native/LiesOfPDeathErgoPolicy.h"
#include <assert.h>
#include <stdio.h>

static int player, manager, save, game_data, other_player, other_manager, other_save, other_data;
typedef struct {
    unsigned owner, active_owner, epoch, active_epoch, lease, active_lease;
    bool thread, death_scope, exact_objects;
    unsigned calls, retire_on_call;
} FakeFence;

static bool fixture_current(void *context) {
    FakeFence *f=context;
    ++f->calls;
    if (f->retire_on_call==f->calls) ++f->active_epoch;
    return f->thread && f->death_scope && f->exact_objects && f->owner && f->epoch && f->lease &&
      f->owner==f->active_owner && f->epoch==f->active_epoch && f->lease==f->active_lease;
}
static void reset(FakeFence *f) {
    *f=(FakeFence){.owner=1,.active_owner=1,.epoch=2,.active_epoch=2,.lease=3,.active_lease=3,
        .thread=true,.death_scope=true,.exact_objects=true};
}
static LOPDeathErgoContext event(void) {
    // key is fixture opaque FName identity, not a guessed real-game FName value.
    return (LOPDeathErgoContext){.death_caller=LOP_DEATH_MAKE_SOUL_RETURN,
        .query_caller=LOP_DEATH_IGNORE_ERGO_QUERY_RETURN,.player=&player,.action_manager=&manager,
        .game_data=&game_data,.pawn_save=&save,.game_data_save=&save,.state_key=1234,
        .canonical_ignore_ergo_state_key=1234,.observed_wallet=500,.exact_supported_death_scope=true,
        .canonical_key_verified=true,.native_death_confirmed=true,.loaded_story_save_confirmed=true,
        .challenge_mode_verified=true,.challenge_mode_active=false};
}
static void admission_tests(void) {
    FakeFence f;reset(&f);
    const LOPDeathErgoOwner o={&player,&manager,&game_data,&save,{fixture_current,&f}};
    const LOPDeathErgoContext good=event();
    assert(lop_death_ergo_protection(o,good,true,false));
    assert(f.calls==2);
    assert(!lop_death_ergo_protection(o,good,false,false));
    assert(lop_death_ergo_protection(o,good,false,true)); // native protection is never removed
    assert(f.calls==2);
    LOPDeathErgoContext wrong=good;wrong.death_caller=0;
    assert(!lop_death_ergo_protection(o,wrong,true,false));
    wrong=good;wrong.query_caller=0;assert(!lop_death_ergo_protection(o,wrong,true,false));
    wrong=good;wrong.query_caller=UINT64_C(0x101624230); // currency AcquireSoul path
    assert(!lop_death_ergo_protection(o,wrong,true,false));
    wrong=good;wrong.query_caller=UINT64_C(0x101580604); // generic setter must not be intercepted
    assert(!lop_death_ergo_protection(o,wrong,true,false));
    wrong=good;wrong.state_key=1235;assert(!lop_death_ergo_protection(o,wrong,true,false));
    wrong=good;wrong.canonical_ignore_ergo_state_key=0;assert(!lop_death_ergo_protection(o,wrong,true,false));
    wrong=good;wrong.canonical_key_verified=false;assert(!lop_death_ergo_protection(o,wrong,true,false));
    wrong=good;wrong.exact_supported_death_scope=false;assert(!lop_death_ergo_protection(o,wrong,true,false));
    wrong=good;wrong.native_death_confirmed=false;assert(!lop_death_ergo_protection(o,wrong,true,false));
    wrong=good;wrong.loaded_story_save_confirmed=false;assert(!lop_death_ergo_protection(o,wrong,true,false));
    wrong=good;wrong.challenge_mode_verified=false;assert(!lop_death_ergo_protection(o,wrong,true,false));
    wrong=good;wrong.challenge_mode_active=true;assert(!lop_death_ergo_protection(o,wrong,true,false));
    wrong=good;wrong.observed_wallet=0;assert(!lop_death_ergo_protection(o,wrong,true,false));
    wrong.observed_wallet=-1;assert(!lop_death_ergo_protection(o,wrong,true,false));
    wrong.observed_wallet=LOP_DEATH_ERGO_WALLET_MAX+1;assert(!lop_death_ergo_protection(o,wrong,true,false));
    wrong=good;wrong.player=&other_player;assert(!lop_death_ergo_protection(o,wrong,true,false));
    wrong=good;wrong.action_manager=&other_manager;assert(!lop_death_ergo_protection(o,wrong,true,false));
    wrong=good;wrong.game_data=&other_data;assert(!lop_death_ergo_protection(o,wrong,true,false));
    wrong=good;wrong.pawn_save=&other_save;assert(!lop_death_ergo_protection(o,wrong,true,false));
    wrong=good;wrong.game_data_save=&other_save;assert(!lop_death_ergo_protection(o,wrong,true,false));
    LOPDeathErgoOwner no_fence=o;no_fence.current.current=NULL;
    assert(!lop_death_ergo_protection(no_fence,good,true,false));
    f.active_owner=9;assert(!lop_death_ergo_protection(o,good,true,false));reset(&f);
    f.active_lease=4;assert(!lop_death_ergo_protection(o,good,true,false));reset(&f);
    f.active_epoch=3;assert(!lop_death_ergo_protection(o,good,true,false));reset(&f);
    f.thread=false;assert(!lop_death_ergo_protection(o,good,true,false));reset(&f);
    f.death_scope=false;assert(!lop_death_ergo_protection(o,good,true,false));reset(&f);
    f.exact_objects=false;assert(!lop_death_ergo_protection(o,good,true,false));reset(&f);
    f.retire_on_call=2;assert(!lop_death_ergo_protection(o,good,true,false));assert(f.calls==2);
    // Even a native true in a retired/unknown scope must not be changed.
    assert(lop_death_ergo_protection(no_fence,wrong,false,true));
}

static void observation_tests(void) {
    // Synthetic positive/negative data for the qualification predicate only.
    // This never executes a game death, invokes native code or synthesizes a receipt.
    const LOPDeathErgoObservation empty_marker={.wallet_before=500,.wallet_after=500,
        .pending_native_amount=0,.native_new_drop_input=0,.marker_before=0,.native_marker_remainder=0,
        .marker_after=0,.confirmed_same_death_and_save=true,.original_normal_death_completed=true};
    assert(lop_death_ergo_observation_matches(empty_marker));
    LOPDeathErgoObservation prior=empty_marker;prior.pending_native_amount=32;prior.native_new_drop_input=32;
    prior.marker_before=200;prior.native_marker_remainder=100;prior.marker_after=132;
    assert(lop_death_ergo_observation_matches(prior)); // native old marker + pending, NOT wallet
    LOPDeathErgoObservation edge=prior;edge.native_marker_remainder=1;edge.marker_after=33;
    assert(lop_death_ergo_observation_matches(edge)); // existing marker must remain positive
    LOPDeathErgoObservation pending=empty_marker;pending.pending_native_amount=32;
    pending.native_new_drop_input=32;pending.marker_after=32;
    assert(lop_death_ergo_observation_matches(pending)); // native pending reward still represented
    LOPDeathErgoObservation wrong=prior;wrong.wallet_after=0;
    assert(!lop_death_ergo_observation_matches(wrong));
    wrong=prior;wrong.wallet_after=600;assert(!lop_death_ergo_observation_matches(wrong));
    wrong=prior;wrong.native_new_drop_input+=prior.wallet_before;wrong.marker_after+=prior.wallet_before;
    assert(!lop_death_ergo_observation_matches(wrong)); // duplicated current wallet
    wrong=prior;wrong.native_marker_remainder=0;wrong.marker_after=32;
    assert(!lop_death_ergo_observation_matches(wrong)); // wiping prior marker not qualification
    wrong=prior;wrong.marker_after=0;assert(!lop_death_ergo_observation_matches(wrong));
    wrong=prior;wrong.pending_native_amount=-1;assert(!lop_death_ergo_observation_matches(wrong));
    wrong=prior;wrong.native_marker_remainder=INT32_MAX;assert(!lop_death_ergo_observation_matches(wrong));
    wrong=prior;wrong.confirmed_same_death_and_save=false;assert(!lop_death_ergo_observation_matches(wrong));
    wrong=prior;wrong.original_normal_death_completed=false;assert(!lop_death_ergo_observation_matches(wrong));
}

int main(void) {
    admission_tests();observation_tests();
    puts("lies_of_p_death_ergo_policy_ok");
    return 0;
}
