#include <assert.h>
#include <stdbool.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "../../native/SupportedLayout.h"

// No live game, save or native patch: exercise actual dispatch and
// full local owner/scope admission with owned in-memory objects.
#define MGT_LOP_PERCEPTION_FIXTURE 1
typedef struct {int32_t index,serial;} MGTUnrealWeakObject;
static unsigned char player[0x1100],npc[0x1500],controller[0xe00],info[0x300],foreign_perception[0x200],foreign_actor[0x1500];
static int world,alternate_world,component,list;
static bool thread_ok=true,live=true,kind_ok=true,hostile=true,npc_alive=true,other_world=false;
static bool has_target,has_warning,has_master,native_result=true;
static bool retire_on_original,replace_npc_on_original,disable_on_original,change_warning_mid;
static unsigned original_calls,target_checks,warning_checks,master_checks;
static uint32_t serial[]={4,8};
static void *objects[]={controller,npc};
static atomic_uint_fast64_t active_epoch=ATOMIC_VAR_INIT(1);
static atomic_uint_fast32_t lop_stat_effects=ATOMIC_VAR_INIT(1u<<17);
#define MGT_MAILBOX_ON_GAME_THREAD() (thread_ok)
typedef struct {uint64_t epoch,world,pawn,save,component,list,token;} LOPEventBinding;
static LOPEventBinding binding={1,2,3,4,5,6,7};
typedef struct {void *component,*list;} FixtureStats;
typedef struct {void *world,*player;FixtureStats stat_owner;} FixtureScope;
typedef struct {LOPEventBinding binding;FixtureScope scope;} LOPStatHookScope;
typedef struct {void *player;FixtureStats owner;} LOPEventOwner;
static void *weak_get(const MGTUnrealWeakObject *w){
    if(w->index<0||(size_t)w->index>=sizeof objects/sizeof objects[0]||serial[w->index]!=(uint32_t)w->serial)return NULL;
    return objects[w->index];
}
static void *player_class(void){return player;}
static bool dead(void *actor){return actor==npc?!npc_alive:false;}
static struct {struct {void *(*weak_get)(const MGTUnrealWeakObject *);} ue;
    struct {void *(*player_class)(void);bool(*is_dead)(void *);} stats;} api={{weak_get},{player_class,dead}};
static bool lop_event_binding_current(LOPEventBinding old){return live&&!memcmp(&old,&binding,sizeof old);}
static bool lop_stat_lease_current(uint64_t epoch){return thread_ok&&live&&epoch==binding.epoch;}
static bool lop_stat_hook_current(void *raw){
    LOPStatHookScope *s=raw;return lop_stat_lease_current(s->binding.epoch)&&lop_event_binding_current(s->binding)&&
       s->scope.world==&world&&s->scope.player==player&&s->scope.stat_owner.component==&component;
}
static bool lop_stat_hook_scope(LOPStatHookScope *scope,void *p,LOPEventOwner *owner){
    if(!lop_stat_lease_current(atomic_load(&active_epoch))||p!=&component)return false;
    *scope=(LOPStatHookScope){binding,{&world,player,{&component,&list}}};*owner=(LOPEventOwner){player,{&component,&list}};return true;
}
static bool lop_event_owner_valid(void *unused,LOPEventOwner owner,void *p){(void)unused;return live&&owner.player==player&&owner.owner.component==p&&p==&component;}
static bool lop_stat_effect_current(LOPEventBinding old,uint32_t bit){
    return lop_stat_lease_current(old.epoch)&&lop_event_binding_current(old)&&(atomic_load(&lop_stat_effects)&bit);
}
static void *mgt_unreal_world(const void *unused){(void)unused;return &world;}
static void *mgt_unreal_player(const void *unused,void *w,void *(*klass)(void)){(void)unused;return w==&world&&klass()==player?player:NULL;}
static bool readSelf(uintptr_t address,void *out,size_t size){
    const struct {void *p;size_t len;} slots[]={{player,sizeof player},{npc,sizeof npc},{controller,sizeof controller},
       {info,sizeof info},{foreign_perception,sizeof foreign_perception},{foreign_actor,sizeof foreign_actor}};
    for(size_t i=0;i<sizeof slots/sizeof slots[0];i++){
        uintptr_t start=(uintptr_t)slots[i].p;
        if(address>=start&&address-start<=slots[i].len&&size<=slots[i].len-(address-start)){
            memcpy(out,(const void*)address,size);return true;
        }
    }
    return false;
}
#include "../../native/LiesOfPPerceptionHooks.h"

