#include "../../native/LiesOfPItemEventPolicy.h"
#include <assert.h>
#include <stdio.h>

static int player, enemy, system, item, other_item, other_player, other_system;
typedef struct {
    unsigned owner, current_owner, epoch, current_epoch, lease, current_lease;
    bool thread, alive, exact_objects;
    unsigned calls, invalidate_on_call;
} FenceFixture;

// The adapter must supply this real-world proof. The fixture models owner,
// lease/epoch and object replacement, even where the pointer values are reused.
static bool fixture_current(void *opaque) {
    FenceFixture *f = opaque;
    ++f->calls;
    if (f->invalidate_on_call == f->calls) ++f->current_epoch;
    return f->thread && f->alive && f->exact_objects && f->owner != 0 && f->epoch != 0 && f->lease != 0 &&
        f->owner == f->current_owner && f->epoch == f->current_epoch && f->lease == f->current_lease;
}
static void reset(FenceFixture *f) {
    *f = (FenceFixture){.owner=1,.current_owner=1,.epoch=12,.current_epoch=12,.lease=19,
        .current_lease=19,.thread=true,.alive=true,.exact_objects=true};
}
static LOPItemEventOwner owner(FenceFixture *f) {
    return (LOPItemEventOwner){&player,&system,{fixture_current,f}};
}
static LOPItemEventContext context(LOPItemEventKind kind, uint64_t caller, const void *origin) {
    return (LOPItemEventContext){kind,caller,&player,&system,origin,true};
}
static LOPOrdinaryItemUse ordinary(const LOPOrdinaryItem *row, int32_t held) {
    return (LOPOrdinaryItemUse){row->code,2,row->second_category,held,1,&item,&item,true,true};
}
static LOPOrdinaryErgoLine currency(const LOPOrdinaryErgoItem *row, const void *identity,
                                    int32_t before, int32_t cost) {
    return (LOPOrdinaryErgoLine){identity,row->code,2,6,row->amount,cost,before,before-cost,true};
}
static void ordinary_tests(void) {
    FenceFixture f;
    reset(&f);
    LOPItemEventOwner o = owner(&f);
    LOPItemEventContext e = context(LOP_ITEM_EVENT_ORDINARY_APPROVAL, LOP_ITEM_APPROVAL_RETURN, &player);
    assert(sizeof lop_ordinary_items / sizeof lop_ordinary_items[0] == 29);
    for (size_t i = 0; i < 29; ++i) {
        const LOPOrdinaryItem *row = &lop_ordinary_items[i];
        assert(lop_ordinary_item(row->code) == row);
        LOPOrdinaryItemUse u = ordinary(row, row->stock_cap);
        assert(lop_item_event_preserve_ordinary(o,e,true,u));
        u.held_count = 1;
        assert(lop_item_event_preserve_ordinary(o,e,true,u));
        u.held_count = row->stock_cap + 1;
        assert(!lop_item_event_preserve_ordinary(o,e,true,u)); // unproven dynamic cap
        u = ordinary(row,1); u.second_category = 6;
        assert(!lop_item_event_preserve_ordinary(o,e,true,u));
    }
    LOPOrdinaryItemUse u = ordinary(&lop_ordinary_items[0],1), good=u;
    assert(!lop_item_event_preserve_ordinary(o,e,false,u));
    const char *excluded[] = {NULL,"", "Drop_Ergo_Protector", "Consume_Drop_Ergo_save",
        "Consume_Rechargeable_1", "Consume_ReturnClock", "Consume_Buff_sharpness_recovery",
        "Grinder_Unit_01", "Monad_Unit_01", "CH01_Boss_Ergo", "Consume_ProtectDropErgo_1",
        "Epic_riddle_box_01", "Reinforce_Blade_Common_G1", "Gesture_Pray",
        "Consume_Throw_Gear_extra", "consume_throw_gear"};
    for (size_t i=0; i<sizeof excluded/sizeof excluded[0]; ++i) {
        u=good;u.code=excluded[i];assert(!lop_item_event_preserve_ordinary(o,e,true,u));
    }
    u=good;u.held_count=0;assert(!lop_item_event_preserve_ordinary(o,e,true,u));
    u=good;u.requested_count=0;assert(!lop_item_event_preserve_ordinary(o,e,true,u));
    u.requested_count=-1;assert(!lop_item_event_preserve_ordinary(o,e,true,u));
    u.requested_count=2;assert(!lop_item_event_preserve_ordinary(o,e,true,u));
    u=good;u.first_category=10;assert(!lop_item_event_preserve_ordinary(o,e,true,u));
    u=good;u.actual_item=&other_item;assert(!lop_item_event_preserve_ordinary(o,e,true,u));
    u=good;u.exact_inventory_member=false;assert(!lop_item_event_preserve_ordinary(o,e,true,u));
    u=good;u.ordinary_approved_use=false;assert(!lop_item_event_preserve_ordinary(o,e,true,u));
    uint64_t wrong_callers[] = {0,UINT64_C(0x101624204),UINT64_C(0x1016298d8),UINT64_C(0x10162a790)};
    for (size_t i=0;i<sizeof wrong_callers/sizeof wrong_callers[0];++i) {
        LOPItemEventContext wrong=e;wrong.caller=wrong_callers[i];
        assert(!lop_item_event_preserve_ordinary(o,wrong,true,good));
    }
    LOPItemEventContext wrong=e;wrong.origin_actor=&enemy;
    assert(!lop_item_event_preserve_ordinary(o,wrong,true,good));
    wrong=e;wrong.player=&other_player;assert(!lop_item_event_preserve_ordinary(o,wrong,true,good));
    wrong=e;wrong.system=&other_system;assert(!lop_item_event_preserve_ordinary(o,wrong,true,good));
    wrong=e;wrong.verified_same_event=false;assert(!lop_item_event_preserve_ordinary(o,wrong,true,good));
    LOPItemEventOwner no_fence=o;no_fence.current.current=NULL;
    assert(!lop_item_event_preserve_ordinary(no_fence,e,true,good));
    f.current_owner=2;assert(!lop_item_event_preserve_ordinary(o,e,true,good));reset(&f);
    f.current_epoch=13;assert(!lop_item_event_preserve_ordinary(o,e,true,good));reset(&f);
    f.current_lease=20;assert(!lop_item_event_preserve_ordinary(o,e,true,good));reset(&f);
    f.thread=false;assert(!lop_item_event_preserve_ordinary(o,e,true,good));reset(&f);
    f.alive=false;assert(!lop_item_event_preserve_ordinary(o,e,true,good));reset(&f);
    f.exact_objects=false;assert(!lop_item_event_preserve_ordinary(o,e,true,good));reset(&f);
    f.invalidate_on_call=2;assert(!lop_item_event_preserve_ordinary(o,e,true,good));assert(f.calls==2);
}

