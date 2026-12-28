#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#define MGT_LOP_CRITICAL_FIXTURE 1
#include "../../native/LiesOfPCriticalHooks.h"

// Pure comparison policy and synthetic relocated-operand shape. No UE code,
// target process, or executable instruction is used here. The actual shared
// hit-owner admission and stale binding tests live in groggy_hooks.c.
static void field(uint8_t *bytes,size_t offset,uintptr_t value) {
    memcpy(bytes+offset,&value,sizeof value);
}
static void word(uint8_t *bytes,size_t offset,uint32_t value) {
    memcpy(bytes+offset,&value,sizeof value);
}
int main(void) {
    assert(lop_critical_rate()==-1);
    assert(!lop_critical_rate_set(-2)&&!lop_critical_rate_set(101)&&lop_critical_rate()==-1);
    assert(lop_critical_rate_set(0)&&lop_critical_rate()==0);
    assert(lop_critical_result(-1,0.5f,0)==0&&lop_critical_result(-1,0.5f,1)==1);
    assert(lop_critical_result(0,0,1)==0&&lop_critical_result(0,1,1)==0);
    assert(lop_critical_rate_set(100)&&lop_critical_rate()==100);
    assert(lop_critical_result(100,0,0)==1&&lop_critical_result(100,1,0)==1);
    assert(lop_critical_rate_set(37)&&lop_critical_rate()==37);
    assert(lop_critical_result(37,0.36f,0)==1&&lop_critical_result(37,0.37f,0)==1);
    assert(lop_critical_result(37,0.38f,1)==0);
    assert(lop_critical_result(37,NAN,1)==1&&lop_critical_result(37,INFINITY,0)==0);
    assert(lop_critical_result(37,-0.1f,1)==1&&lop_critical_result(37,1.1f,0)==0);
    assert(lop_critical_result(37,0.5f,2)==2);
    assert(lop_critical_rate_set(-1)&&lop_critical_rate()==-1);

    uint8_t shape[LOP_HIT_SHAPE_MAX]={0};
    shape[0]=0x14; field(shape,2,1); shape[10]=0x68; field(shape,11,2);
    field(shape,20,3); field(shape,29,4); shape[37]=0x16;
    shape[38]=7; word(shape,39,0x30bff); field(shape,44,1);
    assert(lop_critical_shape(shape));
    field(shape,29,3);assert(!lop_critical_shape(shape));field(shape,29,4);
    field(shape,44,5);assert(!lop_critical_shape(shape));field(shape,44,1);
    word(shape,39,0x30c00);assert(!lop_critical_shape(shape));word(shape,39,0x30bff);
    const size_t opcodes[]={0,1,10,19,28,37,38,43};
    for(unsigned i=0;i<sizeof opcodes/sizeof opcodes[0];i++) {
        size_t offset=opcodes[i];uint8_t old=shape[offset];shape[offset]^=0xff;
        assert(!lop_critical_shape(shape));shape[offset]=old;
    }
    assert(lop_critical_shape(shape));
    puts("lies_of_p_critical_comparison_and_shape_ok");
    return 0;
}
