#define MGT_LOP_LIGHT_DASH_FIXTURE 1
#include <assert.h>
#include <stdio.h>
#include "../../native/LiesOfPLightDashHooks.h"
static bool current=true,valid_pair=true,retire_on_pair;
static unsigned calls,seen_p,seen_dir;
static bool seen_heavy;
static bool fence(void *ctx) {(void)ctx;return current;}
static bool pair(void *ctx,unsigned p,unsigned dir,bool heavy) {
    (void)ctx;++calls;seen_p=p;seen_dir=dir;seen_heavy=heavy;
    if(retire_on_pair)current=false;
    return valid_pair;
}
int main(void) {
    LOPLightDashRow stock[37],actual[37];
    for(unsigned i=0;i<37;++i)stock[i]=(LOPLightDashRow){100+i,200+i};
    for(unsigned i=0;i<37;++i)actual[i]=stock[36-i]; // exact set, native order unaffected
    LOPOwnerFence owner={fence,NULL};
    assert(lop_light_dash_choose(stock[0].action,true,actual,37,stock,0,owner,pair,NULL)==stock[1].action);
    assert(calls==1&&seen_p==0&&seen_dir==0&&!seen_heavy);
    assert(lop_light_dash_choose(stock[9].action,true,actual,37,stock,1,owner,pair,NULL)==stock[8].action);
    assert(calls==2&&seen_p==1&&seen_dir==1&&seen_heavy);
    assert(lop_light_dash_choose(stock[16].action,true,actual,37,stock,3,owner,pair,NULL)==stock[15].action);
    assert(calls==3&&seen_dir==2&&seen_heavy);
    assert(lop_light_dash_choose(stock[2].action,true,actual,37,stock,3,owner,pair,NULL)==stock[2].action); // Pole lock-on shared actual motion
    for(unsigned i=0;i<37;++i) {
        if(i==0||i==2||i==7||i==9||i==14||i==16)continue;
        assert(lop_light_dash_choose(stock[i].action,true,actual,37,stock,0,owner,pair,NULL)==stock[i].action);
    }
    assert(calls==3); // natural light, disabled, double, get-up unchanged
    assert(lop_light_dash_choose(stock[0].action,false,actual,37,stock,0,owner,pair,NULL)==stock[0].action);
    assert(lop_light_dash_choose(stock[0].action,true,actual,36,stock,0,owner,pair,NULL)==stock[0].action);
    actual[36]=actual[35];
    assert(lop_light_dash_choose(stock[0].action,true,actual,37,stock,0,owner,pair,NULL)==stock[0].action);
    actual[36]=stock[0];actual[36].filter=999;
    assert(lop_light_dash_choose(stock[0].action,true,actual,37,stock,0,owner,pair,NULL)==stock[0].action);
    actual[36]=stock[0];assert(calls==3);
    valid_pair=false;
    assert(lop_light_dash_choose(stock[0].action,true,actual,37,stock,0,owner,pair,NULL)==stock[0].action);
    valid_pair=true;retire_on_pair=true;
    assert(lop_light_dash_choose(stock[0].action,true,actual,37,stock,0,owner,pair,NULL)==stock[0].action);
    assert(!current&&calls==5);
    assert(!lop_light_dash_started(stock[1].action,stock[1].action,true,true,owner));
    current=true;
    assert(!lop_light_dash_started(stock[1].action,stock[0].action,true,true,owner));
    assert(!lop_light_dash_started(stock[1].action,stock[1].action,false,true,owner));
    assert(!lop_light_dash_started(stock[1].action,stock[1].action,true,false,owner));
    assert(lop_light_dash_started(stock[1].action,stock[1].action,true,true,owner));
    puts("Lies of P exact ordinary light dash selection + native started readback fixture passed");
}
