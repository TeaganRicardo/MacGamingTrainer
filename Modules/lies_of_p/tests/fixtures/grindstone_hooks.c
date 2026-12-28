#define MGT_LOP_GRINDSTONE_FIXTURE
#include "../../native/LiesOfPGrindstoneHooks.h"
#include <assert.h>
#include <stdio.h>
#define IMAGE UINT64_C(0x100000000)
#define DIRECT (IMAGE+LOP_GRINDSTONE_DIRECT_RETURN)
#define ANIM (IMAGE+LOP_GRINDSTONE_ANIM_RETURN)
#define HIGH (IMAGE+LOP_GRINDSTONE_HIGH_RETURN)
#define LOW (IMAGE+LOP_GRINDSTONE_LOW_RETURN)
static int main_item,unit_item,system,other;
static LOPGrindstoneGate gate;
typedef struct {
    LOPGrindstonePair pair;
    int32_t held,main_held;
    unsigned approvals,effects,high_calls,recharge_checks,low_calls,prepare_calls,fresh_calls,final_calls;
    bool effect,verified,live,ui,off_thread,nested_approval,nested_high,wrong_high,wrong_low,
         wrong_main,wrong_system,wrong_cost,duplicate,disable_before,stale,changed_pair,rearm_fresh,rearm_final;
    uintptr_t source;
} Fixture;
static Fixture f;
static bool fresh(void *p){
    assert(p==&f);++f.fresh_calls;
    if(f.rearm_fresh){lop_grindstone_gate_invalidate(&gate);return true;}
    return f.live&&!f.changed_pair&&f.held==f.pair.held;
}
static bool final(void *p){
    assert(p==&f);++f.final_calls;
    if(f.rearm_final){lop_grindstone_gate_invalidate(&gate);return true;}
    return f.live&&f.effect&&f.verified;
}
static bool prepare(void *p,LOPGrindstoneApproval *a){
    assert(p==&f);++f.prepare_calls;
    *a=(LOPGrindstoneApproval){.pair=f.pair,.fresh=fresh,.final=final,.context=p};
    return f.live;
}
static void native_low(void *item,int32_t cost){
    ++f.low_calls;
    // Native complex route debits one from unit independent of ordinary
    // positive cost, normal main sharpening stays entirely native.
    if(item==&main_item&&cost>0&&!f.pair.use_main&&f.held>0)--f.held;
}
static void high(void *sys,void *main,int32_t cost,uintptr_t caller,bool game,bool verified,bool nested){
    LOPGrindstoneDebit debit={0};
    LOPGrindstoneGuard guard=lop_grindstone_gate_begin_debit(&gate,game,verified&&f.effect,&debit,
       IMAGE,caller,sys,main,cost);
    ++f.high_calls; // native high-level ORIGINAL always runs.
    if(nested){
        // An unrelated high-level nested invocation may call the low-level
        // native function at the same virtual-call return; cannot inherit.
        high(sys,main,cost,HIGH+4,true,verified,false);
    }
    lop_grindstone_low_dispatch(&gate,game,f.effect&&verified,IMAGE,f.wrong_low?LOW+4:LOW,native_low,main,cost);
    if(f.duplicate&&!nested)
       lop_grindstone_low_dispatch(&gate,game,f.effect&&verified,IMAGE,LOW,native_low,main,cost);
    ++f.recharge_checks; // stock native high-level post-call recharge branch.
    lop_grindstone_gate_end(&gate,guard);
}
static void approval(bool nested){
    LOPGrindstoneApproval a={0};
    bool ordinary=lop_grindstone_ordinary_approval(IMAGE,nested?DIRECT+4:f.source,f.ui);
    LOPGrindstoneGuard g=lop_grindstone_gate_begin_approval(&gate,!f.off_thread,
        f.effect&&f.verified&&ordinary,&a,prepare,&f);
    ++f.approvals;
    if(f.held>0||f.pair.use_main){
        ++f.effects; // native effect is independent of charge preservation.
        if(!nested&&f.nested_approval)approval(true);
        if(f.disable_before)f.effect=false;
        if(f.stale){f.live=false;lop_grindstone_gate_invalidate(&gate);}
        high(f.wrong_system?&other:&system,f.wrong_main?&other:&main_item,f.wrong_cost?2:1,
            f.wrong_high?HIGH+4:HIGH,!f.off_thread,f.verified,f.nested_high&&!nested);
    }
    lop_grindstone_gate_end(&gate,g);
}
static void reset(void){
    f=(Fixture){.pair={.system=&system,.main=&main_item,.unit=&unit_item,.rule=&lop_grindstone_rules[0],
        .held=3,.cap=5,.reciprocal=true,.equipped=true,.owned=true,.stock=true,.ordinary=true},
        .held=3,.main_held=1,.effect=true,.verified=true,.live=true,.ui=true,.source=DIRECT};
    gate=(LOPGrindstoneGate){.generation=1};
}
static void run(void){
    approval(false);assert(!gate.approval&&!gate.debit&&f.main_held==1&&f.high_calls==f.recharge_checks);
}
static void original_charge(void){assert(f.held==2&&f.low_calls==1&&f.effects==1&&f.high_calls==1);}
int main(void){
    assert(lop_grindstone_ordinary_approval(IMAGE,DIRECT,true));
    assert(lop_grindstone_ordinary_approval(IMAGE,ANIM,false));
    assert(!lop_grindstone_ordinary_approval(IMAGE,DIRECT,false)&&!lop_grindstone_ordinary_approval(IMAGE,ANIM,true));
    assert(!lop_grindstone_ordinary_approval(IMAGE,DIRECT+4,true));
    for(size_t k=0;k<sizeof lop_grindstone_rules/sizeof *lop_grindstone_rules;++k){
        reset();f.pair.rule=&lop_grindstone_rules[k];run();
        assert(f.held==3&&!f.low_calls&&f.effects==1&&f.high_calls==1&&f.final_calls==1);
    }
    reset();f.source=ANIM;f.ui=false;run();assert(f.held==3&&!f.low_calls&&f.effects==1);
    reset();f.effect=false;run();original_charge();assert(!f.prepare_calls);
    reset();f.verified=false;run();original_charge();assert(!f.prepare_calls);
    reset();f.source=DIRECT+4;run();original_charge();assert(!f.prepare_calls);
    reset();f.ui=false;run();original_charge();assert(!f.prepare_calls);
    reset();f.pair.reciprocal=false;run();original_charge();
    reset();f.pair.equipped=false;run();original_charge();
    reset();f.pair.owned=false;run();original_charge();
    reset();f.pair.stock=false;run();original_charge();
    reset();f.pair.ordinary=false;run();original_charge();
    reset();f.pair.altered=true;run();original_charge();
    reset();f.pair.rule=NULL;run();original_charge();
    reset();f.pair.cap=6;run();original_charge();
    reset();f.pair.cap=2;run();original_charge();
    reset();f.pair.held=f.held=0;run();assert(!f.effects&&!f.low_calls&&!f.high_calls&&!f.held);
    reset();f.pair.use_main=true;run();assert(f.held==3&&f.low_calls==1&&!f.final_calls&&f.effects==1);
    reset();f.wrong_high=true;run();original_charge();assert(!f.fresh_calls);
    reset();f.wrong_low=true;run();original_charge();assert(!f.fresh_calls);
    reset();f.off_thread=true;run();original_charge();assert(!f.prepare_calls);
    reset();f.wrong_cost=true;run();original_charge();assert(!f.fresh_calls);
    reset();f.wrong_system=true;run();original_charge();assert(!f.fresh_calls);
    reset();f.wrong_main=true;run();assert(f.held==3&&f.low_calls==1&&!f.fresh_calls);
    reset();f.disable_before=true;run();original_charge();
    reset();f.stale=true;run();original_charge();
    reset();f.changed_pair=true;run();original_charge();assert(!f.final_calls);
    reset();f.rearm_fresh=true;run();original_charge();assert(!f.final_calls&&gate.generation==2);
    reset();f.rearm_final=true;run();original_charge();assert(f.final_calls==1&&gate.generation==2);
    reset();gate.generation=UINT64_MAX;run();original_charge();assert(!f.prepare_calls);
    reset();f.duplicate=true;run();assert(f.held==2&&f.low_calls==1&&f.fresh_calls==1&&f.effects==1);
    // Native nested unrelated cost may actually consume charge. The outer
    // fresh witness then fails, never overwrites/refills that changed count.
    reset();f.nested_approval=true;run();assert(f.held==1&&f.low_calls==2&&f.effects==2);
    reset();f.nested_high=true;run();assert(f.held==1&&f.low_calls==2&&f.high_calls==2);
    reset();lop_grindstone_low_dispatch(&gate,true,true,IMAGE,LOW,native_low,&main_item,1);
    assert(f.held==2&&f.low_calls==1&&!f.fresh_calls); // no prior approval, native.
    // Unrelated refill/normal inventory route isn't captured by either guard.
    reset();lop_grindstone_low_dispatch(&gate,true,true,IMAGE,LOW+8,native_low,&main_item,0);
    assert(f.held==3&&f.low_calls==1&&!f.fresh_calls);
    puts("lies_of_p_grindstone_scoped_unit_charge_ok");return 0;
}
