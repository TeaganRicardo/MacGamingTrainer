#include <assert.h>
#include <math.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "../../native/SupportedLayout.h"

// Isolated dispatch fixture: no Mach-O, game, actual save or patch install.
// Existing runtime fixtures cover the real shared stat/lease/weak fence;
// here every native call, exact event and ownership witness is controlled.
#define MGT_LOP_MOVEMENT_FIXTURE 1
static unsigned char player[0x1000],movement[0xc00],manager[0x1000],foreign[0xc00];
static int world,stats,list,constants,description,other_action;
static bool thread_ok=true,live=true,kind_ok=true,has_guard,has_lock;
static bool fail_on_read,retire_on_original,disable_on_original,override_on_original,replace_on_original;
static bool guard_names_ok=true,flip_guard_after_query,retire_guard_on_query;
static int32_t walk_low=500,walk_high=2500,sprint_low=900,sprint_high=2200,raw=1000;
static uint64_t movement_identity=20,manager_identity=21,constants_identity=22;
static unsigned original_reads,original_applies,original_guards,guard_queries;
static atomic_uint_fast64_t active_epoch=ATOMIC_VAR_INIT(1);
static atomic_uint_fast32_t lop_stat_effects=ATOMIC_VAR_INIT((1u<<10)|(1u<<11));
#define MGT_MAILBOX_ON_GAME_THREAD() (thread_ok)
typedef struct {uint64_t epoch,world,pawn,save,component,list,token;} LOPEventBinding;
static LOPEventBinding binding={1,2,3,4,5,6,7};
typedef struct {void *component,*list;} FixtureStats;
typedef struct {void *player;FixtureStats stat_owner;} FixtureScope;
typedef struct {LOPEventBinding binding;FixtureScope scope;} LOPStatHookScope;
typedef struct {void *player;FixtureStats owner;} LOPEventOwner;
static void *player_class(void){return player;}
static struct {int ue;struct {void *(*player_class)(void);} stats;} api={0,{player_class}};
static bool lop_event_binding_current(LOPEventBinding old) {
    return live && !memcmp(&old,&binding,sizeof old);
}
static bool lop_stat_lease_current(uint64_t epoch) {return thread_ok && live && epoch==binding.epoch;}
static bool lop_stat_hook_current(void *raw_scope) {
    LOPStatHookScope *s=raw_scope;
    return lop_stat_lease_current(s->binding.epoch) && lop_event_binding_current(s->binding) &&
        s->scope.player==player && s->scope.stat_owner.component==&stats;
}
static bool lop_stat_hook_scope(LOPStatHookScope *scope,void *component,LOPEventOwner *owner) {
    if(!lop_stat_lease_current(atomic_load(&active_epoch)) || component!=&stats)return false;
    *scope=(LOPStatHookScope){binding,{player,{&stats,&list}}};
    *owner=(LOPEventOwner){player,{&stats,&list}};
    return true;
}
static bool lop_event_owner_valid(void *unused,LOPEventOwner owner,void *component) {
    (void)unused;return live && owner.player==player && owner.owner.component==component && component==&stats;
}
static bool lop_stat_effect_current(LOPEventBinding old,uint32_t bit) {
    return lop_stat_lease_current(old.epoch) && lop_event_binding_current(old) && (atomic_load(&lop_stat_effects)&bit);
}
static void *mgt_unreal_world(const void *ue){(void)ue;return &world;}
static void *mgt_unreal_player(const void *ue,const void *w,void *(*klass)(void)) {
    (void)ue;return w==&world && klass()==player?player:NULL;
}
static uint64_t mgt_unreal_identity(const void *ue,const void *object) {
    (void)ue;
    return object==movement?movement_identity:object==manager?manager_identity:object==&constants?constants_identity:0;
}
static bool readSelf(uintptr_t address,void *out,size_t size) {
    const struct {const void *p;size_t size;} slots[]={{player,sizeof player},{movement,sizeof movement},
        {manager,sizeof manager},{foreign,sizeof foreign}};
    if(fail_on_read)return false;
    for(size_t i=0;i<sizeof slots/sizeof slots[0];i++) {
        uintptr_t start=(uintptr_t)slots[i].p;
        if(address>=start && address-start<=slots[i].size && size<=slots[i].size-(address-start)){
            memcpy(out,(const void *)address,size);return true;
        }
    }
    return false;
}

