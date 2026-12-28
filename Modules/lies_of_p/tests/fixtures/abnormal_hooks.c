#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <math.h>
#include <stdatomic.h>
#include <string.h>
#include "../../native/SupportedLayout.h"

// Exercise the actual scoped dispatch source only. No commercial process,
// game save, native patch installation, trainer timer or synthetic game play.
#define MGT_LOP_ABNORMAL_FIXTURE 1
static unsigned char player[0x1100],component[0x240],manager[0x200],save[0x200],data[0x200],
    carcass[0x400],volume[0x400],harm_config[0x210],buff_config[0x210],durable[0x2b0],foreign_durable[0x2b0];
static unsigned char shared[64];static int world,other,item,empty_abnormal;
static uint64_t comp_id=10,mgr_id=11,source_id=12,volume_id=13,save_id=3,item_id=14;
static uint64_t evil=UINT64_C(0x100000010),buff_key=UINT64_C(0x100000011),source_key=UINT64_C(0x100000012),name_arg;
static size_t buff_rule=0;
static bool thread_ok=true,lease=true,story_ok=true,classes=true,weak_ok=true,retire_on_common=false,
    changed_config_on_common=false,stale_after_put=false,make_existing=false,native_put_failed=false,nested_put=false,wrong_item_origin=false;
static bool rearm_during_put,rearm_during_origin,rearm_during_common,rearm_nested_source;
static unsigned source_calls,source_tails,build_calls,put_calls,tick_calls;
static atomic_uint_fast32_t lop_stat_effects;
#define MGT_MAILBOX_ON_GAME_THREAD() (thread_ok)
typedef struct {uint64_t epoch,world,pawn,save,component,list,token;} LOPEventBinding;
static LOPEventBinding binding={1,1,2,3,4,5,17};
typedef struct {void *player,*world,*data;} TestScope;
typedef struct {LOPEventBinding binding;TestScope scope;} LOPStatHookScope;
typedef struct {void *player;} LOPEventOwner;
static struct {int ue;} api;
static uint64_t mgt_unreal_identity(const void *ue,void *p){
    (void)ue;
    return p==player?2:p==component?comp_id:p==manager?mgr_id:p==save?save_id:
        p==carcass?source_id:p==volume?volume_id:p==&world?1:p==data?6:p==&item?item_id:0;
}
static bool lop_event_binding_current(LOPEventBinding b){return thread_ok&&lease&&binding.token&&!memcmp(&b,&binding,sizeof b);}
static bool lop_stat_hook_current(void *raw){LOPStatHookScope *s=raw;return lop_event_binding_current(s->binding)&&s->scope.player==player&&save_id==binding.save;}
static bool lop_item_base_scope(LOPStatHookScope *s,LOPEventOwner *o) {
    if(!lop_event_binding_current(binding))return false;
    *s=(LOPStatHookScope){binding,{player,&world,data}};*o=(LOPEventOwner){player};return true;
}
static bool lop_stat_effect_current(LOPEventBinding b,uint32_t bit){return lop_event_binding_current(b)&&(atomic_load(&lop_stat_effects)&bit);}

#include "../../native/LiesOfPAbnormalHooks.h"

