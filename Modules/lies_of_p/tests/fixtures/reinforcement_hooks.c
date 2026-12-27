#define MGT_LOP_REINFORCEMENT_FIXTURE
#include "../../native/LiesOfPReinforcementHooks.h"
#include <assert.h>
#include <stdio.h>

#define IMAGE UINT64_C(0x100000000)
#define RETURN (IMAGE+LOP_REINFORCE_DEBIT_RETURN)
#define CODE UINT64_C(0x4321)
static int owner,system,foreign,weapon,grade_row;
typedef struct {
    int32_t grade,cap,stock,ergo;
    int wrappers,debits,upgrades,prepare_calls,fresh_calls,final_calls;
    bool effect,live,frame_valid,recipe_valid,inventory_valid,modified,missing_cache,foreign_cache,stale_cache;
    bool nested,wrong_first,off_thread,foreign_call,wrong_return,stale_before_debit,rearm_fresh,rearm_final;
} Case;
static Case c;
static LOPReinforceGate gate;
static bool current(void *p){assert(p==&c);return c.live;}
static bool fresh(void *p){
    assert(p==&c);++c.fresh_calls;
    if(c.rearm_fresh){lop_reinforce_gate_invalidate(&gate);return true;}
    return c.live&&!c.modified&&lop_reinforce_cached_system(c.stale_cache?NULL:&system,&system);
}
static bool final(void *p){
    assert(p==&c);++c.final_calls;
    if(c.rearm_final){lop_reinforce_gate_invalidate(&gate);return true;}
    return c.live&&c.effect;
}
static bool prepare(void *p,LOPReinforceAdmission *a){
    assert(p==&c);++c.prepare_calls;
    if(!lop_reinforce_cached_system(c.missing_cache?NULL:c.foreign_cache?&foreign:&system,&system)||
       !c.frame_valid||!c.live||c.grade<0||c.grade>=c.cap)return false;
    const LOPBladeMaterialGrade *r=(c.cap==5?lop_blade_material_hero:lop_blade_material_normal)+c.grade;
    *a=(LOPReinforceAdmission){.owner={&owner,&system,{current,p}},
         .use={.actual_blade_or_weapon=&weapon,.admitted_blade_or_weapon=&weapon,
             .actual_next_grade=&grade_row,.admitted_next_grade=&grade_row,
             .current_grade=c.grade,.next_grade=c.grade+1,.stock_max_grade=c.cap,
             .requested_material=r->code,.native_next_material=r->code,
             .material_first_category=3,.material_second_category=8,.requested_count=r->count,.native_next_count=r->count,
             .owned_material_total=c.stock,.native_next_ergo=r->ergo,.available_ergo=c.ergo,
             .exact_current_inventory_member=c.inventory_valid,.verified_stock_blade_and_next_grade=c.recipe_valid,
             .native_affordability_passed=c.stock>=r->count&&c.ergo>=r->ergo},
         .material=CODE,.fresh=fresh,.final=final,.context=p};
    return true;
}
static void debit(void *sys,uint64_t code,int32_t count){
    ++c.debits;
    if(sys==&system&&code==CODE&&count>0)c.stock-=count;
}
static void unrelated_exec(void *sys,void *frame,void *result){
    (void)frame;(void)result;++c.wrappers;
    // An invalid nested UI/native approval cannot borrow its parent's scope.
    lop_reinforce_debit_dispatch(&gate,true,c.effect,IMAGE,RETURN,debit,sys,CODE,1);
}
static void original(void *sys,void *frame,void *result){
    assert(frame==&c&&result==&grade_row);
    ++c.wrappers;
    if(c.grade<0||c.grade>=c.cap)return;
    const LOPBladeMaterialGrade *r=(c.cap==5?lop_blade_material_hero:lop_blade_material_normal)+c.grade;
    if(c.stock<r->count||c.ergo<r->ergo)return; // native affordability still required
    if(c.nested)lop_reinforce_exec_dispatch(&gate,true,false,unrelated_exec,prepare,&c,sys,frame,result);
    if(c.stale_before_debit){c.live=false;lop_reinforce_gate_invalidate(&gate);}
    if(c.wrong_first){
        lop_reinforce_debit_dispatch(&gate,true,c.effect,IMAGE,RETURN,debit,&foreign,CODE,r->count);
    }
    lop_reinforce_debit_dispatch(&gate,!c.off_thread,c.effect,IMAGE,c.wrong_return?RETURN+4:RETURN,debit,
        c.foreign_call?&foreign:sys,CODE,r->count);
    // This is simulated ORIGINAL grade and Ergo, not an adapter operation.
    // Retaining only material must not waive the original cost or outcome.
    c.ergo-=r->ergo;++c.grade;++c.upgrades;
}
static void reset(void){
    c=(Case){.cap=10,.stock=9,.ergo=4000,.effect=true,.live=true,.frame_valid=true,.recipe_valid=true,.inventory_valid=true};
    gate=(LOPReinforceGate){.generation=1};
}
static void run(void){
    lop_reinforce_exec_dispatch(&gate,true,c.effect,original,prepare,&c,&system,&c,&grade_row);
    assert(!gate.active); // never retained across native turns
}
int main(void){
    unsigned normal=0,hero=0;
    for(size_t i=0;i<sizeof lop_reinforce_rules/sizeof *lop_reinforce_rules;i++){
        const LOPReinforceRule *r=&lop_reinforce_rules[i];
        assert(r->category>=28&&r->category<=32);
        normal+=r->cap==10;hero+=r->cap==5;
        for(size_t j=0;j<i;j++)assert(strcmp(r->blade,lop_reinforce_rules[j].blade));
        if(!strcmp(r->blade,"WP_PC_BLD_Bayonet"))assert(r->cap==10&&r->category==30);
        if(!strcmp(r->blade,"WP_PC_BLD_DragonGlaive"))assert(r->cap==5&&r->category==30);
        if(!strcmp(r->blade,"WP_PC_BLD_Hwando"))assert(r->cap==5&&r->category==29);
    }
    assert(normal==35&&hero==16);

    reset();run();assert(c.stock==9&&c.ergo==3800&&c.grade==1&&c.wrappers==1&&c.upgrades==1&&!c.debits&&c.final_calls==1);
    reset();c.cap=5;c.grade=4;run();assert(c.stock==9&&c.ergo==3570&&c.grade==5&&!c.debits);
    reset();c.grade=2;run();assert(c.stock==9&&c.ergo==3740&&c.grade==3&&!c.debits);
    reset();c.effect=false;run();assert(c.stock==8&&c.ergo==3800&&c.grade==1&&c.prepare_calls==0&&c.debits==1);
    reset();c.frame_valid=false;run();assert(c.stock==8&&c.debits==1&&c.final_calls==0);
    reset();c.missing_cache=true;run();assert(c.stock==8&&c.debits==1&&c.fresh_calls==0);
    reset();c.foreign_cache=true;run();assert(c.stock==8&&c.debits==1&&c.fresh_calls==0);
    reset();c.stale_cache=true;run();assert(c.stock==8&&c.debits==1&&c.final_calls==0);
    reset();c.recipe_valid=false;run();assert(c.stock==8&&c.debits==1&&c.final_calls==0);
    reset();c.inventory_valid=false;run();assert(c.stock==8&&c.debits==1&&c.final_calls==0);
    reset();c.modified=true;run();assert(c.stock==8&&c.debits==1&&c.final_calls==0);
    reset();c.stock=0;run();assert(c.stock==0&&c.ergo==4000&&c.grade==0&&c.upgrades==0&&!c.debits);
    reset();c.ergo=199;run();assert(c.stock==9&&c.ergo==199&&c.grade==0&&!c.debits&&!c.upgrades);
    reset();c.grade=10;run();assert(c.grade==10&&c.ergo==4000&&!c.debits&&!c.upgrades);
    reset();c.wrong_return=true;run();assert(c.stock==8&&c.debits==1&&c.fresh_calls==0);
    reset();c.foreign_call=true;run();assert(c.debits==1&&c.fresh_calls==0);
    reset();c.off_thread=true;run();assert(c.stock==8&&c.debits==1&&c.fresh_calls==0);
    reset();c.wrong_first=true;run();assert(c.stock==8&&c.debits==2&&c.fresh_calls==0);
    reset();c.nested=true;run();assert(c.stock==8&&c.debits==1&&c.wrappers==2&&c.upgrades==1);
    reset();c.stale_before_debit=true;run();assert(c.stock==8&&c.debits==1&&c.fresh_calls==0);
    reset();c.rearm_fresh=true;run();assert(c.stock==8&&c.debits==1&&c.final_calls==0&&gate.generation==2);
    reset();c.rearm_final=true;run();assert(c.stock==8&&c.debits==1&&c.final_calls==1&&gate.generation==2);
    reset();gate.generation=UINT64_MAX;run();assert(c.stock==8&&c.debits==1&&c.prepare_calls==0);
    puts("lies_of_p_reinforcement_scoped_material_ok");return 0;
}
