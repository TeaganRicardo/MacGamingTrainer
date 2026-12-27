#define MGT_LOP_SELECTED_ITEM_FIXTURE 1
#include <assert.h>
#include <stdio.h>
#include "../../native/LiesOfPSelectedItem.h"
static LOPSelectedSample live;
static bool active,change_after_claim,uncertain,claimed;
static unsigned queries,writes,claims;
static bool capture(LOPSelectedSample*out){++queries;if(!active)return false;*out=live;return true;}
static bool claim(void*ctx,uint64_t request,uint64_t token){(void)ctx;assert(request&&token==live.session);++claims;if(change_after_claim)++live.row;return claimed;}
static LOPSelectedResult write(const LOPSelectedSample*expected,int32_t qty,LOPSelectedSample*out){
    if(!active||!lop_selected_same(expected,&live))return LOP_SELECTED_STALE;
    ++writes;live.held=qty;if(uncertain)return LOP_SELECTED_UNKNOWN;*out=live;return LOP_SELECTED_LIVE_SAVE_PENDING;
}
static const LOPSelectedOps ops={capture,write};
static LOPSelectedCache cache;
static LOPSelectedSample out;
static uint64_t nonce=100;
static bool query(void){return lop_selected_query(&ops,&cache,++nonce);}
static LOPSelectedResult set(int32_t qty){return lop_selected_set(&ops,&cache,live.session,nonce,90,qty,true,claim,NULL,&out);}
static void defaults(void){
    live=(LOPSelectedSample){.epoch=1,.session=2,.world=3,.player=4,.save=5,.ui=6,.main=7,.window=8,
        .list=9,.group=10,.row=11,.instance=12,.system=13,.inventory=14,.item=15,.locker=16,.asset=17,
        .code=18,.rule=18,.held=3,.cap=30,.stored=20};
    active=true;claimed=true;change_after_claim=uncertain=false;
}
typedef struct Node {struct Node *parent;void *tree;bool visible,enabled;} Node;
static bool admissible(void*ctx,void*ptr,void*tree){
    (void)ctx;Node*n=ptr;return n->tree==tree&&n->visible&&n->enabled;
}
static void *parent(void*ctx,void*ptr){(void)ctx;return ((Node*)ptr)->parent;}
static void tree_cases(void){
    static const LOPSelectedTreeOps t={admissible,parent};int tree=0,other=0;
    Node root={NULL,&tree,true,true},upper={&root,&tree,true,true},group={&upper,&tree,true,true},
        lower={&group,&tree,true,true},list={&lower,&tree,true,true};
#define PATH() lop_selected_tree_path(&t,NULL,&list,&group,&root,&tree)
    assert(PATH());
    Node *nodes[]={&list,&lower,&group,&upper,&root};
    for(unsigned n=0;n<sizeof nodes/sizeof nodes[0];++n){
        nodes[n]->visible=false;assert(!PATH());nodes[n]->visible=true;
        nodes[n]->enabled=false;assert(!PATH());nodes[n]->enabled=true;
        nodes[n]->tree=&other;assert(!PATH());nodes[n]->tree=&tree;
    }
    // Hidden/disabled ancestors between group and current widget-tree root
    // are rejected, as is any retained list rooted elsewhere or cycle.
    lower.parent=&root;assert(!PATH());lower.parent=&group;
    upper.parent=NULL;assert(!PATH());upper.parent=&root;
    upper.parent=&group;assert(!PATH());upper.parent=&root;
    list.parent=&list;assert(!PATH());list.parent=&lower;
    Node alias={NULL,&tree,true,true};
    assert(!lop_selected_tree_path(&t,NULL,&list,&group,&alias,&tree));
    assert(PATH());
#undef PATH
}