static void putptr(unsigned char *p,size_t off,void *value){memcpy(p+off,&value,sizeof value);}
static void puti32(unsigned char *p,size_t off,int32_t value){memcpy(p+off,&value,4);}
static void putu64(unsigned char *p,size_t off,uint64_t value){memcpy(p+off,&value,8);}
static int32_t geti32(unsigned char *p,size_t off){int32_t n;memcpy(&n,p+off,4);return n;}
static bool read_field(const void *p,size_t off,void *out,size_t n){
    size_t size=p==player?sizeof player:p==component?sizeof component:p==manager?sizeof manager:
        p==save?sizeof save:p==data?sizeof data:p==carcass?sizeof carcass:p==volume?sizeof volume:
        p==harm_config?sizeof harm_config:p==buff_config?sizeof buff_config:p==durable?sizeof durable:
        p==foreign_durable?sizeof foreign_durable:p==shared?sizeof shared:p==&name_arg?sizeof name_arg:0;
    if(!p||!out||off>size||n>size-off)return false;
    memcpy(out,(const unsigned char*)p+off,n);return true;
}
static bool kind(void *p,uintptr_t clazz){
    return classes&&((p==component&&clazz==LOP_ABNORMAL_COMPONENT_RVA)||
        (p==manager&&clazz==LOP_ABNORMAL_MANAGER_RVA)||(p==carcass&&clazz==LOP_ABNORMAL_CARCASS_CLASS)||
        (p==volume&&clazz==LOP_ABNORMAL_VOLUME_CLASS));
}
static bool story(void){return story_ok;}
static bool weak_is(const void *p,size_t off,void *expected){
    return weak_ok&&((p==component&&off==0xc0&&expected==player)||
        ((p==durable||p==foreign_durable)&&off==0x44&&expected==component));
}
static void *resolve(uint64_t id){return id==source_id?(void*)carcass:id==volume_id?(void*)volume:id==item_id?&item:NULL;}
static void *actor_world(const void *p){return p==carcass||p==volume?&world:NULL;}
static void *get_mgr(void *p){return p==player?manager:NULL;}
static uint64_t find(const char *p){
    return !strcmp(p,lop_abnormal_harm_rules[0].code)?evil:!strcmp(p,lop_abnormal_buff_rules[buff_rule].code)?buff_key:
       !strcmp(p,lop_abnormal_buff_rules[buff_rule].self_source_item)?source_key:0;
}
static void rearm_same_owner(void){uint32_t mask=atomic_load(&lop_stat_effects);atomic_store(&lop_stat_effects,0);lop_abnormal_invalidate();atomic_store(&lop_stat_effects,mask);}
static void *common(const uint64_t *key){
    if(rearm_during_common){rearm_during_common=false;rearm_same_owner();}
    if(retire_on_common){++binding.token;retire_on_common=false;}
    if(changed_config_on_common){harm_config[0x86]=0;changed_config_on_common=false;}
    return *key==evil?harm_config:*key==buff_key?buff_config:NULL;
}
static bool empty(LOPAbnormalBuildupPayload p){return p.words[0]==0&&p.words[1]==0&&p.words[2]==0;}
static bool default_payload(const void *p){return p==&empty_abnormal;}
static bool item_origin(void *p,void *actor,unsigned rule,uint64_t code,LOPEventBinding *proof){
    if(rearm_during_origin){rearm_during_origin=false;rearm_same_owner();}
    if(p!=&item||actor!=player||rule!=buff_rule+1||code!=buff_key||wrong_item_origin||!lop_event_binding_current(binding))return false;
    *proof=binding;return true;
}
static const LOPAbnormalBindings hooks={read_field,kind,story,weak_is,resolve,actor_world,get_mgr,find,common,empty,default_payload,item_origin};
static const uintptr_t image=UINT64_C(0x100000000);
static uintptr_t buildup_lr,put_lr,tick_lr,handle_lr;
static void *handle_item,*handle_actor;
static const void *put_payload;
static bool handle_notify;
static int64_t last_put_result;
static void *hit_component;
static uint64_t hit_key;
static int32_t amount;
static float factor;
static LOPAbnormalBuildupPayload payload;
static bool source_nested=false,source_replaced=false,wrong_outer=false;

