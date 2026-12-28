#ifndef MGT_LOP_REINFORCEMENT_HOOKS_H
#define MGT_LOP_REINFORCEMENT_HOOKS_H
#include "LiesOfPItemEventPolicy.h"

// Only the original forge confirmation -> native blade reinforcement ->
// exact material debit. No material grant, replacement recipe, free Ergo,
// grade setter, hook on generic inventory APIs outside this operation, or
// background work. This synchronous adapter is unregistered until the
// resident independently verifies current hooks, lease and explicit intent.
enum { LOP_REINFORCE_BIT=1u<<21, LOP_REINFORCE_EXEC=0x18eac44,
       LOP_REINFORCE_SERVICE=0x162a5d8, LOP_REINFORCE_DEBIT=0x1626cfc,
       LOP_REINFORCE_EXEC_RETURN=0x1cef898,
       LOP_REINFORCE_DEBIT_RETURN=0x162a790 };
typedef void (*LOPReinforceExec)(void *,void *,void *);
typedef void (*LOPReinforceDebit)(void *,uint64_t,int32_t);
typedef struct {
    LOPItemEventOwner owner;
    LOPBladeMaterialUse use;
    uint64_t material,generation;
    bool attempted;
    bool (*fresh)(void *); // full same synchronous operation provenance
    bool (*final)(void *); // final current lease/effect admission
    void *context;
} LOPReinforceAdmission;
typedef struct {
    uint64_t generation;
    LOPReinforceAdmission *active; // game-thread stack only; never survives original exec
} LOPReinforceGate;
typedef bool (*LOPReinforcePrepare)(void *,LOPReinforceAdmission *);
static inline bool lop_reinforce_cached_system(const void *actual,const void *expected){
    return actual&&expected&&actual==expected;
}
static inline void lop_reinforce_gate_invalidate(LOPReinforceGate *g){
    g->active=NULL;
    if(g->generation<UINT64_MAX) ++g->generation;
}
static inline void lop_reinforce_exec_dispatch(LOPReinforceGate *g,bool game_thread,bool enabled,
    LOPReinforceExec original,LOPReinforcePrepare prepare,void *context,
    void *system,void *frame,void *result){
    if(!game_thread){original(system,frame,result);return;}
    uint64_t generation=g->generation;
    LOPReinforceAdmission *previous=g->active,admission={0};
    g->active=NULL; // ALL nested invocations mask before even reading provenance.
    if(enabled&&generation!=UINT64_MAX&&prepare&&prepare(context,&admission)&&
       generation==g->generation){
        admission.generation=generation;
        g->active=&admission;
    }
    original(system,frame,result);
    g->active=generation==g->generation?previous:NULL;
}
static inline void lop_reinforce_debit_dispatch(LOPReinforceGate *g,bool game_thread,bool enabled,
    uintptr_t image,uintptr_t lr,LOPReinforceDebit original,void *system,uint64_t material,int32_t count){
    if(game_thread&&image&&lr>=image&&lr-image==LOP_REINFORCE_DEBIT_RETURN){
        LOPReinforceAdmission *a=g->active;
        if(a&&!a->attempted){
            // Consume the witness even on mismatch: a later reentrant native
            // reinforcement cannot inherit this admission or replay a debit.
            a->attempted=true;
            LOPItemEventContext e={LOP_ITEM_EVENT_BLADE_MATERIAL,LOP_BLADE_MATERIAL_RETURN,
                a->owner.player,system,a->owner.player,true};
            if(enabled&&a->generation==g->generation&&a->owner.system==system&&
               a->material&&material==a->material&&count==a->use.requested_count&&
               a->fresh&&a->final&&lop_item_event_preserve_blade_material(a->owner,e,true,a->use)&&
               a->fresh(a->context)&&
               g->active==a&&a->generation==g->generation&&a->final(a->context)&&
               g->active==a&&a->generation==g->generation)
                return; // original debit is void, native service continues unchanged.
        }
    }
    original(system,material,count);
}

