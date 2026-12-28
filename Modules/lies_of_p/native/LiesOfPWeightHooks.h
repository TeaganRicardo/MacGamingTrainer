#ifndef MGT_LOP_WEIGHT_HOOKS_H
#define MGT_LOP_WEIGHT_HOOKS_H

#include <math.h>
#include <stdint.h>
#include <string.h>
#include "LiesOfPOwnerFence.h"

// Stock 1.14.0 WeightPenaltyInfo (uasset 500d3765, uexp 19ea575e).
// Default row 2 is normal, not the light row 1 (Allow_Dash_Light and
// possible attack advantage). Only the actual heavy Default rows 3..5
// may substitute row 2. Never change the actual ratio, gear or stat.
typedef struct {
    float upper;
    int32_t speed[7]; // walk F/S/B, run F/S/B, sprint
    unsigned advantage, amulet, warning;
} LOPWeightStock;
static const LOPWeightStock lop_weight_stock[10]={
    {.3f,{150,135,120,400,360,320,700},0,1,1},
    {.6f,{150,135,120,375,340,300,650},1,0,0},
    {.8f,{150,135,120,350,315,280,600},2,0,3},
    {1.f,{150,135,120,300,270,240,500},3,0,4},
    {10.f,{150,135,120,150,135,120,150},4,0,5},
    {.3f,{150,135,120,400,360,320,700},0,1,1},
    {.6f,{150,135,120,400,360,320,700},0,1,1},
    {.8f,{150,135,120,375,340,300,650},1,0,0},
    {1.f,{150,135,120,350,315,280,600},2,0,3},
    {10.f,{150,135,120,300,270,240,500},3,0,4},
};
typedef struct {
    uint64_t group[2], index[10], penalty[10], advantage[5], amulet[2], warning[6], extra_penalty;
} LOPWeightNames;
typedef int (*LOPWeightRead)(uintptr_t,void *,size_t);
typedef bool (*LOPWeightApplied)(void *,const uint64_t *);
static inline bool lop_weight_read_at(LOPWeightRead read,const void *base,size_t off,void *out,size_t n) {
    return read && base && (uintptr_t)base<=UINTPTR_MAX-off && n<=UINTPTR_MAX-((uintptr_t)base+off) &&
        read((uintptr_t)base+off,out,n);
}

// Bounds and offsets corroborated by the pinned native row descriptors
// and FindWeightPenaltyInfo's 0x78-byte stride. No guessed table pointer.
static inline int lop_weight_match_row(LOPWeightRead read,const LOPWeightNames *names,const void *row,float ratio) {
    uint8_t bytes[0x78];
    uint64_t index,group,penalty,advantage,amulet,warning;
    float upper;
    int32_t speed[7];
    if(!names || !isfinite(ratio) || ratio<0 || ratio>10.f ||
       !lop_weight_read_at(read,row,0,bytes,sizeof bytes))return -1;
    memcpy(&index,bytes+0x28,8);memcpy(&group,bytes+0x30,8);memcpy(&upper,bytes+0x38,4);
    memcpy(&penalty,bytes+0x3c,8);memcpy(&advantage,bytes+0x44,8);memcpy(&amulet,bytes+0x4c,8);
    memcpy(speed,bytes+0x54,sizeof speed);memcpy(&warning,bytes+0x70,8);
    for(int i=0;i<10;++i) {
        const LOPWeightStock *stock=&lop_weight_stock[i];
        if(!index || !group || !penalty || !advantage || !amulet ||
           index!=names->index[i] || group!=names->group[i/5] || penalty!=names->penalty[i] ||
           advantage!=names->advantage[stock->advantage] || amulet!=names->amulet[stock->amulet] ||
           warning!=names->warning[stock->warning] || upper!=stock->upper ||
           memcmp(speed,stock->speed,sizeof speed)) continue;
        // Native selects the smallest strictly greater upper threshold,
        // otherwise the family's last row. At the exact boundary use next.
        int expected=0;
        while(expected<4 && ratio>=lop_weight_stock[expected].upper)++expected;
        return i%5==expected?i:-1;
    }
    return -1;
}

static inline const void *lop_weight_scoped_selection(LOPWeightRead read,const LOPWeightNames *names,
                                                      const void *actual,float ratio,const void *normal,
                                                      bool ordinary,LOPOwnerFence owner) {
    if(!ordinary || !owner.current || !lop_owner_current(owner))return actual;
    int i=lop_weight_match_row(read,names,actual,ratio);
    if(i<2 || i>4 || !lop_owner_current(owner) ||
       lop_weight_match_row(read,names,normal,.45f)!=1 || !lop_owner_current(owner))
        return actual;
    return normal;
}

