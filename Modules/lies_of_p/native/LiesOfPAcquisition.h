#ifndef MGT_LOP_ACQUISITION_H
#define MGT_LOP_ACQUISITION_H
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include "LiesOfPOwnerFence.h"
#include "Unreal/UnrealImage.h"

// Supported stock 1.14.0 arm64 UUID only. These are bounded native one-shot
// actions, not a spawn interface, raw stat setter or maintenance loop. The
// resident supplies its already validated current execution/lease/story scope,
// typed weak identities and mapped read-only access. Never use a CDO.
typedef enum {
    LOP_ACQ_HUMANITY_SYSTEM, LOP_ACQ_HUMANITY_DB, LOP_ACQ_PC_INFO,
    LOP_ACQ_CONSTANTS, LOP_ACQ_ITEM_SYSTEM, LOP_ACQ_INVENTORY, LOP_ACQ_LOCKER,
    LOP_ACQ_ITEM_INFO, LOP_ACQ_ITEM, LOP_ACQ_ORDINARY_ITEM, LOP_ACQ_SPECIAL_BUFF
} LOPAcqKind;
// Exact stock GetPrivateStaticClass RVAs, independently verified from the
// retained symbol inventory. Resident identity must also prove current module
// image, object header/type, non-CDO and weak serial before native invocation.
static inline uintptr_t lop_acq_class_rva(LOPAcqKind k) {
    switch(k) {
    case LOP_ACQ_HUMANITY_SYSTEM:return 0x18d3b20;
    case LOP_ACQ_HUMANITY_DB:return 0x18d38f4;
    case LOP_ACQ_PC_INFO:return 0x47872e0;
    case LOP_ACQ_CONSTANTS:return 0x18bb37c;
    case LOP_ACQ_ITEM_SYSTEM:return 0x18ed748;
    case LOP_ACQ_INVENTORY:return 0x18dc1d0;
    case LOP_ACQ_LOCKER:return 0x19649a8;
    case LOP_ACQ_ITEM_INFO:return 0x4909bbc;
    case LOP_ACQ_ITEM:case LOP_ACQ_ORDINARY_ITEM:return 0x18e2cb0;
    case LOP_ACQ_SPECIAL_BUFF:return 0x19a36c8;
    }
    return 0;
}
typedef struct { int32_t index,serial; } LOPAcqWeak;
typedef struct { uintptr_t data; int32_t count,capacity; } LOPAcqArray;
typedef struct { LOPAcqWeak owner; uint64_t function; } LOPAcqListener;
_Static_assert(sizeof(LOPAcqWeak)==8 && sizeof(LOPAcqArray)==16 && sizeof(LOPAcqListener)==16,
               "pinned native UObject weak/TArray/script delegate layout");
typedef struct {
    MGTUnrealImage image;
    void *player,*data,*save,*instance,*component,*list;
    uint64_t token;
    LOPOwnerFence current; // same weak world/player/save/component/list, lease/epoch, game thread and ordinary story
    bool (*read)(uintptr_t,void *,size_t);
    void *(*weak_get)(const LOPAcqWeak *);
    uint64_t (*identity)(void *,LOPAcqKind); // typed live object; ITEM ancestry for read-only enumeration, ORDINARY exact class
    bool (*ordinary_item)(void *,uint64_t,const void *); // exact matched ordinary Wheel native stock eligibility
    uint64_t (*find_name)(const char *); // find-only, existing initialized FName pool
} LOPAcqOwner;
typedef struct {
    int32_t (*stat)(void *,uint8_t);
    void (*add_stat)(void *,uint8_t,int32_t,bool,bool);
    int32_t (*humanity_points)(void *);
    int32_t (*humanity_band)(void *);
    int32_t (*humanity_max)(void *);
    const void *(*find_common)(const uint64_t *);
    const void *(*collection)(const void *);
    int32_t (*max_stack)(void *);
    int32_t (*inventory_count)(void *,uint64_t);
    int32_t (*locker_count)(void *,uint64_t);
    int32_t (*pending_count)(const void *,uint64_t);
    int32_t (*can_gain)(void *,uint64_t,int32_t,int32_t *);
    int32_t (*gain)(void *,uint64_t,int32_t);
} LOPAcqNativeAPI;