#include "../../native/LiesOfPMovementHooks.h"

static void pointer(unsigned char *p,size_t offset,void *value){memcpy(p+offset,&value,sizeof value);}
static void flags(unsigned char *p,uint32_t value){memcpy(p+LOP_STAT_COMPONENT_FLAGS_OFFSET,&value,sizeof value);}
static void override(float value){memcpy(movement+0xbd8,&value,sizeof value);}
static bool fixture_kind(void *obj,uintptr_t rva){
    return kind_ok && ((obj==movement&&rva==LOP_MOVE_CLASS_RVA)||
        (obj==manager&&rva==LOP_GUARD_MANAGER_CLASS_RVA)||(obj==&constants&&rva==LOP_MOVE_CONSTANTS_CLASS_RVA));
}
static void *fixture_movement(void *p){assert(p==player);return movement;}
static void *fixture_manager(void *p){assert(p==player);return manager;}
static void *fixture_constants(void){return &constants;}
static int32_t fixture_walk_min(void *p){assert(p==&constants);return walk_low;}
static int32_t fixture_walk_max(void *p){assert(p==&constants);return walk_high;}
static int32_t fixture_sprint_min(void *p){assert(p==&constants);return sprint_low;}
static int32_t fixture_sprint_max(void *p){assert(p==&constants);return sprint_high;}
static const uint64_t guard_key=UINT64_C(0x1234),lock_key=UINT64_C(0x2345);
static bool fixture_names(uint64_t *perfect,uint64_t *lock){
    *perfect=guard_key;*lock=lock_key;return guard_names_ok;
}
static bool fixture_find(void *p,uint64_t key){
    assert(p==manager && (key==guard_key||key==lock_key));
    ++guard_queries;
    if(retire_guard_on_query)++binding.token;
    if(flip_guard_after_query && guard_queries>=3)has_guard=true;
    return key==guard_key?has_guard:has_lock;
}
static const LOPMovementBindings hooks={fixture_kind,fixture_movement,fixture_manager,fixture_constants,
    fixture_walk_min,fixture_walk_max,fixture_sprint_min,fixture_sprint_max,fixture_find,fixture_names};
