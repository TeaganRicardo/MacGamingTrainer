#ifndef MGT_LOP_GRINDSTONE_HOOKS_H
#define MGT_LOP_GRINDSTONE_HOOKS_H
#include "LiesOfPOwnerFence.h"
#include <stdint.h>
#include <stddef.h>
#include <string.h>

// Exact special-grindstone charge only. Native original approval/effect/
// animation and native high-level debit routine always run; only the known
// lower void branch whose sole effect is decrementing the linked unit charge
// can return unchanged. No new timer, generic complex-item mode or refill.
enum { LOP_GRINDSTONE_BIT=1u<<22, LOP_GRINDSTONE_CONSUME_RVA=0x137070c,
       LOP_GRINDSTONE_HIGH_RETURN=0x1625518, LOP_GRINDSTONE_LOW_RETURN=0x162476c,
       LOP_GRINDSTONE_DIRECT_RETURN=0x1624e44, LOP_GRINDSTONE_ANIM_RETURN=0x13ed8a0 };
static inline bool lop_grindstone_ordinary_approval(uintptr_t image,uintptr_t lr,bool notify_ui){
    return image&&lr>=image&&
       ((lr-image==LOP_GRINDSTONE_DIRECT_RETURN&&notify_ui)||
        (lr-image==LOP_GRINDSTONE_ANIM_RETURN&&!notify_ui));
}
#define LOP_GRINDSTONE_MAIN_CODE "Consume_Buff_sharpness_recovery"
typedef struct {const char *code,*skill,*buff;} LOPGrindstoneRule;
// Exact stock ItemInfo SHA b87c37d5f3746d45818c7b8a6fbc6c9518bc74d8c743a9538e73ce1fea41382b
// and CommonConstantInfo row112 unique_grinder_main_item (not generic group2).
static const LOPGrindstoneRule lop_grindstone_rules[]={
    {"Grinder_Unit_01","UseItem_Grinder_Buff_ST1","G_enchant_fire_attack"},
    {"Grinder_Unit_02","UseItem_Grinder_Buff_ST2","G_enchant_elec_attack"},
    {"Grinder_Unit_03","UseItem_Grinder_Buff_ST3","G_enchant_acid_attack"},
    {"Grinder_Unit_04","UseItem_Grinder_Buff_ST4","G_enchant_guard_boost"},
    {"Grinder_Unit_05","UseItem_Grinder_Buff_ST5","G_enchant_destruction_boost"},
    {"Grinder_Unit_06","UseItem_Grinder_Buff_ST7","G_enchant_critical_boost"},
    {"Grinder_Unit_07","UseItem_Grinder_Buff_ST6","G_enchant_frenzy_point_up"},
    {"Grinder_Unit_08","UseItem_Grinder_Buff_ST8","G_enchant_tough_restore_decrease"},
    {"DLC_Grinder_Unit_01","UseItem_Grinder_Buff_ST9","G_enchant_swing_boost"},
    {"DLC_Grinder_Unit_02","UseItem_Grinder_Buff_ST10","G_echant_thrust_boost"}
};
_Static_assert(sizeof lop_grindstone_rules/sizeof *lop_grindstone_rules==10,"exact stock equipped grinder units");
typedef struct {
    void *system,*main,*unit;
    const LOPGrindstoneRule *rule;
    int32_t held,cap;
    bool reciprocal,equipped,owned,stock,ordinary,use_main,altered;
} LOPGrindstonePair;
static inline bool lop_grindstone_pair_valid(LOPGrindstonePair p){
    bool known=false;
    for(size_t i=0;i<sizeof lop_grindstone_rules/sizeof *lop_grindstone_rules;++i)
        known|=p.rule==&lop_grindstone_rules[i];
    return p.system&&p.main&&p.unit&&p.main!=p.unit&&known&&p.held>0&&p.cap>=p.held&&p.cap<=5&&
       p.reciprocal&&p.equipped&&p.owned&&p.stock&&p.ordinary&&!p.use_main&&!p.altered;
}
typedef struct {
    LOPGrindstonePair pair;
    uint64_t generation;
    bool attempted;
    bool (*fresh)(void *);
    bool (*final)(void *);
    void *context;
} LOPGrindstoneApproval;
typedef struct {LOPGrindstoneApproval *approval;bool attempted;} LOPGrindstoneDebit;
typedef struct {
    uint64_t generation;
    LOPGrindstoneApproval *approval;
    LOPGrindstoneDebit *debit;
} LOPGrindstoneGate;
typedef struct {
    uint64_t generation;
    LOPGrindstoneApproval *approval;
    LOPGrindstoneDebit *debit;
    bool game_thread;
} LOPGrindstoneGuard;
typedef bool (*LOPGrindstonePrepare)(void *,LOPGrindstoneApproval *);
typedef void (*LOPGrindstoneLowOriginal)(void *,int32_t);
static inline void lop_grindstone_gate_invalidate(LOPGrindstoneGate *g){
    g->approval=NULL;g->debit=NULL;
    if(g->generation<UINT64_MAX)++g->generation;
}
static inline LOPGrindstoneGuard lop_grindstone_gate_begin_approval(LOPGrindstoneGate *g,bool game,bool enabled,
    LOPGrindstoneApproval *a,LOPGrindstonePrepare prepare,void *context){
    LOPGrindstoneGuard prior={0};
    if(!game)return prior;
    prior=(LOPGrindstoneGuard){g->generation,g->approval,g->debit,true};
    // Every nested approval, including an unknown/disabled one, masks BOTH
    // outer witnesses BEFORE any eligibility/native reads.
    g->approval=NULL;g->debit=NULL;
    if(enabled&&prior.generation!=UINT64_MAX&&prepare&&prepare(context,a)&&
       prior.generation==g->generation&&lop_grindstone_pair_valid(a->pair)){
        a->generation=prior.generation;g->approval=a;
    }
    return prior;
}
static inline LOPGrindstoneGuard lop_grindstone_gate_begin_debit(LOPGrindstoneGate *g,bool game,bool enabled,
    LOPGrindstoneDebit *d,uintptr_t image,uintptr_t lr,void *system,void *main,int32_t cost){
    LOPGrindstoneGuard prior={0};
    if(!game)return prior;
    prior=(LOPGrindstoneGuard){g->generation,g->approval,g->debit,true};
    g->debit=NULL; // every high-level call masks any outer low-level witness.
    LOPGrindstoneApproval *a=g->approval;
    if(image&&lr>=image&&lr-image==LOP_GRINDSTONE_HIGH_RETURN&&a&&!a->attempted){
        a->attempted=true; // consume even on mismatch; never borrow a later debit.
        if(enabled&&a->generation==g->generation&&a->pair.system==system&&a->pair.main==main&&cost==1&&
           lop_grindstone_pair_valid(a->pair)){
            *d=(LOPGrindstoneDebit){a,false};g->debit=d;
        }
    }
    return prior;
}
static inline void lop_grindstone_gate_end(LOPGrindstoneGate *g,LOPGrindstoneGuard prior){
    if(!prior.game_thread)return;
    if(prior.generation==g->generation){g->approval=prior.approval;g->debit=prior.debit;}
    else {g->approval=NULL;g->debit=NULL;}
}
static inline void lop_grindstone_low_dispatch(LOPGrindstoneGate *g,bool game,bool enabled,uintptr_t image,
    uintptr_t lr,LOPGrindstoneLowOriginal original,void *main,int32_t cost){
    if(game&&image&&lr>=image&&lr-image==LOP_GRINDSTONE_LOW_RETURN){
        LOPGrindstoneDebit *d=g->debit;
        if(d&&!d->attempted){
            d->attempted=true;LOPGrindstoneApproval *a=d->approval;
            if(enabled&&a&&g->approval==a&&a->generation==g->generation&&a->pair.main==main&&cost==1&&
               lop_grindstone_pair_valid(a->pair)&&a->fresh&&a->final&&a->fresh(a->context)&&
               g->approval==a&&g->debit==d&&a->generation==g->generation&&a->final(a->context)&&
               g->approval==a&&g->debit==d&&a->generation==g->generation)return;
        }
    }
    original(main,cost);
}

