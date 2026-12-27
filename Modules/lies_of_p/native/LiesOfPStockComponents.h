#ifndef MGT_LOP_STOCK_COMPONENTS_H
#define MGT_LOP_STOCK_COMPONENTS_H
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include "SupportedLayout.h"

// Finite actual-stock compatibility correction, not a general subclass
// gate. BP_CH_PC_Pino (uasset e9473a7e, uexp d61653b8) CDO class paths
// 2190 HitProc, 2202 PC ActMgr, 2214 Equipment; LNPCCharacterBP (49391cd6,
// e479e914) CDO offsets 277/289/301. ALCharacter::InitActionMgrComponent
// copies pawn+668 to LoadAndAddComponent (13c9f14), checks native ancestry
// and writes +900 at 13ca088. PC manager BP asset 5b5e58da is directly
// derived from native manager; NPC asset 296f8fd0 directly derives PC BP.
// PC SCS104→template86, NPC SCS34→template24 construct Equipment BP
// c6b93de0 (direct native Equipment superclass). Native PostInitialize
// finds ULEquipmentComponent base and stores +8d0 at 13cbd9c. No stock
// native-only fallback is inferred from these positive generated paths.
// The unchanged Structural helper still admits native default subobjects.
typedef enum { LOP_STOCK_PC_ACT,LOP_STOCK_NPC_ACT,LOP_STOCK_EQUIPMENT } LOPStockComponentKind;
typedef struct {
    void *pc_actor,*npc_actor,*act_base,*equipment_base,*bp_meta,*package_meta;
    uint64_t pc_name,pc_package,npc_name,npc_package,equip_name,equip_package;
    bool (*read)(uintptr_t,void *,size_t);
    uint64_t (*identity)(void *);
    void *(*get_class)(void *);
    bool (*is_child)(void *,void *);
    bool (*is_local)(void *);
    void *(*manager)(void *),*(*equipment)(void *);
} LOPStockComponentIO;
static inline bool lop_stock_read(const LOPStockComponentIO *io,const void *p,size_t off,void *out,size_t n) {
    uintptr_t a=(uintptr_t)p;
    return io&&io->read&&a&&out&&n&&off<=UINTPTR_MAX-a&&n-1<=UINTPTR_MAX-a-off&&io->read(a+off,out,n);
}
static inline bool lop_stock_header(const LOPStockComponentIO *io,void *p,void **cls) {
    uintptr_t v=0;uint32_t flags=0;
    return lop_stock_read(io,p,0,&v,8)&&v&&lop_stock_read(io,p,8,&flags,4)&&!(flags&0x30u)&&
        lop_stock_read(io,p,0x10,cls,8)&&*cls&&lop_stock_read(io,*cls,0,&v,8)&&v;
}
static inline bool lop_stock_exact_meta(const LOPStockComponentIO *io,void *obj,void *expected) {
    void *actual=NULL;
    return expected&&lop_stock_header(io,obj,&actual)&&actual==expected&&
        io->identity(obj)&&io->get_class(obj)==actual;
}
static inline bool lop_stock_bp_identity(const LOPStockComponentIO *io,void *cls,uint64_t name,uint64_t pkg_name,
                                        void **parent) {
    void *pkg=NULL;uint64_t actual=0,actual_pkg=0;int32_t extent=0;
    // UStruct::SetSuperStruct 1ce6404 stores exact parent at +40.
    return name&&pkg_name&&lop_stock_exact_meta(io,cls,io->bp_meta)&&
        lop_stock_read(io,cls,0x18,&actual,8)&&actual==name&&
        lop_stock_read(io,cls,0x20,&pkg,8)&&lop_stock_exact_meta(io,pkg,io->package_meta)&&
        lop_stock_read(io,pkg,0x18,&actual_pkg,8)&&actual_pkg==pkg_name&&
        lop_stock_read(io,cls,0x40,parent,8)&&*parent&&
        lop_stock_read(io,cls,0x58,&extent,4)&&extent>0&&extent<=1048576;
}
static inline bool lop_stock_component_class(const LOPStockComponentIO *io,void *cls,
                                              LOPStockComponentKind kind) {
    if(!io||!io->identity||!io->read||!io->get_class||!io->is_child||!cls)return false;
    void *base=kind==LOP_STOCK_EQUIPMENT?io->equipment_base:io->act_base,*parent=NULL,*ancestor=NULL;
    if(!base)return false;
    // Exact native GetPrivateStaticClassBody arguments: ULActMgr 0xdc0
    // (17ea45c), ULEquipment 0x270 (18778dc). Generated instance must
    // retain at least that base extent; validate loaded UClass, not cooked
    // editor serialized object offsets.
    int32_t min=kind==LOP_STOCK_EQUIPMENT?0x270:0xdc0,base_size=0,size=0;
    if(!lop_stock_read(io,base,0x58,&base_size,4)||base_size!=min||
       !lop_stock_read(io,cls,0x58,&size,4)||size<base_size||size>1048576)return false;
    switch(kind) {
    case LOP_STOCK_PC_ACT:
        if(!lop_stock_bp_identity(io,cls,io->pc_name,io->pc_package,&parent)||parent!=base)return false;
        break;
    case LOP_STOCK_NPC_ACT:
        if(!lop_stock_bp_identity(io,cls,io->npc_name,io->npc_package,&parent)||
           !lop_stock_bp_identity(io,parent,io->pc_name,io->pc_package,&ancestor)||ancestor!=base)return false;
        {int32_t parent_size=0;if(!lop_stock_read(io,parent,0x58,&parent_size,4)||parent_size<base_size||parent_size>size)return false;}
        break;
    case LOP_STOCK_EQUIPMENT:
        if(!lop_stock_bp_identity(io,cls,io->equip_name,io->equip_package,&parent)||parent!=base)return false;
        break;
    default:return false;
    }
    return io->is_child(cls,base);
}
static inline bool lop_stock_actor_slot(const LOPStockComponentIO *io,void *actor,void *obj,size_t slot) {
    void *current=NULL,*owner=NULL;uint32_t flags=0;
    return lop_stock_read(io,actor,slot,&current,8)&&current==obj&&
        lop_stock_read(io,obj,LOP_STAT_COMPONENT_OWNER_OFFSET,&owner,8)&&owner==actor&&
        lop_stock_read(io,obj,LOP_STAT_COMPONENT_FLAGS_OFFSET,&flags,4)&&
        (flags&((1u<<24)|(1u<<25)))==(1u<<24);
}
static inline bool lop_stock_component_current(const LOPStockComponentIO *io,void *actor,void *obj,
                                                bool equipment) {
    if(!io||!io->read||!io->identity||!io->get_class||!io->is_child||!io->is_local||
       !io->pc_actor||!io->npc_actor||!(equipment?io->equipment:io->manager)||!actor||!obj)return false;
    void *actor_class=NULL,*actual_class=NULL,*again=NULL;
    if(!lop_stock_header(io,actor,&actor_class)||!io->identity(actor)||io->get_class(actor)!=actor_class||
       !lop_stock_header(io,obj,&actual_class))return false;
    bool pc=io->is_child(actor_class,io->pc_actor),npc=io->is_child(actor_class,io->npc_actor);
    if(pc==npc||(pc&&!io->is_local(actor)))return false;
    const LOPStockComponentKind kind=equipment?LOP_STOCK_EQUIPMENT:pc?LOP_STOCK_PC_ACT:LOP_STOCK_NPC_ACT;
    const size_t slot=equipment?LOP_PAWN_EQUIPMENT_OFFSET:0x900;
    if(!lop_stock_component_class(io,actual_class,kind)||
       !lop_stock_actor_slot(io,actor,obj,slot))return false;
    uint64_t aid=io->identity(actor),id=io->identity(obj),cid=io->identity(actual_class);
    if(!aid||!id||!cid||io->get_class(obj)!=actual_class||
       (equipment?io->equipment(actor):io->manager(actor))!=obj)return false;
    // Current physical parent/owner/loaded component and weak identities,
    // checked again after the independently bound native getter.
    return lop_stock_actor_slot(io,actor,obj,slot)&&lop_stock_header(io,obj,&again)&&again==actual_class&&
        io->get_class(obj)==actual_class&&io->identity(actor)==aid&&io->identity(obj)==id&&
        io->identity(actual_class)==cid&&io->get_class(actor)==actor_class;
}