static void original_buildup(void *comp,uint64_t key,int32_t n,float f,LOPAbnormalBuildupPayload p){
    assert(comp==hit_component&&key==hit_key&&n==amount&&f==factor&&!memcmp(&p,&payload,sizeof p));
    ++build_calls;
}
static void nested_source(void *s){
    assert(s==&other);++source_calls;
    if(rearm_nested_source)rearm_same_owner();
    lop_abnormal_buildup_dispatch(original_buildup,&hooks,image,buildup_lr,hit_component,hit_key,amount,factor,payload);
}
static void original_source(void *p){
    assert(p==carcass||p==volume);++source_calls;
    if(source_nested)lop_abnormal_source_dispatch(nested_source,&hooks,&other,LOP_ABNORMAL_CARCASS_CLASS,LOP_ABNORMAL_CARCASS_RETURN_RVA);
    if(source_replaced){if(p==carcass)++source_id;else ++volume_id;}
    if(wrong_outer)buildup_lr=image+0x124e8ac; // generic BP call
    lop_abnormal_buildup_dispatch(original_buildup,&hooks,image,buildup_lr,hit_component,hit_key,amount,factor,payload);
    ++source_tails;
}
static void config(unsigned char *p,uint64_t name,const LOPAbnormalStockRule *r){
    memset(p,0,0x210);putu64(p,0x38,name);p[0x84]=r->classification;p[0x85]=r->activation;
    p[0x86]=r->buff_debuff;puti32(p,0xa8,r->config_duration_ms);puti32(p,0xbc,r->config_tick);puti32(p,0xfc,r->default_buildup);
}
static void set_members(void *p,int count,int64_t uid,uint64_t code){
    memset(shared,0,sizeof shared);
    if(count) {
        LOPAbnormalShared entry={(uintptr_t)p,UINT64_C(1)};memcpy(shared,&entry,sizeof entry);
        putu64(p,0x80,(uint64_t)uid);putu64(p,0x10,code);
    }
    LOPAbnormalArray a={(uintptr_t)shared,count,4};memcpy(component+0xd0,&a,sizeof a);
}
static int64_t original_put(void *comp,const uint64_t *name,const void *payload_){
    (void)payload_;assert(comp==component);++put_calls;
    if(nested_put){
        nested_put=false;
        assert(lop_abnormal_put_on_dispatch(original_put,&hooks,image,put_lr,comp,name,&other)==31);
    }
    if(native_put_failed)return -1;
    if(stale_after_put)++binding.token;
    if(rearm_during_put)rearm_same_owner();
    if(!make_existing) {
        set_members(durable,1,31,*name);
        putptr(durable,8,buff_config);durable[0x18]=1;
        puti32(durable,0x74,lop_abnormal_buff_rules[buff_rule].config_duration_ms);
        puti32(durable,0x78,lop_abnormal_buff_rules[buff_rule].config_duration_ms);
    }
    return 31;
}
static void original_handle(void *opaque,void *requested,int32_t cost,void *actor,bool notify){
    assert(opaque==&other&&requested==handle_item&&actor==handle_actor&&cost==1&&notify==handle_notify);
    last_put_result=lop_abnormal_put_on_dispatch(original_put,&hooks,image,put_lr,component,&name_arg,put_payload);
}
static void original_tick(void *p,float delta){
    assert(p==durable||p==foreign_durable);++tick_calls;
    if(!((unsigned char*)p)[0x4c])
        puti32(p,0x74,geti32(p,0x74)-(int32_t)(delta*1000));
}
static void reset(size_t rule) {
    memset(player,0,sizeof player);memset(component,0,sizeof component);memset(manager,0,sizeof manager);
    memset(carcass,0,sizeof carcass);memset(volume,0,sizeof volume);memset(durable,0,sizeof durable);memset(foreign_durable,0,sizeof foreign_durable);
    comp_id=10;mgr_id=11;source_id=12;volume_id=13;save_id=3;item_id=14;binding=(LOPEventBinding){1,1,2,3,4,5,17};
    thread_ok=lease=story_ok=classes=weak_ok=true;
    retire_on_common=changed_config_on_common=stale_after_put=make_existing=native_put_failed=nested_put=wrong_item_origin=false;
    source_nested=source_replaced=wrong_outer=false;
    rearm_during_put=rearm_during_origin=rearm_during_common=rearm_nested_source=false;
    source_calls=source_tails=build_calls=put_calls=tick_calls=0;
    atomic_store(&lop_stat_effects,LOP_ABNORMAL_IMMUNITY_EFFECT_BIT|LOP_ABNORMAL_DURATION_EFFECT_BIT);
    lop_abnormal_invalidate();lop_abnormal_put_serial=0;buff_rule=rule;name_arg=buff_key;
    putptr(player,0x8c8,component);putptr(player,0x900,manager);putptr(player,LOP_PAWN_SAVE_OFFSET,save);
    putptr(component,LOP_STAT_COMPONENT_OWNER_OFFSET,player);putptr(manager,LOP_STAT_COMPONENT_OWNER_OFFSET,player);
    puti32(component,LOP_STAT_COMPONENT_FLAGS_OFFSET,1<<24);puti32(manager,LOP_STAT_COMPONENT_FLAGS_OFFSET,1<<24);
    float ready=1;memcpy(carcass+0x98,&ready,4);memcpy(volume+0x98,&ready,4);
    putptr(carcass,0x298,&other);puti32(volume,0x378,1);
    config(harm_config,evil,&lop_abnormal_harm_rules[0]);config(buff_config,buff_key,&lop_abnormal_buff_rules[rule]);
    set_members(NULL,0,0,0);buildup_lr=image+LOP_ABNORMAL_CARCASS_RETURN_RVA;
    put_lr=image+LOP_ABNORMAL_PUT_ON_RETURN_RVA;tick_lr=image+LOP_ABNORMAL_COUNTDOWN_RETURN_RVA;handle_lr=image+LOP_ABNORMAL_HANDLE_ITEM_RETURN_RVA;
    handle_item=&item;handle_actor=player;handle_notify=true;put_payload=&empty_abnormal;last_put_result=-1;
    hit_component=component;hit_key=evil;amount=30;factor=1;payload=(LOPAbnormalBuildupPayload){{0,0,0}};
}
static void source(void *p,unsigned builds,unsigned calls){
    uintptr_t kind=p==carcass?LOP_ABNORMAL_CARCASS_CLASS:LOP_ABNORMAL_VOLUME_CLASS;
    uintptr_t lr=p==carcass?LOP_ABNORMAL_CARCASS_RETURN_RVA:LOP_ABNORMAL_VOLUME_RETURN_RVA;
    lop_abnormal_source_dispatch(original_source,&hooks,p,kind,lr);
    assert(source_calls==calls&&source_tails==1&&build_calls==builds&&!lop_abnormal_source.source);
}
static void approval(bool exact){
    lop_abnormal_approval=lop_abnormal_approval_record(&hooks,binding,player,&item,(unsigned)buff_rule+1,buff_key,true,exact);
}
static int64_t put(void){
    lop_abnormal_handle_dispatch(original_handle,&hooks,image,handle_lr,&other,handle_item,1,handle_actor,handle_notify);
    return last_put_result;
}
static void tick(void *p,float d,unsigned originals){
    lop_abnormal_duration_dispatch(original_tick,&hooks,image,tick_lr,p,d);
    assert(tick_calls==originals);
}