static inline bool lop_acq_bind(MGTUnrealImage image,LOPAcqNativeAPI *api) {
    if(!image || !api)return false;
    *api=(LOPAcqNativeAPI){
        .stat=(__typeof__(api->stat))mgt_unreal_address(image,0x12fc900),
        .add_stat=(__typeof__(api->add_stat))mgt_unreal_address(image,0x12fcdbc),
        .humanity_points=(__typeof__(api->humanity_points))mgt_unreal_address(image,0x15d1f4c),
        .humanity_band=(__typeof__(api->humanity_band))mgt_unreal_address(image,0x15d1f34),
        .humanity_max=(__typeof__(api->humanity_max))mgt_unreal_address(image,0x15c1d08),
        .find_common=(__typeof__(api->find_common))mgt_unreal_address(image,0x136a020),
        .collection=(__typeof__(api->collection))mgt_unreal_address(image,0x13696bc),
        .max_stack=(__typeof__(api->max_stack))mgt_unreal_address(image,0x1365944),
        .inventory_count=(__typeof__(api->inventory_count))mgt_unreal_address(image,0x1364a70),
        .locker_count=(__typeof__(api->locker_count))mgt_unreal_address(image,0x1388108),
        .pending_count=(__typeof__(api->pending_count))mgt_unreal_address(image,0x162e740),
        .can_gain=(__typeof__(api->can_gain))mgt_unreal_address(image,0x136a708),
        .gain=(__typeof__(api->gain))mgt_unreal_address(image,0x1368d38)
    };
    return api->stat && api->add_stat && api->humanity_points && api->humanity_band &&
        api->humanity_max && api->find_common && api->collection && api->max_stack &&
        api->inventory_count && api->locker_count && api->pending_count && api->can_gain && api->gain;
}
static inline bool lop_acq_read(const LOPAcqOwner *o,const void *base,size_t offset,void *out,size_t n) {
    uintptr_t a=(uintptr_t)base;
    return o && o->read && a && out && n && offset<=UINTPTR_MAX-a &&
        n-1<=UINTPTR_MAX-a-offset && o->read(a+offset,out,n);
}
static inline bool lop_acq_global(const LOPAcqOwner *o,size_t rva,void *out,size_t n) {
    return lop_acq_read(o,(void *)o->image,rva,out,n);
}
static inline bool lop_acq_ptr(const LOPAcqOwner *o,const void *base,size_t offset,const void *expected) {
    void *p=NULL;return expected && lop_acq_read(o,base,offset,&p,sizeof p) && p==expected;
}
static inline bool lop_acq_weak(const LOPAcqOwner *o,LOPAcqWeak w,const void *expected) {
    return expected && w.index>=0 && w.serial>0 && o->weak_get(&w)==expected;
}
static inline bool lop_acq_current(const LOPAcqOwner *o) {
    if(!o || !o->image || !o->token || !o->current.current || !o->read || !o->identity ||
       !o->weak_get || !o->player || !o->save || !o->data || !o->instance ||
       !o->component || !o->list || !lop_owner_current(o->current))return false;
    LOPAcqWeak instance={-1,0};uint8_t mode=0;
    return lop_acq_ptr(o,o->player,0x1008,o->save) && lop_acq_ptr(o,o->data,0xa0,o->save) &&
        lop_acq_ptr(o,o->player,0x8c0,o->component) && lop_acq_ptr(o,o->component,0xe0,o->list) &&
        lop_acq_ptr(o,o->data,0x38,o->instance) &&
        lop_acq_global(o,0x644d1b0,&instance,sizeof instance) && lop_acq_weak(o,instance,o->instance) &&
        lop_acq_read(o,o->instance,0x1d9,&mode,1) && mode==6 && lop_owner_current(o->current);
}
static inline bool lop_acq_array(const LOPAcqOwner *o,const void *base,size_t offset,
                                int32_t limit,LOPAcqArray *a) {
    return lop_acq_read(o,base,offset,a,sizeof *a) && a->count>=0 && a->count<=limit &&
        a->capacity>=a->count && a->capacity<=limit*2 && (!a->count || a->data);
}
typedef bool (*LOPAcqClaim)(void *,uint64_t,uint64_t);
typedef enum {
    LOP_ACQ_NOT_EVALUATED, LOP_ACQ_STALE, LOP_ACQ_ALREADY_CLAIMED,
    LOP_ACQ_REFUSED, LOP_ACQ_UNKNOWN, LOP_ACQ_LIVE_DEFERRED_SAVE_PENDING,
    LOP_ACQ_LIVE_NORMAL_SAVE_PENDING
} LOPAcqResult;
static const int32_t lop_acq_humanity_min[]={0,120,243,371,500,630,762,895,1284,1420};
static const int32_t lop_acq_humanity_next[]={120,243,371,500,630,762,895,1284,1420,1660};
static inline int32_t lop_acq_band(int32_t points) {
    if(points<0 || points>1800)return 0;
    int32_t band=1;for(int i=1;i<10;i++)if(points>=lop_acq_humanity_min[i])band=i+1;
    return band;
}
typedef struct {
    uint64_t system,db,pc_info,constants,delegate,listener_name,timer;
    uintptr_t entry,delegate_storage;
    int32_t points,band;
} LOPHumanitySample;