// Native ApplyWeightPenalty copies the seven row speeds into four arrays
// of FLInputAxisSpeedMapping (16 bytes, MaxSpeed +4). The current mapped
// values, not cached selected-row names, establish actual applied movement.
// Direction arrays: F/S/F/B. Each [zero,walk,run,sprint].
typedef struct { uintptr_t data; int32_t count,capacity; } LOPWeightArray;
static inline bool lop_weight_movement_matches(LOPWeightRead read,const void *movement,int row,
                                                LOPOwnerFence owner) {
    static const size_t offsets[]={0xbf8,0xc08,0xc18,0xc28};
    static const unsigned dir[]={0,1,0,2};
    if(row<0 || row>=10 || !owner.current)return false;
    const int32_t *speed=lop_weight_stock[row].speed;
    for(unsigned a=0;a<4;++a) {
        LOPWeightArray first,last;
        float values[4][4];
        if(!lop_owner_current(owner) ||
           !lop_weight_read_at(read,movement,offsets[a],&first,sizeof first) ||
           !first.data || first.count!=4 || first.capacity<4 || first.capacity>1024 ||
           !lop_weight_read_at(read,(const void*)first.data,0,values,sizeof values) ||
           !lop_weight_read_at(read,movement,offsets[a],&last,sizeof last) ||
           memcmp(&first,&last,sizeof first) || !lop_owner_current(owner))return false;
        float expected[]={0.f,(float)speed[dir[a]],(float)speed[dir[a]+3],(float)speed[6]};
        for(unsigned k=0;k<4;++k)
            if(!isfinite(values[k][0]) || values[k][1]!=expected[k] ||
               !isfinite(values[k][2]) || !isfinite(values[k][3]))return false;
    }
    return lop_owner_current(owner);
}
static inline bool lop_weight_applied_matches(LOPWeightRead read,LOPWeightApplied applied,
                                               const LOPWeightNames *names,const void *movement,
                                               void *abnormal,int row,bool ordinary,LOPOwnerFence owner) {
    if(!applied || !names || !abnormal || !lop_weight_movement_matches(read,movement,row,owner))return false;
    // Actual abnormal membership, not the pawn's cached FName fields
    // (those are set before PutOnByPayload). Never confuse a light buff
    // or another family's penalty with the normal applied row.
    for(int i=0;i<10;++i) {
        if(!names->penalty[i] || !lop_owner_current(owner) ||
           applied(abnormal,&names->penalty[i])!=(i==row) ||
           !lop_owner_current(owner))return false;
    }
    if(ordinary) {
        if(!names->extra_penalty || !lop_owner_current(owner) ||
           applied(abnormal,&names->extra_penalty))return false;
        for(int i=0;i<5;++i)
            if(!names->advantage[i] || !lop_owner_current(owner) ||
               applied(abnormal,&names->advantage[i]))return false;
        for(int i=0;i<2;++i)
            if(!names->amulet[i] || !lop_owner_current(owner) ||
               applied(abnormal,&names->amulet[i]))return false;
    }
    return lop_owner_current(owner);
}

// Same bounded explicit native recompute transaction used for enable and
// restore, including owner checks after the actual call. Unknown is never
// retried here. Caller retains possible ownership if readback fails.
typedef void (*LOPWeightRecompute)(void *);
typedef bool (*LOPWeightConfirm)(void *,int);
static inline bool lop_weight_recompute_once(LOPOwnerFence owner,void *ctx,
                                              LOPWeightRecompute recompute,
                                              LOPWeightConfirm confirm,int row) {
    if(!owner.current || !recompute || !confirm || !lop_owner_current(owner))return false;
    recompute(ctx);
    return lop_owner_current(owner)&&confirm(ctx,row)&&lop_owner_current(owner);
}

// Lifecycle retirement is separate from a gameplay policy admission. A
// temporarily missing/dead owner is not a stale serial or permission to
// mutate. Only a qualified living cleanup may recompute once.
typedef enum { LOP_WEIGHT_CLEAN, LOP_WEIGHT_CLEANUP_PENDING, LOP_WEIGHT_UNKNOWN } LOPWeightCleanupResult;
typedef bool (*LOPWeightCleanupConfirm)(void *,int,bool);
static inline LOPWeightCleanupResult lop_weight_cleanup_once(
    bool both_exact_serials_stale,bool same_living_owner,int native_row,bool ordinary,
    LOPOwnerFence owner,void *ctx,LOPWeightRecompute recompute,LOPWeightCleanupConfirm confirm) {
    if(both_exact_serials_stale)return LOP_WEIGHT_CLEAN;
    if(!same_living_owner || !owner.current || !recompute || !confirm ||
       native_row<0 || native_row>=10 || !lop_owner_current(owner))return LOP_WEIGHT_CLEANUP_PENDING;
    if(confirm(ctx,native_row,ordinary) && lop_owner_current(owner))return LOP_WEIGHT_CLEAN;
    if(!ordinary || native_row>4 || !lop_owner_current(owner) ||
       !confirm(ctx,1,true) || !lop_owner_current(owner))return LOP_WEIGHT_CLEANUP_PENDING;
    recompute(ctx); // one actual native call, no retry after uncertain readback
    return lop_owner_current(owner)&&confirm(ctx,native_row,true)&&lop_owner_current(owner)
        ? LOP_WEIGHT_CLEAN : LOP_WEIGHT_UNKNOWN;
}