#if !defined(MGT_LOP_GRINDSTONE_FIXTURE) && (defined(__arm64__) || defined(__aarch64__))
// Include after ItemHooks, Structural and SelectedItem. Existing ItemHooks
// owns the outer approval and high-level cost entries. Central may wrap every
// invocation in the two stack-only guards below; it never replaces either
// original or introduces a general conditional routing layer.
static LOPGrindstoneGate lop_grindstone_gate={.generation=1};
static atomic_bool lop_grindstone_low_installed;
__attribute__((used)) static uintptr_t lop_grindstone_low_resume;
static inline bool lop_grindstone_hooks_ready(void){
    return atomic_load(&lop_grindstone_low_installed)&&lop_item_debit_hook_ready()&&!process_tainted;
}
static inline bool lop_grindstone_partially_installed(void){return atomic_load(&lop_grindstone_low_installed);}
static inline void lop_grindstone_invalidate(void){lop_grindstone_gate_invalidate(&lop_grindstone_gate);}

typedef enum {LOP_GS_MAIN,LOP_GS_UNIT,LOP_GS_SYSTEM,LOP_GS_INV,LOP_GS_EQUIP,LOP_GS_WEAPON,
    LOP_GS_INSTANCE,LOP_GS_DATA,LOP_GS_ASSET,LOP_GS_BUFF,LOP_GS_N_OBJECTS} LOPGrindstoneObject;