// Exact initialized FLStatData native calculated-value delegate and event
// listener proofs; no GetStatInfo fallback, warmed cache, or delegate install.
static inline bool lop_acq_humanity_stat(const LOPAcqOwner *o,LOPHumanitySample *s) {
    if(!lop_acq_current(o))return false;
    LOPAcqArray list,cache,listeners;uint8_t mapped=0,id=0,control=0,ready=0;
    uintptr_t row,table=0,delegate=0,vptr=0,method=0,adjust=UINTPTR_MAX;
    int32_t allocated=0;LOPAcqWeak weak={-1,0};uint64_t handle=0,name=0;
    if(!lop_acq_array(o,o->list,0x28,196,&list) || list.count!=196 ||
       !lop_acq_global(o,0x6615e38,&cache,sizeof cache) || !cache.data ||
       cache.count!=197 || cache.capacity<197 || cache.capacity>394 ||
       !lop_acq_read(o,(void *)cache.data,54,&mapped,1) || mapped!=54 ||
       !lop_acq_read(o,(void *)list.data,53*40,&vptr,sizeof vptr) ||
       vptr!=(uintptr_t)mgt_unreal_address(o->image,0x584f248) ||
       list.data>UINTPTR_MAX-53*40)return false;
    row=list.data+53*40;
    if(!lop_acq_read(o,(void *)row,8,&id,1) || id!=54 ||
       !lop_acq_read(o,(void *)row,0x15,&control,1) || control!=0 ||
       !lop_acq_read(o,(void *)row,0x18,&delegate,sizeof delegate) || !delegate ||
       !lop_acq_read(o,(void *)row,0x20,&allocated,sizeof allocated) || allocated!=3 ||
       !lop_acq_read(o,(void *)delegate,0,&table,sizeof table) ||
       table!=(uintptr_t)mgt_unreal_address(o->image,0x57f2350) ||
       !lop_acq_read(o,(void *)delegate,0x10,&handle,sizeof handle) || !handle ||
       !lop_acq_read(o,(void *)delegate,0x18,&weak,sizeof weak) || !lop_acq_weak(o,weak,o->list) ||
       !lop_acq_read(o,(void *)delegate,0x20,&method,sizeof method) ||
       method!=(uintptr_t)mgt_unreal_address(o->image,0x12fa524) ||
       !lop_acq_read(o,(void *)delegate,0x28,&adjust,sizeof adjust) || adjust!=0 ||
       !lop_acq_global(o,0x6301538,&ready,1) || !(ready&1) ||
       !lop_acq_global(o,0x6301530,&name,sizeof name) || !(uint32_t)name ||
       !lop_acq_array(o,o->component,0x108,64,&listeners))return false;
    int matches=0;for(int32_t i=0;i<listeners.count;i++) {
        LOPAcqListener l;
        if(!lop_acq_read(o,(void *)listeners.data,(size_t)i*sizeof l,&l,sizeof l))return false;
        if(l.function==name && lop_acq_weak(o,l.owner,o->player))matches++;
    }
    if(matches!=1 || !lop_acq_current(o))return false;
    s->entry=row;s->delegate_storage=delegate;s->delegate=handle;s->listener_name=name;
    return true;
}
static inline bool lop_acq_humanity_get(const LOPAcqNativeAPI *a,const LOPAcqOwner *o,
                                         LOPHumanitySample *s) {
    if(!a || !s || !a->stat || !a->humanity_points || !a->humanity_band ||
       !a->humanity_max || !lop_acq_current(o))return false;
    LOPHumanitySample n={0};void *system=NULL,*db=NULL,*pc=NULL,*constants=NULL,*manager=NULL;
    LOPAcqWeak player={-1,0};LOPAcqArray levels;uint8_t ready=0;
    int32_t saved_points=0,saved_band=0;
    // Existing cached locator is mandatory: Humanity()/Get() would otherwise
    // find/create default or fallback objects. No loader or CDO assumption.
    if(!lop_acq_global(o,0x644d1a8,&manager,sizeof manager) || !manager ||
       !lop_acq_read(o,manager,0x1c,&player,sizeof player) || !lop_acq_weak(o,player,o->player) ||
       !lop_acq_global(o,0x63022a8,&system,sizeof system) || !(n.system=o->identity(system,LOP_ACQ_HUMANITY_SYSTEM)) ||
       !lop_acq_ptr(o,system,0x38,o->instance) ||
       !lop_acq_read(o,system,0x78,&db,sizeof db) || !(n.db=o->identity(db,LOP_ACQ_HUMANITY_DB)) ||
       !lop_acq_global(o,0x6752728,&pc,sizeof pc) || !(n.pc_info=o->identity(pc,LOP_ACQ_PC_INFO)) ||
       !lop_acq_array(o,pc,0x150,10,&levels) || levels.count!=10 ||
       !lop_acq_read(o,o->data,0x168,&constants,sizeof constants) ||
       !(n.constants=o->identity(constants,LOP_ACQ_CONSTANTS)) ||
       !lop_acq_global(o,0x644ac68,&ready,1) || !(ready&1) ||
       !lop_acq_humanity_stat(o,&n))return false;
    for(int32_t i=0;i<10;i++) {
        int32_t values[2];
        if(!lop_acq_read(o,(void *)levels.data,(size_t)i*80+0x30,values,sizeof values) ||
           values[0]!=i+1 || values[1]!=lop_acq_humanity_next[i])return false;
    }
    if(a->humanity_max(constants)!=1800 || !lop_acq_current(o))return false;
    LOPHumanitySample witness=n;
    n.points=a->stat(o->component,54);
    if(!lop_acq_humanity_stat(o,&n) || n.entry!=witness.entry ||
       n.delegate_storage!=witness.delegate_storage || n.delegate!=witness.delegate ||
       n.listener_name!=witness.listener_name)return false;
    n.band=a->humanity_band(o->data);
    if(!lop_acq_current(o) || a->humanity_points(o->data)!=n.points ||
       !lop_acq_read(o,o->save,0xc8,&saved_band,sizeof saved_band) ||
       !lop_acq_read(o,o->save,0xcc,&saved_points,sizeof saved_points) ||
       !lop_acq_read(o,o->data,0x1c8,&n.timer,sizeof n.timer) ||
       saved_points!=n.points || saved_band!=n.band || !n.band ||
       n.band!=lop_acq_band(n.points) || !lop_acq_current(o) ||
       !lop_acq_ptr(o,(void *)o->image,0x63022a8,system) ||
       o->identity(system,LOP_ACQ_HUMANITY_SYSTEM)!=n.system ||
       !lop_acq_ptr(o,system,0x78,db) || o->identity(db,LOP_ACQ_HUMANITY_DB)!=n.db ||
       !lop_acq_ptr(o,(void *)o->image,0x6752728,pc) || o->identity(pc,LOP_ACQ_PC_INFO)!=n.pc_info ||
       !lop_acq_ptr(o,o->data,0x168,constants) || o->identity(constants,LOP_ACQ_CONSTANTS)!=n.constants ||
       !lop_acq_humanity_stat(o,&n) || n.entry!=witness.entry ||
       n.delegate_storage!=witness.delegate_storage || n.delegate!=witness.delegate ||
       n.listener_name!=witness.listener_name)return false;
    *s=n;return true;
}
static inline bool lop_acq_humanity_same(LOPHumanitySample a,LOPHumanitySample b) {
    return a.system==b.system && a.db==b.db && a.pc_info==b.pc_info &&
        a.constants==b.constants && a.delegate==b.delegate && a.entry==b.entry &&
        a.delegate_storage==b.delegate_storage && a.listener_name==b.listener_name;
}
// Durable query witness is value-only: do not cache native row/delegate
// storage pointers between commands. Fresh actual same-turn sampling still
// checks those pointers before/after the one-shot mutation.
typedef struct {
    uint64_t system,db,pc_info,constants,delegate,listener_name,timer;
    int32_t points,band;
} LOPHumanityValue;
static inline LOPHumanityValue lop_acq_humanity_value(LOPHumanitySample s){
    return (LOPHumanityValue){s.system,s.db,s.pc_info,s.constants,s.delegate,s.listener_name,s.timer,s.points,s.band};
}
static inline bool lop_acq_humanity_value_same(LOPHumanityValue a,LOPHumanityValue b){
    return a.system==b.system&&a.db==b.db&&a.pc_info==b.pc_info&&a.constants==b.constants&&
      a.delegate==b.delegate&&a.listener_name==b.listener_name&&a.timer==b.timer&&a.points==b.points&&a.band==b.band;
}
typedef struct {
    uint64_t token,request;
    int32_t before_points,before_band,delta,target_band;
    bool accepted_band_change; // explicit reviewed native narrative/buff threshold effect
} LOPHumanityRequest;
static inline LOPAcqResult lop_acq_humanity(const LOPAcqNativeAPI *a,const LOPAcqOwner *o,
    const LOPHumanityRequest *r,const LOPHumanityValue *expected,bool confirmed,LOPAcqClaim claim,void *ctx,LOPHumanitySample *out) {
    if(out)memset(out,0,sizeof *out);
    if(!a || !a->add_stat || !o || !r || !expected || !confirmed || !claim || !out || !r->request ||
       !r->delta || r->before_points<0 || r->before_points>1800 ||
       r->delta>1800-r->before_points || r->delta<-r->before_points ||
       r->target_band!=lop_acq_band(r->before_points+r->delta) ||
       (r->target_band!=r->before_band && !r->accepted_band_change))return LOP_ACQ_NOT_EVALUATED;
    if(r->token!=o->token)return LOP_ACQ_STALE;
    LOPHumanitySample before,now;if(!lop_acq_humanity_get(a,o,&before))return LOP_ACQ_NOT_EVALUATED;
    if(before.points!=r->before_points || before.band!=r->before_band||
       !lop_acq_humanity_value_same(*expected,lop_acq_humanity_value(before)))return LOP_ACQ_STALE;
    if(!claim(ctx,r->request,r->token))return LOP_ACQ_ALREADY_CLAIMED;
    if(!lop_acq_humanity_get(a,o,&now) || !lop_acq_humanity_same(before,now) ||
       now.points!=before.points || now.band!=before.band || now.timer!=before.timer)return LOP_ACQ_UNKNOWN;
    // Actual vanilla acquisition path: signed change, native normal notify.
    // No fabricated Humanity record; legitimate band event30 is collateral.
    // Only a gain starts the game's deferred save. A loss waits for the next
    // ordinary save, with the timer as it was.
    a->add_stat(o->component,54,r->delta,true,true);
    if(!lop_acq_humanity_get(a,o,&now) || !lop_acq_humanity_same(before,now) ||
       now.points!=before.points+r->delta || now.band!=r->target_band ||
       (r->delta>0?!now.timer || now.timer==before.timer:now.timer!=before.timer))return LOP_ACQ_UNKNOWN;
    *out=now;return LOP_ACQ_LIVE_DEFERRED_SAVE_PENDING;
}