// Exact stock ItemInfo evidence 0eb8266f80d23c9c91e9e8acb8315a972d43e6476666713b20b7a5eff88a08e7:
// Common item category data SHA256 4eb5f8670f468bda5e8a8ca27004fb439a81dc734af04b0e03d8f20fee30edc1.
// 35 ten-grade and 16 five-grade tables, 430 rows. Only canonical original
// blade rows; alternate transformed/paired animation forms are excluded.
typedef struct {const char *blade,*table;int32_t cap;uint8_t category;} LOPReinforceRule;
#define LOP_NORMAL_BLADE(n,c) {"WP_PC_BLD_" #n,"Reinforce_Blade_" #n,10,c}
#define LOP_HERO_BLADE(n,c) {"WP_PC_BLD_" #n,"Reinforce_Blade_" #n,5,c}
static const LOPReinforceRule lop_reinforce_rules[]={
    LOP_NORMAL_BLADE(Saber,29),LOP_NORMAL_BLADE(Rapier,29),LOP_NORMAL_BLADE(Bayonet,30),
    LOP_NORMAL_BLADE(GreatSaw,30),LOP_NORMAL_BLADE(Kukri,29),LOP_NORMAL_BLADE(Baton,31),
    LOP_NORMAL_BLADE(FireAxe,31),LOP_NORMAL_BLADE(Cleaver,28),LOP_NORMAL_BLADE(Dagger,28),
    LOP_NORMAL_BLADE(Shamshir,30),LOP_NORMAL_BLADE(ClockworkBlunt,32),LOP_NORMAL_BLADE(CoilRod,31),
    LOP_NORMAL_BLADE(Shovel,31),LOP_NORMAL_BLADE(FirePickaxe,32),LOP_NORMAL_BLADE(FlameSword,30),
    LOP_NORMAL_BLADE(ShieldSpear,29),LOP_NORMAL_BLADE(CrystalSpear,28),LOP_HERO_BLADE(Hwando,29),
    LOP_HERO_BLADE(SevenSword,30),LOP_NORMAL_BLADE(Glaive,30),LOP_NORMAL_BLADE(RockDrill,28),
    LOP_NORMAL_BLADE(Halberd,31),LOP_NORMAL_BLADE(ElectricHammer,32),LOP_HERO_BLADE(ChainScythe,29),
    LOP_HERO_BLADE(CrystalSword,30),LOP_NORMAL_BLADE(SwordLance,30),LOP_NORMAL_BLADE(GreatSpear,29),
    LOP_NORMAL_BLADE(ElectricCutter,31),LOP_NORMAL_BLADE(AcidGreatsword,30),LOP_NORMAL_BLADE(ClockSword,29),
    LOP_NORMAL_BLADE(CrystalAxe,31),LOP_NORMAL_BLADE(FlameDagger,28),LOP_NORMAL_BLADE(GreatAxe,30),
    LOP_HERO_BLADE(ScissorSword,29),LOP_HERO_BLADE(Charkram,29),LOP_HERO_BLADE(TransformGreatSword,30),
    LOP_HERO_BLADE(KkabiClub,32),LOP_HERO_BLADE(UmbrellaSword,28),LOP_HERO_BLADE(Trident,31),
    LOP_HERO_BLADE(NoseStaff,31),LOP_HERO_BLADE(DragonGlaive,30),LOP_NORMAL_BLADE(FireRapier,30),
    LOP_NORMAL_BLADE(ThunderSword,29),LOP_NORMAL_BLADE(AcidHammer,32),LOP_HERO_BLADE(RoseSword,29),
    LOP_NORMAL_BLADE(PinWheel,30),LOP_NORMAL_BLADE(Ballista,30),LOP_NORMAL_BLADE(GuardBat,31),
    LOP_HERO_BLADE(GakGung,28),LOP_HERO_BLADE(GunBlade,30),LOP_HERO_BLADE(IronClaw,29)
};
#undef LOP_NORMAL_BLADE
#undef LOP_HERO_BLADE
_Static_assert(sizeof lop_reinforce_rules/sizeof *lop_reinforce_rules==51,"exact stock blade table witness");

