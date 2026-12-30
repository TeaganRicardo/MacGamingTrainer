#define _DEFAULT_SOURCE 1
#include <assert.h>
#include <stddef.h>
#include <stdio.h>
#include "MahjongMapOfferings.h"
#include "MahjongMapSpirits.h"
struct Il2CppClass {int id;};
struct Il2CppObject {Class *klass;uint64_t pad;uint8_t value[16];};
struct FieldInfo {size_t offset;};
struct MethodInfo {int id;};
static Class tuple={1},tupleArray={2},display={3};
static Field tupleDisplay={offsetof(Object,value)},tupleIndex={offsetof(Object,value)+sizeof(Object*)};
typedef struct {Object base;uint8_t element[16];} OneTuple;
static Object tupleBox={.klass=&tuple};
static OneTuple tupleStorage={.base={.klass=&tupleArray}};
static unsigned barrierWrites;
static Field dirtyField={offsetof(Object,value)};
static void readDirty(Object *o,Field *f,void *value){assert(f==&dirtyField);memcpy(value,(uint8_t*)o+f->offset,1);}
static int32_t valueSize(Class *c,uint32_t *alignment){assert(c==&tuple);*alignment=8;return 16;}
static Object *box(Class *c,void *value){assert(c==&tuple);memcpy(tupleBox.value,value,16);return &tupleBox;}
static void *unbox(Object *o){assert(o==&tupleBox);return o->value;}
static size_t offset(Field *f){return f->offset;}
static Object *arrayNew(Class *c,uintptr_t n){assert(c==&tuple&&n==1);memset(tupleStorage.element,0,16);return &tupleStorage.base;}
static Class *cls(Object *o){return o->klass;}
static uint32_t length(Object *o){assert(o==&tupleStorage.base);return 1;}
static uint32_t bytes(Object *o){assert(o==&tupleStorage.base);return 16;}
static int32_t stride(const Class *c){assert(c==&tupleArray);return 16;}
static uint32_t header(void){return offsetof(OneTuple,element);}
static void barrier(Object *owner,void **target,void *value){assert(owner==&tupleStorage.base);*target=value;++barrierWrites;}
int main(void) {
    managed.class_value_size=valueSize;managed.value_box=box;managed.object_unbox=unbox;
    managed.field_get_offset=offset;managed.array_new=arrayNew;managed.object_get_class=cls;
    managed.array_length=length;managed.array_get_byte_length=bytes;managed.array_element_size=stride;
    managed.array_object_header_size=header;managed.gc_wbarrier_set_field=barrier;
    mapOfferingAPI.tuple=&tuple;mapOfferingAPI.tupleArray=&tupleArray;
    mapOfferingAPI.tupleDisplay=&tupleDisplay;mapOfferingAPI.tupleIndex=&tupleIndex;
    // Dirty merged cache must not call the canonical getter, even for a saved item.
    Object global={0};global.value[0]=1;
    managed.field_get_value=readDirty;stockItemsAPI.dirty=&dirtyField;
    assert(!ownedOfferingDisplay(&global,15,0));
    Object prefab={.klass=&display};
    Object *actual=offeringRemoveTuple(&prefab,1);
    assert(actual==&tupleStorage.base&&barrierWrites==1);
    Object *selected;int32_t index;
    memcpy(&selected,tupleStorage.element,sizeof(selected));memcpy(&index,tupleStorage.element+sizeof(selected),sizeof(index));
    assert(selected==&prefab&&index==1);
    tupleIndex.offset++;assert(!offeringRemoveTuple(&prefab,1)&&barrierWrites==1);tupleIndex.offset--;
    Object a={0},b={0},c={0},d={0};
    MapOfferingItem old[]={{&a,15,0,true},{&b,15,0,true},{&c,22,1,true}};
    MapOfferingItem after[]={{&a,15,0,true},{&c,22,1,true},{&d,19,2,true}};
    MapOfferingObservation before={.owned=old,.count=3,.version=37},next={.owned=after,.count=3,.version=40};
    assert(offeringExactlyChanged(before,next,1,19,2));
    assert(!offeringExactlyChanged(before,next,0,19,2));assert(!offeringExactlyChanged(before,next,1,19,1));
    next.count=2;assert(offeringExactlyChanged(before,next,1,0,0));next.version=37;assert(!offeringExactlyChanged(before,next,1,0,0));
    const char wire[]="map_offering:0123456789abcdef0123456789abcdef:37:1:15:0:19:2:3";
    MGTMailboxRequest packet={1,(const unsigned char*)wire,sizeof(wire)-1};MapOfferingRequest req;
    assert(parseMapOffering(&packet,&req)&&req.index==1&&req.newLevel==2&&req.oldId==15);
    int32_t original[]={21,32,10001},latest[]={21,32,10001,43};
    MapSpiritObservation spiritBefore={.owned=original,.count=3,.version=21},spiritAfter={.owned=latest,.count=4,.version=22};
    assert(mapSpiritExactlyAdded(spiritBefore,spiritAfter,43));
    latest[1]=44;assert(!mapSpiritExactlyAdded(spiritBefore,spiritAfter,43));
    latest[1]=32;spiritAfter.version=21;assert(!mapSpiritExactlyAdded(spiritBefore,spiritAfter,43));
    int32_t removed[]={21,10001};MapSpiritObservation spiritRemoved={.owned=removed,.count=2,.version=22};
    assert(mapSpiritExactlyRemoved(spiritBefore,spiritRemoved,1));assert(!mapSpiritExactlyRemoved(spiritBefore,spiritRemoved,0));
    removed[0]=10001;removed[1]=21;assert(!mapSpiritExactlyRemoved(spiritBefore,spiritRemoved,1));
    removed[0]=21;removed[1]=10001;spiritRemoved.version=21;assert(!mapSpiritExactlyRemoved(spiritBefore,spiritRemoved,1));
    const char spiritPacket[]="map_spirit_acquire:0123456789abcdef0123456789abcdef:21:43:12:3";
    packet.source=(const unsigned char*)spiritPacket;packet.length=sizeof(spiritPacket)-1;MapSpiritAcquireRequest spirit;
    assert(parseMapSpiritAcquire(&packet,&spirit)&&spirit.id==43&&spirit.term==12);
    for(size_t i=1;i<sizeof(spiritTerms)/sizeof(*spiritTerms);++i)assert(strcmp(spiritTerms[i-1],spiritTerms[i])<0);
    puts("demonic_mahjong_map_offering_physical_receipt_ok");
}
