#include <assert.h>
#include <stdbool.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "../../native/SupportedLayout.h"

// Owned objects only. Exercise the actual adapter's event dispatch, weak
// identity, native caller/array shape and final lease guard, with original
// routines represented by narrowly typed in-memory stand-ins.
#define MGT_LOP_ENEMY_ANIM_FIXTURE 1
typedef struct {int32_t index,serial;} MGTUnrealWeakObject;
typedef struct {uint64_t epoch,world,pawn,save,component,list,token;} LOPEventBinding;
typedef struct {void *world,*player;} Scope;
typedef struct {uint64_t epoch;LOPEventBinding binding;Scope scope;} LOPStatHookScope;
typedef struct {void *player;} LOPEventOwner;
static unsigned char player[0x1100],npc[0x1500],manager[0xe00],mesh[0x900],weapon[0x400],info[0x300],foreign[0x1500];
static MGTUnrealWeakObject weapon_slots[2];
static void *objects[]={player,npc,manager,mesh,weapon,foreign};static uint32_t serial[]={1,2,3,4,5,6};
static int world,other_world;
static bool on_thread=true,live=true,same_world=true,hostile=true,alive=true;
static void *weapon_owner=npc,*current_manager=manager;
static LOPEventBinding binding={1,2,3,4,5,6,7};
static atomic_uint_fast32_t lop_stat_effects=ATOMIC_VAR_INIT(1u<<19);
#define MGT_MAILBOX_ON_GAME_THREAD() (on_thread)
static void *weak_get(const MGTUnrealWeakObject *w){
    if(w->index<0||w->index>=6||serial[w->index]!=(uint32_t)w->serial)return NULL;
    return objects[w->index];
}
static struct {struct {void *(*weak_get)(const MGTUnrealWeakObject *);} ue;} api={{weak_get}};
static uint64_t mgt_unreal_identity(const void *unused,void *obj){(void)unused;
    for(unsigned i=0;i<6;i++)if(objects[i]==obj)return ((uint64_t)serial[i]<<32)|i;
    return 0;
}
static bool lop_stat_hook_current(void *raw){LOPStatHookScope *s=raw;
    return on_thread&&live&&!memcmp(&s->binding,&binding,sizeof binding)&&s->scope.world==&world&&s->scope.player==player;
}
static bool lop_item_base_scope(LOPStatHookScope *s,LOPEventOwner *owner){
    if(!on_thread||!live)return false;
    *s=(LOPStatHookScope){binding.epoch,binding,{&world,player}};*owner=(LOPEventOwner){player};return true;
}
static bool lop_stat_effect_current(LOPEventBinding b,uint32_t bit){
    return on_thread&&live&&!memcmp(&b,&binding,sizeof b)&&(atomic_load(&lop_stat_effects)&bit);
}
static bool lop_item_field(const void *obj,size_t off,void *out,size_t len){
    const struct {const void *p;size_t n;} ranges[]={
        {player,sizeof player},{npc,sizeof npc},{manager,sizeof manager},{mesh,sizeof mesh},
        {weapon,sizeof weapon},{info,sizeof info},{foreign,sizeof foreign},{weapon_slots,sizeof weapon_slots}};
    if(!obj||!out||off>UINTPTR_MAX-(uintptr_t)obj)return false;
    uintptr_t addr=(uintptr_t)obj+off;
    for(unsigned i=0;i<sizeof ranges/sizeof ranges[0];i++){
        uintptr_t lo=(uintptr_t)ranges[i].p;
        if(addr>=lo&&addr-lo<=ranges[i].n&&len<=ranges[i].n-(addr-lo)){memcpy(out,(const void*)addr,len);return true;}
    }
    return false;
}
#include "../../native/LiesOfPEnemyAnimHooks.h"

