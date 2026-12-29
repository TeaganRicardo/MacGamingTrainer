#define _DEFAULT_SOURCE 1
#include <assert.h>
#include <stddef.h>
#include <stdio.h>
#include "MahjongGoldMultiplierOwner.h"

struct Il2CppClass { int id; };
struct Il2CppType { Class *type; };
struct Il2CppObject { Class *klass; int32_t id; Object *refs[5]; int32_t ints[8]; float nums[2]; uint8_t active; };
struct FieldInfo { size_t offset,size; Type *type; };
struct MethodInfo { int id; };

static Class unity={1}, ordinary={2}, integer={3}, boolean={4}, single={5}, string={6},
    dictionary={7}, valueInterface={8}, enumKind={9}, coinWrapper={10}, slotWrapper={11};
static Type kindType={&enumKind};
#define REF(i) {offsetof(Object,refs[i]),sizeof(Object *),NULL}
#define INT(i) {offsetof(Object,ints[i]),sizeof(int32_t),NULL}
#define NUM(i) {offsetof(Object,nums[i]),sizeof(float),NULL}
static Field managerRoot,globalRoot,r0=REF(0),r1=REF(1),i0=INT(0),i1=INT(1),i2=INT(2),i4=INT(4),n0=NUM(0),
    dataType={offsetof(Object,ints[3]),sizeof(int32_t),&kindType},
    active={offsetof(Object,active),sizeof(uint8_t),NULL};
static Method alive={1},identity={2},lookup={3},construct={4},set={5},count={6};
static Object *manager,*global,*save;
static Object weakTargets[1]; // only its address is used for thread existence
static Object *targets[128]; static uintptr_t nextWeak=1;
static Object boolBox={.klass=&boolean},intBox={.klass=&integer},intValue={.klass=&integer},floatBox={.klass=&single},
    record={.klass=&ordinary},text={.klass=&string};
static int writes; static bool skipMirror,raiseAfter;

