#include <assert.h>
#include <math.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "../../native/SupportedLayout.h"

#define MGT_LOP_ATTACK_SPEED_FIXTURE 1
static unsigned char player[0x1000],manager[0x1000],action[0xd0],weapon[0x500],foreign[0xd0];
static int world,component,list,item,constants,data,mesh,curve,montage;
static bool thread_ok=true,live=true,weapon_ok=true,kind_ok=true;
static uint32_t serial[]={1,1,1,1,1};
static void *objects[]={manager,action,weapon,&item,&constants};
static atomic_uint_fast64_t active_epoch=ATOMIC_VAR_INIT(1);
static atomic_uint_fast32_t lop_stat_effects=ATOMIC_VAR_INIT(1u<<13);
#define MGT_MAILBOX_ON_GAME_THREAD() (thread_ok)
typedef struct {int32_t index,serial;} MGTUnrealWeakObject;
typedef struct {uint64_t epoch,world,pawn,save,component,list,token;} LOPEventBinding;
static LOPEventBinding binding={1,2,3,4,5,6,7};
typedef struct {void *component,*list;} FixtureStats;
typedef struct {void *player;FixtureStats stat_owner;} FixtureScope;
typedef struct {LOPEventBinding binding;FixtureScope scope;} LOPStatHookScope;
typedef struct {void *player;FixtureStats owner;} LOPEventOwner;
static void *weak_get(const MGTUnrealWeakObject *weak){
    if(weak->index<0||(size_t)weak->index>=sizeof objects/sizeof objects[0]||
       serial[weak->index]!=(uint32_t)weak->serial)return NULL;
    return objects[weak->index];
}
static void *player_class(void){return player;}
static struct {struct {void *(*weak_get)(const MGTUnrealWeakObject *);} ue;struct {void *(*player_class)(void);} stats;} api={{weak_get},{player_class}};
static bool lop_event_binding_current(LOPEventBinding old){return live&&!memcmp(&old,&binding,sizeof old);}
static bool lop_stat_lease_current(uint64_t epoch){return thread_ok&&live&&epoch==binding.epoch;}
static bool lop_stat_hook_current(void *raw){LOPStatHookScope *s=raw;return lop_stat_lease_current(s->binding.epoch)&&lop_event_binding_current(s->binding)&&s->scope.player==player&&s->scope.stat_owner.component==&component;}
static bool lop_stat_hook_scope(LOPStatHookScope *scope,void *stat,LOPEventOwner *owner){
    if(!lop_stat_lease_current(atomic_load(&active_epoch))||stat!=&component)return false;
    *scope=(LOPStatHookScope){binding,{player,{&component,&list}}};*owner=(LOPEventOwner){player,{&component,&list}};return true;
}
static bool lop_event_owner_valid(void *unused,LOPEventOwner owner,void *stat){
    (void)unused;return live&&owner.player==player&&owner.owner.component==stat&&stat==&component;
}
static bool lop_stat_effect_current(LOPEventBinding old,uint32_t bit){return lop_stat_lease_current(old.epoch)&&lop_event_binding_current(old)&&(atomic_load(&lop_stat_effects)&bit);}
static void *mgt_unreal_world(const void *unused){(void)unused;return &world;}
static void *mgt_unreal_player(const void *unused,const void *w,void *(*klass)(void)){(void)unused;return w==&world&&klass()==player?player:NULL;}
static uint64_t mgt_unreal_identity(const void *unused,const void *object){
    (void)unused;
    for(size_t i=0;i<sizeof objects/sizeof objects[0];i++)if(object==objects[i])return ((uint64_t)serial[i]<<32)|i;
    return 0;
}
static bool readSelf(uintptr_t address,void *out,size_t size){
    const struct {const void *p;size_t bytes;} slots[]={{player,sizeof player},{manager,sizeof manager},
        {action,sizeof action},{weapon,sizeof weapon},{foreign,sizeof foreign}};
    for(size_t i=0;i<sizeof slots/sizeof slots[0];i++){uintptr_t start=(uintptr_t)slots[i].p;
        if(address>=start&&address-start<=slots[i].bytes&&size<=slots[i].bytes-(address-start)){memcpy(out,(const void*)address,size);return true;}
    }
    return false;
}
#include "../../native/LiesOfPAttackSpeedHooks.h"

