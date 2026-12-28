#define MGT_LOP_WEIGHT_ADAPTER_FIXTURE 1
#include <assert.h>
#include <stdio.h>
#include "../../native/LiesOfPWeightHooks.h"

static unsigned char rows[10][0x78],movement[0xc38];
static float arrays[4][4][4];
static LOPWeightNames names;
static uint64_t applied_names[4];
static bool current=true,retire_during_read,fail_recompute;
static unsigned reads,retire_read,recompute_calls;
static int applied_row,next_row;

static bool fence(void *ctx) {(void)ctx;return current;}
static bool bounded(uintptr_t from,size_t n,const void *base,size_t total) {
    return from>=(uintptr_t)base && n<=total && from-(uintptr_t)base<=total-n;
}
static int read_memory(uintptr_t from,void *out,size_t n) {
    ++reads;
    if(retire_during_read && reads==retire_read)current=false;
    if(!bounded(from,n,rows,sizeof rows) && !bounded(from,n,movement,sizeof movement) &&
       !bounded(from,n,arrays,sizeof arrays))return 0;
    memcpy(out,(const void *)from,n);return 1;
}
static bool is_applied(void *unused,const uint64_t *name) {
    (void)unused;
    for(unsigned i=0;i<4;++i)if(*name&&*name==applied_names[i])return true;
    return false;
}
static void populate(void) {
    names.group[0]=11;names.group[1]=12;
    for(unsigned i=0;i<10;++i){names.index[i]=100+i;names.penalty[i]=200+i;}
    for(unsigned i=0;i<5;++i)names.advantage[i]=300+i;
    names.amulet[0]=401;names.amulet[1]=402;names.warning[1]=501;names.warning[3]=503;
    names.warning[4]=504;names.warning[5]=505;names.extra_penalty=601;
    for(unsigned i=0;i<10;++i) {
        const LOPWeightStock *r=&lop_weight_stock[i];
        memcpy(rows[i]+0x28,&names.index[i],8);memcpy(rows[i]+0x30,&names.group[i/5],8);
        memcpy(rows[i]+0x38,&r->upper,4);memcpy(rows[i]+0x3c,&names.penalty[i],8);
        memcpy(rows[i]+0x44,&names.advantage[r->advantage],8);
        memcpy(rows[i]+0x4c,&names.amulet[r->amulet],8);
        memcpy(rows[i]+0x54,r->speed,sizeof r->speed);
        memcpy(rows[i]+0x70,&names.warning[r->warning],8);
    }
}
static void apply_row(int row) {
    static const size_t offsets[]={0xbf8,0xc08,0xc18,0xc28};
    static const unsigned dir[]={0,1,0,2};
    for(unsigned i=0;i<4;++i) {
        LOPWeightArray a={(uintptr_t)&arrays[i],4,4};memcpy(movement+offsets[i],&a,sizeof a);
        for(unsigned k=0;k<4;++k) {
            arrays[i][k][0]=(float)k;
            arrays[i][k][1]=k==0?0:k==1?lop_weight_stock[row].speed[dir[i]]:
                k==2?lop_weight_stock[row].speed[dir[i]+3]:lop_weight_stock[row].speed[6];
            arrays[i][k][2]=.2f;arrays[i][k][3]=.3f;
        }
    }
    applied_names[0]=names.penalty[row];applied_names[1]=applied_names[2]=applied_names[3]=0;
    applied_row=row;
}
static LOPOwnerFence owner={fence,NULL};
static bool confirm(void *unused,int row) {
    (void)unused;
    return lop_weight_applied_matches(read_memory,is_applied,&names,movement,&applied_row,row,true,owner);
}
static void recompute(void *unused) {
    (void)unused;++recompute_calls;
    if(!fail_recompute)apply_row(next_row);
}
static unsigned cleanup_reads;
static bool cleanup_confirm(void *unused,int row,bool ordinary) {
    (void)unused;++cleanup_reads;
    return lop_weight_applied_matches(read_memory,is_applied,&names,movement,&applied_row,row,ordinary,owner);
}
static void lifecycle_cleanup(void) {
    unsigned calls=recompute_calls;
    apply_row(1);next_row=3;
    // Missing/dead, partial replacement or unverified identity: defer
    // without native lookup/recompute; never equate null Get to serial death.
    assert(lop_weight_cleanup_once(false,false,3,true,owner,NULL,recompute,cleanup_confirm)==LOP_WEIGHT_CLEANUP_PENDING);
    assert(cleanup_reads==0 && recompute_calls==calls && applied_row==1);
    // Both exact old serials stale retires without touching replacement.
    assert(lop_weight_cleanup_once(true,false,3,true,owner,NULL,recompute,cleanup_confirm)==LOP_WEIGHT_CLEAN);
    assert(cleanup_reads==0 && recompute_calls==calls && applied_row==1);
    // Same retained living owner after a fresh native-ready event.
    assert(lop_weight_cleanup_once(false,true,3,true,owner,NULL,recompute,cleanup_confirm)==LOP_WEIGHT_CLEAN);
    assert(recompute_calls==calls+1 && applied_row==3);
    // Native already restored itself before ready: no redundant setter.
    assert(lop_weight_cleanup_once(false,true,3,true,owner,NULL,recompute,cleanup_confirm)==LOP_WEIGHT_CLEAN);
    assert(recompute_calls==calls+1);
    // Alternate/special row not already verified must not be overwritten.
    apply_row(1);next_row=8;
    assert(lop_weight_cleanup_once(false,true,8,false,owner,NULL,recompute,cleanup_confirm)==LOP_WEIGHT_CLEANUP_PENDING);
    assert(recompute_calls==calls+1 && applied_row==1);
    // Lost owner during read must not enter the write.
    current=true;reads=0;retire_during_read=true;retire_read=2;next_row=4;
    assert(lop_weight_cleanup_once(false,true,4,true,owner,NULL,recompute,cleanup_confirm)==LOP_WEIGHT_CLEANUP_PENDING);
    assert(recompute_calls==calls+1 && applied_row==1);
    retire_during_read=false;current=true;
    // An actual native call with failed readback is an unknown terminal
    // cleanup, not a successful retirement or an automatic retry.
    fail_recompute=true;next_row=4;
    assert(lop_weight_cleanup_once(false,true,4,true,owner,NULL,recompute,cleanup_confirm)==LOP_WEIGHT_UNKNOWN);
    assert(recompute_calls==calls+2 && applied_row==1);
    fail_recompute=false;
}