static void *thread(void){return weakTargets;}
static bool inited(Class *c){return c!=NULL;}
static Class *objClass(Object *o){return o->klass;}
static bool assignable(Class *expected,Class *actual){
    return expected==actual||(expected==&valueInterface&&(actual==&coinWrapper||actual==&slotWrapper));
}
static bool byref(const Type *t){(void)t;return false;}
static Class *fromType(const Type *t){return t->type;}
static Field *getFieldNamed(Class *owner,const char *name){
    return (owner==&coinWrapper||owner==&slotWrapper)&&!strcmp(name,"<DataType>k__BackingField")?&dataType:NULL;
}
static const Type *fieldType(Field *f){return f->type;}
static uint32_t flags(Field *f){(void)f;return 0;}
static void fieldGet(Object *o,Field *f,void *out){assert(o&&f);memcpy(out,(char*)o+f->offset,f->size);}
static void staticGet(Field *f,void *out){assert(f==&managerRoot||f==&globalRoot);*(Object**)out=f==&managerRoot?manager:global;}
static void *unbox(Object *box){return box->klass==&single?(void*)box->nums:(void*)box->ints;}
static uintptr_t weak(Object *o,bool resurrect){assert(o&&!resurrect&&nextWeak<128);targets[nextWeak]=o;return nextWeak++;}
static Object *weakTarget(uintptr_t r){return targets[r];}
static void freeWeak(uintptr_t r){targets[r]=NULL;}
static Object *newObj(Class *cls){assert(cls==&ordinary);return &record;}
static Object *newString(const char *str){assert(*str);return &text;}
static Object *box(Class *cls,void *value){
    if(cls==&single){memcpy(floatBox.nums,value,sizeof(float));return &floatBox;}
    assert(cls==&integer);memcpy(intValue.ints,value,sizeof(int32_t));return &intValue;
}
static Object *invoke(const Method *method,void *owner,void **args,Exception **exception){
    Object *o=owner;*exception=NULL;
    if(method==&alive){boolBox.ints[0]=((Object*)args[0])->id!=0;return &boolBox;}
    if(method==&identity){intBox.ints[0]=o->id;return &intBox;}
    if(method==&lookup){
        int32_t key=*(int32_t*)args[0];
        Object *result=NULL;
        for(size_t i=0;i<ECONOMY_COUNT;++i)
            if(o->refs[i]&&o->refs[i]->ints[3]==key)result=o->refs[i];
        *(Object**)args[1]=result;boolBox.ints[0]=result!=NULL;return &boolBox;
    }
    if(method==&count){intBox.ints[0]=o->ints[1];return &intBox;}
    if(method==&construct){assert(o==&record&&args[0]&&args[1]&&args[2]);return NULL;}
    assert(method==&set&&o==global&&args[2]==&record);++writes;
    int32_t key=*(int32_t*)args[0];Object *value=args[1];
    Object *wrapper=o->refs[0]->refs[key==0?0:key==9?1:2];
    if(key==0){
        wrapper->nums[0]=value->nums[0];
        if(!skipMirror)save->nums[0]=value->nums[0];
    }else{
        assert(key==9||key==5);wrapper->ints[0]=value->ints[0];
        if(!skipMirror)save->ints[key==9?1:4]=value->ints[0];
    }
    if(raiseAfter)*exception=(Exception*)o;
    return NULL;
}
static void bindings(void){
    managed.thread_current=thread;managed.class_is_inited=inited;managed.object_get_class=objClass;
    managed.class_is_assignable_from=assignable;managed.type_is_byref=byref;managed.class_from_type=fromType;
    managed.class_get_field_from_name=getFieldNamed;managed.field_get_type=fieldType;managed.field_get_flags=flags;
    managed.field_get_value=fieldGet;managed.field_static_get_value=staticGet;managed.runtime_invoke=invoke;
    managed.object_unbox=unbox;managed.gchandle_new_weakref=weak;managed.gchandle_get_target=weakTarget;managed.gchandle_free=freeWeak;
    managed.object_new=newObj;managed.string_new=newString;managed.value_box=box;
    api.unityObject=api.manager=api.global=&unity;api.integer=&integer;api.boolean=&boolean;
    api.isAlive=&alive;api.identity=&identity;api.saver=api.gameSaver=&ordinary;
    api.managerInstance=&managerRoot;api.globalInstance=&globalRoot;
    api.managerSaver=&r0;api.managerGameSaver=&r1;api.gameSaverSlot=&i0;
    mapAPI.ready=true;mapAPI.kind=&enumKind;mapAPI.dictionary=&dictionary;mapAPI.valueInterface=&valueInterface;
    mapAPI.values=&r0;mapAPI.findValue=&lookup;mapAPI.single=&single;mapAPI.string=&string;
    mapAPI.recordClass=&ordinary;mapAPI.recordConstructor=&construct;mapAPI.setData=&set;
    economyAPI.single=&single;economyAPI.staticData=economyAPI.config=&ordinary;
    economyAPI.globalStaticData=&r1;economyAPI.gameConfig=&r0;
    economyAPI.runSeed=&i2;economyAPI.runActive=&active;
    economyAPI.field[ECONOMY_COINS]=(EconomyField){.wrapper=&coinWrapper,.value=&n0,.saved=&n0};
    economyAPI.field[ECONOMY_SPIRIT]=(EconomyField){.wrapper=&slotWrapper,.value=&i0,.saved=&i1,.cap=&i2,.count=&count};
    economyAPI.field[ECONOMY_DRAWS_PER_TURN]=(EconomyField){.wrapper=&slotWrapper,.value=&i0,.saved=&i4};
}
int main(void){
    bindings();
    Object coins={.klass=&coinWrapper,.nums={100},.ints={0,0,0,0}};
    Object slots={.klass=&slotWrapper,.ints={4,0,0,9}};
    Object draws={.klass=&slotWrapper,.ints={3,0,0,5}};
    Object dict={.klass=&dictionary,.refs={&coins,&slots,&draws}};
    Object cfg={.klass=&ordinary,.ints={0,0,7}},data={.klass=&ordinary,.refs={&cfg}};
    Object saved={.klass=&ordinary,.nums={100},.ints={0,4,4321,0,3},.active=1};
    Object slot={.klass=&ordinary,.ints={0}};
    Object mgr={.klass=&unity,.id=1,.refs={&saved,&slot}};
    Object map={.klass=&unity,.id=2,.refs={&dict,&data},.ints={0,3}};
    manager=&mgr;global=&map;save=&saved;
    MatchOwner authority,run;
    assert(readGoldGuardOwner(&authority,&run)&&authority.refs[5]==&coins);
    assert(bindMatchOwner(&goldGuardRun,run)&&bindMatchOwner(&goldGuardAuthority,authority));
    Object debit={.klass=&single,.nums={-35}},gain={.klass=&single,.nums={35}};
    Object otherCoins=coins;
    assert(goldGuardArgument(&coins,&debit)->nums[0]==0&&debit.nums[0]==-35);
    assert(goldGuardArgument(&coins,&gain)==&gain);
    assert(goldGuardArgument(&otherCoins,&debit)==&debit);
    assert(goldGuardArgument(&slots,&debit)==&debit);
    global=NULL;
    assert(goldGuardArgument(&coins,&debit)==&debit&&goldGuardRun.token[0]);
    global=&map;
    dict.refs[0]=&otherCoins;
    assert(goldGuardArgument(&coins,&debit)==&debit);
    assert(goldGuardArgument(&otherCoins,&debit)->nums[0]==0); // new map wrapper, same run
    dict.refs[0]=&coins;
    saved.ints[2]++;
    assert(goldGuardArgument(&coins,&debit)==&debit&&!goldGuardRun.token[0]); // never carry into another run
    saved.ints[2]--;
    assert(readGoldGuardOwner(&authority,&run)&&bindMatchOwner(&goldGuardRun,run));
    saved.active=0;
    assert(goldGuardArgument(&coins,&debit)==&debit&&!goldGuardRun.token[0]);
    saved.active=1;
    clearGoldGuardBinding();
    assert(readGoldGuardOwner(&authority,&run)&&bindMatchOwner(&goldMultiplierRun,run));
    goldMultiplierPoints=150;
    assert(goldMultiplierValue(0x3a1f7f0,&map,100,2)==3);
    assert(goldMultiplierValue(0x3a1fd30,&map,101,2)==3);
    assert(goldMultiplierValue(0x3a1f7f0,&map,0,2)==2);
    assert(goldMultiplierValue(0x3a1f7f0,&map,100,-1)==-1);
    assert(goldMultiplierValue(0x3a1f7f0,&map,100,0)==0);
    assert(goldMultiplierValue(0x39e2948,&map,100,2)==2); // match intermediate, never double scale
    Object staleMap=map;
    assert(goldMultiplierValue(0x3a1fd30,&staleMap,101,2)==2);
    saved.ints[2]++;
    assert(goldMultiplierValue(0x3a1f7f0,&map,100,2)==2&&goldMultiplierPoints==100);
    saved.ints[2]--;

    MahjongEconomyObservation r;observeEconomy(&r);
    assert(r.row[ECONOMY_COINS].present&&r.row[ECONOMY_COINS].value==100);
    assert(r.row[ECONOMY_SPIRIT].present&&r.row[ECONOMY_SPIRIT].value==4&&r.row[ECONOMY_SPIRIT].minimum==3&&r.row[ECONOMY_SPIRIT].maximum==7);
    assert(strlen(r.row[ECONOMY_SPIRIT].owner)==32);
    EconomyRequest request;char wire[96];
    snprintf(wire,sizeof(wire),"map_economy:%s:coins:200",r.row[ECONOMY_COINS].owner);
    MGTMailboxRequest packet={1,(const unsigned char*)wire,strlen(wire)};
    assert(parseEconomy(&packet,&request)&&request.kind==ECONOMY_COINS);
    int32_t actual;bool has;
    assert(executeEconomy(request,&actual,&has)==ECONOMY_CONFIRMED&&has&&actual==200&&writes==1);
    assert(coins.nums[0]==200&&saved.nums[0]==200);
    request.requested=16777217;assert(executeEconomy(request,&actual,&has)==ECONOMY_NOT_STARTED&&writes==1);
    request.kind=ECONOMY_SPIRIT;strcpy(request.owner,r.row[ECONOMY_SPIRIT].owner);request.requested=2;
    assert(executeEconomy(request,&actual,&has)==ECONOMY_NOT_STARTED&&writes==1);
    request.requested=8;assert(executeEconomy(request,&actual,&has)==ECONOMY_NOT_STARTED&&writes==1);
    request.requested=6;assert(executeEconomy(request,&actual,&has)==ECONOMY_CONFIRMED&&actual==6&&writes==2);
    skipMirror=true;request.requested=7;assert(executeEconomy(request,&actual,&has)==ECONOMY_UNCONFIRMED&&!has&&writes==3);
    skipMirror=false;saved.ints[1]=7;
    Object substitute=slots;dict.refs[1]=&substitute;
    assert(executeEconomy(request,&actual,&has)==ECONOMY_NOT_STARTED&&writes==3);
    dict.refs[1]=&slots;saved.ints[2]++;
    assert(executeEconomy(request,&actual,&has)==ECONOMY_NOT_STARTED&&writes==3); // same save, different run
    slot.ints[0]=1;
    assert(executeEconomy(request,&actual,&has)==ECONOMY_NOT_STARTED&&writes==3);
    observeEconomy(&r);assert(strcmp(r.row[ECONOMY_SPIRIT].owner,request.owner));
    request.requested=4;strcpy(request.owner,r.row[ECONOMY_SPIRIT].owner);raiseAfter=true;
    assert(executeEconomy(request,&actual,&has)==ECONOMY_UNCONFIRMED&&writes==4);
    raiseAfter=false;
    assert(r.row[ECONOMY_DRAWS_PER_TURN].present&&r.row[ECONOMY_DRAWS_PER_TURN].value==3&&
        r.row[ECONOMY_DRAWS_PER_TURN].minimum==0&&r.row[ECONOMY_DRAWS_PER_TURN].maximum==99);
    snprintf(wire,sizeof(wire),"map_economy:%s:drawsPerTurn:8",r.row[ECONOMY_DRAWS_PER_TURN].owner);
    packet.source=(const unsigned char*)wire;packet.length=strlen(wire);
    assert(parseEconomy(&packet,&request)&&request.kind==ECONOMY_DRAWS_PER_TURN);
    assert(executeEconomy(request,&actual,&has)==ECONOMY_CONFIRMED&&actual==8&&has&&writes==5);
    assert(draws.ints[0]==8&&saved.ints[4]==8&&slots.ints[0]==4&&coins.nums[0]==200);
    // A repeat, out-of-bounds edit or stale owner is not another game mutation.
    assert(executeEconomy(request,&actual,&has)==ECONOMY_CONFIRMED&&writes==5);
    request.requested=100;assert(executeEconomy(request,&actual,&has)==ECONOMY_NOT_STARTED&&writes==5);
    request.requested=4;saved.ints[2]++;
    assert(executeEconomy(request,&actual,&has)==ECONOMY_NOT_STARTED&&writes==5);
    observeEconomy(&r);strcpy(request.owner,r.row[ECONOMY_DRAWS_PER_TURN].owner);
    skipMirror=true;assert(executeEconomy(request,&actual,&has)==ECONOMY_UNCONFIRMED&&!has&&writes==6);
    global=NULL;observeEconomy(&r);assert(!r.row[ECONOMY_COINS].present&&!economyAPI.field[ECONOMY_COINS].binding.token[0]);
    puts("demonic_mahjong_map_economy_ok");
}