typedef struct {
    uint64_t system,inventory,locker,asset,stack,buffer,name;
    uintptr_t common,stack_pointer;
    int32_t occupied,stored,capacity;
} LOPGrantSample;
// Ordinary existing Sawtoothed Wheel only, not arbitrary FName input. Role
// 2/5, base cap30, stackable, not NGP-only-one, no current collection entry.
// Read-only prospective capacity uses the existing item native max getter.
// Native CanGain(FName,...) creates IDs: only after explicit claimed action.
static inline bool lop_acq_count_stack(const LOPAcqOwner *o,const void *holder,size_t offset,
                                       uint64_t name,const void *common,void **stack,int32_t *count) {
    LOPAcqArray items;if(!lop_acq_array(o,holder,offset,4096,&items))return false;
    *stack=NULL;*count=0;
    for(int32_t i=0;i<items.count;i++) {
        void *item=NULL,*row=NULL;uint64_t code=0;int32_t units=0;
        if(!lop_acq_read(o,(void *)items.data,(size_t)i*sizeof item,&item,sizeof item) ||
           !o->identity(item,LOP_ACQ_ITEM) || !lop_acq_read(o,item,0x38,&row,sizeof row) ||
           !row || !lop_acq_read(o,row,0x28,&code,sizeof code))return false;
        if(code!=name)continue;
        if(row!=common || *stack || !o->identity(item,LOP_ACQ_ORDINARY_ITEM)||!o->ordinary_item||
           !o->ordinary_item(item,name,common)||!lop_acq_read(o,item,0x40,&units,sizeof units) ||
           units<1 || units>999999)return false;
        *stack=item;*count=units;
    }
    return true;
}
static inline bool lop_acq_grant_get(const LOPAcqNativeAPI *a,const LOPAcqOwner *o,LOPGrantSample *s) {
    if(!a || !s || !a->find_common || !a->collection || !a->max_stack || !a->inventory_count ||
       !a->locker_count || !a->pending_count || !o || !o->find_name || !lop_acq_current(o))return false;
    LOPGrantSample n={0};void *sys=NULL,*inventory=NULL,*locker=NULL,*buff=NULL,*asset=NULL,*item=NULL,*stored=NULL;
    if(!lop_acq_global(o,0x6302220,&sys,sizeof sys) || !(n.system=o->identity(sys,LOP_ACQ_ITEM_SYSTEM)) ||
       !lop_acq_ptr(o,sys,0x38,o->instance) ||
       !lop_acq_read(o,sys,0x180,&inventory,sizeof inventory) || !(n.inventory=o->identity(inventory,LOP_ACQ_INVENTORY)) ||
       !lop_acq_read(o,sys,0x190,&locker,sizeof locker) || !(n.locker=o->identity(locker,LOP_ACQ_LOCKER)) ||
       inventory==locker || !lop_acq_ptr(o,inventory,0x20,sys) || !lop_acq_ptr(o,locker,0x20,sys) ||
       !lop_acq_global(o,0x6302268,&buff,sizeof buff) || !(n.buffer=o->identity(buff,LOP_ACQ_SPECIAL_BUFF)) ||
       !lop_acq_ptr(o,buff,0x38,o->instance) ||
       !lop_acq_global(o,0x6752898,&asset,sizeof asset) || !(n.asset=o->identity(asset,LOP_ACQ_ITEM_INFO)) ||
       !(n.name=o->find_name("Consume_Throw_Gear")) || !(uint32_t)n.name || !lop_acq_current(o))return false;
    const void *common=a->find_common(&n.name);
    uint64_t code=0;uint8_t category[2]={0},stackable=0,only_one=1;int32_t base=0;
    if(!common || !lop_acq_read(o,common,0x28,&code,sizeof code) || code!=n.name ||
       !lop_acq_read(o,common,0x48,category,sizeof category) || category[0]!=2 || category[1]!=5 ||
       !lop_acq_read(o,common,0x134,&stackable,1) || stackable!=1 ||
       !lop_acq_read(o,common,0x138,&base,sizeof base) || base!=30 ||
       !lop_acq_read(o,common,0x192,&only_one,1) || only_one!=0 ||
       !lop_acq_count_stack(o,inventory,0x1e8,n.name,common,&item,&n.occupied) || !item ||
       !(n.stack=o->identity(item,LOP_ACQ_ORDINARY_ITEM)) || n.occupied>30 ||
       !lop_acq_count_stack(o,locker,0x100,n.name,common,&stored,&n.stored) ||
       !lop_acq_current(o))return false;
    (void)stored;
    n.common=(uintptr_t)common;n.stack_pointer=(uintptr_t)item;
    if(o->identity(item,LOP_ACQ_ORDINARY_ITEM)!=n.stack||a->collection(item)!=NULL || !lop_acq_current(o) ||
       a->inventory_count(inventory,n.name)!=n.occupied || !lop_acq_current(o) ||
       a->locker_count(locker,n.name)!=n.stored || !lop_acq_current(o) ||
       a->pending_count((const unsigned char *)sys+0x90,n.name)!=0 ||
       !lop_acq_current(o) || a->pending_count((const unsigned char *)sys+0x108,n.name)!=0 ||
       !lop_acq_current(o))return false;
    int32_t cap=a->max_stack(item);if(!lop_acq_current(o) || cap<n.occupied || cap<1)return false;
    n.capacity=cap>30?30:cap;
    void *fresh_item=NULL,*fresh_stored=NULL; int32_t fresh_count=0,fresh_locker_count=0;
    if(!lop_acq_ptr(o,(void *)o->image,0x6302220,sys) ||
       o->identity(sys,LOP_ACQ_ITEM_SYSTEM)!=n.system ||
       !lop_acq_ptr(o,sys,0x180,inventory) || o->identity(inventory,LOP_ACQ_INVENTORY)!=n.inventory ||
       !lop_acq_ptr(o,sys,0x190,locker) || o->identity(locker,LOP_ACQ_LOCKER)!=n.locker ||
       !lop_acq_ptr(o,(void *)o->image,0x6302268,buff) || o->identity(buff,LOP_ACQ_SPECIAL_BUFF)!=n.buffer ||
       !lop_acq_ptr(o,(void *)o->image,0x6752898,asset) || o->identity(asset,LOP_ACQ_ITEM_INFO)!=n.asset ||
       !lop_acq_count_stack(o,inventory,0x1e8,n.name,common,&fresh_item,&fresh_count) ||
       !lop_acq_count_stack(o,locker,0x100,n.name,common,&fresh_stored,&fresh_locker_count) ||
       fresh_item!=item || o->identity(fresh_item,LOP_ACQ_ORDINARY_ITEM)!=n.stack || fresh_count!=n.occupied ||
       fresh_locker_count!=n.stored || !lop_acq_current(o))return false;
    *s=n;return true;
}
static inline bool lop_acq_grant_same(LOPGrantSample a,LOPGrantSample b) {
    return a.system==b.system && a.inventory==b.inventory && a.locker==b.locker &&
        a.asset==b.asset && a.stack==b.stack && a.buffer==b.buffer && a.name==b.name &&
        a.common==b.common && a.stack_pointer==b.stack_pointer && a.capacity==b.capacity;
}
typedef struct {
    uint64_t system,inventory,locker,asset,stack,buffer,name;
    int32_t occupied,stored,capacity;
} LOPGrantValue;
static inline LOPGrantValue lop_acq_grant_value(LOPGrantSample s){
    return (LOPGrantValue){s.system,s.inventory,s.locker,s.asset,s.stack,s.buffer,s.name,s.occupied,s.stored,s.capacity};
}
static inline bool lop_acq_grant_value_same(LOPGrantValue a,LOPGrantValue b){
    return a.system==b.system&&a.inventory==b.inventory&&a.locker==b.locker&&a.asset==b.asset&&
      a.stack==b.stack&&a.buffer==b.buffer&&a.name==b.name&&a.occupied==b.occupied&&a.stored==b.stored&&a.capacity==b.capacity;
}
typedef struct {
    uint64_t token,request,stack_identity;
    int32_t occupied,stored,capacity,amount;
} LOPGrantRequest;
static inline LOPAcqResult lop_acq_grant(const LOPAcqNativeAPI *a,const LOPAcqOwner *o,
    const LOPGrantRequest *r,const LOPGrantValue *expected,bool confirmed,LOPAcqClaim claim,void *ctx,LOPGrantSample *out) {
    if(out)memset(out,0,sizeof *out);
    if(!a || !a->can_gain || !a->gain || !o || !r || !expected || !confirmed || !claim || !out ||
       !r->request || r->amount<1 || r->amount>30)return LOP_ACQ_NOT_EVALUATED;
    if(r->token!=o->token)return LOP_ACQ_STALE;
    LOPGrantSample before,now;
    if(!lop_acq_grant_get(a,o,&before))return LOP_ACQ_NOT_EVALUATED;
    if(before.stack!=r->stack_identity || before.occupied!=r->occupied ||
       before.stored!=r->stored || before.capacity!=r->capacity||
       !lop_acq_grant_value_same(*expected,lop_acq_grant_value(before)))return LOP_ACQ_STALE;
    if(r->amount>before.capacity-before.occupied)return LOP_ACQ_REFUSED;
    if(!claim(ctx,r->request,r->token))return LOP_ACQ_ALREADY_CLAIMED;
    if(!lop_acq_grant_get(a,o,&now) || !lop_acq_grant_same(before,now) ||
       before.occupied!=now.occupied || before.stored!=now.stored)return LOP_ACQ_UNKNOWN;
    void *sys=NULL,*inventory=NULL;
    if(!lop_acq_global(o,0x6302220,&sys,sizeof sys) || o->identity(sys,LOP_ACQ_ITEM_SYSTEM)!=before.system ||
       !lop_acq_read(o,sys,0x180,&inventory,sizeof inventory) ||
       o->identity(inventory,LOP_ACQ_INVENTORY)!=before.inventory || !lop_acq_current(o))return LOP_ACQ_UNKNOWN;
    int32_t overflow=-1;int32_t admission=a->can_gain(inventory,before.name,r->amount,&overflow);
    if(!lop_acq_grant_get(a,o,&now) || !lop_acq_grant_same(before,now) ||
       before.occupied!=now.occupied || before.stored!=now.stored)return LOP_ACQ_UNKNOWN;
    if(admission!=0)return (admission==1 || admission==2 || admission==3 || admission==5)?
        LOP_ACQ_REFUSED:LOP_ACQ_UNKNOWN;
    if(overflow!=0 || !lop_acq_ptr(o,sys,0x180,inventory) ||
       o->identity(inventory,LOP_ACQ_INVENTORY)!=before.inventory || !lop_acq_current(o))return LOP_ACQ_UNKNOWN;
    const int32_t accepted=a->gain(inventory,before.name,r->amount);
    if(!lop_acq_grant_get(a,o,&now) || !lop_acq_grant_same(before,now) ||
       accepted!=r->amount || now.occupied!=before.occupied+r->amount ||
       now.stored!=before.stored)return LOP_ACQ_UNKNOWN;
    *out=now;
    // The stock direct grant leaves persistence to game save lifecycle.
    // Do not invent a forced additional save or durable acknowledgement.
    return LOP_ACQ_LIVE_NORMAL_SAVE_PENDING;
}
#endif
