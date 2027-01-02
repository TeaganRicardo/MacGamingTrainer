#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "../../native/LiesOfPAcquisition.h"

#define IMG ((uintptr_t)0x10000000000)
enum { GOOD, BAD_MIRROR, BAD_TIMER, LOST_AFTER_ADD, WRONG_BAND, BAD_DELTA,
       DENIED, OVERFLOW, ADMIT_DIRTY, LOST_ADMISSION, PARTIAL, SPILL, REPLACED,
       LOST_GRANT, COLLECTION, DYNAMIC_CAP };
static struct {
    unsigned char player[0x1100],data[0x200],save[0x200],instance[0x200],component[0x120],
        list[0x100],rows[196][40],delegate[48],hum[0x100],db[0x80],pc[0x200],levels[10][80],
        constants[0x80],mgr[0x40],cache[197],item_sys[0x200],inventory[0x260],locker[0x120],
        buff[0x80],item_asset[0x80],item[0x80],stored[0x80],derived[0x80],common[0x1c0],derived_common[0x1c0];
    LOPAcqListener listeners[2];
    void *inventory_items[2],*locker_items[2];
    bool valid,ordinary_ok;
    int scenario,points,cap,pending_count;
    uint64_t claim_id,stack_id;
    unsigned additions,admissions,grants;
} f;
static const uint64_t stockname=0x1234,listener=0x4356;
static void put(void *p,size_t offset,const void *v,size_t n) {memcpy((unsigned char *)p+offset,v,n);}
static void ptr(void *p,size_t offset,const void *v) {put(p,offset,&v,sizeof v);}
static void u64(void *p,size_t offset,uint64_t v) {put(p,offset,&v,sizeof v);}
static void i32(void *p,size_t offset,int32_t v) {put(p,offset,&v,sizeof v);}
static int32_t val(const void *p,size_t offset) {int32_t v;memcpy(&v,(const unsigned char *)p+offset,sizeof v);return v;}
static void arr(void *p,size_t offset,const void *data,int32_t n) {
    LOPAcqArray a={(uintptr_t)data,n,n};put(p,offset,&a,sizeof a);
}
static bool mapped(uintptr_t addr,void *out,size_t n) {
    // Sparse synthetic executable globals, not mapped real process data.
    if(addr>=IMG && addr<IMG+0x7000000) {
        const size_t r=addr-IMG;
        const void *p=NULL;
        switch(r) {
        case 0x644d1a8:p=f.mgr;break;
        case 0x63022a8:p=f.hum;break;
        case 0x6752728:p=f.pc;break;
        case 0x6302220:p=f.item_sys;break;
        case 0x6302268:p=f.buff;break;
        case 0x6752898:p=f.item_asset;break;
        case 0x644d1b0:{
            LOPAcqWeak w={1,11};if(n!=sizeof w)return false;memcpy(out,&w,n);return true;
        }
        case 0x6615e38:{
            LOPAcqArray a={(uintptr_t)f.cache,197,197};if(n!=sizeof a)return false;memcpy(out,&a,n);return true;
        }
        case 0x6301538:case 0x644ac68:{
            if(n!=1)return false;*(uint8_t *)out=1;return true;
        }
        case 0x6301530:{
            if(n!=sizeof listener)return false;memcpy(out,&listener,n);return true;
        }
        default:return false;
        }
        if(n!=sizeof p)return false;memcpy(out,&p,n);return true;
    }
    const struct {const void *p;size_t n;} regions[]={
#define REGION(name) {f.name,sizeof f.name}
        REGION(player),REGION(data),REGION(save),REGION(instance),REGION(component),REGION(list),
        REGION(rows),REGION(delegate),REGION(hum),REGION(db),REGION(pc),REGION(levels),REGION(constants),
        REGION(mgr),REGION(cache),REGION(item_sys),REGION(inventory),REGION(locker),REGION(buff),
        REGION(item_asset),REGION(item),REGION(stored),REGION(derived),REGION(common),REGION(derived_common),REGION(listeners),
        REGION(inventory_items),REGION(locker_items)
#undef REGION
    };
    for(size_t i=0;i<sizeof regions/sizeof regions[0];i++) {
        uintptr_t base=(uintptr_t)regions[i].p;
        if(addr>=base && addr-base<=regions[i].n && n<=regions[i].n-(addr-base)) {
            memcpy(out,(const void *)addr,n);return true;
        }
    }
    return false;
}
static bool current(void *ctx) {assert(ctx==&f);return f.valid;}
static void *weak(const LOPAcqWeak *w) {
    if(w->index==1 && w->serial==11)return f.instance;
    if(w->index==2 && w->serial==22)return f.player;
    if(w->index==3 && w->serial==33)return f.list;
    return NULL;
}
static uint64_t identity(void *p,LOPAcqKind k) {
    switch(k) {
    case LOP_ACQ_HUMANITY_SYSTEM:return p==f.hum?101:0;
    case LOP_ACQ_HUMANITY_DB:return p==f.db?102:0;
    case LOP_ACQ_PC_INFO:return p==f.pc?103:0;
    case LOP_ACQ_CONSTANTS:return p==f.constants?104:0;
    case LOP_ACQ_ITEM_SYSTEM:return p==f.item_sys?105:0;
    case LOP_ACQ_INVENTORY:return p==f.inventory?106:0;
    case LOP_ACQ_LOCKER:return p==f.locker?107:0;
    case LOP_ACQ_ITEM_INFO:return p==f.item_asset?108:0;
    case LOP_ACQ_SPECIAL_BUFF:return p==f.buff?109:0;
    case LOP_ACQ_ITEM:return p==f.item?f.stack_id:p==f.stored?888:p==f.derived?999:0;
    case LOP_ACQ_ORDINARY_ITEM:return p==f.item?f.stack_id:p==f.stored?888:0;
    }
    return 0;
}
static bool ordinary(void *p,uint64_t name,const void *row){return f.ordinary_ok&&(p==f.item||p==f.stored)&&name==stockname&&row==f.common;}
static uint64_t find_name(const char *s) {assert(!strcmp(s,"Consume_Throw_Gear"));return stockname;}
static bool claim(void *ctx,uint64_t request,uint64_t token) {
    assert(ctx==&f && token==42 && request);
    if(f.claim_id)return false;f.claim_id=request;return true;
}
static int32_t stat(void *p,uint8_t id) {assert(p==f.component && id==54);return f.points;}
static int32_t points(void *p) {assert(p==f.data);return val(f.save,0xcc);}
static int32_t band(void *p) {assert(p==f.data);return val(f.save,0xc8);}
static int32_t maxhumanity(void *p) {assert(p==f.constants);return 1800;}
static void add(void *p,uint8_t id,int32_t d,bool x,bool y) {
    assert(p==f.component && id==54 && d && x && y && f.claim_id);f.additions++;
    f.points+=d-(f.scenario==BAD_DELTA);
    if(f.scenario!=BAD_MIRROR)i32(f.save,0xcc,f.points);
    i32(f.save,0xc8,lop_acq_band(f.points)+(f.scenario==WRONG_BAND));
    if((d>0)==(f.scenario!=BAD_TIMER))u64(f.data,0x1c8,2);
    if(f.scenario==LOST_AFTER_ADD)f.valid=false;
}
static const void *common(const uint64_t *name) {assert(*name==stockname);return f.common;}
static const void *collection(const void *item) {assert(item==f.item);return f.scenario==COLLECTION?f.common:NULL;}
static int32_t maxstack(void *item) {assert(item==f.item);return f.cap;}
static int32_t inv_count(void *inventory,uint64_t name) {assert(inventory==f.inventory&&name==stockname);return val(f.item,0x40);}
static int32_t locker_count(void *locker,uint64_t name) {assert(locker==f.locker&&name==stockname);return val(f.stored,0x40);}
static int32_t pending(const void *set,uint64_t name) {
    assert((set==f.item_sys+0x90 || set==f.item_sys+0x108)&&name==stockname);return f.pending_count;
}
static int32_t admit(void *inv,uint64_t n,int32_t count,int32_t *overflow) {
    assert(inv==f.inventory && n==stockname && count==2 && f.claim_id);f.admissions++;
    *overflow=f.scenario==OVERFLOW?1:0;
    if(f.scenario==ADMIT_DIRTY)i32(f.item,0x40,5);
    if(f.scenario==LOST_ADMISSION)f.valid=false;
    return f.scenario==DENIED?3:0;
}
static int32_t gain(void *inv,uint64_t n,int32_t count) {
    assert(inv==f.inventory && n==stockname && count==2 && f.claim_id && f.admissions==1);f.grants++;
    i32(f.item,0x40,3+count-(f.scenario==PARTIAL));
    if(f.scenario==SPILL)i32(f.stored,0x40,2);
    if(f.scenario==REPLACED)f.stack_id++;
    if(f.scenario==LOST_GRANT)f.valid=false;
    return count-(f.scenario==PARTIAL);
}
static const LOPAcqNativeAPI api={stat,add,points,band,maxhumanity,common,collection,
    maxstack,inv_count,locker_count,pending,admit,gain};