#if !defined(MGT_LOP_WEIGHT_ADAPTER_FIXTURE) && (defined(__arm64__) || defined(__aarch64__))
enum { LOP_WEIGHT_SELECTOR=0x1580e58, LOP_WEIGHT_UPDATE=0x1578fa4, LOP_WEIGHT_GAMEPLAY_LR=0x1578fc8 };
typedef struct {
    LOPExecutionScope scope;
    LOPEventBinding binding;
    void *movement,*abnormal,*act,*gear;
    uint64_t movement_id,abnormal_id,act_id,gear_id;
    bool lease,cleanup;
    uint64_t cleanup_generation;
} LOPWeightScope;
typedef struct {
    LOPEventBinding binding;
    uint64_t movement_id,abnormal_id,act_id,gear_id;
    bool armed,may_own,unknown,pending,awaiting_ready;
} LOPWeightOwnership;
static LOPWeightOwnership lop_weight_owner;
static uintptr_t lop_weight_image;
static bool lop_weight_installed,lop_weight_busy;
static uint64_t lop_weight_cleanup_generation; // invalidates reentrant cleanup, never a lease token
static LOPWeightNames lop_weight_names;
static bool lop_weight_names_ready;
__attribute__((used)) static uintptr_t lop_weight_resume;

static inline uintptr_t lop_weight_bound_image(void) {
    return resident_image && (!lop_weight_image || lop_weight_image==resident_image)?resident_image:0;
}
static bool lop_weight_name(uint64_t *out,const char *name) {
    uintptr_t image=lop_weight_bound_image();
    if(!image)return false;
    *out=0;
    // Existing loaded asset names only (FNAME_Find, not an insertion).
    ((void (*)(uint64_t *,const char *,uint32_t))(image+0x1c40c60))(out,name,0);
    return *out!=0;
}
static bool lop_weight_load_names(void) {
    if(lop_weight_names_ready)return true;
    LOPWeightNames names={0};
    static const char *indices[]={"1","2","3","4","5","6","7","8","9","10"};
    static const char *penalties[]={"weight_overcome_I","weight_overcome_II","weight_overcome_III","weight_overcome_IV","weight_overcome_V",
        "weight_overcome_L1_I","weight_overcome_L1_II","weight_overcome_L1_III","weight_overcome_L1_IV","weight_overcome_L1_V"};
    static const char *advantages[]={"weight_advantage_I","weight_advantage_II","weight_advantage_III","weight_advantage_IV","weight_advantage_V"};
    if(!lop_weight_name(&names.group[0],"Default") || !lop_weight_name(&names.group[1],"Decrease_L1") ||
       !lop_weight_name(&names.extra_penalty,"weight_overcome_VI") ||
       !lop_weight_name(&names.amulet[0],"AC_weight_no_atk_up") || !lop_weight_name(&names.amulet[1],"AC_weight_atk_up") ||
       !lop_weight_name(&names.warning[1],"WeightOvercomeI") || !lop_weight_name(&names.warning[3],"WeightOvercomeIII") ||
       !lop_weight_name(&names.warning[4],"WeightOvercomeIV") || !lop_weight_name(&names.warning[5],"WeightOvercomeV")) return false;
    for(unsigned i=0;i<10;++i)
        if(!lop_weight_name(&names.index[i],indices[i]) || !lop_weight_name(&names.penalty[i],penalties[i]))return false;
    for(unsigned i=0;i<5;++i)if(!lop_weight_name(&names.advantage[i],advantages[i]))return false;
    lop_weight_names=names;lop_weight_names_ready=true;return true;
}
static bool lop_weight_component(void *player,void *component,uintptr_t cls,uint64_t *id) {
    void *owner=NULL;uint32_t flags=0;
    if(!(cls==0x17ea3c8?lop_stock_act_manager(player,component):lop_structural_class(&api,component,cls)) ||
       !lop_weight_read_at(readSelf,component,LOP_STAT_COMPONENT_FLAGS_OFFSET,&flags,sizeof flags) ||
       !lop_weight_read_at(readSelf,component,LOP_STAT_COMPONENT_OWNER_OFFSET,&owner,sizeof owner) ||
       owner!=player || (flags&((1u<<24)|(1u<<25)))!=(1u<<24))return false;
    *id=mgt_unreal_identity(&api.ue,component);return *id!=0;
}
static bool lop_weight_native_components(void *player,LOPWeightScope *scope) {
    uintptr_t image=lop_weight_bound_image();
    if(!image || !player)return false;
    void *move=((void *(*)(void *))(image+0x1301cc4))(player);
    void *abnormal=NULL,*act=((void *(*)(void *))(image+0x12eec20))(player);
    // Same actual system-local PC used by the native equipment mass getter.
    void *system=((void *(*)(void))(image+0x16e2d50))();
    MGTUnrealWeakObject local={-1,0};
    if(!lop_weight_read_at(readSelf,system,0x1c,&local,sizeof local) ||
       local.index<0 || !local.serial || api.ue.weak_get(&local)!=player ||
       ((void *(*)(void *))(image+0x1329688))(player)!=scope->scope.stat_owner.component ||
       !lop_weight_read_at(readSelf,player,0x8c8,&abnormal,sizeof abnormal) ||
       !lop_weight_component(player,move,0x182befc,&scope->movement_id) ||
       !lop_weight_component(player,abnormal,0x17affa4,&scope->abnormal_id) ||
       !lop_weight_component(player,act,0x17ea3c8,&scope->act_id))return false;
    void *item_system=((void *(*)(void))(image+0x16e24e4))(),*gear=NULL;
    if(!lop_structural_class(&api,item_system,0x18ed748) ||
       !lop_weight_read_at(readSelf,item_system,0x188,&gear,sizeof gear) ||
       !lop_structural_class(&api,gear,0x1960cb0))return false;
    scope->gear_id=mgt_unreal_identity(&api.ue,gear);
    if(!scope->gear_id)return false;
    scope->movement=move;scope->abnormal=abnormal;scope->act=act;scope->gear=gear;return true;
}
static bool lop_weight_cleanup_fence(const LOPWeightScope *scope) {
    // This is a local structural cleanup witness, not a fabricated session
    // or generation. It can only retire previously owned same-actor state.
    if(!scope->cleanup || scope->lease || process_tainted || !MGT_MAILBOX_ON_GAME_THREAD() ||
       !lop_weight_owner.pending || !lop_weight_owner.may_own || lop_weight_owner.armed ||
       lop_weight_owner.unknown || scope->cleanup_generation!=lop_weight_cleanup_generation ||
       scope->scope.player_identity!=lop_weight_owner.binding.pawn ||
       scope->movement_id!=lop_weight_owner.movement_id ||
       scope->abnormal_id!=lop_weight_owner.abnormal_id)return false;
    void *world=mgt_unreal_world(&api.ue);
    void *player=mgt_unreal_player(&api.ue,world,api.stats.player_class);
    if(world!=scope->scope.world || mgt_unreal_identity(&api.ue,world)!=scope->scope.world_identity ||
       player!=scope->scope.player || mgt_unreal_identity(&api.ue,player)!=scope->scope.player_identity)return false;
    void *data=lop_current_data_candidate(&api,player);
    LOPStatsOwner actual;
    if(!data || data!=scope->scope.data || !lop_current_stat_owner(&api,player,data,&actual) ||
       mgt_unreal_identity(&api.ue,lop_combat_pointer(data,LOP_GAME_DATA_SAVE_OFFSET))!=scope->scope.save_identity ||
       actual.component!=scope->scope.stat_owner.component || actual.list!=scope->scope.stat_owner.list ||
       mgt_unreal_identity(&api.ue,actual.component)!=scope->scope.component_identity ||
       mgt_unreal_identity(&api.ue,actual.list)!=scope->scope.list_identity)return false;
    return scope->cleanup_generation==lop_weight_cleanup_generation && lop_weight_owner.pending &&
        lop_weight_owner.may_own && !lop_weight_owner.armed && !lop_weight_owner.unknown && !process_tainted;
}
static bool lop_weight_scope_binding_current(const LOPWeightScope *scope) {
    if(scope->cleanup)return lop_weight_cleanup_fence(scope);
    return lop_event_binding_current(scope->binding) &&
        (!scope->lease || lop_stat_lease_flags_current(scope->binding.epoch)) &&
        lop_scope_current((void*)&scope->scope) && lop_event_binding_current(scope->binding) &&
        (!scope->lease || lop_stat_lease_flags_current(scope->binding.epoch));
}
static bool lop_weight_scope_current(void *raw) {
    LOPWeightScope *scope=raw;
    LOPWeightScope next=*scope;
    return lop_weight_scope_binding_current(scope) &&
        lop_weight_native_components(scope->scope.player,&next) &&
        next.movement==scope->movement && next.abnormal==scope->abnormal &&
        next.act==scope->act && next.gear==scope->gear &&
        next.movement_id==scope->movement_id && next.abnormal_id==scope->abnormal_id &&
        next.act_id==scope->act_id && next.gear_id==scope->gear_id &&
        lop_weight_scope_binding_current(scope);
}
static bool lop_weight_capture(void *actor,bool lease,LOPWeightScope *scope) {
    if(!MGT_MAILBOX_ON_GAME_THREAD() || !scope || process_tainted || !session.token)return false;
    LOPEventBinding binding=lop_event_binding;
    if(!lop_event_binding_current(binding) || (lease&&!lop_stat_lease_current(binding.epoch)))return false;
    void *world=mgt_unreal_world(&api.ue);
    void *player=mgt_unreal_player(&api.ue,world,api.stats.player_class);
    if(!player || (actor&&actor!=player))return false;
    void *data=lop_current_data_candidate(&api,player);
    LOPScene scene={.world=world,.player=player,.data=data};
    *scope=(LOPWeightScope){.scope=lop_scope(&api,&session,&scene),.binding=binding,.lease=lease};
    return lop_scope_stats(&scope->scope) && lop_weight_native_components(player,scope) &&
        lop_weight_scope_current(scope);
}
// Genuine local living ready can prove cleanup even when the original
// lease has been retired. The mutation domain is exact actor + both
// originally affected component weak identities, not the old save or a
// stale action token. All current stat/gear/component structure is verified
// afresh and fenced throughout the one restore call.
static bool lop_weight_capture_cleanup(void *actor,LOPWeightScope *scope) {
    if(!scope || !actor || !MGT_MAILBOX_ON_GAME_THREAD() || process_tainted ||
       !lop_weight_owner.pending || !lop_weight_owner.may_own || lop_weight_owner.armed ||
       lop_weight_owner.unknown)return false;
    void *world=mgt_unreal_world(&api.ue);
    void *player=mgt_unreal_player(&api.ue,world,api.stats.player_class);
    if(actor!=player)return false;
    uint64_t pawn=mgt_unreal_identity(&api.ue,player),world_id=mgt_unreal_identity(&api.ue,world);
    if(!pawn || pawn!=lop_weight_owner.binding.pawn || !world_id)return false;
    void *data=lop_current_data_candidate(&api,player);
    LOPStatsOwner actual;
    if(!data || !lop_current_stat_owner(&api,player,data,&actual))return false;
    uint64_t save=mgt_unreal_identity(&api.ue,lop_combat_pointer(data,LOP_GAME_DATA_SAVE_OFFSET));
    uint64_t component=mgt_unreal_identity(&api.ue,actual.component),list=mgt_unreal_identity(&api.ue,actual.list);
    if(!save || !component || !list)return false;
    *scope=(LOPWeightScope){.scope={.api=&api,.world=world,.player=player,.data=data,
        .world_identity=world_id,.player_identity=pawn,.save_identity=save,.stat_owner=actual,
        .component_identity=component,.list_identity=list},
        .cleanup=true,.cleanup_generation=lop_weight_cleanup_generation};
    return lop_weight_native_components(player,scope) && lop_weight_scope_current(scope);
}
// UE FWeakObjectPtr::IsStale(bool including pending kill,bool threadsafe).
// With threadsafe=true native code returns before checking pending-kill
// flags, after bounds/serial comparison. A null Get() alone is not proof.
static bool lop_weight_exact_serial_stale(uint64_t identity) {
    uintptr_t image=lop_weight_bound_image();
    if(!image || !identity || !MGT_MAILBOX_ON_GAME_THREAD() || !mgt_unreal_running(&api.ue) ||
       *api.ue.collecting)return false;
    MGTUnrealWeakObject weak={(int32_t)(uint32_t)identity,(int32_t)(identity>>32)};
    return weak.index>=0 && weak.serial>0 &&
        ((bool (*)(const MGTUnrealWeakObject *,bool,bool))(image+0x1e3fd10))(&weak,false,true);
}
static bool lop_weight_both_serials_stale(void) {
    return lop_weight_exact_serial_stale(lop_weight_owner.movement_id) &&
        lop_weight_exact_serial_stale(lop_weight_owner.abnormal_id);
}
static bool lop_weight_ordinary(LOPWeightScope *scope) {
    uintptr_t image=lop_weight_bound_image();
    // Weight_Override, Decrease_L1, native weight advantage and amulet
    // advantage are precisely the special branches in the stock methods.
    const uintptr_t states[]={0x6615528,0x66153b8,0x66153c0,0x66153c8};
    if(!image)return false;
    for(unsigned i=0;i<sizeof states/sizeof states[0];++i) {
        uint64_t name=0;
        if(!lop_weight_scope_current(scope) || !readSelf(image+states[i],&name,sizeof name) || !name ||
           ((bool (*)(void *,uint64_t))(image+0x124729c))(scope->act,name))return false;
    }
    return lop_weight_scope_current(scope);
}
static bool lop_weight_same_owner(LOPWeightScope *scope) {
    return !memcmp(&scope->binding,&lop_weight_owner.binding,sizeof scope->binding) &&
        scope->movement_id==lop_weight_owner.movement_id && scope->abnormal_id==lop_weight_owner.abnormal_id &&
        scope->act_id==lop_weight_owner.act_id && scope->gear_id==lop_weight_owner.gear_id;
}
static bool lop_weight_applied_native(void *abnormal,const uint64_t *name) {
    uintptr_t image=lop_weight_bound_image();
    return image&&((bool (*)(void *,const uint64_t *))(image+0x124c2bc))(abnormal,name);
}
static bool lop_weight_readback(LOPWeightScope *scope,int row,bool ordinary) {
    return lop_weight_applied_matches(readSelf,lop_weight_applied_native,&lop_weight_names,
        scope->movement,scope->abnormal,row,ordinary,(LOPOwnerFence){lop_weight_scope_current,scope});
}
__attribute__((used,naked,noinline)) static void *lop_weight_trampoline(void *actor,float ratio) {
    __asm__ volatile(".long 0x6dbd23e9\n" ".long 0xa9014ff4\n" ".long 0xa9027bfd\n" ".long 0x910083fd\n"
                     "adrp x16, _lop_weight_resume@PAGE\n" "ldr x16, [x16, _lop_weight_resume@PAGEOFF]\n" "br x16\n");
}
static inline bool lop_weight_hook_ready(void) {
    return lop_weight_installed && lop_weight_image && lop_weight_bound_image() && !process_tainted;
}
static const void *lop_weight_actual(LOPWeightScope *scope,float *ratio) {
    uintptr_t image=lop_weight_bound_image();
    if(!lop_weight_hook_ready() || !lop_weight_scope_current(scope))return NULL;
    *ratio=((float (*)(void *))(image+0x13348e8))(scope->scope.player);
    if(!isfinite(*ratio) || *ratio<0 || *ratio>10.f || !lop_weight_scope_current(scope))return NULL;
    return lop_weight_trampoline(scope->scope.player,*ratio);
}
__attribute__((used,noinline)) static void *lop_weight_entry(void *actor,float ratio) {
    uintptr_t lr=(uintptr_t)__builtin_return_address(0);
    void *actual=lop_weight_trampoline(actor,ratio);
    // One native actual lookup; an independent normal-row lookup only for
    // positively heavy current ordinary local gameplay.
    if(!MGT_MAILBOX_ON_GAME_THREAD() || !lop_weight_hook_ready() || !lop_weight_owner.armed ||
       lop_weight_owner.unknown || lr!=lop_weight_image+LOP_WEIGHT_GAMEPLAY_LR)return actual;
    LOPWeightScope scope;
    if(!lop_weight_capture(actor,true,&scope) || !lop_weight_same_owner(&scope) ||
       !lop_weight_ordinary(&scope) || !lop_weight_load_names())return actual;
    int row=lop_weight_match_row(readSelf,&lop_weight_names,actual,ratio);
    if(row<2 || row>4)return actual;
    const void *normal=lop_weight_trampoline(actor,.45f);
    const void *chosen=lop_weight_scoped_selection(readSelf,&lop_weight_names,actual,ratio,normal,
        lop_weight_ordinary(&scope),(LOPOwnerFence){lop_weight_scope_current,&scope});
    if(chosen!=actual && lop_weight_same_owner(&scope) && lop_weight_owner.armed &&
       lop_stat_lease_current(scope.binding.epoch)) {
        // The native caller owns application; only the later explicit
        // readback can claim actual effect. Preserve possible ownership.
        lop_weight_owner.may_own=true;
        return (void*)chosen;
    }
    return actual;
}
static void lop_weight_uncertain(void) {
    lop_weight_owner.unknown=true;lop_weight_owner.armed=false;
    atomic_store(&lop_stat_effects,0);atomic_store(&lop_stat_desired,0);
    process_tainted=1;
    if(active_lease.slot)(void)mgt_mailbox_poison(active_lease.slot,active_lease.hi,active_lease.lo);
    lop_event_request();
}
static void lop_weight_recompute(void *raw) {
    LOPWeightScope *scope=raw;
    ((void (*)(void *))(lop_weight_image+LOP_WEIGHT_UPDATE))(scope->scope.player);
}
static bool lop_weight_confirm(void *raw,int row) {return lop_weight_readback(raw,row,true);}
static bool lop_weight_apply_row(LOPWeightScope *scope,int row) {
    lop_weight_busy=true;
    bool confirmed=lop_weight_recompute_once((LOPOwnerFence){lop_weight_scope_current,scope},
                                             scope,lop_weight_recompute,lop_weight_confirm,row);
    lop_weight_busy=false;
    return confirmed;
}
static bool lop_weight_cleanup_pending(void) {return lop_weight_owner.pending;}
static bool lop_weight_cleanup_confirm(void *raw,int row,bool ordinary) {
    return lop_weight_readback(raw,row,ordinary);
}
// Never restore on a death/map-preload callback or clear ownership midway
// through an enclosing OnUpdateWeightPenalty still applying its row. The
// genuine next-tick ready callback (or a separate explicit clean disable)
// establishes the next safe observation. Repeated reset signals only
// invalidate an in-flight cleanup; they do not launch retries.
static bool lop_weight_disarm(bool awaiting_ready) {
    lop_weight_owner.armed=false;
    ++lop_weight_cleanup_generation;
    if(lop_weight_owner.unknown)return false;
    if(!lop_weight_owner.may_own){lop_weight_owner=(LOPWeightOwnership){0};return true;}
    lop_weight_owner.pending=true;
    if(awaiting_ready)lop_weight_owner.awaiting_ready=true;
    return true;
}
static bool lop_weight_suspend(void) {return lop_weight_disarm(true);}
static LOPWeightCleanupResult lop_weight_try_cleanup(void *actor,bool genuine_ready) {
    if(lop_weight_owner.unknown || lop_weight_busy)return LOP_WEIGHT_UNKNOWN;
    if(!lop_weight_owner.may_own){lop_weight_owner=(LOPWeightOwnership){0};return LOP_WEIGHT_CLEAN;}
    if(!lop_weight_owner.pending || lop_weight_owner.armed)return LOP_WEIGHT_CLEANUP_PENDING;
    uint64_t generation=lop_weight_cleanup_generation;
    if(lop_weight_both_serials_stale() && generation==lop_weight_cleanup_generation) {
        lop_weight_owner=(LOPWeightOwnership){0};return LOP_WEIGHT_CLEAN;
    }
    // A mere living marker during a pre-load/same-pawn replacement is
    // insufficient. Only genuine ready clears a lifecycle wait. Explicit
    // disable/close may distinguish exact stale retirement but may not
    // perform a restoration until that barrier has ended.
    if(lop_weight_owner.awaiting_ready && !genuine_ready)return LOP_WEIGHT_CLEANUP_PENDING;
    LOPWeightScope scope;float ratio=NAN;
    if(!lop_weight_capture_cleanup(actor,&scope))return LOP_WEIGHT_CLEANUP_PENDING;
    if(genuine_ready)lop_weight_owner.awaiting_ready=false;
    const void *actual=lop_weight_actual(&scope,&ratio);
    int row=lop_weight_match_row(readSelf,&lop_weight_names,actual,ratio);
    bool ordinary=lop_weight_ordinary(&scope);
    lop_weight_busy=true;
    LOPWeightCleanupResult result=lop_weight_cleanup_once(false,true,row,ordinary,
        (LOPOwnerFence){lop_weight_scope_current,&scope},&scope,lop_weight_recompute,lop_weight_cleanup_confirm);
    lop_weight_busy=false;
    if(result==LOP_WEIGHT_CLEAN)lop_weight_owner=(LOPWeightOwnership){0};
    else if(result==LOP_WEIGHT_UNKNOWN)lop_weight_uncertain();
    return result;
}
// Called only from the completed native genuine post-init ready event, not
// from ordinary reads, old marker guesses, or a periodic callback.
static bool lop_weight_resume_cleanup(void *genuine_actor) {
    if(!lop_weight_owner.pending)return !lop_weight_owner.unknown;
    return lop_weight_try_cleanup(genuine_actor,true)==LOP_WEIGHT_CLEAN;
}
// Explicit Disable/lease close is strict: a known pending/hidden/partially
// replaced owner is not a confirmed restoration, but neither is it an
// ambiguous attempted native write. Preserve separate cleanup evidence.
static LOPWeightCleanupResult lop_weight_restore_result(void) {
    if(!lop_weight_disarm(false) || lop_weight_busy)return LOP_WEIGHT_UNKNOWN;
    if(!lop_weight_owner.pending)return LOP_WEIGHT_CLEAN;
    void *actor=mgt_unreal_player(&api.ue,mgt_unreal_world(&api.ue),api.stats.player_class);
    return lop_weight_try_cleanup(actor,false);
}
static inline bool lop_weight_restore(void) {
    return lop_weight_restore_result()==LOP_WEIGHT_CLEAN;
}
static int lop_weight_apply(bool enabled,uint64_t token) {
    if(!enabled) {
        LOPWeightCleanupResult result=lop_weight_restore_result();
        if(result==LOP_WEIGHT_CLEAN)return 0;
        if(result==LOP_WEIGHT_CLEANUP_PENDING)return LOP_WEIGHT_PENDING;
        lop_weight_uncertain();return LOP_UNCONFIRMED;
    }
    if(!lop_weight_hook_ready() || lop_weight_busy || lop_weight_owner.unknown || lop_weight_owner.pending)return LOP_NOT_READY;
    LOPWeightScope scope;float ratio=NAN;
    if(!lop_weight_capture(NULL,true,&scope) || scope.binding.token!=token ||
       !lop_weight_ordinary(&scope))return LOP_NOT_READY;
    if(lop_weight_owner.may_own && !lop_weight_same_owner(&scope))return LOP_CHANGED;
    const void *actual=lop_weight_actual(&scope,&ratio);
    if(!actual || !lop_weight_load_names())return LOP_NOT_READY;
    int row=lop_weight_match_row(readSelf,&lop_weight_names,actual,ratio);
    if(row<0 || row>4)return LOP_NOT_READY;
    bool prior=lop_weight_owner.may_own&&lop_weight_same_owner(&scope);
    if(prior&&row>=2&&lop_weight_readback(&scope,1,true)) {
        lop_weight_owner.armed=true;return 0;
    }
    if(!lop_weight_readback(&scope,row,true))return LOP_NOT_READY;
    lop_weight_owner=(LOPWeightOwnership){.binding=scope.binding,.movement_id=scope.movement_id,
        .abnormal_id=scope.abnormal_id,.act_id=scope.act_id,.gear_id=scope.gear_id,.armed=true};
    // Naturally light/normal stays exactly native; arm only for a future
    // positively heavy same-owner gameplay update, without a redundant write.
    if(row<2)return 0;
    const void *normal=lop_weight_trampoline(scope.scope.player,.45f);
    if(lop_weight_match_row(readSelf,&lop_weight_names,normal,.45f)!=1 ||
       !lop_weight_scope_current(&scope) || !lop_stat_lease_current(scope.binding.epoch)) {
        lop_weight_owner=(LOPWeightOwnership){0};return LOP_NOT_READY;
    }
    if(!lop_weight_apply_row(&scope,1) || !lop_weight_owner.may_own) {
        lop_weight_uncertain();return LOP_UNCONFIRMED;
    }
    return 0;
}
// Read-only active proof; merely armed on a naturally normal loadout is not
// a claim that any penalty or movement value was modified.
static inline bool lop_weight_observe(bool *active) {
    if(!active)return false;
    *active=false;
    if(lop_weight_owner.unknown)return false;
    if(!lop_weight_owner.armed)return !lop_weight_owner.may_own;
    LOPWeightScope scope;float ratio=NAN;
    if(!lop_weight_capture(NULL,true,&scope)||!lop_weight_same_owner(&scope))return false;
    const void *actual=lop_weight_actual(&scope,&ratio);
    int row=lop_weight_match_row(readSelf,&lop_weight_names,actual,ratio);
    bool ordinary=lop_weight_ordinary(&scope);
    if(row<0)return false;
    if(ordinary&&row>=2&&row<=4&&lop_weight_owner.may_own&&lop_weight_readback(&scope,1,true)) {
        *active=true;return true;
    }
    // Naturally light, normal or special native gameplay remains known
    // passthrough only if the actual native readback corroborates this.
    return lop_weight_readback(&scope,row,ordinary);
}
static inline bool lop_weight_active(void) {
    bool active=false;
    return lop_weight_observe(&active)&&active;
}
static inline bool lop_weight_may_be_owned(void) {
    return lop_weight_owner.armed||lop_weight_owner.may_own||lop_weight_owner.unknown||lop_weight_owner.pending;
}
__attribute__((used)) static int lop_install_weight_entry(uintptr_t image,uint64_t deadline) {
    if(!MGT_MAILBOX_ON_GAME_THREAD() || !image || image!=resident_image ||
       (lop_weight_image&&lop_weight_image!=image))return INSTALL_FAILURE;
    uint32_t call;
    if(!readSelf(image+0x1578fc4,&call,sizeof call)||call!=UINT32_C(0x94001fa5))return INSTALL_RESTART_REQUIRED;
    if(lop_weight_installed) {
        uint8_t expected[16],observed[16];
        mgtArm64AbsoluteJump(expected,(uintptr_t)lop_weight_entry);
        return readSelf(image+LOP_WEIGHT_SELECTOR,observed,sizeof observed)&&!memcmp(expected,observed,sizeof observed)?0:INSTALL_RESTART_REQUIRED;
    }
    const uint32_t words[]={UINT32_C(0x6dbd23e9),UINT32_C(0xa9014ff4),UINT32_C(0xa9027bfd),UINT32_C(0x910083fd)};
    uint8_t original[16];memcpy(original,words,sizeof original);
    lop_weight_image=image;
    int result=lop_install_pinned_entry(image+LOP_WEIGHT_SELECTOR,original,(uintptr_t)lop_weight_entry,&lop_weight_resume,deadline);
    if(!result)lop_weight_installed=true;
    return result;
}
#endif
#endif
