#include "../../native/LiesOfPAbnormalPolicy.h"
#include <assert.h>
#include <stdio.h>

static int player, component, manager, save, other_player, other_component, other_manager, other_save;
static int durable, other_durable;
typedef struct {
    unsigned owner, current_owner, epoch, current_epoch, lease, current_lease;
    bool thread, alive, exact_objects;
    unsigned calls, retire_at;
} FakeFence;
static bool current(void *ctx) {
    FakeFence *f=ctx;++f->calls;
    if (f->calls==f->retire_at) ++f->current_epoch;
    return f->thread&&f->alive&&f->exact_objects&&f->owner&&f->epoch&&f->lease&&
        f->owner==f->current_owner&&f->epoch==f->current_epoch&&f->lease==f->current_lease;
}
static void reset(FakeFence *f) {
    *f=(FakeFence){.owner=1,.current_owner=1,.epoch=12,.current_epoch=12,.lease=19,.current_lease=19,
      .thread=true,.alive=true,.exact_objects=true};
}
static LOPAbnormalPolicyOwner owner(FakeFence *f) {
    return (LOPAbnormalPolicyOwner){&player,&component,&manager,&save,{current,f}};
}
static LOPAbnormalPolicyContext context(void) {
    return (LOPAbnormalPolicyContext){&player,&component,&manager,&save,true,true};
}
static LOPAbnormalStock stock(const LOPAbnormalStockRule *r) {
    return (LOPAbnormalStock){r->code,r->classification,r->activation,r->buff_debuff,
        r->config_duration_ms,r->config_tick,r->default_buildup,true};
}
static LOPAbnormalBuildupEvent buildup(const LOPAbnormalStockRule *r) {
    return (LOPAbnormalBuildupEvent){.buildup_caller=LOP_ABNORMAL_BUILDUP_BP_RETURN,
        .query_caller=LOP_ABNORMAL_IMMUNE_QUERY_RETURN,.state_key=729,.canonical_native_immunity_key=729,
        .stock=stock(r),.requested_amount=10,.factor=1,.canonical_key_verified=true,
        .ordinary_hit_or_environment_source_verified=true};
}
static LOPAbnormalDurableWitness witness(const LOPAbnormalStockRule *r) {
    return (LOPAbnormalDurableWitness){.actual_durable=&durable,.admitted_durable=&durable,
        .actual_unique_id=17,.admitted_unique_id=17,.stock=stock(r),.exact_current_shared_membership=true,
        .proven_ordinary_source=true,.active_or_buildup=true};
}

