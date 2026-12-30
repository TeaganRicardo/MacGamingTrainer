#include <assert.h>
#include <stdbool.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "../../native/SupportedLayout.h"
#define MGT_LOP_GROGGY_FIXTURE 1
// Synthetic owned actors and exact reflected field shape; native gameplay
// is never launched. Test genuine positive Calc input, not a fake bool.
typedef struct{int32_t index,serial;} MGTUnrealWeakObject;
typedef struct{uint64_t epoch,world,pawn,save,component,list,token;} LOPEventBinding;
typedef struct{void *world,*player;} Scope;
typedef struct{uint64_t epoch;LOPEventBinding binding;Scope scope;} LOPStatHookScope;
typedef struct{void *player;} LOPEventOwner;
static unsigned char player[0x1100],npc[0x1500],component[0x400],context[0x900],npcrow[0x300],statsrow[0x200],skillrow[0x100],hitinfo[0x1c0],copy[0x1c0];
static void *objects[]={player,npc,component,context};static uint32_t serial[]={1,2,3,4};
static int world,hit,part;static float damage;
static bool on_thread=true,live=true,world_ok=true,hostile=true,alive=true,protected=false,groggy_ok=true,remaining_ok=true;
static int32_t remaining=100,maximum=120;
static atomic_uint_least32_t lop_stat_effects=ATOMIC_VAR_INIT(1u<<18);
#define MGT_MAILBOX_ON_GAME_THREAD() (on_thread)
static LOPEventBinding binding={1,2,3,4,5,6,7};
static void *weak_get(const MGTUnrealWeakObject *w){return w->index>=0&&w->index<4&&serial[w->index]==(uint32_t)w->serial?objects[w->index]:NULL;}
static struct {struct{void *(*weak_get)(const MGTUnrealWeakObject *);} ue;} api={{weak_get}};
static uint64_t mgt_unreal_identity(const void *ignored,void *obj){(void)ignored;for(unsigned i=0;i<4;i++)if(objects[i]==obj)return ((uint64_t)serial[i]<<32)|i;return 0;}
static bool lop_stat_hook_current(void *raw){LOPStatHookScope *s=raw;return on_thread&&live&&!memcmp(&s->binding,&binding,sizeof binding)&&s->scope.world==&world&&s->scope.player==player;}
static bool lop_item_base_scope(LOPStatHookScope *s,LOPEventOwner *owner){if(!on_thread||!live)return false;*s=(LOPStatHookScope){binding.epoch,binding,{&world,player}};*owner=(LOPEventOwner){player};return true;}
static bool lop_stat_effect_current(LOPEventBinding old,uint32_t bit){return on_thread&&live&&!memcmp(&old,&binding,sizeof old)&&(atomic_load(&lop_stat_effects)&bit);}
static bool lop_read_field(const void *obj,size_t off,void *out,size_t n){
    const struct {const void *p;size_t n;} slots[]={{player,sizeof player},{npc,sizeof npc},{component,sizeof component},
      {context,sizeof context},{npcrow,sizeof npcrow},{statsrow,sizeof statsrow},{skillrow,sizeof skillrow},
      {hitinfo,sizeof hitinfo},{copy,sizeof copy},{&damage,sizeof damage}};
    if(!obj||!out||off>UINTPTR_MAX-(uintptr_t)obj)return false;
    uintptr_t addr=(uintptr_t)obj+off;
    for(unsigned i=0;i<sizeof slots/sizeof slots[0];i++){uintptr_t lo=(uintptr_t)slots[i].p;
        if(addr>=lo&&addr-lo<=slots[i].n&&n<=slots[i].n-(addr-lo)){memcpy(out,(const void*)addr,n);return true;}}
    return false;
}
#include "../../native/LiesOfPGroggyHooks.h"
static bool kind(void *p,LOPGroggyKind k){return (p==npc&&k==LOP_GROGGY_NPC)||(p==component&&k==LOP_GROGGY_HIT_PROC)||(p==context&&k==LOP_GROGGY_CONTEXT);}
static bool in_world(void *p,void *w){assert(p==player||p==npc);return world_ok&&w==&world;}
static bool enemy(void *p,void *n){assert(p==player&&n==npc);return hostile;}
static bool living(void *p){assert(p==npc);return alive;}static bool prot(void *p){assert(p==player||p==npc);return protected;}
static bool not_groggy(void *p){assert(p==npc);return groggy_ok;}
static void *hp(void *p){assert(p==player);return component;}
static bool rem(void *p,int32_t *c,int32_t *m){assert(p==npc);*c=remaining;*m=maximum;return remaining_ok;}
static const LOPGroggyBindings b={kind,in_world,enemy,living,prot,not_groggy,hp,rem};
static void ptr(unsigned char *p,size_t off,void *v){memcpy(p+off,&v,sizeof v);}static void u32(unsigned char *p,size_t off,uint32_t v){memcpy(p+off,&v,4);}static void u64(unsigned char *p,size_t off,uint64_t v){memcpy(p+off,&v,8);}
static const uintptr_t image=UINT64_C(0x100000000);
static unsigned hit_calls,calc_calls,checks,settles;static float base=6.25f,out_value=3.5f,actual,duplicate;
static uintptr_t calc_lr=LOP_GROGGY_CALC_LR;static void *parts=NULL;static const void *calc_info=NULL;
static bool retire,replace_npc,replace_context,disable,change_guard,nested,twice,simulate_native=true,native_protection=false,native_reaction=true;
static float original_calc(void *a,void *v,const void *i,float *out,void *p){(void)a;(void)v;(void)i;(void)p;calc_calls++;
    if(out)*out=out_value;
    if(retire)binding.token++;
    if(replace_npc)serial[1]++;
    if(replace_context)serial[3]++;
    if(disable)atomic_store(&lop_stat_effects,0);
    if(change_guard)context[0x800]=8;
    return base;
}
static bool native_ready(int32_t points,bool check_only){ // stand-in for original eligibility and resistance math
    if(check_only)checks++;else settles++;
    if(native_protection||points<=0)return false;
    return points>=remaining;
}
static bool check_result,settlement_result,critical_scope_before,critical_scope_after;
static void original_hit(void *c,void *a,void *v,const void *h,const void *i){hit_calls++;
    if(nested){nested=false;lop_groggy_hit_dispatch(original_hit,&b,image,image+0x130b938,c,a,v,h,i);nested=true;}
    LOPGroggyScope *scope=lop_groggy_scope;
    critical_scope_before=scope&&(scope->requested&LOP_CRITICAL_EFFECT_BIT)&&lop_hit_current(scope);
    const void *processed=context+LOP_GROGGY_PROCESSED_OFFSET;
    actual=lop_groggy_calc_dispatch(original_calc,image,image+calc_lr,a,v,calc_info?calc_info:processed,&damage,parts);
    critical_scope_after=scope&&!scope->invalidated&&critical_scope_before&&lop_hit_current(scope)&&
        lop_stat_effect_current(scope->local.binding,LOP_CRITICAL_EFFECT_BIT);
    if(twice)duplicate=lop_groggy_calc_dispatch(original_calc,image,image+calc_lr,a,v,processed,&damage,parts);
    if(simulate_native&&isfinite(actual)&&actual>=0&&actual<=LOP_GROGGY_EXACT_FLOAT_INT){
        // The verified cooked graph FFloor passes actual calculation to
        // original true check; false settlement remains native, conditional.
        int32_t points=(int32_t)floorf(actual);check_result=native_ready(points,true);settlement_result=false;
        if(check_result&&native_reaction)settlement_result=native_ready(points,false);
    }
}
static void run(uintptr_t lr,void *a,void *v){unsigned h=hit_calls,k=calc_calls;
    lop_groggy_hit_dispatch(original_hit,&b,image,image+lr,component,a,v,&hit,hitinfo);
    assert(hit_calls==h+1+(nested?1u:0u));assert(calc_calls==k+(twice?2u:1u)*(nested?2u:1u));
    assert(!lop_groggy_scope&&damage==out_value);
}
#define HIT() run(LOP_GROGGY_OUTGOING_LR,player,npc)
#define NATIVE() do{HIT();assert(actual==base);}while(0)
int main(void){
    ptr(player,0x908,component);ptr(component,0x128,context);ptr(component,LOP_STAT_COMPONENT_OWNER_OFFSET,player);
    u32(component,LOP_STAT_COMPONENT_FLAGS_OFFSET,1u<<24);component[0x304]=1;
    ptr(npc,0xf38,npcrow);ptr(npc,0xf40,statsrow);u32(statsrow,0xc8,120);
    npcrow[0x128]=1;npcrow[0x129]=6;npcrow[0x12a]=1;npcrow[0x20d]=1;
    u64(hitinfo,0xb0,10);u64(hitinfo,0xb8,20);u64(hitinfo,0xc0,20);u64(hitinfo,0xd0,30);
    u32(hitinfo,0x74,7);u32(hitinfo,0xc8,3);u32(hitinfo,0xcc,1);u32(hitinfo,0x190,1);ptr(hitinfo,0xd8,player);
    ptr(context,0x28,player);ptr(context,0x30,npc);u64(context,0x2d8,20);ptr(context,0x2e0,skillrow);u64(skillrow,0x28,20);skillrow[0x30]=1;
    memcpy(context+LOP_GROGGY_PROCESSED_OFFSET,hitinfo,sizeof hitinfo);memcpy(copy,hitinfo,sizeof copy);
    HIT();assert(actual==100&&check_result&&settlement_result&&checks==1&&settles==1&&damage==3.5f);
    native_protection=true;HIT();assert(actual==100&&!check_result&&!settlement_result&&settles==1);native_protection=false;
    native_reaction=false;HIT();assert(actual==100&&check_result&&!settlement_result&&settles==1);native_reaction=true;
    twice=true;HIT();assert(actual==100&&duplicate==base);twice=false;
    nested=true;NATIVE();nested=false;
    run(0x130b938,player,npc);assert(actual==base);
    run(LOP_GROGGY_OUTGOING_LR,npc,player);assert(actual==base);
    calc_lr=LOP_GROGGY_CALC_LR+4;NATIVE();calc_lr=LOP_GROGGY_CALC_LR;
    parts=&part;NATIVE();parts=NULL;calc_info=copy;NATIVE();calc_info=NULL;
    context[0x800]=8;NATIVE();context[0x800]=0;
    context[LOP_GROGGY_PROCESSED_OFFSET+0x171]=1;HIT();assert(actual==100);
    context[LOP_GROGGY_PROCESSED_OFFSET+0x171]=2;NATIVE();context[LOP_GROGGY_PROCESSED_OFFSET+0x171]=0;
    u64(context,0x2d8,99);NATIVE();u64(context,0x2d8,20);
    skillrow[0x30]=13;HIT();assert(actual==100);
    skillrow[0x30]=0xff;NATIVE();skillrow[0x30]=1;
    component[0x305]=1;NATIVE();component[0x305]=0;
    // Phase metadata, grade, static faction and respawn metadata alone do not
    // decide current hostility or native protection.
    u64(npc,0x1334,1);npcrow[0x128]=2;npcrow[0x129]=5;npcrow[0x12a]=0;
    HIT();assert(actual==100&&check_result&&settlement_result);
    protected=true;NATIVE();protected=false;
    u64(npc,0x1334,0);npcrow[0x128]=1;npcrow[0x129]=6;npcrow[0x12a]=1;
    protected=true;NATIVE();protected=false;groggy_ok=false;NATIVE();groggy_ok=true;
    world_ok=false;NATIVE();world_ok=true;
    alive=false;NATIVE();alive=true;hostile=false;NATIVE();hostile=true;
    remaining_ok=false;NATIVE();remaining_ok=true;
    remaining=0;NATIVE();remaining=100;maximum=99;NATIVE();maximum=120;
    maximum=LOP_GROGGY_EXACT_FLOAT_INT+1;NATIVE();maximum=120;
    base=101.5f;NATIVE();base=0;NATIVE();base=0.5f;HIT();assert(actual==100);base=-1;NATIVE();base=6.25f;
    out_value=0;NATIVE();out_value=3.5f;
    on_thread=false;NATIVE();on_thread=true;live=false;NATIVE();live=true;
    retire=true;NATIVE();retire=false;replace_npc=true;NATIVE();replace_npc=false;
    replace_context=true;NATIVE();replace_context=false;change_guard=true;NATIVE();change_guard=false;context[0x800]=0;
    disable=true;NATIVE();disable=false;NATIVE();atomic_store(&lop_stat_effects,LOP_GROGGY_EFFECT_BIT);
    HIT();assert(actual==100&&check_result&&settlement_result);
    // The actual shared ProcessHit admission also serves Critical alone.
    // No critical comparison or target game code is executed in this fixture.
    atomic_store(&lop_stat_effects,LOP_CRITICAL_EFFECT_BIT);
    NATIVE();assert(critical_scope_before&&critical_scope_after);
    run(LOP_GROGGY_OUTGOING_LR,npc,player);assert(!critical_scope_before&&!critical_scope_after);
    hostile=false;NATIVE();assert(!critical_scope_before&&!critical_scope_after);hostile=true;
    protected=true;NATIVE();assert(!critical_scope_before&&!critical_scope_after);protected=false;
    retire=true;NATIVE();assert(critical_scope_before&&!critical_scope_after);retire=false;
    replace_context=true;NATIVE();assert(critical_scope_before&&!critical_scope_after);replace_context=false;
    disable=true;NATIVE();assert(critical_scope_before&&!critical_scope_after);disable=false;
    puts("lies_of_p_groggy_native_positive_ordinary_calculation_ok");return 0;
}