static const uintptr_t image=UINT64_C(0x100000000);
static int32_t original_stat(void *p,uint32_t stat){
    (void)p;(void)stat;++original_reads;
    if(retire_on_original){++binding.token;}
    if(disable_on_original)atomic_store(&lop_stat_effects,0);
    if(override_on_original)override(100);
    if(replace_on_original)++movement_identity;
    return raw;
}
static int32_t result;
static uint32_t test_stat=65;
static uintptr_t test_lr=LOP_MOVE_WALK_RETURN;
static void *test_component=&stats;
static bool nested_foreign;
static void nested(void *p,float delta){
    (void)delta;assert(p==foreign);
    assert(lop_movement_stat_dispatch(original_stat,&hooks,image,image+test_lr,&stats,test_stat)==raw);
}
static void original_apply(void *p,float delta){
    assert(p && delta==0.016f);++original_applies;
    if(nested_foreign)lop_movement_apply_dispatch(nested,&hooks,image,image+LOP_MOVE_APPLY_RETURN,foreign,delta);
    result=lop_movement_stat_dispatch(original_stat,&hooks,image,image+test_lr,test_component,test_stat);
}
static void apply(void *p,uintptr_t lr,int32_t want){
    unsigned before=original_applies;
    lop_movement_apply_dispatch(original_apply,&hooks,image,image+lr,p,0.016f);
    assert(original_applies==before+1 && result==want && !lop_active_movement_witness.movement_identity);
}
static float guard_duration,guard_secondary;
static void *guard_manager,*guard_source,*guard_action;
static const void *guard_description;
static uint64_t guard_name;
static bool guard_temporary;
static uint8_t guard_immunity;
static uint32_t original_guard(void *p,float duration,uint64_t name,bool temporary,void *source,void *action,
                               uint8_t immunity,float secondary,const void *text){
    ++original_guards;guard_manager=p;guard_duration=duration;guard_name=name;guard_temporary=temporary;
    guard_source=source;guard_action=action;guard_immunity=immunity;guard_secondary=secondary;guard_description=text;
    return UINT32_C(0x81234567);
}
static void guard(void *p,uintptr_t lr,float duration,uint64_t name,bool temporary,void *source,void *action,
                  uint8_t immunity,float secondary,const void *text,float want){
    unsigned before=original_guards;
    uint32_t handle=lop_guard_dispatch(original_guard,&hooks,image,image+lr,p,duration,name,temporary,source,
                                     action,immunity,secondary,text);
    assert(handle==UINT32_C(0x81234567) && original_guards==before+1 && guard_manager==p &&
       guard_name==name && guard_temporary==temporary && guard_source==source && guard_action==action &&
       guard_immunity==immunity && guard_secondary==secondary && guard_description==text);
    assert(fabsf(guard_duration-want)<0.00001f);
}
#define GUARD(want) guard(manager,LOP_GUARD_ADD_RETURN,0.1f,guard_key,true,manager,NULL,0,-1.0f,&description,want)

// Exercise the exact shared ordered descriptor policy without a Mach patch.
static unsigned witness_reads,entry_installs;
static uintptr_t descriptor_refused;
static bool lop_exact_words(uintptr_t base,uintptr_t rva,const uint32_t *words,size_t count) {
    uint32_t actual[6];
    ++witness_reads;
    return count<=6&&lop_read_field((const void *)base,rva,actual,count*4)&&!memcmp(words,actual,count*4);
}
static int lop_pinned_install(uintptr_t base,uintptr_t rva,const uint32_t *words,uintptr_t wrapper,
                              uintptr_t *resume,atomic_bool *installed,uint64_t deadline) {
    assert(base==(uintptr_t)foreign&&deadline==17&&wrapper==rva+1&&words[0]==rva);
    ++entry_installs;
    if(rva==descriptor_refused)return 2;
    *resume=base+rva+16;atomic_store(installed,true);return 0;
}
#include "../../native/Unreal/HookDescriptors.h"
static void descriptor_journey(void) {
    uint32_t word=7;
    const LOPCodeWitness pins[]={{0,1,{7}},{4,1,{8}},{8,1,{9}}};
    memcpy(foreign,&word,4); // second witness intentionally fails
    assert(!lop_verify_witnesses((uintptr_t)foreign,pins,3)&&witness_reads==2);
    word=8;memcpy(foreign+4,&word,4);word=9;memcpy(foreign+8,&word,4);
    witness_reads=0;
    assert(lop_verify_witnesses((uintptr_t)foreign,pins,3)&&witness_reads==3);
    assert(lop_read_field(foreign,4,&word,4)&&word==8);
    assert(lop_read_span(foreign,8,&word,4)&&word==9);
    assert(!lop_read_field((void *)UINTPTR_MAX,1,&word,4)&&!lop_read_span((void *)UINTPTR_MAX,1,&word,4));
    atomic_bool installed[3]={false,false,false};uintptr_t resumes[3]={0};
    const uint32_t prefixes[3][4]={{0},{4},{8}};
    const LOPEntryDescriptor entries[]={{0,prefixes[0],1,&resumes[0],&installed[0]},
        {4,prefixes[1],5,&resumes[1],&installed[1]},{8,prefixes[2],9,&resumes[2],&installed[2]}};
    descriptor_refused=4;
    assert(lop_install_entries((uintptr_t)foreign,entries,3,17)==2&&entry_installs==2);
    assert(atomic_load(&installed[0])&&!atomic_load(&installed[1])&&!atomic_load(&installed[2]));
    assert(resumes[0]==(uintptr_t)foreign+16&&!resumes[1]&&!resumes[2]);
    // Re-verification goes through the first descriptor; no invisible skip.
    descriptor_refused=UINTPTR_MAX;entry_installs=0;
    assert(!lop_install_entries((uintptr_t)foreign,entries,3,17)&&entry_installs==3);
    assert(atomic_load(&installed[1])&&atomic_load(&installed[2]));
    memset(foreign,0,sizeof foreign);
}