#if !defined(MGT_LOP_REINFORCEMENT_FIXTURE) && (defined(__arm64__) || defined(__aarch64__))
// Included after existing StatHooks, Structural, ItemHooks and SelectedItem.
static LOPReinforceGate lop_reinforce_gate={.generation=1};
static atomic_bool lop_reinforce_exec_installed,lop_reinforce_debit_installed;
__attribute__((used)) static uintptr_t lop_reinforce_exec_resume,lop_reinforce_debit_resume;
static inline bool lop_reinforce_hooks_ready(void){
    return atomic_load(&lop_reinforce_exec_installed)&&atomic_load(&lop_reinforce_debit_installed)&&!process_tainted;
}
static inline bool lop_reinforce_partially_installed(void){
    return atomic_load(&lop_reinforce_exec_installed)||atomic_load(&lop_reinforce_debit_installed);
}
static inline void lop_reinforce_invalidate(void){lop_reinforce_gate_invalidate(&lop_reinforce_gate);}

static inline uint64_t lop_reinforce_live(void *object){
    void *cls=NULL;
    if(!lop_sel_header(object,&cls))return 0;
    uint64_t id=mgt_unreal_identity(&api.ue,object);
    return id&&lop_sel_resolve_identity(id)==object&&api.ue.get_class(object)==cls?id:0;
}
static inline bool lop_reinforce_named(void *object,const char *key){
    uint64_t actual=0,want=lop_item_native_find(key);
    return want&&lop_item_field(object,0x18,&actual,8)&&actual==want;
}
// Actual serialized forge CallbackReinforced verified complete VM721
// (981-byte serialized script, 26 statements, PAK s5). It first closes the
// popup, admits confirmation BtnKey.InputName==1, then the precise original
// native call with SelectedWeapon or SelectedBlade. The only admitted arg
// offsets in the same native FFrame are VM0x10d / VM0x25a; after native Step
// and EX_EndFunctionParms the corresponding Code offsets are0x117/0x264.
// UFunction::Invoke writes CurrentNativeFunction+88 and passes same FFrame;
// ProcessEvent initializes Node+10/Object+18/Code+20 from UStruct.Script+60.
// No native Blueprint method invoked by the trainer.
typedef struct {
    void *widget,*node,*native,*script,*property,*item;
    bool paired;
} LOPReinforceFrame;
static inline bool lop_reinforce_frame(void *frame,void *system,bool after,LOPReinforceFrame *out){
    void *widget=NULL,*cls=NULL,*pkg=NULL,*node=NULL,*native=NULL,*native_owner=NULL,*script=NULL,*code=NULL,
         *arg_owner=NULL,*arg_class=NULL,*arg=NULL,*function_arg=NULL,*item=NULL;
    int32_t script_count=0,dim=0,size=0,off=0,bound=0;uint32_t node_flags=0,native_flags=0;
    uint8_t owner_tag=0,call=0,var=0,end=0;
    uintptr_t native_entry=0;
    if(!frame||!system||!lop_item_field(frame,0x10,&node,8)||!lop_sel_native(node,0x1cf09bc)||
       !lop_item_field(frame,0x18,&widget,8)||!lop_sel_header(widget,&cls)||!lop_reinforce_live(widget)||
       !lop_sel_native(cls,0x335c4cc)||!lop_reinforce_named(cls,"UIW_BladeReinforced_C")||
       !lop_item_field(cls,0x20,&pkg,8)||!lop_sel_native(pkg,0x1db7550)||
       !lop_reinforce_named(pkg,"/Game/UI/Widget/Forge/UIW_BladeReinforced")||
       !lop_reinforce_named(node,"CallbackReinforced")||!lop_sel_ptr(node,0x20,cls)||
       !lop_item_field(node,0xb0,&node_flags,4)||(node_flags&0x400u)||
       !lop_item_field(node,0x60,&script,8)||!script||!lop_item_field(node,0x68,&script_count,4)||script_count!=721||
       !lop_item_field(frame,0x20,&code,8)||!code||
       !lop_item_field(frame,0x88,&native,8)||!lop_sel_native(native,0x1cf09bc)||
       !lop_reinforce_named(native,"ReinforceBlade")||!lop_item_field(native,0x20,&native_owner,8)||
       !lop_sel_ptr(system,0x10,native_owner)||!lop_sel_native(system,0x18ed748)||
       !lop_item_field(native,0xb0,&native_flags,4)||!(native_flags&0x400u)||
       !lop_item_field(native,0xd8,&native_entry,8)||native_entry!=resident_image+LOP_REINFORCE_EXEC)return false;
    uintptr_t begin=(uintptr_t)script,at=(uintptr_t)code;
    if(at<begin)return false;
    uintptr_t relative=at-begin;
    bool paired=relative==(after?0x117u:0x10du);
    if(!paired&&relative!=(after?0x264u:0x25au))return false;
    size_t pos=paired?0x10du:0x25au;
    if(!lop_item_field(script,pos-9,&call,1)||call!=0x1c||
       !lop_item_field(script,pos-8,&function_arg,8)||function_arg!=native||
       !lop_item_field(script,pos,&var,1)||var!=1||
       !lop_item_field(script,pos+1,&arg,8)||!arg||
       !lop_item_field(script,pos+9,&end,1)||end!=0x16||
       !lop_item_field(arg,8,&arg_class,8)||arg_class!=(void*)(resident_image+0x64ce2f0)||
       !lop_item_field(arg,0x10,&arg_owner,8)||arg_owner!=cls||
       !lop_item_field(arg,0x18,&owner_tag,1)||owner_tag!=1||
       !lop_item_field(arg,0x34,&dim,4)||dim!=1||!lop_item_field(arg,0x38,&size,4)||size!=8||
       !lop_item_field(arg,0x4c,&off,4)||!lop_item_field(cls,0x58,&bound,4)||
       bound<8||bound>0x100000||off<0x28||off>bound-8)return false;
    uint64_t key=lop_item_native_find(paired?"SelectedWeapon":"SelectedBlade"),name=0;
    if(!key||!lop_item_field(arg,0x28,&name,8)||name!=key||
       !lop_item_field(widget,(size_t)off,&item,8)||!item||
       !lop_sel_native(item,paired?0x18e561c:0x18e2cb0)||!lop_reinforce_live(item))return false;
    *out=(LOPReinforceFrame){widget,node,native,script,arg,item,paired};return true;
}