typedef struct {
    LOPGrindstonePair pair;
    void *objects[LOP_GS_N_OBJECTS];
    uint64_t ids[LOP_GS_N_OBJECTS],main_code,unit_code;
    const void *main_common,*unit_common,*main_consume,*unit_consume;
    uint8_t weapon_slot;int32_t main_count;
} LOPGrindstoneObservation;
typedef struct {
    LOPGrindstoneApproval admission;
    LOPStatHookScope stat;
    void *system,*main,*actor;
    LOPGrindstoneObservation admitted;
} LOPGrindstoneNativeApproval;
static inline uint64_t lop_grindstone_identity(void *obj){
    void *cls=NULL;if(!lop_sel_header(obj,&cls))return 0;
    uint64_t id=mgt_unreal_identity(&api.ue,obj);
    return id&&lop_sel_resolve_identity(id)==obj&&api.ue.get_class(obj)==cls?id:0;
}
static inline bool lop_grindstone_current(LOPGrindstoneNativeApproval *s){
    void *cached=NULL;
    return lop_stat_hook_current(&s->stat)&&s->actor==s->stat.scope.player&&
        readSelf(resident_image+0x6302220,&cached,8)&&cached==s->system&&
        lop_item_native_story(&lop_item_native_bindings)&&lop_stat_hook_current(&s->stat);
}
static inline bool lop_grindstone_final(void *p){
    LOPGrindstoneNativeApproval *s=p;
    return lop_stat_effect_current(s->stat.binding,LOP_GRINDSTONE_BIT);
}
// Read the stock row itself and native accessor, not an inferred category.
// Main and ordinary ten special units have distinct exact role/skill/buff
// metadata, and only the unit has the five-charge upper stock limit.
static inline bool lop_grindstone_stock(void *item,bool main,const LOPGrindstoneRule *rule,uint64_t code,
    const void **common_out,const void **consume_out){
    const LOPItemHookBindings *b=&lop_item_native_bindings;
    void *common=NULL,*consume=NULL;uint64_t actual=0,skill=0,buff=0,altered=0;
    uint8_t cat[2]={0},complex[3]={0},quick=0,stack=1,only=0,humanity=1,changed=1,
        unconsumable=0,recharge=0,require_weapon=0,challenge=0,recall=1,stack_use=1,
        force=1,toggle=1,inventory_use=1,helpmate=1,target=1;
    int32_t base=0,limit=0,charge=0,wealth=0;
    const void *(*find_common)(const uint64_t*)=(const void*(*)(const uint64_t*))(resident_image+0x136a020);
    if(!lop_item_field(item,0x38,&common,8)||!common||b->common_info(item)!=common||find_common(&code)!=common||
       !lop_item_field(common,0x28,&actual,8)||actual!=code||
       !lop_item_field(common,0x48,cat,2)||cat[0]!=(main?2:10)||cat[1]!=(main?3:10)||
       !lop_item_field(common,0x12c,&quick,1)||quick!=(main?1:0)||
       !lop_item_field(common,0x134,&stack,1)||stack||
       !lop_item_field(common,0x138,&base,4)||base!=99||
       !lop_item_field(common,0x192,&only,1)||only!=(main?0:1)||
       !lop_item_field(common,0x1a9,&humanity,1)||humanity||
       !lop_item_field(common,0x1aa,&changed,1)||changed||
       !(consume=b->consume_info(item))||!lop_item_field(consume,0x38,&actual,8)||actual!=code||
       !lop_item_field(consume,0x40,complex,3)||complex[0]!=(main?1:2)||complex[1]!=2||complex[2]!=(main?2:0)||
       !lop_item_field(consume,0x44,&skill,8)||!skill||skill!=b->find_name(main?"UseItem_Grinder":rule->skill)||
       !lop_item_field(consume,0x9c,&unconsumable,1)||unconsumable!=(main?1:0)||
       !lop_item_field(consume,0x9d,&recharge,1)||recharge!=1||
       !lop_item_field(consume,0xa0,&charge,4)||charge!=1||
       !lop_item_field(consume,0xa4,&limit,4)||limit!=(main?1:5)||
       !lop_item_field(consume,0xa8,&buff,8)||(main?buff!=0:(!buff||buff!=b->find_name(rule->buff)))||
       !lop_item_field(consume,0xb8,&recall,1)||recall||
       !lop_item_field(consume,0xbc,&wealth,4)||wealth||
       !lop_item_field(consume,0xc0,&stack_use,1)||stack_use||
       !lop_item_field(consume,0xd0,&require_weapon,1)||require_weapon!=1||
       !lop_item_field(consume,0xe8,&force,1)||force||
       !lop_item_field(consume,0xf4,&toggle,1)||toggle||
       !lop_item_field(consume,0xf8,&altered,8)||altered||
       !lop_item_field(consume,0x100,&inventory_use,1)||inventory_use||
       !lop_item_field(consume,0x101,&helpmate,1)||helpmate||
       !lop_item_field(consume,0x102,&target,1)||target||
       !lop_item_field(consume,0x103,&challenge,1)||challenge!=(main?1:0))return false;
    *common_out=common;*consume_out=consume;return true;
}
static inline bool lop_grindstone_owned(void *inventory,void *item,uint64_t code){
    const LOPItemHookBindings *b=&lop_item_native_bindings;
    void *iface=NULL,*vt=NULL,*method=NULL;
    return lop_sel_member(inventory,0x1e8,item)&&b->inventory_has_item(inventory,item)&&
       lop_sel_unique_stack(inventory,item,code)&&lop_item_field(item,0xa0,&iface,8)&&
       (uintptr_t)iface==(uintptr_t)inventory+0x28&&lop_item_field(iface,0,&vt,8)&&
       lop_item_field(vt,0,&method,8)&&method==(void*)(resident_image+0x13624e8);
}
static inline bool lop_grindstone_capture(LOPGrindstoneNativeApproval *s,LOPGrindstoneObservation *o){
    *o=(LOPGrindstoneObservation){0};
    const LOPItemHookBindings *b=&lop_item_native_bindings;
    void *main=s->main,*sys=s->system,*instance=NULL,*inventory=NULL,*equip=NULL,*asset=NULL,*buff=NULL,
         *unit=NULL,*weapon=NULL,*cached=NULL,*vtable=NULL,*method=NULL,*common=NULL;
    MGTUnrealWeakObject weak={-1,0},back={-1,0};
    uint64_t code=0,want=b->find_name(LOP_GRINDSTONE_MAIN_CODE);
    uint8_t use_main=0;
    if(!want||!lop_grindstone_current(s)||!lop_sel_instance(&s->stat,&instance)||
       !lop_sel_native(sys,0x18ed748)||!lop_sel_ptr(sys,0x38,instance)||
       !lop_item_field(sys,0x180,&inventory,8)||!lop_sel_native(inventory,0x18dc1d0)||
       !lop_sel_ptr(inventory,0x20,sys)||!lop_item_field(sys,0x188,&equip,8)||!lop_sel_native(equip,0x1960cb0)||
       !lop_sel_ptr(equip,0x20,sys)||
       !readSelf(resident_image+0x6752898,&asset,8)||!lop_sel_native(asset,0x4909bbc)||
       !readSelf(resident_image+0x6302268,&buff,8)||!lop_sel_native(buff,0x19a36c8)||!lop_sel_ptr(buff,0x38,instance)||
       !lop_sel_native(main,0x18e2cb0)||!lop_grindstone_identity(main)||
       !lop_item_field(main,0,&vtable,8)||!lop_item_field(vtable,0x310,&method,8)||
       method!=(void*)(resident_image+LOP_GRINDSTONE_CONSUME_RVA)||
       !lop_item_field(main,0x38,&common,8)||!lop_item_field(common,0x28,&code,8)||code!=want||
       !lop_grindstone_stock(main,true,NULL,code,&o->main_common,&o->main_consume)||
       !lop_grindstone_owned(inventory,main,code)||!lop_item_field(main,0x60,&use_main,1)||(use_main&1)||
       b->complex_use_main(main)||b->altered_item(main)||
       !lop_item_field(main,0x50,&weak,sizeof weak)||weak.index<0||weak.serial<=0||
       !(unit=api.ue.weak_get(&weak))||unit==main||!lop_sel_native(unit,0x18e2cb0)||!lop_grindstone_identity(unit)||
       b->complex_unit(main)!=unit||!lop_item_field(unit,0x58,&back,sizeof back)||back.index<0||back.serial<=0||
       api.ue.weak_get(&back)!=main||((void*(*)(void*))(resident_image+0x1371838))(unit)!=main||
       b->altered_item(unit)||!lop_item_field(unit,0x38,&common,8)||!lop_item_field(common,0x28,&o->unit_code,8)||
       !o->unit_code)return false;
    o->main_code=code;
    const LOPGrindstoneRule *rule=NULL;
    for(size_t i=0;i<sizeof lop_grindstone_rules/sizeof *lop_grindstone_rules;++i)
       if(b->find_name(lop_grindstone_rules[i].code)==o->unit_code){rule=&lop_grindstone_rules[i];break;}
    if(!rule||!lop_grindstone_stock(unit,false,rule,o->unit_code,&o->unit_common,&o->unit_consume)||
       !lop_grindstone_owned(inventory,unit,o->unit_code))return false;
    // Stock ELEquipSlotType E_GRINDER_UNIT_SLOT=12, E_MONAD_UNIT_SLOT=11.
    // Original CheckItemCanUsed reads first byte of GetChosenWeaponItem's
    // 24-byte value (equipment+178); native weapon slots are 1,2,17.
    void *(*get_equip)(void*,uint8_t)=(void*(*)(void*,uint8_t))(resident_image+0x137c20c);
    if(get_equip(equip,12)!=unit||!lop_item_field(equip,0x178,&o->weapon_slot,1)||
       (o->weapon_slot!=1&&o->weapon_slot!=2&&o->weapon_slot!=17)||
       !(weapon=get_equip(equip,o->weapon_slot))||!lop_sel_native(weapon,0x18e561c)||
       !lop_sel_member(inventory,0x1e8,weapon)||!b->inventory_has_item(inventory,weapon)||
       !lop_item_field(main,0x40,&o->main_count,4)||o->main_count<0||o->main_count>1||
       !lop_item_field(unit,0x40,&o->pair.held,4)||o->pair.held<=0)return false;
    o->objects[LOP_GS_MAIN]=main;o->objects[LOP_GS_UNIT]=unit;o->objects[LOP_GS_SYSTEM]=sys;
    o->objects[LOP_GS_INV]=inventory;o->objects[LOP_GS_EQUIP]=equip;o->objects[LOP_GS_WEAPON]=weapon;
    o->objects[LOP_GS_INSTANCE]=instance;o->objects[LOP_GS_DATA]=s->stat.scope.data;
    o->objects[LOP_GS_ASSET]=asset;o->objects[LOP_GS_BUFF]=buff;
    for(size_t i=0;i<LOP_GS_N_OBJECTS;++i)
        if(!(o->ids[i]=lop_grindstone_identity(o->objects[i])))return false;
    // Native max may apply existing special buffs. Already-cached exact
    // system/owner only; require positive observed unit charge <= that max
    // and conservative stock limit, never attempt recharge or grant.
    o->pair.cap=b->max_recharge(unit);
    o->pair.system=sys;o->pair.main=main;o->pair.unit=unit;o->pair.rule=rule;
    o->pair.reciprocal=o->pair.equipped=o->pair.owned=o->pair.stock=o->pair.ordinary=true;
    if(!lop_grindstone_pair_valid(o->pair))return false;
    for(size_t i=0;i<LOP_GS_N_OBJECTS;++i)
        if(lop_sel_resolve_identity(o->ids[i])!=o->objects[i])return false;
    // No pointers saved across callbacks. Recheck native pair, exact row
    // identities/content and held charge after cap calculation.
    int32_t held=0;int32_t main_count=0;uint8_t slot=0;
    const void *mc=NULL,*mr=NULL,*uc=NULL,*ur=NULL;
    return readSelf(resident_image+0x6302268,&cached,8)&&cached==buff&&
       readSelf(resident_image+0x6752898,&cached,8)&&cached==asset&&
       lop_sel_ptr(sys,0x180,inventory)&&lop_sel_ptr(sys,0x188,equip)&&
       lop_item_field(equip,0x178,&slot,1)&&slot==o->weapon_slot&&
       get_equip(equip,12)==unit&&get_equip(equip,slot)==weapon&&
       lop_item_resolve_weak(main,0x50,unit)&&lop_item_resolve_weak(unit,0x58,main)&&!b->complex_use_main(main)&&
       !b->altered_item(main)&&!b->altered_item(unit)&&
       lop_grindstone_stock(main,true,NULL,o->main_code,&mc,&mr)&&mc==o->main_common&&mr==o->main_consume&&
       lop_grindstone_stock(unit,false,rule,o->unit_code,&uc,&ur)&&uc==o->unit_common&&ur==o->unit_consume&&
       lop_grindstone_owned(inventory,main,o->main_code)&&lop_grindstone_owned(inventory,unit,o->unit_code)&&
       lop_item_field(main,0x40,&main_count,4)&&main_count==o->main_count&&
       lop_item_field(unit,0x40,&held,4)&&held==o->pair.held&&lop_grindstone_current(s);
}
static inline bool lop_grindstone_same(const LOPGrindstoneObservation *a,const LOPGrindstoneObservation *b){
    return a->pair.system==b->pair.system&&a->pair.main==b->pair.main&&a->pair.unit==b->pair.unit&&
       a->pair.rule==b->pair.rule&&a->pair.held==b->pair.held&&a->pair.cap==b->pair.cap&&
       !memcmp(a->objects,b->objects,sizeof a->objects)&&!memcmp(a->ids,b->ids,sizeof a->ids)&&
       a->main_code==b->main_code&&a->unit_code==b->unit_code&&a->main_common==b->main_common&&
       a->unit_common==b->unit_common&&a->main_consume==b->main_consume&&a->unit_consume==b->unit_consume&&
       a->weapon_slot==b->weapon_slot&&a->main_count==b->main_count;
}
static inline bool lop_grindstone_fresh(void *p){
    LOPGrindstoneNativeApproval *s=p;LOPGrindstoneObservation now;
    for(size_t i=0;i<LOP_GS_N_OBJECTS;++i)
        if(lop_sel_resolve_identity(s->admitted.ids[i])!=s->admitted.objects[i])return false;
    return lop_grindstone_capture(s,&now)&&lop_grindstone_same(&s->admitted,&now);
}
static inline bool lop_grindstone_prepare(void *p,LOPGrindstoneApproval *a){
    LOPGrindstoneNativeApproval *s=p;LOPEventOwner owner;
    if(!lop_item_base_scope(&s->stat,&owner)||owner.player!=s->actor||!lop_first_live_invariants(&s->stat.scope)||
       !lop_grindstone_capture(s,&s->admitted))return false;
    *a=(LOPGrindstoneApproval){.pair=s->admitted.pair,.fresh=lop_grindstone_fresh,.final=lop_grindstone_final,.context=s};
    return true;
}
// Central wraps EVERY native approval/consume entry (including unverified
// ones) with these direct guards and always calls existing original pipeline.
// Stack objects and guards must survive precisely that synchronous call.
// 'verified' is central's current-rendezvous verification of all 3 entries.
static inline LOPGrindstoneGuard lop_grindstone_begin_approval(LOPGrindstoneNativeApproval *s,
    uintptr_t image,uintptr_t lr,void *system,void *main,int32_t cost,void *actor,bool notify_ui,bool verified){
    bool game=MGT_MAILBOX_ON_GAME_THREAD();
    bool ordinary=image==resident_image&&lop_grindstone_ordinary_approval(image,lr,notify_ui);
    *s=(LOPGrindstoneNativeApproval){.system=system,.main=main,.actor=actor};
    return lop_grindstone_gate_begin_approval(&lop_grindstone_gate,game,verified&&ordinary&&cost==1&&actor&&
       lop_grindstone_hooks_ready()&&(atomic_load(&lop_stat_effects)&LOP_GRINDSTONE_BIT),
       &s->admission,lop_grindstone_prepare,s);
}
static inline LOPGrindstoneGuard lop_grindstone_begin_debit(LOPGrindstoneDebit *d,uintptr_t image,uintptr_t lr,
    void *system,void *main,int32_t cost,bool verified){
    return lop_grindstone_gate_begin_debit(&lop_grindstone_gate,MGT_MAILBOX_ON_GAME_THREAD(),
       verified&&image==resident_image&&lop_grindstone_hooks_ready()&&(atomic_load(&lop_stat_effects)&LOP_GRINDSTONE_BIT),
       d,image,lr,system,main,cost);
}
static inline void lop_grindstone_end(LOPGrindstoneGuard guard){lop_grindstone_gate_end(&lop_grindstone_gate,guard);}