static LOPAcqOwner owner;
static LOPHumanityRequest hr;
static LOPGrantRequest gr;
static LOPHumanitySample hs;
static LOPGrantSample gs;
static LOPHumanityValue hv;static LOPGrantValue gv;
static void setup(int scenario) {
    memset(&f,0,sizeof f);f.valid=true;f.ordinary_ok=true;f.scenario=scenario;f.points=119;f.cap=30;f.stack_id=777;
    ptr(f.player,0x1008,f.save);ptr(f.player,0x8c0,f.component);ptr(f.data,0xa0,f.save);
    ptr(f.data,0x38,f.instance);ptr(f.component,0xe0,f.list);f.instance[0x1d9]=6;
    LOPAcqWeak pr={2,22},li={3,33};put(f.mgr,0x1c,&pr,sizeof pr);
    ptr(f.hum,0x38,f.instance);ptr(f.hum,0x78,f.db);ptr(f.data,0x168,f.constants);
    arr(f.pc,0x150,f.levels,10);
    for(int i=0;i<10;i++) {i32(f.levels[i],0x30,i+1);i32(f.levels[i],0x34,lop_acq_humanity_next[i]);}
    arr(f.list,0x28,f.rows,196);
    f.cache[54]=54;
    u64(f.rows[53],0,IMG+0x584f248);f.rows[53][8]=54;
    ptr(f.rows[53],0x18,f.delegate);i32(f.rows[53],0x20,3);
    u64(f.delegate,0,IMG+0x57f2350);u64(f.delegate,0x10,555);put(f.delegate,0x18,&li,sizeof li);
    u64(f.delegate,0x20,IMG+0x12fa524);
    f.listeners[0]=(LOPAcqListener){pr,listener};arr(f.component,0x108,f.listeners,1);
    i32(f.save,0xcc,f.points);i32(f.save,0xc8,1);u64(f.data,0x1c8,1);

    ptr(f.item_sys,0x38,f.instance);ptr(f.item_sys,0x180,f.inventory);ptr(f.item_sys,0x190,f.locker);
    ptr(f.inventory,0x20,f.item_sys);ptr(f.locker,0x20,f.item_sys);ptr(f.buff,0x38,f.instance);
    f.inventory_items[0]=f.item;f.locker_items[0]=f.stored;
    arr(f.inventory,0x1e8,f.inventory_items,1);arr(f.locker,0x100,f.locker_items,1);
    ptr(f.item,0x38,f.common);ptr(f.stored,0x38,f.common);ptr(f.derived,0x38,f.derived_common);u64(f.derived_common,0x28,stockname+1);i32(f.item,0x40,3);i32(f.stored,0x40,1);
    u64(f.common,0x28,stockname);f.common[0x48]=2;f.common[0x49]=5;f.common[0x134]=1;i32(f.common,0x138,30);

    owner=(LOPAcqOwner){IMG,f.player,f.data,f.save,f.instance,f.component,f.list,42,
        {current,&f},mapped,weak,identity,ordinary,find_name};
    hr=(LOPHumanityRequest){42,1,119,1,1,2,true};
    gr=(LOPGrantRequest){42,1,777,3,1,30,2};
    LOPHumanitySample before_h={0};LOPGrantSample before_g={0};
    assert(lop_acq_humanity_get(&api,&owner,&before_h));hv=lop_acq_humanity_value(before_h);
    (void)lop_acq_grant_get(&api,&owner,&before_g);gv=lop_acq_grant_value(before_g);
}
static LOPAcqResult h(bool yes) {return lop_acq_humanity(&api,&owner,&hr,&hv,yes,claim,&f,&hs);}
static LOPAcqResult g(bool yes) {return lop_acq_grant(&api,&owner,&gr,&gv,yes,claim,&f,&gs);}
static void h_no(LOPAcqResult expected){assert(h(true)==expected && !f.claim_id && !f.additions);}
static void g_no(LOPAcqResult expected){assert(g(true)==expected && !f.claim_id && !f.admissions && !f.grants);}
int main(void) {
    assert(lop_acq_class_rva(LOP_ACQ_PC_INFO)==0x47872e0 &&
           lop_acq_class_rva(LOP_ACQ_ITEM_INFO)==0x4909bbc &&
           lop_acq_class_rva((LOPAcqKind)-1)==0);
    setup(GOOD);assert(h(true)==LOP_ACQ_LIVE_DEFERRED_SAVE_PENDING && hs.points==120 &&
       hs.band==2 && hs.timer==2 && f.additions==1);
    assert(h(true)!=LOP_ACQ_LIVE_DEFERRED_SAVE_PENDING && f.additions==1);
    setup(GOOD);hr.accepted_band_change=false;h_no(LOP_ACQ_NOT_EVALUATED);
    setup(GOOD);assert(h(false)==LOP_ACQ_NOT_EVALUATED && !f.claim_id);
    setup(GOOD);hr.token++;h_no(LOP_ACQ_STALE);
    setup(GOOD);hr.before_points=118;hr.target_band=1;h_no(LOP_ACQ_STALE);
    setup(GOOD);hr.delta=0;h_no(LOP_ACQ_NOT_EVALUATED);
    // A loss keeps the save timer as it was. One that starts it is not this edit.
    setup(GOOD);hr.delta=-119;hr.target_band=1;assert(h(true)==LOP_ACQ_LIVE_DEFERRED_SAVE_PENDING && !hs.points &&
       hs.band==1 && hs.timer==1 && f.additions==1);
    setup(BAD_TIMER);hr.delta=-1;hr.target_band=1;assert(h(true)==LOP_ACQ_UNKNOWN && f.additions==1);
    setup(GOOD);hr.delta=-120;hr.target_band=0;h_no(LOP_ACQ_NOT_EVALUATED);
    setup(GOOD);hr.delta=1682;h_no(LOP_ACQ_NOT_EVALUATED);
    setup(GOOD);f.cache[54]=0;h_no(LOP_ACQ_NOT_EVALUATED);
    setup(GOOD);u64(f.delegate,0x20,IMG+0x12fa528);h_no(LOP_ACQ_NOT_EVALUATED);
    setup(GOOD);f.delegate[0x1c]++;h_no(LOP_ACQ_NOT_EVALUATED);
    setup(GOOD);f.listeners[0].owner.serial++;h_no(LOP_ACQ_NOT_EVALUATED);
    setup(GOOD);f.listeners[1]=f.listeners[0];arr(f.component,0x108,f.listeners,2);h_no(LOP_ACQ_NOT_EVALUATED);
    setup(GOOD);i32(f.levels[5],0x34,760);h_no(LOP_ACQ_NOT_EVALUATED);
    setup(GOOD);ptr(f.hum,0x78,f.item);h_no(LOP_ACQ_NOT_EVALUATED);
    setup(GOOD);i32(f.save,0xcc,118);h_no(LOP_ACQ_NOT_EVALUATED);
    setup(GOOD);f.instance[0x1d9]=7;h_no(LOP_ACQ_NOT_EVALUATED);
    setup(GOOD);f.valid=false;h_no(LOP_ACQ_NOT_EVALUATED);
    const int hpost[]={BAD_MIRROR,BAD_TIMER,LOST_AFTER_ADD,WRONG_BAND,BAD_DELTA};
    for(size_t i=0;i<sizeof hpost/sizeof hpost[0];i++) {
        setup(hpost[i]);assert(h(true)==LOP_ACQ_UNKNOWN && f.additions==1);
        assert(h(true)!=LOP_ACQ_LIVE_DEFERRED_SAVE_PENDING && f.additions==1);
    }
    setup(GOOD);assert(g(true)==LOP_ACQ_LIVE_NORMAL_SAVE_PENDING && gs.occupied==5 &&
        gs.stored==1 && gs.stack==777 && f.admissions==1 && f.grants==1 && val(f.data,0x1c8)==1);
    assert(g(true)!=LOP_ACQ_LIVE_NORMAL_SAVE_PENDING && f.grants==1);
    setup(GOOD);assert(g(false)==LOP_ACQ_NOT_EVALUATED && !f.claim_id && !f.admissions);
    // Legitimate unrelated derived inventory/locker rows are enumerated
    // read-only, not promoted to an ordinary grant target. A derived item
    // bearing the exact Wheel code and even matching stock row is refused.
    setup(GOOD);f.inventory_items[1]=f.derived;arr(f.inventory,0x1e8,f.inventory_items,2);
    assert(g(true)==LOP_ACQ_LIVE_NORMAL_SAVE_PENDING&&f.grants==1&&gs.occupied==5);
    setup(GOOD);f.locker_items[1]=f.derived;arr(f.locker,0x100,f.locker_items,2);
    assert(g(true)==LOP_ACQ_LIVE_NORMAL_SAVE_PENDING&&f.grants==1&&gs.stored==1);
    setup(GOOD);ptr(f.derived,0x38,f.common);i32(f.derived,0x40,3);f.inventory_items[0]=f.derived;
    g_no(LOP_ACQ_NOT_EVALUATED);
    setup(GOOD);ptr(f.derived,0x38,f.common);i32(f.derived,0x40,1);f.locker_items[0]=f.derived;
    g_no(LOP_ACQ_NOT_EVALUATED);
    setup(GOOD);f.ordinary_ok=false;g_no(LOP_ACQ_NOT_EVALUATED);
    setup(GOOD);++gv.inventory;g_no(LOP_ACQ_STALE);
    setup(GOOD);++gv.asset;g_no(LOP_ACQ_STALE);
    setup(GOOD);++hv.db;h_no(LOP_ACQ_STALE);
    setup(GOOD);++hv.timer;h_no(LOP_ACQ_STALE);
    setup(GOOD);gr.token++;g_no(LOP_ACQ_STALE);
    setup(GOOD);gr.stack_identity++;g_no(LOP_ACQ_STALE);
    setup(GOOD);gr.occupied++;g_no(LOP_ACQ_STALE);
    setup(GOOD);gr.stored++;g_no(LOP_ACQ_STALE);
    setup(GOOD);gr.amount=28;g_no(LOP_ACQ_REFUSED);
    setup(DYNAMIC_CAP);f.cap=4;gr.capacity=4;gv.capacity=4;g_no(LOP_ACQ_REFUSED);
    setup(GOOD);f.pending_count=1;g_no(LOP_ACQ_NOT_EVALUATED);
    setup(GOOD);f.common[0x192]=1;g_no(LOP_ACQ_NOT_EVALUATED);
    setup(GOOD);f.common[0x49]=4;g_no(LOP_ACQ_NOT_EVALUATED);
    setup(GOOD);i32(f.common,0x138,99);g_no(LOP_ACQ_NOT_EVALUATED);
    setup(GOOD);ptr(f.item_sys,0x38,f.player);g_no(LOP_ACQ_NOT_EVALUATED);
    setup(GOOD);ptr(f.locker,0x20,f.player);g_no(LOP_ACQ_NOT_EVALUATED);
    setup(GOOD);arr(f.inventory,0x1e8,f.inventory_items,0);g_no(LOP_ACQ_NOT_EVALUATED);
    setup(GOOD);f.inventory_items[1]=f.item;arr(f.inventory,0x1e8,f.inventory_items,2);
    g_no(LOP_ACQ_NOT_EVALUATED);
    setup(COLLECTION);g_no(LOP_ACQ_NOT_EVALUATED);
    setup(DENIED);assert(g(true)==LOP_ACQ_REFUSED && f.admissions==1 && !f.grants);
    assert(g(true)==LOP_ACQ_ALREADY_CLAIMED && f.admissions==1 && !f.grants);
    const int admitpost[]={OVERFLOW,ADMIT_DIRTY,LOST_ADMISSION};
    for(size_t i=0;i<sizeof admitpost/sizeof admitpost[0];i++) {
        setup(admitpost[i]);assert(g(true)==LOP_ACQ_UNKNOWN && f.admissions==1 && !f.grants);
        assert(g(true)!=LOP_ACQ_LIVE_NORMAL_SAVE_PENDING && !f.grants);
    }
    const int grantpost[]={PARTIAL,SPILL,REPLACED,LOST_GRANT};
    for(size_t i=0;i<sizeof grantpost/sizeof grantpost[0];i++) {
        setup(grantpost[i]);assert(g(true)==LOP_ACQ_UNKNOWN && f.grants==1);
        assert(g(true)!=LOP_ACQ_LIVE_NORMAL_SAVE_PENDING && f.grants==1);
    }
    puts("lies_of_p_native_acquisition_adapter_ok");
}
