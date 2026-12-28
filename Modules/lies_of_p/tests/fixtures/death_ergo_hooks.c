#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdatomic.h>
#include <string.h>
#include "../../native/SupportedLayout.h"

// Execute the actual scoped dispatch/admission source against controlled
// objects and callbacks, never a commercial game, save or patch installer.
#define MGT_LOP_DEATH_ERGO_FIXTURE 1
static unsigned char pawn[0x1100],data[0x200],save[0x400],mgr[0x200],component[0x200],list[0x80];
static int world,other;
static uint64_t world_id=1,pawn_id=2,save_id=3,component_id=4,list_id=5,data_id=6,manager_id=7;
static bool game_thread=true,lease=true,desired=true,story=true,classes=true;
static bool change_save_during_wallet=false,retire_during_query=false,disable_during_query=false;
static bool native_protection=false,recursive_query=false,repeated_query=false,second_result=false;
static bool nested_unrelated_death=false,change_owner_in_original=false,skip_native_dead=false;
static int32_t wallet=500,old_marker=80,pending=25,new_drop,marker;
static unsigned death_calls,make_calls,query_calls,tail_calls;
static bool protection;
static uint64_t epoch=1;
typedef struct {uint64_t epoch,world,pawn,save,component,list,token;} LOPEventBinding;
static LOPEventBinding lop_event_binding={1,1,2,3,4,5,17};
static struct {uint64_t token;} session={17};
static atomic_uint_fast32_t lop_stat_effects=ATOMIC_VAR_INIT(1u<<12);
#define MGT_MAILBOX_ON_GAME_THREAD() (game_thread)
static void *player_class(void){return pawn;}
static bool is_dead(void *p){return p==pawn && (pawn[0x490]&3)!=0;}
static struct {int ue;struct {void *(*player_class)(void);bool (*is_dead)(void *);} stats;} api={0,{player_class,is_dead}};
static bool lop_stat_lease_flags_current(uint64_t e){return game_thread&&lease&&e==epoch;}
static bool lop_stat_lease_current(uint64_t e){return lop_stat_lease_flags_current(e);}
static bool lop_event_binding_current(LOPEventBinding b){
    return session.token && session.token==b.token && !memcmp(&b,&lop_event_binding,sizeof b);
}
static bool lop_stat_effect_current(LOPEventBinding b,uint32_t bit){
    return lop_stat_lease_current(b.epoch)&&lop_event_binding_current(b)&&(atomic_load(&lop_stat_effects)&bit);
}
static void *mgt_unreal_world(const void *ue){(void)ue;return &world;}
static void *mgt_unreal_player(const void *ue,void *w,void *(*klass)(void)){
    (void)ue;return w==&world&&klass()==pawn?pawn:NULL;
}
static uint64_t mgt_unreal_identity(const void *ue,void *p){
    (void)ue;
    if(p==&world)return world_id;
    if(p==pawn)return pawn_id;
    if(p==save)return save_id;
    if(p==component)return component_id;
    if(p==list)return list_id;
    if(p==data)return data_id;
    if(p==mgr)return manager_id;
    return 0;
}

#include "../../native/LiesOfPDeathErgoHooks.h"

static bool read_field(const void *p,size_t off,void *out,size_t n){
    const size_t size=p==pawn?sizeof pawn:p==data?sizeof data:p==save?sizeof save:
        p==mgr?sizeof mgr:p==component?sizeof component:p==list?sizeof list:0;
    if(!p||!out||off>size||n>size-off)return false;
    memcpy(out,(const unsigned char*)p+off,n);return true;
}
static bool kind(void *p,uintptr_t rva) {
    return classes && ((p==data&&rva==LOP_DEATH_DATA_RVA)||(p==save&&rva==LOP_DEATH_SAVE_RVA)||
        (p==mgr&&rva==LOP_DEATH_MANAGER_RVA)||(p==component&&rva==LOP_DEATH_STAT_RVA)||(p==list&&rva==LOP_DEATH_LIST_RVA));
}
static bool story_now(void){return story;}
static void *get_data(void){return data;}
static void *get_mgr(void *p){return p==pawn?mgr:NULL;}
static int32_t get_wallet(void *d){
    if(d!=data)return -1;
    if(change_save_during_wallet){++save_id;change_save_during_wallet=false;}
    return wallet;
}
static const uint64_t canonical=UINT64_C(0x100000044);
static uint64_t state_key(void){return canonical;}
static bool choice(void){return desired;}
static const LOPDeathErgoBindings hooks={read_field,kind,story_now,get_data,get_mgr,get_wallet,state_key,choice};
static const uintptr_t image=UINT64_C(0x100000000);
static uintptr_t make_lr,query_lr;
static uint64_t query_key;
static void *query_manager;