static bool kind(void *p,LOPEnemyAnimKind k){
    return (k==LOP_ENEMY_ANIM_NPC&&p==npc)||(k==LOP_ENEMY_ANIM_ACT_MGR&&p==manager)||
        (k==LOP_ENEMY_ANIM_MESH&&p==mesh)||(k==LOP_ENEMY_ANIM_WEAPON&&p==weapon);
}
static bool actor_world(void *p,void *w){assert(p==npc||p==player||p==weapon);return same_world&&w==&world&&w!=&other_world;}
static bool enemy(void *n,void *p){assert(n==npc&&p==player);return hostile;}
static bool living(void *p){assert(p==npc);return alive;}
static void *mgr(void *p){assert(p==npc);return current_manager;}
static void *owner(void *p){assert(p==weapon);return weapon_owner;}
static const LOPEnemyAnimBindings b={kind,actor_world,enemy,living,mgr,owner};
static void ptr(unsigned char *p,size_t off,void *v){memcpy(p+off,&v,sizeof v);}
static void u32(unsigned char *p,size_t off,uint32_t v){memcpy(p+off,&v,sizeof v);}
static void u64(unsigned char *p,size_t off,uint64_t v){memcpy(p+off,&v,sizeof v);}
static const uintptr_t image=UINT64_C(0x100000000);
static unsigned outer_calls,compose_calls;
static float base=2,secondary,duplicate,nested;
typedef enum {STORY,BOSS_RUSH,BOSS_CHALLENGE} FixtureMode;
static FixtureMode mode; // fixture-native scene, intentionally not exposed as an adapter gate
static uintptr_t inner_lr=LOP_ENEMY_ANIM_GLOBAL_LR;
static void *inner_array=NULL;
static bool retire_during_original,replace_npc,replace_mesh,replace_weapon,change_factor,disable,wrong_delta,call_nested,do_duplicate;
static float compose_original(void *m,float d,void *a){(void)m;(void)d;(void)a;compose_calls++;
    if(retire_during_original)binding.token++;
    if(replace_npc)serial[1]++;
    if(replace_mesh)serial[3]++;
    if(replace_weapon)serial[4]++;
    if(change_factor)assert(lop_enemy_anim_factor_set(0.25f));
    if(disable)atomic_store(&lop_stat_effects,0);
    return base*(1+(float)mode);
}
static float outer_original(void *m,float d,void *a){(void)a;outer_calls++;
    if(call_nested){call_nested=false;nested=lop_enemy_anim_outer_dispatch(outer_original,&b,image,image+0x13e2720,m,d,player);call_nested=true;}
    float g=lop_enemy_anim_compose_dispatch(compose_original,image,image+inner_lr,m,wrong_delta?d+1:d,inner_array?inner_array:(void*)((uintptr_t)m+0x430));
    if(do_duplicate)duplicate=lop_enemy_anim_compose_dispatch(compose_original,image,image+LOP_ENEMY_ANIM_GLOBAL_LR,m,d,(void*)((uintptr_t)m+0x430));
    // Native per-montage composition must remain original even on a valid actor Tick.
    secondary=lop_enemy_anim_compose_dispatch(compose_original,image,image+0x126c010,m,d,(void*)((uintptr_t)m+0x450));return g;
}
static float run(void *m,void *p,uintptr_t lr,float delta){unsigned n=outer_calls,k=compose_calls;
    float got=lop_enemy_anim_outer_dispatch(outer_original,&b,image,image+lr,m,delta,p);
    assert(outer_calls==n+1+(call_nested?1u:0u));
    assert(compose_calls==k+(do_duplicate?3u:2u)*(call_nested?2u:1u));
    assert(!lop_enemy_anim_scope);return got;
}
#define TICK() run(manager,npc,LOP_ENEMY_ANIM_TICK_LR,0.016f)
#define NORMAL() assert(TICK()==base&&secondary==base)
int main(void){
    ptr(npc,0xf38,info);ptr(npc,0x240,mesh);ptr(npc,0x900,manager);
    ptr(manager,LOP_STAT_COMPONENT_OWNER_OFFSET,npc);ptr(mesh,LOP_STAT_COMPONENT_OWNER_OFFSET,npc);
    u32(manager,LOP_STAT_COMPONENT_FLAGS_OFFSET,1u<<24);u32(mesh,LOP_STAT_COMPONENT_FLAGS_OFFSET,1u<<24);
    info[0x128]=1;info[0x129]=6;info[0x12a]=1;info[0x20d]=1;
    ptr(manager,0x5d8,weapon_slots);u32(manager,0x5e0,1);u32(manager,0x5e4,2);weapon_slots[0]=(MGTUnrealWeakObject){4,(int32_t)serial[4]};
    assert(lop_enemy_anim_factor_set(0.5f));assert(TICK()==1&&secondary==2);
    base=4;assert(TICK()==2&&secondary==4);base=2;
    assert(!lop_enemy_anim_factor_set(0));assert(!lop_enemy_anim_factor_set(1.1f));assert(!lop_enemy_anim_factor_set(NAN));
    do_duplicate=true;assert(TICK()==1&&duplicate==base);do_duplicate=false;
    call_nested=true;assert(TICK()==1&&nested==base);call_nested=false;
    assert(run(manager,player,LOP_ENEMY_ANIM_TICK_LR,0.016f)==base);
    assert(run(manager,npc,0x13e2720,0.016f)==base);
    assert(run(manager,npc,LOP_ENEMY_ANIM_TICK_LR,0)==base);
    inner_lr=0x126c010;NORMAL();inner_lr=LOP_ENEMY_ANIM_GLOBAL_LR;
    inner_array=manager+0x450;NORMAL();inner_array=NULL;
    wrong_delta=true;NORMAL();wrong_delta=false;
    same_world=false;NORMAL();same_world=true;
    hostile=false;NORMAL();hostile=true;
    alive=false;NORMAL();alive=true;
    // Nonrespawning boss with phase and immunity metadata, but native
    // owned animation composition, still admits the same rate change.
    u64(npc,0x1334,5);u64(info,0x12c,5);
    info[0x128]=5;info[0x129]=11;info[0x20d]=3;info[0x12a]=0;
    assert(TICK()==1&&secondary==2);
    for(mode=BOSS_RUSH;mode<=BOSS_CHALLENGE;mode++) {
        assert(TICK()==1+(float)mode && secondary==2*(1+(float)mode));
    }
    mode=STORY;
    ptr(npc,0xf38,NULL);assert(TICK()==1);ptr(npc,0xf38,info);
    u64(npc,0x1334,0);u64(info,0x12c,0);
    info[0x128]=1;info[0x129]=6;info[0x20d]=1;info[0x12a]=1;
    current_manager=foreign;NORMAL();current_manager=manager;
    ptr(npc,0x240,foreign);NORMAL();ptr(npc,0x240,mesh);
    ptr(mesh,LOP_STAT_COMPONENT_OWNER_OFFSET,player);NORMAL();ptr(mesh,LOP_STAT_COMPONENT_OWNER_OFFSET,npc);
    u32(manager,LOP_STAT_COMPONENT_FLAGS_OFFSET,3u<<24);NORMAL();u32(manager,LOP_STAT_COMPONENT_FLAGS_OFFSET,1u<<24);
    weapon_owner=player;NORMAL();weapon_owner=npc;
    weapon_slots[0].serial++;NORMAL();weapon_slots[0].serial--;
    u32(manager,0x5e0,17);NORMAL();u32(manager,0x5e0,1);
    on_thread=false;NORMAL();on_thread=true;
    live=false;NORMAL();live=true;
    retire_during_original=true;NORMAL();retire_during_original=false;
    replace_npc=true;NORMAL();replace_npc=false;
    replace_mesh=true;NORMAL();replace_mesh=false;
    replace_weapon=true;NORMAL();replace_weapon=false;weapon_slots[0].serial=(int32_t)serial[4];
    change_factor=true;NORMAL();change_factor=false;assert(TICK()==0.5f);
    assert(lop_enemy_anim_factor_set(0.5f));
    disable=true;NORMAL();disable=false;NORMAL();
    atomic_store(&lop_stat_effects,LOP_ENEMY_ANIM_EFFECT_BIT);assert(TICK()==1);
    assert(lop_enemy_anim_factor_set(1));NORMAL();assert(lop_enemy_anim_factor_set(0.5f));
    base=-1;NORMAL();base=0;NORMAL();base=1e-6f;NORMAL();base=NAN;assert(isnan(TICK())&&isnan(secondary));
    base=2;assert(TICK()==1);
    puts("lies_of_p_enemy_animation_scoped_native_composition_ok");return 0;
}
