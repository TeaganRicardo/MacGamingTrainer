#ifndef MGT_LOP_ACQUISITION_RESIDENT_H
#define MGT_LOP_ACQUISITION_RESIDENT_H
#include "LiesOfPAcquisition.h"

// Included only after resident StatHooks, Structural and ItemHooks. This
// stack-only scope is freshly constructed for each query/explicit command;
// it contains the real producer/epoch/session/world/player/save/component/list
// proof, never a cached raw pointer or synthetic capability. Only the value
// query structs below may survive between operations. Central owns nonce,
// one-shot claim/journal, typed transport, explicit UI consent and recovery.
typedef struct {
    LOPStatHookScope stat;
    LOPAcqOwner owner;
    LOPAcqNativeAPI native;
    uint64_t data_id,instance_id;
} LOPAcqResidentScope;
typedef struct {
    uint64_t epoch,token,world,player,save,component,list,data,instance;
} LOPAcqResidentOwnerValue;
typedef struct {LOPAcqResidentOwnerValue owner;LOPHumanityValue value;} LOPAcqResidentHumanityQuery;
typedef struct {LOPAcqResidentOwnerValue owner;LOPGrantValue value;} LOPAcqResidentGrantQuery;
static inline bool lop_acq_resident_read(uintptr_t address,void *out,size_t size){return readSelf(address,out,size)!=0;}
static inline void *lop_acq_resident_weak(const LOPAcqWeak *weak){
    if(!weak||weak->index<0||weak->serial<=0||!MGT_MAILBOX_ON_GAME_THREAD()||
       !mgt_unreal_running(&api.ue)||*api.ue.collecting)return NULL;
    MGTUnrealWeakObject native={weak->index,weak->serial};return api.ue.weak_get(&native);
}
static inline void *lop_acq_resident_resolve(uint64_t id){
    LOPAcqWeak weak={(int32_t)(uint32_t)id,(int32_t)(id>>32)};
    return id?lop_acq_resident_weak(&weak):NULL;
}
static inline uint64_t lop_acq_resident_typed(void *object,uintptr_t rva,bool derived){
    uintptr_t vptr=0,raw_class=0,class_header=0;uint32_t flags=0;
    if(!MGT_MAILBOX_ON_GAME_THREAD()||!resident_image||!rva||rva>UINTPTR_MAX-resident_image||
       !mgt_unreal_running(&api.ue)||*api.ue.collecting||
       !lop_read_field(object,0,&vptr,sizeof vptr)||!vptr||!lop_read_field(object,8,&flags,4)||(flags&0x30u)||
       !lop_read_field(object,0x10,&raw_class,sizeof raw_class)||!raw_class||
       !readSelf(raw_class,&class_header,sizeof class_header)||!class_header)return 0;
    void *expected=((void *(*)(void))(resident_image+rva))();
    if(!expected||(!derived&&(uintptr_t)expected!=raw_class))return 0;
    uint64_t id=mgt_unreal_identity(&api.ue,object);
    if(!id||lop_acq_resident_resolve(id)!=object)return 0;
    void *actual=api.ue.get_class(object);
    return (uintptr_t)actual==raw_class&&(actual==expected||(derived&&api.ue.is_child(actual,expected)))&&
       lop_acq_resident_resolve(id)==object?id:0;
}
static inline uint64_t lop_acq_resident_identity(void *object,LOPAcqKind kind){
    // Only enumeration can accept a legitimate derived ULItem. Every
    // other system and the matched ordinary Wheel require exact class.
    return lop_acq_resident_typed(object,lop_acq_class_rva(kind),kind==LOP_ACQ_ITEM);
}
static inline uint64_t lop_acq_resident_find(const char *name){
    return name&&!strcmp(name,"Consume_Throw_Gear")?lop_item_native_find("Consume_Throw_Gear"):0;
}
static inline bool lop_acq_resident_ordinary(void *item,uint64_t code,const void *common){
    const LOPItemHookBindings *b=&lop_item_native_bindings;
    uint64_t id=lop_acq_resident_identity(item,LOP_ACQ_ORDINARY_ITEM),actual_code=0;
    void *actual_common=NULL;
    // First prove exact class, live weak identity and the finite stock
    // native common row; only then call known ordinary read-only methods.
    if(!id||!common||!code||lop_acq_resident_find("Consume_Throw_Gear")!=code||
       !lop_read_field(item,0x38,&actual_common,sizeof actual_common)||actual_common!=common||
       !lop_read_field(common,0x28,&actual_code,8)||actual_code!=code)return false;
    unsigned rule=0;
    for(unsigned i=0;i<sizeof lop_ordinary_items/sizeof lop_ordinary_items[0];++i)
        if(!strcmp(lop_ordinary_items[i].code,"Consume_Throw_Gear")){rule=i+1;break;}
    if(!rule||lop_acq_resident_resolve(id)!=item||b->common_info(item)!=common)return false;
    LOPItemUseScope u={.bindings=b,.item=item,.common=actual_common,.code_id=code,.rule=rule};
    u.consume=b->consume_info(item);
    return u.consume&&lop_acq_resident_resolve(id)==item&&lop_item_stock_flags(&u)&&
      !b->altered_item(item)&&!b->complex_use_main(item)&&!b->complex_unit(item)&&
      lop_acq_resident_resolve(id)==item&&b->common_info(item)==common&&b->consume_info(item)==u.consume;
}
static inline bool lop_acq_resident_current(void *raw){
    LOPAcqResidentScope *r=raw;
    if(!r||r->owner.image!=resident_image||!lop_stat_hook_current(&r->stat)||
       !lop_stat_lease_current(r->stat.epoch)||!lop_item_native_story(&lop_item_native_bindings)||
       lop_acq_resident_resolve(r->data_id)!=r->owner.data||lop_acq_resident_resolve(r->instance_id)!=r->owner.instance||
       lop_acq_resident_resolve(r->stat.binding.save)!=r->owner.save||
       lop_acq_resident_resolve(r->stat.binding.component)!=r->owner.component||
       lop_acq_resident_resolve(r->stat.binding.list)!=r->owner.list||
       !lop_stat_hook_current(&r->stat))return false;
    // Final producer + exact owner/epoch slot check after native getters.
    return lop_producer_current(live_producer)&&lop_event_binding_current(r->stat.binding)&&
       lop_stat_lease_flags_current(r->stat.epoch);
}
static inline bool lop_acq_resident_begin(LOPAcqResidentScope *r){
    if(!r||!MGT_MAILBOX_ON_GAME_THREAD()||!resident_image||!lop_item_bind_native(resident_image))return false;
    *r=(LOPAcqResidentScope){0};LOPEventOwner owner;
    void *save=NULL,*instance=NULL;
    if(!lop_item_base_scope(&r->stat,&owner)||!lop_first_live_invariants(&r->stat.scope)||
       !lop_read_field(r->stat.scope.player,LOP_PAWN_SAVE_OFFSET,&save,sizeof save)||
       !lop_read_field(r->stat.scope.data,0x38,&instance,sizeof instance)||
       !(r->data_id=lop_acq_resident_typed(r->stat.scope.data,0x18c010c,false))||
       !(r->instance_id=lop_acq_resident_typed(instance,0x18c1e34,true))||
       lop_acq_resident_resolve(r->stat.binding.save)!=save||!lop_acq_bind(resident_image,&r->native))return false;
    r->owner=(LOPAcqOwner){.image=resident_image,.player=r->stat.scope.player,.data=r->stat.scope.data,.save=save,
        .instance=instance,.component=r->stat.scope.stat_owner.component,.list=r->stat.scope.stat_owner.list,
        .token=r->stat.binding.token,.current={lop_acq_resident_current,r},.read=lop_acq_resident_read,.weak_get=lop_acq_resident_weak,
        .identity=lop_acq_resident_identity,.ordinary_item=lop_acq_resident_ordinary,.find_name=lop_acq_resident_find};
    return lop_acq_current(&r->owner);
}
static inline LOPAcqResidentOwnerValue lop_acq_resident_owner_value(const LOPAcqResidentScope *r){
    LOPEventBinding b=r->stat.binding;
    return (LOPAcqResidentOwnerValue){b.epoch,b.token,b.world,b.pawn,b.save,b.component,b.list,r->data_id,r->instance_id};
}
static inline bool lop_acq_resident_owner_same(LOPAcqResidentOwnerValue a,LOPAcqResidentOwnerValue b){
    return a.epoch==b.epoch&&a.token==b.token&&a.world==b.world&&a.player==b.player&&a.save==b.save&&
       a.component==b.component&&a.list==b.list&&a.data==b.data&&a.instance==b.instance;
}
static inline bool lop_acq_resident_humanity_query(LOPAcqResidentScope *r,LOPAcqResidentHumanityQuery *out){
    LOPHumanitySample actual={0};if(!out||!r||!lop_acq_humanity_get(&r->native,&r->owner,&actual)||
       !lop_acq_resident_current(r))return false;
    *out=(LOPAcqResidentHumanityQuery){lop_acq_resident_owner_value(r),lop_acq_humanity_value(actual)};return true;
}
static inline bool lop_acq_resident_grant_query(LOPAcqResidentScope *r,LOPAcqResidentGrantQuery *out){
    LOPGrantSample actual={0};if(!out||!r||!lop_acq_grant_get(&r->native,&r->owner,&actual)||
       !lop_acq_resident_current(r))return false;
    *out=(LOPAcqResidentGrantQuery){lop_acq_resident_owner_value(r),lop_acq_grant_value(actual)};return true;
}
static inline LOPAcqResult lop_acq_resident_humanity(LOPAcqResidentScope *r,const LOPAcqResidentHumanityQuery *expected,
    const LOPHumanityRequest *request,bool confirmed,LOPAcqClaim claim,void *ctx,LOPHumanityValue *out){
    if(out)*out=(LOPHumanityValue){0};
    if(!r||!expected||!out||!lop_acq_resident_current(r)||
       !lop_acq_resident_owner_same(expected->owner,lop_acq_resident_owner_value(r)))return LOP_ACQ_STALE;
    LOPHumanitySample result={0};LOPAcqResult status=lop_acq_humanity(&r->native,&r->owner,request,&expected->value,confirmed,claim,ctx,&result);
    if(status==LOP_ACQ_LIVE_DEFERRED_SAVE_PENDING)*out=lop_acq_humanity_value(result);
    return status;
}
static inline LOPAcqResult lop_acq_resident_grant(LOPAcqResidentScope *r,const LOPAcqResidentGrantQuery *expected,
    const LOPGrantRequest *request,bool confirmed,LOPAcqClaim claim,void *ctx,LOPGrantValue *out){
    if(out)*out=(LOPGrantValue){0};
    if(!r||!expected||!out||!lop_acq_resident_current(r)||
       !lop_acq_resident_owner_same(expected->owner,lop_acq_resident_owner_value(r)))return LOP_ACQ_STALE;
    LOPGrantSample result={0};LOPAcqResult status=lop_acq_grant(&r->native,&r->owner,request,&expected->value,confirmed,claim,ctx,&result);
    if(status==LOP_ACQ_LIVE_NORMAL_SAVE_PENDING)*out=lop_acq_grant_value(result);
    return status;
}
#endif