static bool original_query(void *p,uint64_t key) {
    (void)p;(void)key;++query_calls;
    if(retire_during_query){lop_death_ergo_invalidate();retire_during_query=false;}
    if(disable_during_query){desired=false;disable_during_query=false;}
    if(recursive_query){
        recursive_query=false;
        bool nested=lop_death_ergo_query_dispatch(original_query,&hooks,image,image+LOP_DEATH_QUERY_RETURN_RVA,mgr,canonical);
        assert(nested==native_protection);
    }
    return native_protection;
}
static void original_make(void *p) {
    assert(p==pawn);++make_calls;
    protection=lop_death_ergo_query_dispatch(original_query,&hooks,image,query_lr,query_manager,query_key);
    if(repeated_query)second_result=lop_death_ergo_query_dispatch(original_query,&hooks,image,query_lr,query_manager,query_key);
    // Synthetic model of the original path; never used to infer native
    // marker decay. The adapter does not write anything in this model.
    new_drop=pending+(protection?0:wallet);
    marker=old_marker/2+new_drop;
    if(!protection)wallet=0;
    ++tail_calls;
}
static void foreign_original(void *p){assert(p==&other);++tail_calls;}
static void original_death(void *p) {
    assert(p==pawn);++death_calls;
    if(!skip_native_dead)pawn[0x490]|=1;
    if(change_owner_in_original)++pawn_id;
    if(nested_unrelated_death)lop_death_ergo_run_original(&hooks,(LOPDeathErgoTicket){0},&other,foreign_original);
    lop_death_ergo_make_dispatch(original_make,&hooks,image,make_lr,p);
    ++tail_calls;
}
static void ptr(unsigned char *p,size_t off,void *value){memcpy(p+off,&value,sizeof value);}
static void setup(void) {
    memset(pawn,0,sizeof pawn);memset(data,0,sizeof data);memset(mgr,0,sizeof mgr);memset(component,0,sizeof component);
    world_id=1;pawn_id=2;save_id=3;component_id=4;list_id=5;data_id=6;manager_id=7;
    epoch=1;game_thread=lease=desired=story=classes=true;
    change_save_during_wallet=retire_during_query=disable_during_query=native_protection=false;
    recursive_query=repeated_query=second_result=nested_unrelated_death=change_owner_in_original=skip_native_dead=false;
    wallet=500;old_marker=80;pending=25;new_drop=marker=-1;
    death_calls=make_calls=query_calls=tail_calls=0;protection=false;
    make_lr=image+LOP_DEATH_MAKE_RETURN_RVA;query_lr=image+LOP_DEATH_QUERY_RETURN_RVA;
    query_key=canonical;query_manager=mgr;
    lop_event_binding=(LOPEventBinding){1,1,2,3,4,5,17};session.token=17;
    atomic_store(&lop_stat_effects,LOP_DEATH_ERGO_EFFECT_BIT);
    lop_death_ergo_serial=lop_death_ergo_consumed_serial=0;lop_death_ergo_active=(LOPDeathErgoActive){0};
    ptr(pawn,LOP_PAWN_SAVE_OFFSET,save);ptr(data,LOP_GAME_DATA_SAVE_OFFSET,save);
    ptr(pawn,LOP_PAWN_STAT_COMPONENT_OFFSET,component);ptr(component,LOP_STAT_COMPONENT_LIST_OFFSET,list);
    ptr(pawn,0x900,mgr);ptr(component,LOP_STAT_COMPONENT_OWNER_OFFSET,pawn);ptr(mgr,LOP_STAT_COMPONENT_OWNER_OFFSET,pawn);
    uint32_t flags=1u<<24;
    memcpy(component+LOP_STAT_COMPONENT_FLAGS_OFFSET,&flags,sizeof flags);
    memcpy(mgr+LOP_STAT_COMPONENT_FLAGS_OFFSET,&flags,sizeof flags);
}
static LOPDeathErgoTicket capture(bool verified){
    return lop_death_ergo_capture_for(&hooks,pawn,verified);
}
static void normal_reset(void){
    lop_death_ergo_invalidate();
    session.token=0;lop_event_binding=(LOPEventBinding){0};
    atomic_store(&lop_stat_effects,0);
}
static void run(LOPDeathErgoTicket t,bool want,unsigned queries,unsigned tails){
    lop_death_ergo_run_original(&hooks,t,pawn,original_death);
    assert(death_calls==1&&make_calls==1&&query_calls==queries&&tail_calls==tails);
    assert(protection==want&&lop_death_ergo_active.phase==LOP_DEATH_CLOSED&&!atomic_load(&lop_stat_effects));
    assert(wallet==(want?500:0)&&new_drop==(want?25:525)&&marker==(want?65:565));
}
int main(void) {
    LOPDeathErgoTicket t;
    setup();t=capture(true);assert(t.owner.token==17&&t.manager==7&&t.data==6);normal_reset();run(t,true,1,2);
    // Old marker/pending amounts survive; wallet is not a newly duplicated drop.
    assert(lop_death_ergo_observation_matches((LOPDeathErgoObservation){500,wallet,pending,new_drop,old_marker,40,marker,true,true}));
    assert(!session.token&&!lop_event_binding.token);
    // Reusing the copied ticket after a fake same-object flag ABA is refused,
    // even though the original always executes again.
    pawn[0x490]=0;death_calls=make_calls=query_calls=tail_calls=0;wallet=500;
    run(t,false,1,2);

    setup();t=capture(false);assert(!t.data);normal_reset();run(t,false,1,2);
    setup();atomic_store(&lop_stat_effects,0);t=capture(true);assert(!t.data);normal_reset();run(t,false,1,2);
    setup();t=capture(true);normal_reset();lop_death_ergo_invalidate();run(t,false,1,2);
    setup();t=capture(true);normal_reset();desired=false;run(t,false,1,2);
    setup();t=capture(true);normal_reset();epoch=2;run(t,false,1,2);
    setup();t=capture(true);normal_reset();lease=false;run(t,false,1,2);
    setup();t=capture(true);normal_reset();story=false;run(t,false,1,2);
    setup();t=capture(true);normal_reset();classes=false;run(t,false,1,2);
    setup();t=capture(true);normal_reset();++world_id;run(t,false,1,2);
    setup();t=capture(true);normal_reset();++save_id;run(t,false,1,2);
    setup();t=capture(true);normal_reset();++manager_id;run(t,false,1,2);
    setup();t=capture(true);normal_reset();++component_id;run(t,false,1,2);
    setup();t=capture(true);normal_reset();++list_id;run(t,false,1,2);
    setup();t=capture(true);normal_reset();++data_id;run(t,false,1,2);
    setup();t=capture(true);normal_reset();ptr(data,LOP_GAME_DATA_SAVE_OFFSET,&other);run(t,false,1,2);
    setup();t=capture(true);normal_reset();++make_lr;run(t,false,1,2);
    setup();t=capture(true);normal_reset();++query_lr;run(t,false,1,2);
    setup();t=capture(true);normal_reset();query_key=canonical+UINT64_C(0x100000000);run(t,false,1,2);
    setup();t=capture(true);normal_reset();query_manager=&other;run(t,false,1,2);
    setup();t=capture(true);normal_reset();skip_native_dead=true;run(t,false,1,2);
    setup();t=capture(true);normal_reset();change_owner_in_original=true;run(t,false,1,2);
    setup();t=capture(true);normal_reset();nested_unrelated_death=true;run(t,false,1,3);
    setup();t=capture(true);normal_reset();retire_during_query=true;run(t,false,1,2);
    setup();t=capture(true);normal_reset();disable_during_query=true;run(t,false,1,2);
    setup();t=capture(true);normal_reset();change_save_during_wallet=true;run(t,false,1,2);
    setup();t=capture(true);normal_reset();recursive_query=true;run(t,true,2,2);
    setup();t=capture(true);normal_reset();repeated_query=true;run(t,true,2,2);assert(!second_result);
    setup();t=capture(false);normal_reset();native_protection=true;query_key=0;run(t,true,1,2);
    setup();t=capture(true);normal_reset();game_thread=false;run(t,false,1,2);
    // Generic unrelated/original true remains native outside an actual death.
    setup();native_protection=true;
    assert(lop_death_ergo_query_dispatch(original_query,&hooks,image,image+LOP_DEATH_QUERY_RETURN_RVA,mgr,canonical)&&query_calls==1);
    native_protection=false;
    assert(!lop_death_ergo_query_dispatch(original_query,&hooks,image,image+LOP_DEATH_QUERY_RETURN_RVA,mgr,canonical)&&query_calls==2);
    puts("lies_of_p_death_ergo_native_scoped_dispatch_ok");
}