static void reward_tests(void) {
    FenceFixture f;reset(&f);
    LOPItemEventOwner o=owner(&f);
    LOPItemEventContext e=context(LOP_ITEM_EVENT_ENEMY_DROP,LOP_ENEMY_ERGO_DROP_RETURN,&enemy);
    assert(lop_item_event_ergo_award(o,e,true,2.5,11,NULL,0)==27); // native positive truncation
    for(int percent=100;percent<=1000;percent++) {
        float wire=(float)percent/100.f;
        assert(lop_item_event_ergo_award(o,e,true,wire,100,NULL,0)==percent);
    }
    assert(lop_item_event_ergo_award(o,e,false,2.5,11,NULL,0)==11);
    assert(lop_item_event_ergo_award(o,e,true,1,11,NULL,0)==11);
    assert(lop_item_event_ergo_award(o,e,true,0.5,11,NULL,0)==11);
    assert(lop_item_event_ergo_award(o,e,true,NAN,11,NULL,0)==11);
    assert(lop_item_event_ergo_award(o,e,true,INFINITY,11,NULL,0)==11);
    assert(lop_item_event_ergo_award(o,e,true,-2,11,NULL,0)==11);
    assert(lop_item_event_ergo_award(o,e,true,2,0,NULL,0)==0);
    assert(lop_item_event_ergo_award(o,e,true,2,-1,NULL,0)==-1);
    assert(lop_item_event_ergo_award(o,e,true,2,INT32_MAX,NULL,0)==INT32_MAX);
    assert(lop_item_event_ergo_award(o,e,true,2,500000000,NULL,0)==500000000); // no saturation/overflow
    assert(lop_item_event_ergo_award(o,e,true,2,499999999,NULL,0)==999999998);
    LOPItemEventContext wrong=e;wrong.origin_actor=&player;
    assert(lop_item_event_ergo_award(o,wrong,true,2,11,NULL,0)==11);
    wrong=e;wrong.origin_actor=NULL;assert(lop_item_event_ergo_award(o,wrong,true,2,11,NULL,0)==11);
    // Transfer, world reward, recovery, manual and shared effect callers remain original.
    uint64_t wrong_callers[]={0,UINT64_C(0x101625c18),UINT64_C(0x101716770),
        UINT64_C(0x10161ab10),UINT64_C(0x101527054),UINT64_C(0x10138b91c),LOP_ORDINARY_ERGO_BATCH_RETURN};
    for (size_t i=0;i<sizeof wrong_callers/sizeof wrong_callers[0];++i) {
        wrong=e;wrong.caller=wrong_callers[i];assert(lop_item_event_ergo_award(o,wrong,true,2,11,NULL,0)==11);
    }
    wrong=e;wrong.verified_same_event=false;assert(lop_item_event_ergo_award(o,wrong,true,2,11,NULL,0)==11);
    f.current_owner=2;assert(lop_item_event_ergo_award(o,e,true,2,11,NULL,0)==11);reset(&f);
    f.current_lease=20;assert(lop_item_event_ergo_award(o,e,true,2,11,NULL,0)==11);reset(&f);
    f.invalidate_on_call=2;assert(lop_item_event_ergo_award(o,e,true,2,11,NULL,0)==11);reset(&f);
    e=context(LOP_ITEM_EVENT_ORDINARY_ERGO_BATCH,LOP_ORDINARY_ERGO_BATCH_RETURN,&player);
    assert(sizeof lop_ordinary_ergo_items/sizeof lop_ordinary_ergo_items[0]==15);
    for (size_t i=0;i<15;++i) {
        const LOPOrdinaryErgoItem *row=&lop_ordinary_ergo_items[i];
        LOPOrdinaryErgoLine line=currency(row,&item,3,3);
        assert(lop_item_event_ergo_award(o,e,true,2,row->amount*3,&line,1)==row->amount*6);
        assert(line.observed_after_count==0); // pure policy does not replace or alter stock cost
    }
    LOPOrdinaryErgoLine lines[]={currency(&lop_ordinary_ergo_items[0],&item,4,2),
        currency(&lop_ordinary_ergo_items[1],&other_item,2,1)};
    int32_t total=lines[0].native_unit_award*2+lines[1].native_unit_award;
    assert(lop_item_event_ergo_award(o,e,true,2,total,lines,2)==total*2);
    assert(lop_item_event_ergo_award(o,e,true,2,total,NULL,0)==total);
    assert(lop_item_event_ergo_award(o,e,true,2,total-1,lines,2)==total-1);
    assert(lop_item_event_ergo_award(o,e,true,2,total+1,lines,2)==total+1);
    LOPOrdinaryErgoLine saved=lines[1];
    lines[1].code="CH01_Boss_Ergo";assert(lop_item_event_ergo_award(o,e,true,2,total,lines,2)==total);
    lines[1]=saved;lines[1].second_category=46;assert(lop_item_event_ergo_award(o,e,true,2,total,lines,2)==total);
    lines[1]=saved;lines[1].confirmed_native_cost=false;assert(lop_item_event_ergo_award(o,e,true,2,total,lines,2)==total);
    lines[1]=saved;lines[1].native_unit_award+=1;assert(lop_item_event_ergo_award(o,e,true,2,total,lines,2)==total);
    lines[1]=saved;lines[1].observed_after_count=2;assert(lop_item_event_ergo_award(o,e,true,2,total,lines,2)==total);
    lines[1]=saved;lines[1].requested_count=INT32_MAX;assert(lop_item_event_ergo_award(o,e,true,2,total,lines,2)==total);
    lines[1]=saved;lines[1].item=lines[0].item;assert(lop_item_event_ergo_award(o,e,true,2,total,lines,2)==total);
    lines[1]=saved;lines[1].prior_count=100;lines[1].observed_after_count=99;
    assert(lop_item_event_ergo_award(o,e,true,2,total,lines,2)==total);lines[1]=saved;
    assert(lop_item_event_ergo_award(o,e,true,2,total,lines,LOP_ITEM_ERGO_BATCH_MAX+1)==total);
    wrong=e;wrong.caller=UINT64_C(0x101625c18);assert(lop_item_event_ergo_award(o,wrong,true,2,total,lines,2)==total);
    wrong=e;wrong.kind=LOP_ITEM_EVENT_UNVERIFIED;assert(lop_item_event_ergo_award(o,wrong,true,2,total,lines,2)==total);
    wrong=e;wrong.origin_actor=&enemy;assert(lop_item_event_ergo_award(o,wrong,true,2,total,lines,2)==total);
    reset(&f);f.invalidate_on_call=2;assert(lop_item_event_ergo_award(o,e,true,2,total,lines,2)==total);
}