typedef enum {LOP_RF_WIDGET,LOP_RF_NODE,LOP_RF_FUNCTION,LOP_RF_ITEM,LOP_RF_SYSTEM,LOP_RF_INVENTORY,
    LOP_RF_DATA,LOP_RF_INSTANCE,LOP_RF_ASSET,LOP_RF_UI,LOP_RF_MAIN,LOP_RF_STACK,LOP_RF_N_OBJECTS} LOPReinforceIdentity;
typedef struct {
    LOPReinforceFrame frame;
    void *objects[LOP_RF_N_OBJECTS];
    uint64_t ids[LOP_RF_N_OBJECTS];
    const void *next,*blade_row,*blade_common,*material_common;
    const LOPReinforceRule *rule;
    const LOPBladeMaterialGrade *recipe;
    uint64_t blade,table,material;
    int32_t grade,need,held,price,ergo;
} LOPReinforceObservation;
typedef struct {
    void *system,*frame;
    LOPStatHookScope stat;
    LOPReinforceObservation admitted;
} LOPReinforceScope;
static inline bool lop_reinforce_current(void *ctx){
    LOPReinforceScope *s=ctx;
    return lop_stat_hook_current(&s->stat)&&lop_item_native_story(&lop_item_native_bindings)&&
        lop_stat_hook_current(&s->stat);
}
static inline bool lop_reinforce_final(void *ctx){
    LOPReinforceScope *s=ctx;
    return lop_stat_effect_current(s->stat.binding,LOP_REINFORCE_BIT);
}
static inline bool lop_reinforce_ui(LOPReinforceScope *s,LOPReinforceObservation *o){
    void *instance=NULL,*main=NULL,*ui=NULL,*top=NULL;MGTUnrealWeakObject mw={-1,0};
    LOPSelArray windows={0};bool opened=false,input=false,enabled=false;uint8_t visible=0;int32_t popup=-1;
    void *widget=o->frame.widget;
    if(!lop_sel_instance(&s->stat,&instance)||!readSelf(resident_image+0x63021d8,&ui,8)||
       !lop_sel_native(ui,0x19b892c)||!lop_sel_ptr(ui,0x38,instance)||
       !lop_item_field(ui,0x1e8,&visible,1)||visible!=1||
       !lop_item_field(ui,0x1d8,&mw,sizeof mw)||mw.index<0||mw.serial<=0||
       !(main=api.ue.weak_get(&mw))||!lop_sel_bp(main,SEL_MAIN)||!lop_sel_visible(main)||
       !((bool(*)(const void*))(resident_image+0x32c3218))(main)||
       ((void*(*)(const void*))(resident_image+0x32bfddc))(main)!=s->stat.scope.world||
       !lop_sel_field(main,SEL_TOP,&top)||top!=widget||!lop_sel_visible(widget)||
       ((void*(*)(const void*))(resident_image+0x32bfddc))(widget)!=s->stat.scope.world||
       !lop_sel_field(main,SEL_WINDOW_ARRAY,&windows)||!lop_sel_contains(windows,widget)||
       !lop_sel_field(main,SEL_POPUP,&popup)||popup!=0||!lop_sel_field(main,SEL_OPEN,&opened)||!opened||
       !lop_sel_field(main,SEL_INPUT,&input)||!input||
       !lop_sel_field(widget,SEL_ENABLED,&enabled)||!enabled)return false;
    o->objects[LOP_RF_INSTANCE]=instance;o->objects[LOP_RF_UI]=ui;o->objects[LOP_RF_MAIN]=main;
    return true;
}
// Require one standard current material stack (native total agrees).
// Splits/altered/multiple rows/unknown native object types remain original;
// no modifying arrays, granting currency/materials or using locker stock.
static inline bool lop_reinforce_material(LOPReinforceObservation *o,void *inventory){
    LOPSelArray items={0};
    if(!lop_item_field(inventory,0x1e8,&items,sizeof items)||
       items.count<1||items.count>4096||items.capacity<items.count||items.capacity>8192||
       !items.data||items.data>UINTPTR_MAX-(size_t)items.count*8)return false;
    void *found=NULL;int32_t held=0;
    for(int32_t i=0;i<items.count;++i){
        void *item=NULL,*common=NULL;uint64_t code=0;
        if(!readSelf(items.data+(size_t)i*8,&item,8)||!lop_reinforce_live(item)||
           !lop_item_native_kind(item,LOP_ITEM_KIND_ITEM)||!lop_item_field(item,0x38,&common,8)||!common||
           !lop_item_field(common,0x28,&code,8))return false;
        if(code!=o->material)continue;
        if(found||common!=o->material_common||!lop_sel_native(item,0x18e2cb0)||
           !lop_item_field(item,0x40,&held,4)||held<1||held>99)return false;
        found=item;
    }
    if(!found||held<o->need||((int32_t(*)(void*,uint64_t))(resident_image+0x1364a70))(inventory,o->material)!=held)return false;
    o->objects[LOP_RF_STACK]=found;o->held=held;return true;
}
static inline bool lop_reinforce_capture(LOPReinforceScope *s,bool after,LOPReinforceObservation *o){
    *o=(LOPReinforceObservation){0};
    const LOPItemHookBindings *b=&lop_item_native_bindings;
    const void *(*find_common)(const uint64_t*)=(const void*(*)(const uint64_t*))(resident_image+0x136a020);
    void *inventory=NULL,*asset=NULL,*data=s->stat.scope.data,*cached_system=NULL;
    // The exact already-cached native subsystem only; do not call FLSystemMgr
    // lookup (which can materialize a missing object in an unknown scene).
    if(!readSelf(resident_image+0x6302220,&cached_system,8)||
       !lop_reinforce_cached_system(cached_system,s->system)||!lop_reinforce_current(s)||
       !lop_reinforce_frame(s->frame,s->system,after,&o->frame)||!lop_reinforce_ui(s,o)||
       !lop_sel_ptr(s->system,0x38,o->objects[LOP_RF_INSTANCE])||
       !lop_item_field(s->system,0x180,&inventory,8)||!lop_sel_native(inventory,0x18dc1d0)||
       !lop_sel_ptr(inventory,0x20,s->system)||!b->inventory_has_item(inventory,o->frame.item)||
       !lop_sel_member(inventory,0x1e8,o->frame.item)||
       !lop_sel_native(data,0x18c010c)||!readSelf(resident_image+0x6752898,&asset,8)||
       !lop_sel_native(asset,0x4909bbc))return false;
    o->objects[LOP_RF_WIDGET]=o->frame.widget;o->objects[LOP_RF_NODE]=o->frame.node;
    o->objects[LOP_RF_FUNCTION]=o->frame.native;o->objects[LOP_RF_ITEM]=o->frame.item;
    o->objects[LOP_RF_SYSTEM]=s->system;o->objects[LOP_RF_INVENTORY]=inventory;
    o->objects[LOP_RF_DATA]=data;o->objects[LOP_RF_ASSET]=asset;
    void *part=(uint8_t*)o->frame.item+(o->frame.paired?0xa8:0x68);
    int32_t item_count=0,row_grade=0,cap=0;uint8_t category[2]={0},stack=0,once=1;
    uint64_t code=0,table=0,material=0;
    if(!lop_item_field(o->frame.item,0x40,&item_count,4)||item_count!=1||
       !lop_item_field(part,0,&o->blade,8)||!o->blade||
       !lop_item_field(part,8,&o->grade,4)||o->grade<0||
       !lop_item_field(part,0x18,&o->next,8)||!o->next)return false;
    o->blade_row=((const void*(*)(void*))(resident_image+(o->frame.paired?0x1368894:0x136df50)))(o->frame.item);
    o->blade_common=o->frame.paired?((const void*(*)(void*))(resident_image+0x13732a0))(o->frame.item):b->common_info(o->frame.item);
    if(!o->blade_row||!o->blade_common||find_common(&o->blade)!=o->blade_common||
       !lop_item_field(o->blade_row,0x28,&code,8)||code!=o->blade||
       !lop_item_field(o->blade_row,0xac,&o->table,8)||!o->table)return false;
    for(size_t i=0;i<sizeof lop_reinforce_rules/sizeof *lop_reinforce_rules;++i)
        if(lop_item_native_find(lop_reinforce_rules[i].blade)==o->blade){
            o->rule=&lop_reinforce_rules[i];break;
        }
    if(!o->rule||o->grade>=o->rule->cap||lop_item_native_find(o->rule->table)!=o->table||
       !lop_item_field(o->blade_common,0x28,&code,8)||code!=o->blade||
       !lop_item_field(o->blade_common,0x48,category,2)||category[0]!=5||
       category[1]!=o->rule->category||
       !lop_item_field(o->blade_common,0x134,&stack,1)||stack!=0||
       !lop_item_field(o->next,0x28,&table,8)||table!=o->table||
       !lop_item_field(o->next,0x40,&row_grade,4)||row_grade!=o->grade+1||
       !lop_item_field(o->next,0xac,&o->material,8)||!o->material||
       !lop_item_field(o->next,0xb4,&o->need,4)||!lop_item_field(o->next,0xb8,&o->price,4))return false;
    o->recipe=(o->rule->cap==10?lop_blade_material_normal:lop_blade_material_hero)+o->grade;
    if(lop_item_native_find(o->recipe->code)!=o->material||o->recipe->count!=o->need||o->recipe->ergo!=o->price)return false;
    o->material_common=find_common(&o->material);
    if(!o->material_common||!lop_item_field(o->material_common,0x28,&material,8)||material!=o->material||
       !lop_item_field(o->material_common,0x48,category,2)||category[0]!=3||category[1]!=8||
       !lop_item_field(o->material_common,0x134,&stack,1)||stack!=1||
       !lop_item_field(o->material_common,0x138,&cap,4)||cap!=99||
       !lop_item_field(o->material_common,0x192,&once,1)||once!=0||
       !lop_reinforce_material(o,inventory))return false;
    o->ergo=((int32_t(*)(void*))(resident_image+0x15d1f04))(data);
    if(o->ergo<o->price||o->ergo>LOP_ITEM_ERGO_MAX)return false;
    for(size_t i=0;i<LOP_RF_N_OBJECTS;++i)
        if(!(o->ids[i]=lop_reinforce_live(o->objects[i])))return false;
    return lop_reinforce_current(s)&&readSelf(resident_image+0x6302220,&cached_system,8)&&
        lop_reinforce_cached_system(cached_system,s->system);
}
static inline bool lop_reinforce_same(const LOPReinforceObservation *a,const LOPReinforceObservation *b){
    return a->frame.widget==b->frame.widget&&a->frame.node==b->frame.node&&a->frame.native==b->frame.native&&
        a->frame.script==b->frame.script&&a->frame.property==b->frame.property&&a->frame.item==b->frame.item&&
        a->frame.paired==b->frame.paired&&!memcmp(a->objects,b->objects,sizeof a->objects)&&
        !memcmp(a->ids,b->ids,sizeof a->ids)&&a->next==b->next&&a->blade_row==b->blade_row&&
        a->blade_common==b->blade_common&&a->material_common==b->material_common&&a->rule==b->rule&&
        a->recipe==b->recipe&&a->blade==b->blade&&a->table==b->table&&a->material==b->material&&
        a->grade==b->grade&&a->need==b->need&&a->held==b->held&&a->price==b->price&&a->ergo==b->ergo;
}
static inline bool lop_reinforce_fresh(void *raw){
    LOPReinforceScope *s=raw;LOPReinforceObservation now;
    // Resolve the original identities before native readback; never trust an
    // address reused during original argument evaluation or UI notification.
    for(size_t i=0;i<LOP_RF_N_OBJECTS;++i)
        if(lop_sel_resolve_identity(s->admitted.ids[i])!=s->admitted.objects[i])return false;
    return lop_reinforce_capture(s,true,&now)&&lop_reinforce_same(&s->admitted,&now);
}
static inline bool lop_reinforce_prepare(void *raw,LOPReinforceAdmission *a){
    LOPReinforceScope *s=raw;LOPEventOwner owner;
    if(!lop_item_base_scope(&s->stat,&owner)||!lop_first_live_invariants(&s->stat.scope)||
       !lop_reinforce_capture(s,false,&s->admitted))return false;
    const LOPReinforceObservation *o=&s->admitted;
    *a=(LOPReinforceAdmission){.owner={owner.player,s->system,{lop_reinforce_current,s}},
       .use={.actual_blade_or_weapon=o->frame.item,.admitted_blade_or_weapon=o->frame.item,
             .actual_next_grade=o->next,.admitted_next_grade=o->next,.current_grade=o->grade,
             .next_grade=o->grade+1,.stock_max_grade=o->rule->cap,.requested_material=o->recipe->code,
             .native_next_material=o->recipe->code,.material_first_category=3,.material_second_category=8,
             .requested_count=o->need,.native_next_count=o->need,.owned_material_total=o->held,
             .native_next_ergo=o->price,.available_ergo=o->ergo,.exact_current_inventory_member=true,
             .verified_stock_blade_and_next_grade=true,.native_affordability_passed=true},
       .material=o->material,.fresh=lop_reinforce_fresh,.final=lop_reinforce_final,.context=s};
    return true;
}

