#define MGT_LOP_STOCK_COMPONENT_FIXTURE
#include "../../native/LiesOfPStockComponents.h"
#include <assert.h>
#include <stdio.h>
static uint8_t pc[0x1100],npc[0x1500],act[0xdc0],enemy_act[0xdc0],eq[0x270],
    pc_type[0xa0],npc_type[0xa0],actor_pc_base[0xa0],actor_npc_base[0xa0],
    native_act[0xa0],native_eq[0xa0],bp_meta[0xa0],pkg_meta[0xa0],
    pc_bp[0xa0],npc_bp[0xa0],eq_bp[0xa0],foreign_bp[0xa0],
    pc_pkg[0xa0],npc_pkg[0xa0],eq_pkg[0xa0],foreign_pkg[0xa0];
typedef struct {uint8_t *data;size_t size;uint64_t id;} Obj;
#define OBJ(a,i) {a,sizeof a,i}
static Obj objects[]={OBJ(pc,1),OBJ(npc,2),OBJ(act,3),OBJ(enemy_act,4),OBJ(eq,5),
    OBJ(pc_type,6),OBJ(npc_type,7),OBJ(actor_pc_base,8),OBJ(actor_npc_base,9),
    OBJ(native_act,10),OBJ(native_eq,11),OBJ(bp_meta,12),OBJ(pkg_meta,13),
    OBJ(pc_bp,14),OBJ(npc_bp,15),OBJ(eq_bp,16),OBJ(foreign_bp,17),
    OBJ(pc_pkg,18),OBJ(npc_pkg,19),OBJ(eq_pkg,20),OBJ(foreign_pkg,21)};
static bool retire_on_get,wrong_getter,remote_pc;
static void ptr(uint8_t*p,size_t o,void*v){memcpy(p+o,&v,8);}
static void value(uint8_t*p,size_t o,uint64_t v){memcpy(p+o,&v,8);}
static void i32(uint8_t*p,size_t o,int32_t v){memcpy(p+o,&v,4);}
static bool read(uintptr_t a,void*out,size_t n){
    for(size_t i=0;i<sizeof objects/sizeof objects[0];++i){
        uintptr_t p=(uintptr_t)objects[i].data;
        if(a>=p&&a-p<=objects[i].size&&n<=objects[i].size-(a-p)){
            memcpy(out,(void*)a,n);return true;
        }
    }
    return false;
}
static uint64_t identity(void*p){for(size_t i=0;i<sizeof objects/sizeof objects[0];++i)if(objects[i].data==p)return objects[i].id;return 0;}
static void *get_class(void*p){void *c=NULL;return read((uintptr_t)p+0x10,&c,8)?c:NULL;}
static bool child(void*p,void*ancestor){
    for(unsigned i=0;p&&i<8;++i){if(p==ancestor)return true;void *next=NULL;if(!read((uintptr_t)p+0x40,&next,8))return false;p=next;}return false;
}
static bool local(void*p){return p==pc&&!remote_pc;}
static void *manager(void*p){
    void *v=NULL;assert(read((uintptr_t)p+0x900,&v,8));if(retire_on_get)objects[p==pc?2:3].id++;return wrong_getter?eq:v;
}
static void *equipment(void*p){
    void *v=NULL;assert(read((uintptr_t)p+0x8d0,&v,8));if(retire_on_get)objects[4].id++;return wrong_getter?act:v;
}
static void obj(uint8_t*p,void*cls){value(p,0,0x1234);ptr(p,0x10,cls);}
static void make_class(uint8_t*p,uint64_t name,void*pkg,void*parent,int32_t size){
    obj(p,bp_meta);value(p,0x18,name);ptr(p,0x20,pkg);ptr(p,0x40,parent);i32(p,0x58,size);
}
static void make_pkg(uint8_t*p,uint64_t name){obj(p,pkg_meta);value(p,0x18,name);}
static void component(uint8_t*p,uint8_t*actor,void*cls){obj(p,cls);ptr(p,LOP_STAT_COMPONENT_OWNER_OFFSET,actor);i32(p,LOP_STAT_COMPONENT_FLAGS_OFFSET,1<<24);}
static const LOPStockComponentIO io={actor_pc_base,actor_npc_base,native_act,native_eq,bp_meta,pkg_meta,
    101,102,103,104,105,106,read,identity,get_class,child,local,manager,equipment};
