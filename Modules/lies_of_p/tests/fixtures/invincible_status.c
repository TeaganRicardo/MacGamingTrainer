#define MGT_LOP_INVINCIBLE_STATUS_FIXTURE
#include "../../native/LiesOfPInvincibleStatus.h"
#include <assert.h>
#include <stdio.h>
#define IMG UINT64_C(0x100000000)
static int local,foreign;
static LOPAbnormalStock harm(const LOPAbnormalStockRule *r){
    return (LOPAbnormalStock){r->code,r->classification,r->activation,r->buff_debuff,
                             r->config_duration_ms,r->config_tick,r->default_buildup,true};
}
static LOPInvStatusTicket ticket(LOPInvStatusKind k,uintptr_t caller){
    return (LOPInvStatusTicket){.kind=k,.component=&local,.key=7,.caller=caller};
}
int main(void){
    LOPAbnormalStock h=harm(&lop_abnormal_harm_rules[0]),p=harm(&lop_abnormal_buff_rules[0]);
    assert(lop_abnormal_harm(h)&&!lop_abnormal_harm(p));
    assert(LOP_IVSTATUS_REFUSED_UID==-1);
    const uintptr_t args[]={0x81ec,0xeb8e,0x2777a,0x39be7};
    for(unsigned i=0;i<4;i++){
        const LOPInvStatusSite *site=lop_inv_status_site(args[i],false);
        assert(site&&site==lop_inv_status_site(args[i]+10,true));
        assert(!lop_inv_status_site(args[i]+1,false)&&!lop_inv_status_site(args[i],true));
    }
    LOPInvStatusCalc a={.key_lo=7,.amount=40,.factor=1.25f,.flags=0x100,.index=12,.serial=73},b=a;
    assert(lop_inv_status_calc_positive(a,h)&&!lop_inv_status_calc_positive(a,p));
    b.padding=0xffff;assert(lop_inv_status_calc_same(a,b)); // native padding not semantic.
    b.index++;assert(!lop_inv_status_calc_same(a,b));b=a;b.amount++;assert(!lop_inv_status_calc_same(a,b));
    b=a;b.factor=0;assert(!lop_inv_status_calc_positive(b,h));b.factor=NAN;assert(!lop_inv_status_calc_positive(b,h));
    b=a;b.serial=0;assert(!lop_inv_status_calc_positive(b,h));b=a;b.flags=2;assert(!lop_inv_status_calc_positive(b,h));
    b=a;b.amount=0;assert(!lop_inv_status_calc_positive(b,h));b.flags=1;assert(lop_inv_status_calc_positive(b,h));
    assert(!lop_inv_status_calc_positive(b,harm(&lop_abnormal_harm_rules[10]))); // no native default positive.
    // The native flag overrides the supplied amount, including positive or negative.
    b.amount=40;assert(!lop_inv_status_calc_positive(b,harm(&lop_abnormal_harm_rules[10])));
    b.amount=-40;assert(lop_inv_status_calc_positive(b,h));
    b.flags=0;assert(!lop_inv_status_calc_positive(b,h));
    b.amount=40;assert(lop_inv_status_calc_positive(b,harm(&lop_abnormal_harm_rules[10])));
    assert(lop_inv_status_prop_route(IMG,IMG+LOP_IVSTATUS_PROP_PUT_RETURN,true,true,h));
    assert(!lop_inv_status_prop_route(IMG,IMG+LOP_IVSTATUS_PROP_PUT_RETURN,false,true,h));
    assert(!lop_inv_status_prop_route(IMG,IMG+LOP_IVSTATUS_PROP_PUT_RETURN,true,false,h));
    assert(!lop_inv_status_prop_route(IMG,IMG+LOP_IVSTATUS_PROP_PUT_RETURN,true,true,p));
    assert(!lop_inv_status_prop_route(IMG,IMG+LOP_IVSTATUS_PROP_PUT_RETURN+4,true,true,h));
    LOPInvStatusGate g={1,NULL};
    LOPInvStatusTicket t=ticket(LOP_IVSTATUS_BP,LOP_IVSTATUS_BP_RETURN);
    LOPInvStatusGuard outer=lop_inv_status_gate_begin(&g,true);
    assert(lop_inv_status_gate_activate(&g,outer,&t));
    assert(!lop_inv_status_claim(&g,LOP_IVSTATUS_BP,&foreign,LOP_IVSTATUS_BP_RETURN,7,h,true));
    assert(!lop_inv_status_claim(&g,LOP_IVSTATUS_BP,&local,LOP_IVSTATUS_BP_RETURN+4,7,h,true));
    assert(!t.claimed);
    assert(lop_inv_status_claim(&g,LOP_IVSTATUS_BP,&local,LOP_IVSTATUS_BP_RETURN,7,h,true));
    assert(!lop_inv_status_claim(&g,LOP_IVSTATUS_BP,&local,LOP_IVSTATUS_BP_RETURN,7,h,true));
    lop_inv_status_gate_end(&g,outer);assert(!g.active);
    // Wrong/positive row consumes first exact original event instead of
    // lending its scope to a subsequent reentrant call with a harmful row.
    t=ticket(LOP_IVSTATUS_BP,LOP_IVSTATUS_BP_RETURN);outer=lop_inv_status_gate_begin(&g,true);
    assert(lop_inv_status_gate_activate(&g,outer,&t));
    assert(!lop_inv_status_claim(&g,LOP_IVSTATUS_BP,&local,LOP_IVSTATUS_BP_RETURN,7,p,true)&&t.claimed);
    assert(!lop_inv_status_claim(&g,LOP_IVSTATUS_BP,&local,LOP_IVSTATUS_BP_RETURN,7,h,true));
    lop_inv_status_gate_end(&g,outer);
    // Every nested original (unknown/disabled) masks parent before reading.
    t=ticket(LOP_IVSTATUS_CARCASS,LOP_IVSTATUS_CARCASS_PUT_RETURN);outer=lop_inv_status_gate_begin(&g,true);
    assert(lop_inv_status_gate_activate(&g,outer,&t));
    LOPInvStatusGuard nested=lop_inv_status_gate_begin(&g,true);
    assert(!g.active&&!lop_inv_status_claim(&g,LOP_IVSTATUS_CARCASS,&local,LOP_IVSTATUS_CARCASS_PUT_RETURN,7,h,true));
    lop_inv_status_gate_end(&g,nested);assert(g.active==&t);
    assert(lop_inv_status_claim(&g,LOP_IVSTATUS_CARCASS,&local,LOP_IVSTATUS_CARCASS_PUT_RETURN,7,h,true));
    lop_inv_status_gate_end(&g,outer);
    t=ticket(LOP_IVSTATUS_CARCASS,LOP_IVSTATUS_CARCASS_PUT_RETURN);outer=lop_inv_status_gate_begin(&g,true);
    assert(lop_inv_status_gate_activate(&g,outer,&t));nested=lop_inv_status_gate_begin(&g,true);
    lop_inv_status_gate_invalidate(&g);lop_inv_status_gate_end(&g,nested);
    assert(!g.active&&!lop_inv_status_claim(&g,LOP_IVSTATUS_CARCASS,&local,LOP_IVSTATUS_CARCASS_PUT_RETURN,7,h,true));
    lop_inv_status_gate_end(&g,outer);assert(!g.active&&g.generation==2);
    // Independent invulnerable environment scope. No bit15 dependency,
    // and each real native same-target qualifying buildup is independent.
    t=ticket(LOP_IVSTATUS_ENV,0x1441b18);t.key=0;outer=lop_inv_status_gate_begin(&g,true);
    assert(lop_inv_status_gate_activate(&g,outer,&t));
    assert(!lop_inv_status_claim(&g,LOP_IVSTATUS_ENV,&local,0x1441b18,7,h,false));
    assert(!lop_inv_status_claim(&g,LOP_IVSTATUS_ENV,&foreign,0x1441b18,7,h,true));
    assert(lop_inv_status_claim(&g,LOP_IVSTATUS_ENV,&local,0x1441b18,7,h,true));
    assert(lop_inv_status_claim(&g,LOP_IVSTATUS_ENV,&local,0x1441b18,8,h,true));
    lop_inv_status_gate_end(&g,outer);
    outer=lop_inv_status_gate_begin(&g,false);assert(!lop_inv_status_gate_activate(&g,outer,&t));
    lop_inv_status_gate_end(&g,outer);assert(!g.active);
    g.generation=UINT64_MAX;outer=lop_inv_status_gate_begin(&g,true);
    assert(!lop_inv_status_gate_activate(&g,outer,&t));lop_inv_status_gate_end(&g,outer);
    assert(!g.active);
    puts("lies_of_p_invincible_negative_status_scoped_ok");return 0;
}