__attribute__((used,naked,noinline)) static void lop_reinforce_exec_original(void *system,void *frame,void *result){
    __asm__ volatile(".long 0xd10103ff\n.long 0xa90157f6\n.long 0xa9024ff4\n.long 0xa9037bfd\n"
        "adrp x16, _lop_reinforce_exec_resume@PAGE\nldr x16,[x16,_lop_reinforce_exec_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,naked,noinline)) static void lop_reinforce_debit_original(void *system,uint64_t material,int32_t count){
    __asm__ volatile(".long 0xd10143ff\n.long 0xa9015ff8\n.long 0xa90257f6\n.long 0xa9034ff4\n"
        "adrp x16, _lop_reinforce_debit_resume@PAGE\nldr x16,[x16,_lop_reinforce_debit_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,noinline)) static void lop_reinforce_exec_entry(void *system,void *frame,void *result){
    uintptr_t lr=(uintptr_t)__builtin_return_address(0);
    bool game=MGT_MAILBOX_ON_GAME_THREAD();
    bool enabled=game&&lop_reinforce_hooks_ready()&&lr>=resident_image&&
        lr-resident_image==LOP_REINFORCE_EXEC_RETURN&&(atomic_load(&lop_stat_effects)&LOP_REINFORCE_BIT);
    LOPReinforceScope s={.system=system,.frame=frame};
    lop_reinforce_exec_dispatch(&lop_reinforce_gate,game,enabled,lop_reinforce_exec_original,
       lop_reinforce_prepare,&s,system,frame,result);
}
__attribute__((used,noinline)) static void lop_reinforce_debit_entry(void *system,uint64_t material,int32_t count){
    lop_reinforce_debit_dispatch(&lop_reinforce_gate,MGT_MAILBOX_ON_GAME_THREAD(),
       lop_reinforce_hooks_ready()&&(atomic_load(&lop_stat_effects)&LOP_REINFORCE_BIT),
       resident_image,(uintptr_t)__builtin_return_address(0),lop_reinforce_debit_original,system,material,count);
}
__attribute__((used)) static int lop_install_reinforcement_entries(uintptr_t image,uint64_t deadline){
    if(!MGT_MAILBOX_ON_GAME_THREAD()||!lop_item_bind_native(image))return INSTALL_FAILURE;
    const uint32_t exec[]={0xd10103ff,0xa90157f6,0xa9024ff4,0xa9037bfd};
    const uint32_t service[]={0xd10243ff,0xa90467fa,0xa9055ff8,0xa90657f6};
    const uint32_t debit[]={0xd10143ff,0xa9015ff8,0xa90257f6,0xa9034ff4};
    const uint32_t invoke[]={0xf9406ea8,0xaa1603e0,0xaa1303e1,0xaa1403e2,0xd63f0100};
    const uint32_t route[]={0xf94007e1,0xaa1403e0,0x97f4fe48};
    const uint32_t material[]={0xf84ac301,0xb940b702,0xaa1403e0,0x97fff15c};
    // Exact sequential original native affordability and separate Ergo cost.
    const uint32_t held[]={0x97f4e8d1,0xb940b708,0x6b08001f,0x5400012b};
    const uint32_t ergo[]={0x97fe9dee,0xb940bb08,0x6b08001f,0x5400012a};
    const uint32_t charge[]={0x9402bb1c,0xb940bb01,0x97feaa9b};
    if(!lop_item_exact_words(image,LOP_REINFORCE_SERVICE,service,4)||
       !lop_item_exact_words(image,0x1cef884,invoke,5)||!lop_item_exact_words(image,0x18eacb0,route,3)||
       !lop_item_exact_words(image,0x162a780,material,4)||!lop_item_exact_words(image,0x162a72c,held,4)||
       !lop_item_exact_words(image,0x162a74c,ergo,4)||!lop_item_exact_words(image,0x162a798,charge,3))
        return INSTALL_RESTART_REQUIRED;
    int r=lop_item_pinned_install(image,LOP_REINFORCE_EXEC,exec,(uintptr_t)lop_reinforce_exec_entry,
       &lop_reinforce_exec_resume,&lop_reinforce_exec_installed,deadline);
    if(r)return r;
    return lop_item_pinned_install(image,LOP_REINFORCE_DEBIT,debit,(uintptr_t)lop_reinforce_debit_entry,
       &lop_reinforce_debit_resume,&lop_reinforce_debit_installed,deadline);
}
#endif
#endif