static void pulse_tests(void) {
    FenceFixture f;reset(&f);LOPItemEventOwner o=owner(&f);
    LOPItemEventContext e=context(LOP_ITEM_EVENT_PULSE_APPROVAL,LOP_ITEM_APPROVAL_RETURN,&player);
    const LOPPulseItemUse good={.code=LOP_PULSE_ITEM_CODE,.first_category=2,.second_category=3,
        .actual_item=&item,.admitted_item=&item,.current_inventory_pulse=&item,
        .held_charges=1,.native_max_charges=5,.requested_charges=1,
        .verified_pulse_class_and_constant=true,.exact_inventory_member=true,.ordinary_approved_use=true};
    assert(lop_item_event_preserve_pulse(o,e,true,good));
    assert(!lop_item_event_preserve_pulse(o,e,false,good));
    LOPPulseItemUse u=good;u.held_charges=7;u.native_max_charges=7;
    assert(lop_item_event_preserve_pulse(o,e,true,u)); // native dynamic current max is authoritative
    u=good;u.held_charges=0;assert(!lop_item_event_preserve_pulse(o,e,true,u)); // no refill
    u.held_charges=-1;assert(!lop_item_event_preserve_pulse(o,e,true,u));
    u=good;u.held_charges=6;assert(!lop_item_event_preserve_pulse(o,e,true,u));
    u=good;u.native_max_charges=0;assert(!lop_item_event_preserve_pulse(o,e,true,u));
    u=good;u.requested_charges=2;assert(!lop_item_event_preserve_pulse(o,e,true,u));
    u.requested_charges=0;assert(!lop_item_event_preserve_pulse(o,e,true,u));
    u=good;u.code="Consume_Buff_sharpness_recovery";assert(!lop_item_event_preserve_pulse(o,e,true,u));
    u.code="Grinder_Unit_01";assert(!lop_item_event_preserve_pulse(o,e,true,u));
    u.code="Monad_Unit_01";assert(!lop_item_event_preserve_pulse(o,e,true,u));
    u.code=NULL;assert(!lop_item_event_preserve_pulse(o,e,true,u));
    u=good;u.second_category=46;assert(!lop_item_event_preserve_pulse(o,e,true,u));
    u=good;u.current_inventory_pulse=&other_item;assert(!lop_item_event_preserve_pulse(o,e,true,u));
    u=good;u.admitted_item=&other_item;assert(!lop_item_event_preserve_pulse(o,e,true,u));
    u=good;u.verified_pulse_class_and_constant=false;assert(!lop_item_event_preserve_pulse(o,e,true,u));
    u=good;u.exact_inventory_member=false;assert(!lop_item_event_preserve_pulse(o,e,true,u));
    u=good;u.ordinary_approved_use=false;assert(!lop_item_event_preserve_pulse(o,e,true,u));
    LOPItemEventContext wrong=e;wrong.kind=LOP_ITEM_EVENT_ORDINARY_APPROVAL;
    assert(!lop_item_event_preserve_pulse(o,wrong,true,good));
    wrong=e;wrong.caller=UINT64_C(0x1016298d8);assert(!lop_item_event_preserve_pulse(o,wrong,true,good));
    wrong=e;wrong.caller=UINT64_C(0x101624204);assert(!lop_item_event_preserve_pulse(o,wrong,true,good));
    wrong=e;wrong.origin_actor=&enemy;assert(!lop_item_event_preserve_pulse(o,wrong,true,good));
    wrong=e;wrong.verified_same_event=false;assert(!lop_item_event_preserve_pulse(o,wrong,true,good));
    f.current_owner=2;assert(!lop_item_event_preserve_pulse(o,e,true,good));reset(&f);
    f.current_lease=20;assert(!lop_item_event_preserve_pulse(o,e,true,good));reset(&f);
    f.exact_objects=false;assert(!lop_item_event_preserve_pulse(o,e,true,good));reset(&f);
    f.invalidate_on_call=2;assert(!lop_item_event_preserve_pulse(o,e,true,good));
}