static unsigned char *const perception=controller+0x6a0;
static void ptr(unsigned char *p,size_t off,void *value){memcpy(p+off,&value,sizeof value);}
static void weak(unsigned char *p,size_t off,int index,int identity){MGTUnrealWeakObject w={(int32_t)index,(int32_t)identity};memcpy(p+off,&w,sizeof w);}
static void u32(unsigned char *p,size_t off,uint32_t value){memcpy(p+off,&value,sizeof value);}
static void u64(unsigned char *p,size_t off,uint64_t value){memcpy(p+off,&value,sizeof value);}
static bool kind(void *p,LOPVisualKind k){
    return kind_ok&&((p==npc&&k==LOP_VISUAL_KIND_NPC)||(p==controller&&k==LOP_VISUAL_KIND_CONTROLLER));
}
static void *actor_world(void *p){assert(p==npc||p==controller);return other_world?&alternate_world:&world;}
static bool enemy(void *n,void *p){assert(n==npc&&p==player);return hostile;}
static bool target_exists(void *c){assert(c==controller);++target_checks;return has_target;}
static bool warning_exists(void *c){
    assert(c==controller);++warning_checks;
    if(change_warning_mid){++binding.token;return false;}
    return has_warning;
}
static bool master_exists(void *c){assert(c==controller);++master_checks;return has_master;}
static const LOPPerceptionBindings bind={kind,actor_world,enemy,target_exists,warning_exists,master_exists};
static bool original(void *self,void *target){
    (void)self;(void)target;++original_calls;
    if(retire_on_original)++binding.token;
    if(replace_npc_on_original)++serial[1];
    if(disable_on_original)atomic_store(&lop_stat_effects,0);
    return native_result;
}
static const uintptr_t image=UINT64_C(0x100000000);
static void check(void *self,void *target,uintptr_t lr,bool expected){
    unsigned before=original_calls;bool result=lop_visual_dispatch(original,&bind,image,image+lr,self,target);
    assert(original_calls==before+1&&result==expected);
}
#define SIGHT(want) check(perception,player,LOP_VISUAL_NEW_SIGHT_RETURN,want)
int main(void){
    ptr(player,LOP_PAWN_STAT_COMPONENT_OFFSET,&component);
    ptr(controller,0x220,npc);ptr(controller,0x3d0,npc);ptr(npc,0x218,controller);ptr(npc,0xf38,info);
    weak(perception,0x24,0,(int)serial[0]);weak(perception,0x2c,1,(int)serial[1]);
    weak(controller,0x628,0,(int)serial[0]);weak(controller,0x678,-1,0);
    perception[0x20]=8;info[0x128]=1;info[0x129]=6;info[0x12a]=1;info[0x20d]=1;
    // Only proven, positive new ordinary visual acquisition is suppressed.
    SIGHT(false);assert(target_checks==1&&warning_checks==1&&master_checks==1);
    info[0x129]=7;info[0x20d]=2;SIGHT(false);info[0x129]=6;info[0x20d]=1;
    check(perception,player,0x1561a50,true); // ProcessSenseEvent: no hearing, damage or warning suppression
    check(perception,player,LOP_VISUAL_NEW_SIGHT_RETURN+4,true);
    check(perception,foreign_actor,LOP_VISUAL_NEW_SIGHT_RETURN,true);
    memcpy(foreign_perception,perception,sizeof foreign_perception);
    check(foreign_perception,player,LOP_VISUAL_NEW_SIGHT_RETURN,true);
    native_result=false;SIGHT(false);native_result=true;
    perception[0x20]=0;SIGHT(true);perception[0x20]=8|32;SIGHT(true);perception[0x20]=8;
    has_target=true;SIGHT(true);has_target=false;
    u32(controller,0x670,1);SIGHT(true);u32(controller,0x670,0);
    has_warning=true;SIGHT(true);has_warning=false;
    has_master=true;SIGHT(true);has_master=false;
    weak(controller,0x678,1,(int)serial[1]);SIGHT(true);weak(controller,0x678,-1,0);
    controller[0x680]=1;SIGHT(true);controller[0x680]=0;
    hostile=false;SIGHT(true);hostile=true;
    other_world=true;SIGHT(true);other_world=false;
    npc_alive=false;SIGHT(true);npc_alive=true;
    // A native new sight event for a boss with nonrespawning / distinct
    // faction metadata and configured initial phase still uses the same
    // actual player ownership, hostile and target checks. No story mode
    // callback is required for BossRush/BossChallenge native sight.
    info[0x128]=5;info[0x129]=5;info[0x12a]=0;info[0x20d]=6;
    u64(info,0x12c,1);u64(npc,0x1334,1);SIGHT(false);
    hostile=false;SIGHT(true);hostile=true;
    has_target=true;SIGHT(true);has_target=false;
    ptr(npc,0xf38,NULL);SIGHT(false);ptr(npc,0xf38,info);
    info[0x128]=1;info[0x129]=6;info[0x12a]=1;info[0x20d]=1;
    u64(info,0x12c,0);u64(npc,0x1334,0);
    ptr(npc,0x218,foreign_actor);SIGHT(true);ptr(npc,0x218,controller);
    ptr(controller,0x220,foreign_actor);SIGHT(true);ptr(controller,0x220,npc);
    ptr(controller,0x3d0,foreign_actor);SIGHT(true);ptr(controller,0x3d0,npc);
    weak(controller,0x628,1,(int)serial[1]);SIGHT(true);weak(controller,0x628,0,(int)serial[0]);
    kind_ok=false;SIGHT(true);kind_ok=true;
    thread_ok=false;SIGHT(true);thread_ok=true;
    live=false;SIGHT(true);live=true;
    retire_on_original=true;SIGHT(true);retire_on_original=false;
    replace_npc_on_original=true;SIGHT(true);replace_npc_on_original=false;
    weak(perception,0x2c,1,(int)serial[1]);
    change_warning_mid=true;unsigned before=master_checks;SIGHT(true);assert(master_checks==before);change_warning_mid=false;
    disable_on_original=true;SIGHT(true);disable_on_original=false;
    atomic_store(&lop_stat_effects,LOP_VISUAL_PERCEPTION_EFFECT_BIT);SIGHT(false);
    atomic_store(&lop_stat_effects,0);SIGHT(true);
    puts("lies_of_p_new_ordinary_visual_detection_dispatch_ok");
    return 0;
}