#if !defined(MGT_LOP_STOCK_COMPONENT_FIXTURE) && (defined(__arm64__) || defined(__aarch64__))
static uint64_t lop_stock_name(const char *text) {
    uint8_t ready=0;uint64_t name=0;
    if(!resident_image||!readSelf(resident_image+0x64c9000,&ready,1)||!(ready&1))return 0;
    ((void(*)(uint64_t*,const char*,uint32_t))(resident_image+0x1c40c60))(&name,text,0);
    return (uint32_t)name?name:0; // FNAME_Find only, no pool insertion
}
static bool lop_stock_mapped_read(uintptr_t address,void *out,size_t n){return readSelf(address,out,n)!=0;}
static uint64_t lop_stock_identity(void *obj){return mgt_unreal_identity(&api.ue,obj);}
static void *lop_stock_get_class(void *obj){return api.ue.get_class(obj);}
static bool lop_stock_is_child(void *cls,void *parent){return cls==parent||api.ue.is_child(cls,parent);}
static bool lop_stock_local(void *actor){return api.ue.is_local(actor);}
static void *lop_stock_manager_get(void *actor){return ((void*(*)(void*))(resident_image+0x12eec20))(actor);}
static void *lop_stock_equipment_get(void *actor){return ((void*(*)(void*))(resident_image+0x1330d0c))(actor);}
static inline bool lop_stock_native_component(void *actor,void *obj,bool equipment) {
    if(!resident_image||!MGT_MAILBOX_ON_GAME_THREAD()||!mgt_unreal_running(&api.ue)||*api.ue.collecting)return false;
    // FName IDs alone are process-local stable; no actor/class pointer
    // retained between invocations. Resolve only missing stock names
    // from this already initialized native pool on an actual command/event.
    static uint64_t pc_n,pc_p,npc_n,npc_p,eq_n,eq_p;
    if(equipment){
        if(!eq_n)eq_n=lop_stock_name("LEquipmentComponentBP_C");
        if(!eq_p)eq_p=lop_stock_name("/Game/Blueprints/LEquipmentComponentBP");
    }else{
        if(!pc_n)pc_n=lop_stock_name("LPCActMgrComponentBP_C");
        if(!pc_p)pc_p=lop_stock_name("/Game/Blueprints/LPCActMgrComponentBP");
        if(!npc_n)npc_n=lop_stock_name("LNPCActMgrComponentBP_C");
        if(!npc_p)npc_p=lop_stock_name("/Game/Blueprints/LNPCActMgrComponentBP");
    }
    LOPStockComponentIO io={
        .pc_actor=api.stats.player_class(),.npc_actor=((void*(*)(void))(resident_image+0x192079c))(),
        .act_base=((void*(*)(void))(resident_image+0x17ea3c8))(),
        .equipment_base=((void*(*)(void))(resident_image+0x1877848))(),
        .bp_meta=((void*(*)(void))(resident_image+0x3eec63c))(),
        .package_meta=((void*(*)(void))(resident_image+0x1db7550))(),
        .pc_name=pc_n,.pc_package=pc_p,.npc_name=npc_n,.npc_package=npc_p,.equip_name=eq_n,.equip_package=eq_p,
        .read=lop_stock_mapped_read,.identity=lop_stock_identity,.get_class=lop_stock_get_class,.is_child=lop_stock_is_child,
        .is_local=lop_stock_local,.manager=lop_stock_manager_get,.equipment=lop_stock_equipment_get};
    return lop_stock_component_current(&io,actor,obj,equipment);
}
static inline bool lop_stock_act_manager(void *actor,void *obj){return lop_stock_native_component(actor,obj,false);}
static inline bool lop_stock_equipment(void *actor,void *obj){return lop_stock_native_component(actor,obj,true);}
#else
static inline bool lop_stock_act_manager(void *actor,void *obj){(void)actor;(void)obj;return false;}
static inline bool lop_stock_equipment(void *actor,void *obj){(void)actor;(void)obj;return false;}
#endif
#endif