static int next_grade, different_next_grade;
static LOPBladeMaterialUse blade_material(int cap, int current) {
    const LOPBladeMaterialGrade *row=(cap==5?lop_blade_material_hero:lop_blade_material_normal)+current;
    return (LOPBladeMaterialUse){.actual_blade_or_weapon=&item,.admitted_blade_or_weapon=&item,
        .actual_next_grade=&next_grade,.admitted_next_grade=&next_grade,.current_grade=current,
        .next_grade=current+1,.stock_max_grade=cap,.requested_material=row->code,.native_next_material=row->code,
        .material_first_category=3,.material_second_category=8,.requested_count=row->count,
        .native_next_count=row->count,.owned_material_total=row->count,.native_next_ergo=row->ergo,
        .available_ergo=row->ergo,.exact_current_inventory_member=true,.verified_stock_blade_and_next_grade=true,
        .native_affordability_passed=true};
}
static void blade_tests(void) {
    FenceFixture f;reset(&f);LOPItemEventOwner o=owner(&f);
    LOPItemEventContext e=context(LOP_ITEM_EVENT_BLADE_MATERIAL,LOP_BLADE_MATERIAL_RETURN,&player);
    assert(sizeof lop_blade_material_normal/sizeof lop_blade_material_normal[0]==10);
    assert(sizeof lop_blade_material_hero/sizeof lop_blade_material_hero[0]==5);
    for (int cap=5;cap<=10;cap+=5) {
        for (int current=0;current<cap;++current) {
            LOPBladeMaterialUse u=blade_material(cap,current);
            assert(lop_item_event_preserve_blade_material(o,e,true,u));
            u.owned_material_total-=1;
            assert(!lop_item_event_preserve_blade_material(o,e,true,u)); // native material eligibility remains
            u=blade_material(cap,current);u.available_ergo-=1;
            assert(!lop_item_event_preserve_blade_material(o,e,true,u)); // Ergo eligibility and debit remain native
        }
    }
    const LOPBladeMaterialUse good=blade_material(10,9);
    assert(!lop_item_event_preserve_blade_material(o,e,false,good));
    assert(good.native_next_ergo==2100 && good.requested_count==1);
    LOPBladeMaterialUse u=good;u.actual_blade_or_weapon=&other_item;
    assert(!lop_item_event_preserve_blade_material(o,e,true,u));
    u=good;u.actual_next_grade=&different_next_grade;assert(!lop_item_event_preserve_blade_material(o,e,true,u));
    u=good;u.exact_current_inventory_member=false;assert(!lop_item_event_preserve_blade_material(o,e,true,u));
    u=good;u.verified_stock_blade_and_next_grade=false;assert(!lop_item_event_preserve_blade_material(o,e,true,u));
    u=good;u.native_affordability_passed=false;assert(!lop_item_event_preserve_blade_material(o,e,true,u));
    u=good;u.current_grade=10;u.next_grade=11;assert(!lop_item_event_preserve_blade_material(o,e,true,u));
    u=good;u.current_grade=-1;u.next_grade=0;assert(!lop_item_event_preserve_blade_material(o,e,true,u));
    u=good;u.stock_max_grade=5;assert(!lop_item_event_preserve_blade_material(o,e,true,u));
    u=good;u.next_grade=9;assert(!lop_item_event_preserve_blade_material(o,e,true,u));
    u=good;u.requested_material="Reinforce_Hero_G2";assert(!lop_item_event_preserve_blade_material(o,e,true,u));
    u=good;u.native_next_material="Reinforce_Blade_Common_G3";assert(!lop_item_event_preserve_blade_material(o,e,true,u));
    u=good;u.requested_count=2;u.native_next_count=2;u.owned_material_total=2;
    assert(!lop_item_event_preserve_blade_material(o,e,true,u));
    u=good;u.native_next_ergo=200;assert(!lop_item_event_preserve_blade_material(o,e,true,u));
    u=good;u.material_second_category=9;assert(!lop_item_event_preserve_blade_material(o,e,true,u));
    uint64_t wrong_callers[]={0,UINT64_C(0x101627e94),UINT64_C(0x101628bdc),UINT64_C(0x101628bec),
        UINT64_C(0x10162aea8),LOP_ITEM_APPROVAL_RETURN,LOP_ORDINARY_ERGO_BATCH_RETURN};
    for(size_t i=0;i<sizeof wrong_callers/sizeof wrong_callers[0];++i) {
        LOPItemEventContext wrong=e;wrong.caller=wrong_callers[i];
        assert(!lop_item_event_preserve_blade_material(o,wrong,true,good));
    }
    LOPItemEventContext wrong=e;wrong.kind=LOP_ITEM_EVENT_UNVERIFIED;
    assert(!lop_item_event_preserve_blade_material(o,wrong,true,good));
    wrong=e;wrong.verified_same_event=false;assert(!lop_item_event_preserve_blade_material(o,wrong,true,good));
    wrong=e;wrong.origin_actor=&enemy;assert(!lop_item_event_preserve_blade_material(o,wrong,true,good));
    f.current_epoch=13;assert(!lop_item_event_preserve_blade_material(o,e,true,good));reset(&f);
    f.current_lease=20;assert(!lop_item_event_preserve_blade_material(o,e,true,good));reset(&f);
    f.invalidate_on_call=2;assert(!lop_item_event_preserve_blade_material(o,e,true,good));
}

int main(void) {
    ordinary_tests(); reward_tests(); pulse_tests(); blade_tests();
    puts("lies_of_p_item_event_policy_ok");
    return 0;
}