int main(void) {
    reset(0);source(carcass,0,1); // scoped ordinary native source, original tail runs
    reset(0);buildup_lr=image+LOP_ABNORMAL_VOLUME_RETURN_RVA;source(volume,0,1);
    reset(0);wrong_outer=true;source(carcass,1,1); // BP excluded
    reset(0);hit_key=buff_key;source(carcass,1,1);
    reset(0);amount=0;source(carcass,1,1);
    reset(0);factor=.5f;source(carcass,1,1);
    reset(0);payload.words[1]=1;source(carcass,1,1);
    reset(0);hit_component=&other;source(carcass,1,1);
    reset(0);source_replaced=true;source(carcass,1,1);
    reset(0);source_nested=true;source(carcass,1,2);
    reset(0);story_ok=false;source(carcass,1,1);
    reset(0);thread_ok=false;source(carcass,1,1);
    reset(0);lease=false;source(carcass,1,1);
    reset(0);weak_ok=false;source(carcass,1,1);
    reset(0);classes=false;source(carcass,1,1);
    reset(0);changed_config_on_common=true;source(carcass,1,1);
    reset(0);retire_on_common=true;source(carcass,1,1);
    reset(0);atomic_store(&lop_stat_effects,0);source(carcass,1,1);
    reset(0);lop_abnormal_buildup_dispatch(original_buildup,&hooks,image,buildup_lr,component,evil,amount,factor,payload);assert(build_calls==1);

    // All four exact ordinary self consumables can independently earn a
    // native UID witness with duration bit only (no cost-preservation bit).
    for(size_t i=0;i<4;++i){
        reset(i);atomic_store(&lop_stat_effects,LOP_ABNORMAL_DURATION_EFFECT_BIT);approval(true);assert(lop_abnormal_approval.rule==i+1);
        assert(put()==31&&put_calls==1&&lop_abnormal_buff_witness[i].unique==31&&!lop_abnormal_approval.rule);
        int32_t before=geti32(durable,0x74);tick(durable,.25f,0);assert(geti32(durable,0x74)==before);
        atomic_store(&lop_stat_effects,0);tick(durable,.25f,1);assert(geti32(durable,0x74)==before-250);
    }
    reset(0);approval(false);assert(put()==31&&!lop_abnormal_buff_witness[0].unique);tick(durable,.25f,1);
    reset(0);approval(true);put_lr=image+0x1625c84;assert(put()==31&&!lop_abnormal_buff_witness[0].unique);tick(durable,.25f,1);
    reset(0);approval(true);handle_lr++;assert(put()==31&&!lop_abnormal_buff_witness[0].unique);tick(durable,.25f,1);
    reset(0);approval(true);handle_item=&other;assert(put()==31&&!lop_abnormal_buff_witness[0].unique);tick(durable,.25f,1);
    reset(0);approval(true);handle_actor=&other;assert(put()==31&&!lop_abnormal_buff_witness[0].unique);tick(durable,.25f,1);
    reset(0);approval(true);handle_notify=false;assert(put()==31&&!lop_abnormal_buff_witness[0].unique);tick(durable,.25f,1);
    reset(0);approval(true);++item_id;assert(put()==31&&!lop_abnormal_buff_witness[0].unique);tick(durable,.25f,1);
    reset(0);approval(true);wrong_item_origin=true;assert(put()==31&&!lop_abnormal_buff_witness[0].unique);tick(durable,.25f,1);
    reset(0);approval(true);put_payload=&other;assert(put()==31&&!lop_abnormal_buff_witness[0].unique);tick(durable,.25f,1);
    reset(0);approval(true);assert(lop_abnormal_put_on_dispatch(original_put,&hooks,image,put_lr,component,&name_arg,&empty_abnormal)==31&&!lop_abnormal_buff_witness[0].unique);tick(durable,.25f,1);
    reset(0);approval(true);nested_put=true;assert(put()==31&&put_calls==2&&!lop_abnormal_buff_witness[0].unique);tick(durable,.25f,1);
    reset(0);approval(true);native_put_failed=true;assert(put()==-1&&!lop_abnormal_buff_witness[0].unique);
    reset(0);approval(true);set_members(durable,1,31,buff_key);make_existing=true;assert(put()==31&&!lop_abnormal_buff_witness[0].unique);
    reset(0);approval(true);stale_after_put=true;assert(put()==31&&!lop_abnormal_buff_witness[0].unique);tick(durable,.25f,1);
    reset(0);approval(true);assert(put()==31);durable[0x4c]=1;tick(durable,.25f,1); // native forced expiry
    reset(0);approval(true);assert(put()==31);durable[0x18]=0;tick(durable,.25f,1);
    reset(0);approval(true);assert(put()==31);durable[0x7c]=1;tick(durable,.25f,1);
    reset(0);approval(true);assert(put()==31);puti32(durable,0x74,0);tick(durable,.25f,1);
    reset(0);approval(true);assert(put()==31);puti32(durable,0x78,999999);tick(durable,.25f,1);
    reset(0);approval(true);assert(put()==31);buff_config[0x78]=1;tick(durable,.25f,1);
    reset(0);approval(true);assert(put()==31);tick_lr++;tick(durable,.25f,1);
    reset(0);approval(true);assert(put()==31);tick(foreign_durable,.25f,1);
    reset(0);approval(true);assert(put()==31);set_members(foreign_durable,1,31,buff_key);tick(durable,.25f,1);
    reset(0);approval(true);assert(put()==31);++comp_id;tick(durable,.25f,1);
    reset(0);approval(true);assert(put()==31);++binding.token;tick(durable,.25f,1);
    reset(0);approval(true);assert(put()==31);lop_abnormal_invalidate();tick(durable,.25f,1);
    reset(0);approval(true);assert(put()==31);lease=false;tick(durable,.25f,1);
    reset(0);approval(true);assert(put()==31);thread_ok=false;tick(durable,.25f,1);
    reset(0);approval(true);assert(put()==31);weak_ok=false;tick(durable,.25f,1);
    reset(0);approval(true);assert(put()==31);put_lr++;make_existing=true;assert(put()==31&&!lop_abnormal_buff_witness[0].unique);tick(durable,.25f,1);
    // Synchronous original/native query invalidation, same owner and mask
    // re-arm: no old source/approval/countdown proof may be reminted.
    reset(0);approval(true);rearm_during_put=true;assert(put()==31&&put_calls==1&&!lop_abnormal_buff_witness[0].unique);tick(durable,.25f,1);
    reset(0);approval(true);rearm_during_origin=true;assert(put()==31&&put_calls==1&&!lop_abnormal_buff_witness[0].unique);tick(durable,.25f,1);
    reset(0);approval(true);assert(put()==31);rearm_during_common=true;tick(durable,.25f,1);assert(!lop_abnormal_buff_witness[0].unique);
    reset(0);source_nested=true;rearm_nested_source=true;source(carcass,2,2);
    puts("lies_of_p_abnormal_invalidation_blocks_reentrant_republication_ok");
    // Actual approval-bridge restoration helper: an unknown nested frame
    // masks the parent; only unchanged current provenance is restored.
    reset(0);approval(true);LOPAbnormalApproval parent=lop_abnormal_approval;
    uint64_t generation=lop_abnormal_approval_generation;
    lop_abnormal_approval=(LOPAbnormalApproval){0};assert(!lop_abnormal_approval.rule);
    lop_abnormal_restore_approval(&hooks,parent,generation,true);assert(lop_abnormal_approval.rule==1);
    parent.handling=true;lop_abnormal_restore_approval(&hooks,parent,generation,true);
    assert(lop_abnormal_approval.handling&&lop_abnormal_approval.item==parent.item);
    lop_abnormal_invalidate(); // same owner can disable/re-enable; old parent never resurrects
    assert(lop_abnormal_approval_generation!=generation);
    lop_abnormal_restore_approval(&hooks,parent,generation,true);assert(!lop_abnormal_approval.rule);
    reset(0);approval(true);parent=lop_abnormal_approval;generation=lop_abnormal_approval_generation;
    lop_abnormal_restore_approval(&hooks,parent,generation,false);assert(!lop_abnormal_approval.rule);
    lop_abnormal_restore_approval(&hooks,parent,generation,true);assert(lop_abnormal_approval.rule==1);
    ++binding.token;lop_abnormal_restore_approval(&hooks,parent,generation,true);assert(!lop_abnormal_approval.rule);
    reset(0);approval(true);parent=lop_abnormal_approval;generation=lop_abnormal_approval_generation;
    ++item_id;lop_abnormal_restore_approval(&hooks,parent,generation,true);assert(!lop_abnormal_approval.rule);
    reset(0);approval(true);parent=lop_abnormal_approval;generation=lop_abnormal_approval_generation;
    ++comp_id;lop_abnormal_restore_approval(&hooks,parent,generation,true);assert(!lop_abnormal_approval.rule);
    reset(0);approval(true);parent=lop_abnormal_approval;generation=lop_abnormal_approval_generation;
    wrong_item_origin=true;lop_abnormal_restore_approval(&hooks,parent,generation,true);assert(!lop_abnormal_approval.rule);
    reset(0);approval(true);parent=lop_abnormal_approval;generation=lop_abnormal_approval_generation;
    atomic_store(&lop_stat_effects,0);lop_abnormal_restore_approval(&hooks,parent,generation,true);assert(!lop_abnormal_approval.rule);
    reset(0);approval(true);parent=lop_abnormal_approval;generation=lop_abnormal_approval_generation;
    lease=false;lop_abnormal_restore_approval(&hooks,parent,generation,true);assert(!lop_abnormal_approval.rule);
    reset(0);approval(true);parent=lop_abnormal_approval;
    lop_abnormal_approval_generation=UINT64_MAX;lop_abnormal_invalidate();
    assert(lop_abnormal_approval_generation==UINT64_MAX);
    lop_abnormal_restore_approval(&hooks,parent,UINT64_MAX,true);assert(!lop_abnormal_approval.rule);
    puts("lies_of_p_abnormal_item_approval_restore_fence_ok");
    puts("lies_of_p_abnormal_native_scoped_environment_and_duration_ok");
}