static void immunity_tests(void) {
    FakeFence f;reset(&f);LOPAbnormalPolicyOwner o=owner(&f);LOPAbnormalPolicyContext c=context();
    assert(sizeof lop_abnormal_harm_rules/sizeof lop_abnormal_harm_rules[0]==15);
    for (size_t i=0;i<15;++i) {
      const LOPAbnormalStockRule *row=&lop_abnormal_harm_rules[i];
      LOPAbnormalBuildupEvent e=buildup(row);
      assert(lop_abnormal_immunity(o,c,e,true,false));
      e.buildup_caller=LOP_ABNORMAL_BUILDUP_CARCASS_RETURN;assert(lop_abnormal_immunity(o,c,e,true,false));
      e.buildup_caller=LOP_ABNORMAL_BUILDUP_VOLUME_RETURN;assert(lop_abnormal_immunity(o,c,e,true,false));
      e.native_default_buildup_payload=true;e.requested_amount=0;
      assert(lop_abnormal_immunity(o,c,e,true,false)==(row->default_buildup>0));
    }
    const LOPAbnormalBuildupEvent good=buildup(&lop_abnormal_harm_rules[0]);
    assert(!lop_abnormal_immunity(o,c,good,false,false));
    assert(lop_abnormal_immunity(o,c,good,false,true));
    LOPAbnormalBuildupEvent e=good;
    uint64_t callers[]={0,UINT64_C(0x10124a9c4),UINT64_C(0x10124abd8),UINT64_C(0x101251478),UINT64_C(0x10125521c)};
    for(size_t i=0;i<sizeof callers/sizeof callers[0];++i) { e=good;e.buildup_caller=callers[i];assert(!lop_abnormal_immunity(o,c,e,true,false)); }
    e=good;e.query_caller=UINT64_C(0x10124f454); // BuildupHeal native guard must remain original
    assert(!lop_abnormal_immunity(o,c,e,true,false));
    e=good;e.ordinary_hit_or_environment_source_verified=false;assert(!lop_abnormal_immunity(o,c,e,true,false));
    e=good;e.canonical_key_verified=false;assert(!lop_abnormal_immunity(o,c,e,true,false));
    e=good;e.state_key=730;assert(!lop_abnormal_immunity(o,c,e,true,false));
    e=good;e.canonical_native_immunity_key=0;assert(!lop_abnormal_immunity(o,c,e,true,false));
    e=good;e.factor=NAN;assert(!lop_abnormal_immunity(o,c,e,true,false));
    e.factor=INFINITY;assert(!lop_abnormal_immunity(o,c,e,true,false));
    e.factor=0;assert(!lop_abnormal_immunity(o,c,e,true,false));
    e=good;e.requested_amount=0;assert(!lop_abnormal_immunity(o,c,e,true,false));
    e.requested_amount=-1;assert(!lop_abnormal_immunity(o,c,e,true,false));
    e=good;e.stock.activation=1;assert(!lop_abnormal_immunity(o,c,e,true,false));
    e=good;e.stock.buff_debuff=0;assert(!lop_abnormal_immunity(o,c,e,true,false));
    e=good;e.stock.config_tick+=1;assert(!lop_abnormal_immunity(o,c,e,true,false));
    e=good;e.stock.exact_native_stock_config=false;assert(!lop_abnormal_immunity(o,c,e,true,false));
    const char *excluded[]={NULL,"Frozen","Bear_trap","test_overlap_buildup","NPC_Spore_Debuff_Curse_dot",
        "NPC_Spore_Debuff_Curse4","NPC_CarcassTail_Debuff_Curse_dot","Elemental_Debuff_Acid_instance",
        "Consume_Buff_Gain_Exp","Enchant_fire_attack_buff","Elemental_Debuff_Fire_unknown"};
    for(size_t i=0;i<sizeof excluded/sizeof excluded[0];++i) {
        e=good;e.stock.code=excluded[i];assert(!lop_abnormal_immunity(o,c,e,true,false));
    }
    LOPAbnormalPolicyContext wrong=c;wrong.player=&other_player;assert(!lop_abnormal_immunity(o,wrong,good,true,false));
    wrong=c;wrong.component=&other_component;assert(!lop_abnormal_immunity(o,wrong,good,true,false));
    wrong=c;wrong.action_manager=&other_manager;assert(!lop_abnormal_immunity(o,wrong,good,true,false));
    wrong=c;wrong.save=&other_save;assert(!lop_abnormal_immunity(o,wrong,good,true,false));
    wrong=c;wrong.living_local_loaded_story=false;assert(!lop_abnormal_immunity(o,wrong,good,true,false));
    wrong=c;wrong.exact_supported_event=false;assert(!lop_abnormal_immunity(o,wrong,good,true,false));
    LOPAbnormalPolicyOwner no_fence=o;no_fence.current.current=NULL;
    assert(!lop_abnormal_immunity(no_fence,c,good,true,false));
    assert(lop_abnormal_immunity(no_fence,wrong,good,false,true));
    f.current_owner=2;assert(!lop_abnormal_immunity(o,c,good,true,false));reset(&f);
    f.current_lease=20;assert(!lop_abnormal_immunity(o,c,good,true,false));reset(&f);
    f.retire_at=2;assert(!lop_abnormal_immunity(o,c,good,true,false));
}