int main(void) {
    populate();
    assert(lop_weight_match_row(read_memory,&names,rows[0],.2f)==0);
    assert(lop_weight_match_row(read_memory,&names,rows[1],.45f)==1);
    assert(lop_weight_match_row(read_memory,&names,rows[2],.6f)==2);
    assert(lop_weight_match_row(read_memory,&names,rows[3],.8f)==3);
    assert(lop_weight_match_row(read_memory,&names,rows[4],1.f)==4);
    assert(lop_weight_match_row(read_memory,&names,rows[7],.6f)==7);
    assert(lop_weight_match_row(read_memory,&names,rows[4],INFINITY)==-1);
    assert(lop_weight_match_row(read_memory,&names,(void*)1,.7f)==-1);
    assert(lop_weight_scoped_selection(read_memory,&names,rows[3],.9f,rows[1],true,owner)==rows[1]);
    assert(lop_weight_scoped_selection(read_memory,&names,rows[3],.9f,rows[0],true,owner)==rows[3]); // no light/attack bonus
    assert(lop_weight_scoped_selection(read_memory,&names,rows[3],.9f,rows[1],false,owner)==rows[3]); // special condition
    assert(lop_weight_scoped_selection(read_memory,&names,rows[8],.9f,rows[1],true,owner)==rows[8]); // alternate family
    assert(lop_weight_scoped_selection(read_memory,&names,rows[0],.2f,rows[1],true,owner)==rows[0]); // natural light
    assert(lop_weight_scoped_selection(read_memory,&names,rows[1],.5f,rows[1],true,owner)==rows[1]); // natural normal
    // Modified runtime row signature cannot inherit authorization.
    rows[1][0x54]^=1;
    assert(lop_weight_scoped_selection(read_memory,&names,rows[3],.9f,rows[1],true,owner)==rows[3]);
    rows[1][0x54]^=1;
    apply_row(3);assert(confirm(NULL,3));assert(!confirm(NULL,1));
    next_row=1;assert(lop_weight_recompute_once(owner,NULL,recompute,confirm,1)&&recompute_calls==1&&applied_row==1);
    assert(confirm(NULL,1));applied_names[1]=names.amulet[1];assert(!confirm(NULL,1));
    applied_names[1]=names.penalty[3];assert(!confirm(NULL,1)); // cached selected row not enough
    applied_names[1]=0;arrays[2][2][1]=999;assert(!confirm(NULL,1));
    apply_row(1);assert(confirm(NULL,1));
    // Disable uses freshly selected actual row, not the pre-enable row.
    next_row=4;assert(lop_weight_recompute_once(owner,NULL,recompute,confirm,4)&&recompute_calls==2&&applied_row==4);
    // Native light preserves its own light values rather than trainer adding them.
    next_row=0;assert(lop_weight_recompute_once(owner,NULL,recompute,confirm,0)&&recompute_calls==3);
    assert(confirm(NULL,0));
    // An ambiguous map/event never gets retried by the transaction.
    next_row=1;fail_recompute=true;
    assert(!lop_weight_recompute_once(owner,NULL,recompute,confirm,1)&&recompute_calls==4&&applied_row==0);
    fail_recompute=false;current=false;
    assert(!lop_weight_recompute_once(owner,NULL,recompute,confirm,1)&&recompute_calls==4);
    current=true;apply_row(1);reads=0;retire_during_read=true;retire_read=2;
    assert(!confirm(NULL,1));current=true;retire_during_read=false;
    LOPWeightArray invalid={1,4,4};memcpy(movement+0xbf8,&invalid,sizeof invalid);
    assert(!confirm(NULL,1));
    current=true;apply_row(1);lifecycle_cleanup();
    puts("Lies of P normal-weight native row/actual movement/abnormal readback and single recompute fixture passed");
}