int main(void){
    descriptor_journey();
    pointer(player,0x248,movement);pointer(player,0x900,manager);pointer(player,LOP_PAWN_STAT_COMPONENT_OFFSET,&stats);
    pointer(movement,LOP_STAT_COMPONENT_OWNER_OFFSET,player);pointer(movement,0x148,player);flags(movement,1u<<24);
    pointer(manager,LOP_STAT_COMPONENT_OWNER_OFFSET,player);flags(manager,1u<<24);
    assert(lop_movement_factor_set(1.5f) && lop_guard_factor_set(3.0f));
    assert(!lop_movement_factor_set(NAN) && !lop_guard_factor_set(3.1f));
    assert(lop_movement_factor()==1.5f && lop_guard_factor()==3.0f);
    // Positive proof includes the actual known outer and inner native sites.
    unsigned before=original_reads;
    apply(movement,LOP_MOVE_APPLY_RETURN,1500);
    assert(original_reads==before+1);
    test_stat=74;test_lr=LOP_MOVE_SPRINT_RETURN;raw=1800;
    apply(movement,LOP_MOVE_APPLY_RETURN,2200);
    raw=1000;test_stat=65;test_lr=LOP_MOVE_WALK_RETURN;
    assert(lop_movement_stat_dispatch(original_stat,&hooks,image,image+test_lr,&stats,65)==raw);
    apply(movement,LOP_MOVE_APPLY_RETURN+4,raw);
    apply(foreign,LOP_MOVE_APPLY_RETURN,raw);
    nested_foreign=true;apply(movement,LOP_MOVE_APPLY_RETURN,1500);nested_foreign=false;
    test_stat=87;apply(movement,LOP_MOVE_APPLY_RETURN,raw);
    test_stat=99;apply(movement,LOP_MOVE_APPLY_RETURN,raw);
    test_stat=65;test_lr=LOP_MOVE_SPRINT_RETURN;apply(movement,LOP_MOVE_APPLY_RETURN,raw);
    test_lr=LOP_MOVE_WALK_RETURN;test_component=&other_action;apply(movement,LOP_MOVE_APPLY_RETURN,raw);test_component=&stats;
    override(80);apply(movement,LOP_MOVE_APPLY_RETURN,raw);override(0);
    override_on_original=true;apply(movement,LOP_MOVE_APPLY_RETURN,raw);override_on_original=false;override(0);
    thread_ok=false;apply(movement,LOP_MOVE_APPLY_RETURN,raw);thread_ok=true;
    flags(movement,1u<<25);apply(movement,LOP_MOVE_APPLY_RETURN,raw);flags(movement,1u<<24);
    pointer(movement,0x148,foreign);apply(movement,LOP_MOVE_APPLY_RETURN,raw);pointer(movement,0x148,player);
    pointer(player,0x248,foreign);apply(movement,LOP_MOVE_APPLY_RETURN,raw);pointer(player,0x248,movement);
    kind_ok=false;apply(movement,LOP_MOVE_APPLY_RETURN,raw);kind_ok=true;
    walk_low=3000;apply(movement,LOP_MOVE_APPLY_RETURN,raw);walk_low=500;
    replace_on_original=true;apply(movement,LOP_MOVE_APPLY_RETURN,raw);replace_on_original=false;
    retire_on_original=true;apply(movement,LOP_MOVE_APPLY_RETURN,raw);retire_on_original=false;
    live=false;apply(movement,LOP_MOVE_APPLY_RETURN,raw);live=true;
    disable_on_original=true;apply(movement,LOP_MOVE_APPLY_RETURN,raw);disable_on_original=false;
    atomic_store(&lop_stat_effects,LOP_MOVEMENT_EFFECT_BIT|LOP_GUARD_EFFECT_BIT);
    assert(lop_movement_factor_set(1));apply(movement,LOP_MOVE_APPLY_RETURN,raw);assert(lop_movement_factor_set(1.5f));
    fail_on_read=true;apply(movement,LOP_MOVE_APPLY_RETURN,raw);fail_on_read=false;
    GUARD(0.3f);
    guard(manager,LOP_GUARD_ADD_RETURN+4,0.1f,guard_key,true,manager,NULL,0,-1,&description,0.1f);
    guard(manager,LOP_GUARD_ADD_RETURN,0.1f,lock_key,true,manager,NULL,0,-1,&description,0.1f);
    guard(manager,LOP_GUARD_ADD_RETURN,0.1f,guard_key,false,manager,NULL,0,-1,&description,0.1f);
    guard(manager,LOP_GUARD_ADD_RETURN,0.1f,guard_key,true,foreign,NULL,0,-1,&description,0.1f);
    guard(manager,LOP_GUARD_ADD_RETURN,0.1f,guard_key,true,manager,&other_action,0,-1,&description,0.1f);
    guard(manager,LOP_GUARD_ADD_RETURN,0.1f,guard_key,true,manager,NULL,1,-1,&description,0.1f);
    guard(manager,LOP_GUARD_ADD_RETURN,0.1f,guard_key,true,manager,NULL,0,1,&description,0.1f);
    guard(manager,LOP_GUARD_ADD_RETURN,0.1f,guard_key,true,manager,NULL,0,-1,NULL,0.1f);
    guard(manager,LOP_GUARD_ADD_RETURN,2.0f,guard_key,true,manager,NULL,0,-1,&description,2.0f);
    guard(foreign,LOP_GUARD_ADD_RETURN,0.1f,guard_key,true,foreign,NULL,0,-1,&description,0.1f);
    has_guard=true;GUARD(0.1f);has_guard=false;
    has_lock=true;GUARD(0.1f);has_lock=false;
    guard_queries=0;flip_guard_after_query=true;GUARD(0.1f);flip_guard_after_query=false;has_guard=false;
    guard_names_ok=false;GUARD(0.1f);guard_names_ok=true;
    guard_queries=0;retire_guard_on_query=true;GUARD(0.1f);assert(guard_queries==1);retire_guard_on_query=false;
    thread_ok=false;GUARD(0.1f);thread_ok=true;
    live=false;GUARD(0.1f);live=true;
    pointer(manager,LOP_STAT_COMPONENT_OWNER_OFFSET,foreign);GUARD(0.1f);pointer(manager,LOP_STAT_COMPONENT_OWNER_OFFSET,player);
    atomic_store(&lop_stat_effects,LOP_MOVEMENT_EFFECT_BIT);GUARD(0.1f);
    atomic_store(&lop_stat_effects,LOP_GUARD_EFFECT_BIT);apply(movement,LOP_MOVE_APPLY_RETURN,raw);GUARD(0.3f);
    assert(lop_guard_factor_set(1));GUARD(0.1f);
    puts("lies_of_p_movement_guard_dispatch_ok");
    return 0;
}