static LOPAbnormalClearTicket clear_ticket(void) {
    return (LOPAbnormalClearTicket){.operation=44,.unique_id=17,.state=LOP_ABNORMAL_CLEAR_NEW,
        .explicitly_requested=true,.safe_outside_native_iteration_or_reentry=true,.linked_native_cleanup_bounded=true};
}
static void clear_tests(void) {
    FakeFence f;reset(&f);LOPAbnormalPolicyOwner o=owner(&f);LOPAbnormalPolicyContext c=context();
    for(size_t i=0;i<15;++i) {
        LOPAbnormalDurableWitness w=witness(&lop_abnormal_harm_rules[i]);LOPAbnormalClearTicket t=clear_ticket();
        assert(lop_abnormal_admit_clear(o,c,w,&t)&&t.state==LOP_ABNORMAL_CLEAR_ATTEMPTED);
        assert(!lop_abnormal_admit_clear(o,c,w,&t)); // never replay an attempted unique ID
        assert(lop_abnormal_finish_clear(&t,44,true,true)&&t.state==LOP_ABNORMAL_CLEAR_CONFIRMED);
        assert(!lop_abnormal_admit_clear(o,c,w,&t));
    }
    const LOPAbnormalDurableWitness good=witness(&lop_abnormal_harm_rules[0]);
    LOPAbnormalDurableWitness w=good;LOPAbnormalClearTicket t=clear_ticket();
    assert(lop_abnormal_admit_clear(o,c,w,&t));
    assert(!lop_abnormal_finish_clear(&t,44,true,false)&&t.state==LOP_ABNORMAL_CLEAR_UNKNOWN);
    assert(!lop_abnormal_admit_clear(o,c,w,&t));
    t=clear_ticket();assert(lop_abnormal_admit_clear(o,c,w,&t));
    assert(!lop_abnormal_finish_clear(&t,44,false,true)&&t.state==LOP_ABNORMAL_CLEAR_UNKNOWN);
    assert(!lop_abnormal_admit_clear(o,c,w,&t));
    t=clear_ticket();t.explicitly_requested=false;assert(!lop_abnormal_admit_clear(o,c,w,&t));
    t=clear_ticket();t.linked_native_cleanup_bounded=false;assert(!lop_abnormal_admit_clear(o,c,w,&t));
    t=clear_ticket();t.safe_outside_native_iteration_or_reentry=false;assert(!lop_abnormal_admit_clear(o,c,w,&t));
    t=clear_ticket();t.unique_id=18;assert(!lop_abnormal_admit_clear(o,c,w,&t));
    t=clear_ticket();t.operation=0;assert(!lop_abnormal_admit_clear(o,c,w,&t));
    t=clear_ticket();w=good;w.actual_durable=&other_durable;assert(!lop_abnormal_admit_clear(o,c,w,&t));
    w=good;w.actual_unique_id=18;assert(!lop_abnormal_admit_clear(o,c,w,&t));
    w=good;w.exact_current_shared_membership=false;assert(!lop_abnormal_admit_clear(o,c,w,&t));
    w=good;w.active_or_buildup=false;assert(!lop_abnormal_admit_clear(o,c,w,&t));
    w=good;w.pending_removal=true;assert(!lop_abnormal_admit_clear(o,c,w,&t));
    w=good;w.proven_ordinary_source=false;assert(!lop_abnormal_admit_clear(o,c,w,&t));
    w=good;w.stock=stock(&lop_abnormal_buff_rules[0]);assert(!lop_abnormal_admit_clear(o,c,w,&t));
    w=good;w.stock.code="Frozen";assert(!lop_abnormal_admit_clear(o,c,w,&t));
    assert(t.state==LOP_ABNORMAL_CLEAR_NEW);
    reset(&f);f.retire_at=2;
    assert(!lop_abnormal_admit_clear(o,c,good,&t)&&t.state==LOP_ABNORMAL_CLEAR_NEW);
}

