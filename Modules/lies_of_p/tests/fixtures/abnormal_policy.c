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
static LOPAbnormalDurableWitness witness(const LOPAbnormalStockRule *r) {
    return (LOPAbnormalDurableWitness){.actual_durable=&durable,.admitted_durable=&durable,
        .actual_unique_id=17,.admitted_unique_id=17,.stock=stock(r),.exact_current_shared_membership=true,
        .proven_ordinary_source=true,.active_or_buildup=true};
}

static void harm_tests(void) {
    assert(sizeof lop_abnormal_harm_rules/sizeof lop_abnormal_harm_rules[0]==15);
    for (size_t i=0;i<15;++i)
        assert(lop_abnormal_harm(stock(&lop_abnormal_harm_rules[i]))==&lop_abnormal_harm_rules[i]);
    const LOPAbnormalStock good=stock(&lop_abnormal_harm_rules[0]);
    LOPAbnormalStock a=good;a.activation=1;assert(!lop_abnormal_harm(a));
    a=good;a.buff_debuff=0;assert(!lop_abnormal_harm(a));
    a=good;a.config_tick+=1;assert(!lop_abnormal_harm(a));
    a=good;a.exact_native_stock_config=false;assert(!lop_abnormal_harm(a));
    const char *excluded[]={NULL,"Frozen","Bear_trap","test_overlap_buildup","NPC_Spore_Debuff_Curse_dot",
        "NPC_Spore_Debuff_Curse4","NPC_CarcassTail_Debuff_Curse_dot","Elemental_Debuff_Acid_instance",
        "Consume_Buff_Gain_Exp","Enchant_fire_attack_buff","Elemental_Debuff_Fire_unknown"};
    for(size_t i=0;i<sizeof excluded/sizeof excluded[0];++i) {
        a=good;a.code=excluded[i];assert(!lop_abnormal_harm(a));
    }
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
    LOPAbnormalPolicyContext wrong=c;wrong.player=&other_player;assert(!lop_abnormal_skip_countdown(o,wrong,good,true));
    wrong=c;wrong.component=&other_component;assert(!lop_abnormal_skip_countdown(o,wrong,good,true));
    wrong=c;wrong.action_manager=&other_manager;assert(!lop_abnormal_skip_countdown(o,wrong,good,true));
    wrong=c;wrong.save=&other_save;assert(!lop_abnormal_skip_countdown(o,wrong,good,true));
    wrong=c;wrong.living_local_loaded_story=false;assert(!lop_abnormal_skip_countdown(o,wrong,good,true));
    wrong=c;wrong.exact_supported_event=false;assert(!lop_abnormal_skip_countdown(o,wrong,good,true));
    LOPAbnormalPolicyOwner no_fence=o;no_fence.current.current=NULL;
    assert(!lop_abnormal_skip_countdown(no_fence,c,good,true));
    e=good;e.durable.exact_current_shared_membership=false;assert(!lop_abnormal_skip_countdown(o,c,e,true));
    e=good;e.durable.active_or_buildup=false;assert(!lop_abnormal_skip_countdown(o,c,e,true));
    e=good;e.durable.proven_ordinary_source=false;assert(!lop_abnormal_skip_countdown(o,c,e,true));
    f.current_owner=2;assert(!lop_abnormal_skip_countdown(o,c,good,true));reset(&f);
    f.current_epoch=13;assert(!lop_abnormal_skip_countdown(o,c,good,true));reset(&f);
    f.current_lease=20;assert(!lop_abnormal_skip_countdown(o,c,good,true));reset(&f);
    f.exact_objects=false;assert(!lop_abnormal_skip_countdown(o,c,good,true));reset(&f);
    f.retire_at=2;assert(!lop_abnormal_skip_countdown(o,c,good,true));
}

int main(void) {
    harm_tests();duration_tests();
    puts("lies_of_p_abnormal_policy_ok");
    return 0;
}