typedef struct {
    void *ptr,*replacement;uint64_t identity;LOPSelectedSample sample;
    unsigned readiness,resolve_calls,sets,reads;
    bool invalidate_pre,release_on_set,reuse_on_set,replace_on_set,
         invalidate_post_ready,unknown_readback;
} Mutation;
static bool mutation_ready(void*ctx){
    Mutation*m=ctx;++m->readiness;
    if((m->readiness==1&&m->invalidate_pre)||(m->readiness==2&&m->invalidate_post_ready))m->ptr=NULL;
    return true;
}
static void *mutation_resolve(void*ctx,int32_t index,int32_t serial){
    Mutation*m=ctx;++m->resolve_calls;
    return index==(int32_t)(uint32_t)m->identity&&serial==(int32_t)(m->identity>>32)?m->ptr:NULL;
}
static void mutation_set(void*ctx,void*item,int32_t qty){
    Mutation*m=ctx;assert(item==m->ptr&&m->sets==0);++m->sets;m->sample.held=qty;
    if(m->release_on_set)m->ptr=NULL;
    if(m->reuse_on_set)m->identity+=UINT64_C(1)<<32; // address reused by a different serial
    if(m->replace_on_set)m->ptr=m->replacement;
}
static bool mutation_readback(void*ctx,void*item,LOPSelectedSample*out){
    Mutation*m=ctx;assert(item==m->ptr);++m->reads;*out=m->sample;return !m->unknown_readback;
}
static void mutation_cases(void){
    static const LOPSelectedMutationOps m={mutation_ready,mutation_resolve,mutation_set,mutation_readback};
    defaults();int object=0,replacement=0;
    live.item=(UINT64_C(92)<<32)|17;
    Mutation original={.ptr=&object,.replacement=&replacement,.identity=live.item,.sample=live},actual;
#define MUTATE() lop_selected_mutate(&m,&actual,&live,&object,9,&out)
    actual=original;assert(MUTATE()==LOP_SELECTED_LIVE_SAVE_PENDING&&actual.sets==1&&actual.reads==1&&out.held==9);
    actual=original;actual.invalidate_pre=true;assert(MUTATE()==LOP_SELECTED_STALE&&actual.sets==0&&actual.reads==0);
    actual=original;actual.identity+=UINT64_C(1)<<32;assert(MUTATE()==LOP_SELECTED_STALE&&actual.sets==0&&actual.reads==0);
    actual=original;actual.ptr=&replacement;assert(MUTATE()==LOP_SELECTED_STALE&&actual.sets==0&&actual.reads==0);
    actual=original;actual.release_on_set=true;assert(MUTATE()==LOP_SELECTED_UNKNOWN&&actual.sets==1&&actual.reads==0);
    actual=original;actual.reuse_on_set=true;assert(MUTATE()==LOP_SELECTED_UNKNOWN&&actual.sets==1&&actual.reads==0);
    actual=original;actual.replace_on_set=true;assert(MUTATE()==LOP_SELECTED_UNKNOWN&&actual.sets==1&&actual.reads==0);
    actual=original;actual.invalidate_post_ready=true;assert(MUTATE()==LOP_SELECTED_UNKNOWN&&actual.sets==1&&actual.reads==0);
    actual=original;actual.unknown_readback=true;assert(MUTATE()==LOP_SELECTED_UNKNOWN&&actual.sets==1&&actual.reads==1);
#undef MUTATE
}
int main(void){
    defaults();assert(query());assert(set(5)==LOP_SELECTED_LIVE_SAVE_PENDING&&writes==1&&claims==1&&out.held==5);
    assert(set(8)==LOP_SELECTED_STALE&&writes==1);
    assert(query());active=false;assert(set(8)==LOP_SELECTED_STALE&&writes==1);
    defaults();assert(query());++live.row;assert(set(8)==LOP_SELECTED_STALE&&writes==1);
    defaults();assert(query());++live.item;assert(set(8)==LOP_SELECTED_STALE&&writes==1);
    defaults();assert(query());++live.window;assert(set(8)==LOP_SELECTED_STALE&&writes==1);
    defaults();assert(query());++live.session;assert(set(8)==LOP_SELECTED_STALE&&writes==1);
    defaults();assert(query());++live.held;assert(set(8)==LOP_SELECTED_STALE&&writes==1);
    defaults();assert(query());++live.stored;assert(set(8)==LOP_SELECTED_STALE&&writes==1);
    defaults();assert(query());live.cap=3;assert(set(8)==LOP_SELECTED_STALE&&writes==1);
    defaults();live.cap=3;assert(query());assert(set(4)==LOP_SELECTED_REFUSED&&writes==1);
    defaults();assert(query());assert(set(3)==LOP_SELECTED_REFUSED&&writes==1);
    defaults();assert(query());claimed=false;assert(set(7)==LOP_SELECTED_ALREADY_CLAIMED&&writes==1);
    defaults();assert(query());change_after_claim=true;assert(set(7)==LOP_SELECTED_STALE&&writes==1);
    defaults();assert(query());uncertain=true;assert(set(7)==LOP_SELECTED_UNKNOWN&&writes==2&&live.held==7);
    assert(set(9)==LOP_SELECTED_STALE&&writes==2); // unknown never replays
    defaults();assert(query());active=false;assert(!query()&&!cache.nonce);
    defaults();live.rule=30;assert(!query()&&!cache.nonce);
    defaults();live.held=0;assert(!query());
    defaults();live.cap=31;assert(!query());
    assert(queries>20);tree_cases();mutation_cases();
    puts("lies_of_p_selected_ordinary_inventory_one_shot_ok");return 0;
}