__attribute__((used,naked,noinline)) static void lop_grindstone_low_original(void *main,int32_t cost){
    __asm__ volatile(".long 0xa9bc5ff8\n.long 0xa90157f6\n.long 0xa9024ff4\n.long 0xa9037bfd\n"
       "adrp x16,_lop_grindstone_low_resume@PAGE\nldr x16,[x16,_lop_grindstone_low_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,noinline)) static void lop_grindstone_low_entry(void *main,int32_t cost){
    lop_grindstone_low_dispatch(&lop_grindstone_gate,MGT_MAILBOX_ON_GAME_THREAD(),
       lop_grindstone_hooks_ready()&&(atomic_load(&lop_stat_effects)&LOP_GRINDSTONE_BIT),
       resident_image,(uintptr_t)__builtin_return_address(0),lop_grindstone_low_original,main,cost);
}
__attribute__((used)) static int lop_install_grindstone_entry(uintptr_t image,uint64_t deadline){
    if(!MGT_MAILBOX_ON_GAME_THREAD()||!lop_item_bind_native(image)||!lop_item_debit_hook_ready())return INSTALL_FAILURE;
    const uint32_t entry[]={0xa9bc5ff8,0xa90157f6,0xa9024ff4,0xa9037bfd};
    // Actual original high-level virtual ULItem consume call, followed by
    // unchanged native GetConsumeInfo and recharge/skip-removal path.
    const uint32_t high[]={0xf9400268,0xf9418908,0xaa1303e0,0xaa1503e1,0xd63f0100};
    const uint32_t recharge[]={0x39427408,0x350000e8};
    const uint32_t outer[]={0xaa1603e0,0xaa1403e1,0xaa1503e2,0x97fffc6f};
    // Current exact complex main uses linked unit weak+50 only when not
    // UseMainInstead; that branch solely reads unit count and decrements once.
    const uint32_t complex[]={0x7100043f,0x540009ab,0xaa0103f4,0xaa0003f3,0x39418008,0x37000188};
    const uint32_t weak[]={0x91014275,0xaa1503e0,0x942b3d55,0x34000100};
    const uint32_t get[]={0xaa1503e0,0x942b3d93,0xaa0003f3,0xaa1503e0,0x942b3d90,0xb9404008};
    const uint32_t branch[]={0x1400006d};
    const uint32_t count[]={0x51000501,0xaa1303e0,0xa9437bfd,0xa9424ff4,0xa94157f6,0xa8c45ff8};
    const uint32_t tail[]={0x17ffcda2};
    if(!lop_item_exact_words(image,0x1624758,high,5)||!lop_item_exact_words(image,0x16247c8,recharge,2)||
       !lop_item_exact_words(image,0x1625508,outer,4)||!lop_item_exact_words(image,0x1370720,complex,6)||
       !lop_item_exact_words(image,0x1370738,weak,4)||!lop_item_exact_words(image,0x1370748,get,6)||
       !lop_item_exact_words(image,0x1370760,branch,1)||!lop_item_exact_words(image,0x1370914,count,6)||
       !lop_item_exact_words(image,0x137092c,tail,1))return INSTALL_RESTART_REQUIRED;
    return lop_item_pinned_install(image,LOP_GRINDSTONE_CONSUME_RVA,entry,(uintptr_t)lop_grindstone_low_entry,
       &lop_grindstone_low_resume,&lop_grindstone_low_installed,deadline);
}
#endif
#endif