static LOPAbnormalDurationEvent buff(const LOPAbnormalStockRule *r) {
    return (LOPAbnormalDurationEvent){.caller=LOP_ABNORMAL_DURATION_RETURN,.durable=witness(r),
        .verified_self_consumable_code=r->self_source_item,.native_delta_seconds=.25f,
        .remaining_ms=r->config_duration_ms-1,.native_max_duration_ms=r->config_duration_ms,
        .exact_ordinary_self_use_origin=true,.active_timed_effect=true};
}
static void duration_tests(void) {
    FakeFence f;reset(&f);LOPAbnormalPolicyOwner o=owner(&f);LOPAbnormalPolicyContext c=context();
    assert(sizeof lop_abnormal_buff_rules/sizeof lop_abnormal_buff_rules[0]==4);
    for(size_t i=0;i<4;++i) {
        LOPAbnormalDurationEvent e=buff(&lop_abnormal_buff_rules[i]);
        int32_t remain=e.remaining_ms;
        assert(lop_abnormal_skip_countdown(o,c,e,true));
        assert(e.remaining_ms==remain); // no fake writes to game timer
        assert(!lop_abnormal_skip_countdown(o,c,e,false)); // original native countdown resumes
    }
    const LOPAbnormalDurationEvent good=buff(&lop_abnormal_buff_rules[0]);
    LOPAbnormalDurationEvent e=good;e.caller=0;assert(!lop_abnormal_skip_countdown(o,c,e,true));
    e=good;e.verified_self_consumable_code="Consume_Buff_Gain_Exp";assert(!lop_abnormal_skip_countdown(o,c,e,true));
    e=good;e.exact_ordinary_self_use_origin=false;assert(!lop_abnormal_skip_countdown(o,c,e,true));
    e=good;e.active_timed_effect=false;assert(!lop_abnormal_skip_countdown(o,c,e,true));
    e=good;e.forced_expiry_or_release=true;assert(!lop_abnormal_skip_countdown(o,c,e,true));
    e=good;e.durable.pending_removal=true;assert(!lop_abnormal_skip_countdown(o,c,e,true));
    e=good;e.durable.actual_durable=&other_durable;assert(!lop_abnormal_skip_countdown(o,c,e,true));
    e=good;e.durable.actual_unique_id=18;assert(!lop_abnormal_skip_countdown(o,c,e,true));
    e=good;e.durable.stock.code="Enchant_fire_attack_buff";assert(!lop_abnormal_skip_countdown(o,c,e,true));
    e=good;e.durable.stock.code="Enchant_Fable_Fire_buff";assert(!lop_abnormal_skip_countdown(o,c,e,true));
    e=good;e.durable.stock.code="Consume_Buff_Body_Enhance";assert(!lop_abnormal_skip_countdown(o,c,e,true));
    e=good;e.durable.stock=stock(&lop_abnormal_harm_rules[0]);assert(!lop_abnormal_skip_countdown(o,c,e,true));
    e=good;e.remaining_ms=0;assert(!lop_abnormal_skip_countdown(o,c,e,true));
    e.remaining_ms=-1;assert(!lop_abnormal_skip_countdown(o,c,e,true));
    e=good;e.native_max_duration_ms=0;assert(!lop_abnormal_skip_countdown(o,c,e,true));
    e=good;e.remaining_ms=e.native_max_duration_ms+1;assert(!lop_abnormal_skip_countdown(o,c,e,true));
    e=good;e.native_delta_seconds=NAN;assert(!lop_abnormal_skip_countdown(o,c,e,true));
    e.native_delta_seconds=INFINITY;assert(!lop_abnormal_skip_countdown(o,c,e,true));
    e.native_delta_seconds=0;assert(!lop_abnormal_skip_countdown(o,c,e,true));
    f.current_epoch=13;assert(!lop_abnormal_skip_countdown(o,c,good,true));reset(&f);
    f.current_lease=20;assert(!lop_abnormal_skip_countdown(o,c,good,true));reset(&f);
    f.exact_objects=false;assert(!lop_abnormal_skip_countdown(o,c,good,true));reset(&f);
    f.retire_at=2;assert(!lop_abnormal_skip_countdown(o,c,good,true));
}

int main(void) {
    immunity_tests();clear_tests();duration_tests();
    puts("lies_of_p_abnormal_policy_ok");
    return 0;
}