static void baseline(void){
    for(size_t i=0;i<sizeof objects/sizeof objects[0];++i){memset(objects[i].data,0,objects[i].size);objects[i].id=i+1;}
    retire_on_get=wrong_getter=remote_pc=false;
    value(bp_meta,0,0x123);value(pkg_meta,0,0x123);value(actor_pc_base,0,0x123);value(actor_npc_base,0,0x123);
    value(native_act,0,0x123);value(native_eq,0,0x123);i32(native_act,0x58,0xdc0);i32(native_eq,0x58,0x270);
    make_pkg(pc_pkg,102);make_pkg(npc_pkg,104);make_pkg(eq_pkg,106);make_pkg(foreign_pkg,999);
    make_class(pc_bp,101,pc_pkg,native_act,0xdd0);make_class(npc_bp,103,npc_pkg,pc_bp,0xde0);
    make_class(eq_bp,105,eq_pkg,native_eq,0x278);make_class(foreign_bp,999,foreign_pkg,native_act,0xdd0);
    make_class(pc_type,201,pc_pkg,actor_pc_base,0x1100);make_class(npc_type,202,npc_pkg,actor_npc_base,0x1500);
    obj(pc,pc_type);obj(npc,npc_type);component(act,pc,pc_bp);component(enemy_act,npc,npc_bp);component(eq,pc,eq_bp);
    ptr(pc,0x900,act);ptr(npc,0x900,enemy_act);ptr(pc,0x8d0,eq);
}
static bool p(void){return lop_stock_component_current(&io,pc,act,false);}
static bool n(void){return lop_stock_component_current(&io,npc,enemy_act,false);}
static bool e(void){return lop_stock_component_current(&io,pc,eq,true);}
int main(void){
    baseline();assert(p()&&n()&&e());
    ptr(eq,LOP_STAT_COMPONENT_OWNER_OFFSET,npc);ptr(npc,0x8d0,eq);assert(lop_stock_component_current(&io,npc,eq,true));
    baseline();ptr(act,0x10,npc_bp);assert(!p());
    baseline();ptr(enemy_act,0x10,pc_bp);assert(!n());
    baseline();ptr(act,0x10,native_act);assert(!p()); // no positive native fallback evidence
    baseline();ptr(eq,0x10,native_eq);assert(!e());
    baseline();ptr(act,0x10,foreign_bp);assert(!p());
    baseline();ptr(pc_bp,0x20,foreign_pkg);assert(!p()&&!n());
    baseline();value(pc_bp,0x18,999);assert(!p()&&!n());
    baseline();ptr(npc_bp,0x40,native_act);assert(!n()&&p());
    baseline();ptr(pc_bp,0x40,native_eq);assert(!p()&&!n());
    baseline();ptr(eq_bp,0x10,pkg_meta);assert(!e());
    baseline();ptr(eq_bp,0x40,pc_bp);assert(!e());
    baseline();i32(pc_bp,0x58,0xdbf);assert(!p()&&!n());
    baseline();i32(native_eq,0x58,0x269);assert(!e());
    baseline();ptr(pc,0x900,enemy_act);assert(!p());
    baseline();ptr(eq,LOP_STAT_COMPONENT_OWNER_OFFSET,npc);assert(!e());
    baseline();i32(act,LOP_STAT_COMPONENT_FLAGS_OFFSET,0);assert(!p());
    baseline();i32(act,LOP_STAT_COMPONENT_FLAGS_OFFSET,(1<<24)|(1<<25));assert(!p());
    baseline();i32(act,8,0x10);assert(!p()); // CDO
    baseline();wrong_getter=true;assert(!p()&&!e());
    baseline();retire_on_get=true;assert(!p()&&!n()&&!e());
    baseline();objects[2].id=0;assert(!p());
    baseline();remote_pc=true;assert(!p()&&!e());
    puts("lies_of_p_exact_stock_generated_component_owner_shape_ok");return 0;
}