static void ptr(unsigned char *p,size_t offset,void *v){memcpy(p+offset,&v,sizeof v);}
static void u32(unsigned char *p,size_t offset,uint32_t v){memcpy(p+offset,&v,sizeof v);}
static void u16(unsigned char *p,size_t offset,uint16_t v){memcpy(p+offset,&v,sizeof v);}
static bool fixture_kind(void *object,LOPAttackKind k){
    return kind_ok&&((object==manager&&k==LOP_ATTACK_KIND_MANAGER)||(object==action&&k==LOP_ATTACK_KIND_ACTION)||
        (object==weapon&&k==LOP_ATTACK_KIND_WEAPON)||(object==&item&&k==LOP_ATTACK_KIND_ITEM)||
        (object==&constants&&k==LOP_ATTACK_KIND_CONSTANTS));
}
static void *fixture_manager(void *p){assert(p==player);return manager;}
static void *fixture_weapon(void *p){assert(p==player);return weapon_ok?weapon:NULL;}
static void *fixture_item(void *p){assert(p==weapon);return &item;}
static void *fixture_owner(void *p){assert(p==weapon);return player;}
static void *fixture_constants(void){return &constants;}
static int32_t min=500,max=2500;
static bool retire_on_bound;
static unsigned min_calls,max_calls;
static int32_t fixture_min(void *p){assert(p==&constants);++min_calls;if(retire_on_bound)++binding.token;return min;}
static int32_t fixture_max(void *p){assert(p==&constants);++max_calls;return max;}
static const LOPAttackSpeedBindings fixture={fixture_kind,fixture_manager,fixture_weapon,fixture_item,fixture_owner,fixture_constants,fixture_min,fixture_max};

