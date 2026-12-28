#define MGT_LOP_DURABILITY_BP_FIXTURE 1
#include <assert.h>
#include <stdio.h>
#include "../../native/LiesOfPDurabilityHooks.h"
static void pointer(uint8_t *b,size_t at,uintptr_t p) {memcpy(b+at,&p,8);}
int main(void) {
    LOPDurabilityBPProperties props={101,102,103,104,105,106,107};
    uint8_t attacker[60]={0},victim[60]={0};
    attacker[0]=victim[0]=0x1c;pointer(attacker,1,props.function);pointer(victim,1,props.function);
    attacker[9]=victim[9]=0x00;pointer(attacker,10,props.attacker_cost);pointer(victim,10,props.victim_cost);
    attacker[18]=victim[18]=0x27;attacker[19]=victim[19]=0;pointer(attacker,20,props.attacker_out);pointer(victim,20,props.victim_out);
    attacker[28]=0x19;attacker[29]=0x01;pointer(attacker,30,props.cached_context);
    uint32_t skip=9;memcpy(attacker+38,&skip,4);pointer(attacker,42,props.attacker_weapon);
    attacker[50]=0x01;pointer(attacker,51,props.attacker_weapon);attacker[59]=0x16;
    victim[28]=0x2a;victim[29]=0x16;
    assert(lop_durability_bp_shape(attacker,60,props)==LOP_DURABILITY_MELEE_ATTACKER);
    assert(lop_durability_bp_shape(victim,30,props)==LOP_DURABILITY_MELEE_VICTIM);
    assert(lop_durability_bp_shape(attacker,59,props)==LOP_DURABILITY_UNVERIFIED);
    assert(lop_durability_bp_shape(victim,29,props)==LOP_DURABILITY_UNVERIFIED);
    for(unsigned i=0;i<60;++i) {
        attacker[i]^=0x80;
        assert(lop_durability_bp_shape(attacker,60,props)==LOP_DURABILITY_UNVERIFIED);
        attacker[i]^=0x80;
    }
    for(unsigned i=0;i<30;++i) {
        victim[i]^=0x80;
        assert(lop_durability_bp_shape(victim,30,props)==LOP_DURABILITY_UNVERIFIED);
        victim[i]^=0x80;
    }
    uint8_t native_bool[]={1,0,1,0xff};
    assert(lop_durability_bp_native_bool(native_bool));
    for(unsigned i=0;i<sizeof native_bool;++i) {
        native_bool[i]^=0x80;assert(!lop_durability_bp_native_bool(native_bool));native_bool[i]^=0x80;
    }
    int selected=0,foreign=0;bool out=false,other=false;
    assert(lop_durability_bp_arguments(LOP_DURABILITY_MELEE_ATTACKER,7,7,true,&out,&out,&selected,&selected));
    assert(lop_durability_bp_arguments(LOP_DURABILITY_MELEE_VICTIM,7,7,true,&out,&out,&selected,NULL));
    assert(!lop_durability_bp_arguments(LOP_DURABILITY_MELEE_VICTIM,7,7,true,&out,&out,&selected,&selected));
    assert(!lop_durability_bp_arguments(LOP_DURABILITY_MELEE_ATTACKER,7,7,true,&out,&out,&selected,&foreign));
    assert(!lop_durability_bp_arguments(LOP_DURABILITY_MELEE_ATTACKER,7,8,true,&out,&out,&selected,&selected));
    assert(!lop_durability_bp_arguments(LOP_DURABILITY_MELEE_ATTACKER,7,7,false,&out,&out,&selected,&selected));
    assert(!lop_durability_bp_arguments(LOP_DURABILITY_MELEE_ATTACKER,7,7,true,&out,&other,&selected,&selected));
    assert(!lop_durability_bp_arguments(LOP_DURABILITY_MELEE_ATTACKER,0,0,true,&out,&out,&selected,&selected));
    assert(lop_durability_bp_ordinary(LOP_DURABILITY_MELEE_ATTACKER,1,0));
    assert(!lop_durability_bp_ordinary(LOP_DURABILITY_MELEE_ATTACKER,4,0));
    for(unsigned flag=0x8;flag<=0x40;flag<<=1)
        assert(lop_durability_bp_ordinary(LOP_DURABILITY_MELEE_VICTIM,1,(uint16_t)flag));
    assert(!lop_durability_bp_ordinary(LOP_DURABILITY_MELEE_VICTIM,1,0));
    assert(!lop_durability_bp_ordinary(LOP_DURABILITY_MELEE_VICTIM,4,0x8));
    puts("Lies of P exact loaded attacker/victim BP durability call shape and role fixture passed");
}