static const uintptr_t image=UINT64_C(0x100000000);
static uintptr_t add_return=LOP_ATTACK_ADD_RETURN;
static uint32_t add_operation=1;
static float add_rate=1,add_duration=0,add_end=1,seen_rate;
static void *add_source=player,*add_mesh,*add_montage,*add_curve;
static unsigned start_calls,add_calls;
static bool original_result=true,retire_before_add,replace_action_before_add,swap_mode_before_add,nested_foreign,disable_before_add;
static uint32_t original_add(void *m,uint32_t operation,float rate,float duration,void *source,void *msh,void *mont,void *crv,float end){
    assert(m==manager&&operation==add_operation&&duration==add_duration&&source==add_source&&msh==add_mesh&&mont==add_montage&&crv==add_curve&&end==add_end);
    ++add_calls;seen_rate=rate;return UINT32_C(0x81abcdef);
}
static uint32_t add(void){
    return lop_attack_add_dispatch(original_add,&fixture,image,image+add_return,manager,add_operation,add_rate,add_duration,
                                   add_source,add_mesh,add_montage,add_curve,add_end);
}
static bool nested(void *m,void *a){assert(m==manager&&a==foreign);assert(add()==UINT32_C(0x81abcdef)&&seen_rate==add_rate);return false;}
static bool original_start(void *m,void *a){
    assert(m==manager&&a);++start_calls;
    if(nested_foreign)assert(!lop_attack_start_dispatch(nested,&fixture,image,image+LOP_ATTACK_START_RETURN,manager,foreign));
    if(retire_before_add)++binding.token;
    if(replace_action_before_add)++serial[1];
    if(swap_mode_before_add)u16(weapon,0x398,2);
    if(disable_before_add)atomic_store(&lop_stat_effects,0);
    assert(add()==UINT32_C(0x81abcdef));return original_result;
}
static void start(void *a,uintptr_t lr,float want){
    unsigned start_before=start_calls,add_before=add_calls;
    assert(lop_attack_start_dispatch(original_start,&fixture,image,image+lr,manager,a)==original_result);
    assert(start_calls==start_before+1&&add_calls==add_before+1+(nested_foreign?1:0)&&
       fabsf(seen_rate-want)<1e-6f&&!lop_active_attack_speed.action);
}
int main(void){
    ptr(player,0x900,manager);ptr(player,LOP_PAWN_STAT_COMPONENT_OFFSET,&component);
    ptr(manager,LOP_STAT_COMPONENT_OWNER_OFFSET,player);u32(manager,LOP_STAT_COMPONENT_FLAGS_OFFSET,1u<<24);
    ptr(action,0x38,player);ptr(action,0x40,manager);u32(action,0x48,9);action[0xc0]=1;action[0x68]=2;
    ptr(weapon,0x3f8,&data);u16(weapon,0x398,0);
    assert(lop_attack_speed_factor_set(1.5f)&&!lop_attack_speed_factor_set(NAN));
    assert(lop_attack_speed_factor()==1.5f);
    start(action,LOP_ATTACK_START_RETURN,1.5f);
    add_rate=2;start(action,LOP_ATTACK_START_RETURN,2.5f);add_rate=1;
    add();assert(seen_rate==1);
    start(action,LOP_ATTACK_START_RETURN+4,1);
    start(foreign,LOP_ATTACK_START_RETURN,1);
    for(unsigned i=2;i<=5;i++){action[0x68]=(uint8_t)i;start(action,LOP_ATTACK_START_RETURN,1.5f);}
    action[0x68]=40;start(action,LOP_ATTACK_START_RETURN,1);
    action[0x68]=1;start(action,LOP_ATTACK_START_RETURN,1);action[0x68]=2;
    // Motion ratio99, developer NPC override, unknown animation sites.
    const uintptr_t unrelated[]={0x13cfebc,0x1275338,0x12b183c,LOP_ATTACK_ADD_RETURN+4};
    for(size_t i=0;i<sizeof unrelated/sizeof unrelated[0];i++){add_return=unrelated[i];start(action,LOP_ATTACK_START_RETURN,1);}
    add_return=LOP_ATTACK_ADD_RETURN;
    add_operation=2;start(action,LOP_ATTACK_START_RETURN,1);add_operation=1;
    add_duration=0.5f;start(action,LOP_ATTACK_START_RETURN,1);add_duration=0;
    add_end=2;start(action,LOP_ATTACK_START_RETURN,1);add_end=1;
    add_mesh=&mesh;start(action,LOP_ATTACK_START_RETURN,1);add_mesh=NULL;
    add_montage=&montage;start(action,LOP_ATTACK_START_RETURN,1);add_montage=NULL;
    add_curve=&curve;start(action,LOP_ATTACK_START_RETURN,1);add_curve=NULL;
    add_source=foreign;start(action,LOP_ATTACK_START_RETURN,1);add_source=player;
    min=1100;start(action,LOP_ATTACK_START_RETURN,1);min=500;
    max=400;start(action,LOP_ATTACK_START_RETURN,1);max=2500;
    retire_on_bound=true;unsigned before=max_calls;start(action,LOP_ATTACK_START_RETURN,1);assert(max_calls==before);retire_on_bound=false;
    assert(min_calls>0);
    thread_ok=false;start(action,LOP_ATTACK_START_RETURN,1);thread_ok=true;
    live=false;start(action,LOP_ATTACK_START_RETURN,1);live=true;
    kind_ok=false;start(action,LOP_ATTACK_START_RETURN,1);kind_ok=true;
    action[0xc0]=0;start(action,LOP_ATTACK_START_RETURN,1);action[0xc0]=1;
    ptr(action,0x38,foreign);start(action,LOP_ATTACK_START_RETURN,1);ptr(action,0x38,player);
    ptr(action,0x40,foreign);start(action,LOP_ATTACK_START_RETURN,1);ptr(action,0x40,manager);
    weapon_ok=false;start(action,LOP_ATTACK_START_RETURN,1);weapon_ok=true;
    ptr(weapon,0x3f8,NULL);start(action,LOP_ATTACK_START_RETURN,1);ptr(weapon,0x3f8,&data);
    u16(weapon,0x398,1);start(action,LOP_ATTACK_START_RETURN,1);u16(weapon,0x398,0);
    swap_mode_before_add=true;start(action,LOP_ATTACK_START_RETURN,1);swap_mode_before_add=false;
    start(action,LOP_ATTACK_START_RETURN,1.5f);u16(weapon,0x398,0);
    replace_action_before_add=true;start(action,LOP_ATTACK_START_RETURN,1);replace_action_before_add=false;
    retire_before_add=true;start(action,LOP_ATTACK_START_RETURN,1);retire_before_add=false;
    nested_foreign=true;start(action,LOP_ATTACK_START_RETURN,1.5f);nested_foreign=false;
    disable_before_add=true;start(action,LOP_ATTACK_START_RETURN,1);disable_before_add=false;
    atomic_store(&lop_stat_effects,LOP_ATTACK_SPEED_EFFECT_BIT);
    assert(lop_attack_speed_factor_set(1));start(action,LOP_ATTACK_START_RETURN,1);
    assert(lop_attack_speed_factor_set(0.25f));start(action,LOP_ATTACK_START_RETURN,0.5f);
    original_result=false;start(action,LOP_ATTACK_START_RETURN,0.5f);original_result=true;
    puts("lies_of_p_attack_speed_native_dispatch_ok");
    return 0;
}
