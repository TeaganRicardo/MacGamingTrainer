#define _DEFAULT_SOURCE 1
#include <assert.h>
#include <stddef.h>
#include "MailboxProtocol.h"
#include "MahjongVitals.h"
#include "MahjongGuardOwners.h"

struct Il2CppClass { int id; };
struct Il2CppObject { Class *klass; int32_t id, ints[4]; Object *refs[7]; uint8_t flag; };
struct FieldInfo { size_t offset, size; };
struct MethodInfo { int id; };

static Class unity = {1}, integer = {2}, boolean = {3}, ordinary = {4}, animation = {5};
static Field root, managerRoot;
#define INT(i) {offsetof(Object,ints[i]),sizeof(int32_t)}
#define REF(i) {offsetof(Object,refs[i]),sizeof(Object *)}
static Field i0=INT(0),i1=INT(1),i3=INT(3);
static Field r0=REF(0),r1=REF(1),r2=REF(2);
static Field flag={offsetof(Object,flag),1};
static Method alive={1},identity={2},hp={3},maxhp={4},saveMax={5},soulAdd={6},soulMax={7},lastAnim={8};
static Object *sceneRoot,*mgrRoot;
static Object resultInt={.klass=&integer},resultBool={.klass=&boolean};
static Object maxAnim={.klass=&animation,.flag=1},soulAnim={.klass=&animation};
static Object *refs[128];static uintptr_t next=1;
static int calls[9];
static bool replaceOnMax;
static bool inited(Class *c){return c!=NULL;}
static Class *objClass(Object *o){return o->klass;}
static bool assignable(Class *a,Class *b){return a==b;}
static void *thread(void){return &root;}
static void getStatic(Field *f,void *out){assert(f==&root||f==&managerRoot);*(Object **)out=f==&root?sceneRoot:mgrRoot;}
static void getField(Object *o,Field *f,void *out){assert(o&&f);memcpy(out,(char *)o+f->offset,f->size);}
static void *unbox(Object *o){return o->klass==&boolean?(void *)&o->flag:(void *)&o->ints[0];}
static uintptr_t weak(Object *o,bool resurrect){assert(o&&!resurrect&&next<128);refs[next]=o;return next++;}
static Object *target(uintptr_t n){return refs[n];}
static void freeWeak(uintptr_t n){refs[n]=NULL;}
static Object *invoke(const Method *method,void *raw,void **args,Exception **exception){
    *exception=NULL; Object *o=raw;
    switch(method->id){
    case 1: resultBool.flag=((Object *)args[0])->id!=0;return &resultBool;
    case 2: resultInt.ints[0]=o->id;return &resultInt;
    case 3: ++calls[3];o->ints[0]=*(int32_t *)args[0]<o->ints[1]?*(int32_t *)args[0]:o->ints[1];break;
    case 4: ++calls[4];o->ints[1]=*(int32_t *)args[0];if(replaceOnMax)sceneRoot=NULL;break;
    case 5: ++calls[5];o->ints[1]=*(int32_t *)args[0];break;
    case 6:{
        ++calls[6];Object *max=o->refs[0],*current=o->refs[1];
        int32_t cap=max?max->ints[0]:o->ints[1];
        int32_t base=current?(current->ints[0]<cap?current->ints[0]:cap):o->ints[0];
        o->ints[0]=base+*(int32_t *)args[0];soulAnim.ints[0]=o->ints[0];o->refs[1]=&soulAnim;resultInt.ints[0]=o->ints[0];return &resultInt;
    }
    case 7: ++calls[7];maxAnim.ints[0]=*(int32_t *)args[0];o->refs[0]=&maxAnim;break;
    case 8:return *(uint8_t *)args[0]?o->refs[0]:o->refs[1];
    default:assert(false);
    }return NULL;
}
static void bindings(void){
    managed.thread_current=thread;managed.class_is_inited=inited;managed.object_get_class=objClass;
    managed.class_is_assignable_from=assignable;managed.field_static_get_value=getStatic;
    managed.field_get_value=getField;managed.runtime_invoke=invoke;managed.object_unbox=unbox;
    managed.gchandle_new_weakref=weak;managed.gchandle_get_target=target;managed.gchandle_free=freeWeak;
    api.unityObject=api.manager=&unity;api.integer=&integer;api.boolean=&boolean;
    api.isAlive=&alive;api.identity=&identity;api.saver=api.gameSaver=&ordinary;
    api.managerInstance=&managerRoot;api.managerSaver=&r0;api.managerGameSaver=&r1;api.gameSaverSlot=&i0;
    matchAPI.ready=true;matchAPI.scene=matchAPI.player=matchAPI.hp=matchAPI.soul=&unity;
    matchAPI.instance=&root;matchAPI.scenePlayer=&r0;matchAPI.roundEnded=&flag;matchAPI.battleSeed=&i3;
    matchAPI.playerHP=&r0;matchAPI.playerSoul=&r1;matchAPI.hpValue=&i0;matchAPI.hpMax=&i1;
    matchAPI.soulValue=&i0;matchAPI.soulMax=&i1;
    vitalAPI.ready=true;vitalAPI.pipeline=&unity;vitalAPI.scenePipeline=&r1;vitalAPI.playerPipeline=&r2;
    vitalAPI.pipelinePlayer=&r0;vitalAPI.pipelineHP=&r1;vitalAPI.pipelineSoul=&r2;vitalAPI.sceneHP=&r2;
    vitalAPI.savedMaxHealth=&i1;vitalAPI.changeHP=&hp;vitalAPI.changeHPMax=&maxhp;vitalAPI.saveHPMax=&saveMax;
    vitalAPI.soulAnimation=&animation;vitalAPI.animIsMax=&flag;vitalAPI.animTarget=&i0;
    vitalAPI.lastSoulAnimation=&lastAnim;vitalAPI.addSoul=&soulAdd;vitalAPI.setSoulMax=&soulMax;
}
int main(void){
    bindings();
    Object hpObject={.klass=&unity,.id=1,.ints={3,6}};
    Object soulObject={.klass=&unity,.id=2,.ints={18,10}};
    maxAnim.ints[0]=20;soulAnim.ints[0]=18;soulObject.refs[0]=&maxAnim;soulObject.refs[1]=&soulAnim;
    Object pipeline={.klass=&unity,.id=3}, player={.klass=&unity,.id=4};
    player.refs[0]=&hpObject;player.refs[1]=&soulObject;player.refs[2]=&pipeline;
    pipeline.refs[0]=&player;pipeline.refs[1]=&hpObject;pipeline.refs[2]=&soulObject;
    Object scene={.klass=&unity,.id=5,.ints={0,0,0,123},.refs={&player,&pipeline,&hpObject}};
    Object saver={.klass=&ordinary,.ints={0,6}}, gameSaver={.klass=&ordinary,.ints={0}};
    Object manager={.klass=&unity,.id=6,.refs={&saver,&gameSaver}};
    mgrRoot=&manager;sceneRoot=&scene;
    MahjongMatchObservation match={.owner=OWNER_PRESENT,.sceneInstance=5};
    observeVitals(&match);
    assert(match.health.value==3&&match.maxHealth.value==6&&match.soul.value==18&&match.maxSoul.value==20);
    assert(strlen(match.healthOwner)==32&&strlen(match.soulOwner)==32);
    MatchOwner guardSave;
    assert(guardCurrentSave(&guardSave)&&bindMatchOwner(&guards[GUARD_HEALTH].save,guardSave));
    assert(bindMatchOwner(&guards[GUARD_SOUL].save,guardSave));
    assert(guardSubject(GUARD_HEALTH,&hpObject)&&guardSubject(GUARD_SOUL,&soulObject));
    Object foreignHp=hpObject; // same fake Unity ID cannot substitute physical owner
    assert(!guardSubject(GUARD_HEALTH,&foreignHp));
    scene.flag=1; // authoritative settlement can occur after roundEnded
    assert(guardSubject(GUARD_HEALTH,&hpObject));
    scene.flag=0;
    sceneRoot=NULL; // loading/absence does not imply the same save was replaced
    assert(!guardSubject(GUARD_HEALTH,&hpObject)&&guards[GUARD_HEALTH].save.token[0]);
    sceneRoot=&scene;
    mgrRoot=NULL;
    assert(!guardSubject(GUARD_SOUL,&soulObject)&&guards[GUARD_SOUL].save.token[0]);
    mgrRoot=&manager;
    player.refs[0]=pipeline.refs[1]=scene.refs[2]=&foreignHp;
    assert(!guardSubject(GUARD_HEALTH,&hpObject)&&guardSubject(GUARD_HEALTH,&foreignHp));
    player.refs[0]=pipeline.refs[1]=scene.refs[2]=&hpObject;
    gameSaver.ints[0]=2;
    assert(!guardSubject(GUARD_HEALTH,&hpObject)&&!guards[GUARD_HEALTH].save.token[0]);
    assert(!guardSubject(GUARD_SOUL,&soulObject)&&!guards[GUARD_SOUL].save.token[0]);
    gameSaver.ints[0]=0;
    assert(!guardSubject(GUARD_HEALTH,&hpObject));
    assert(bindMatchOwner(&guards[GUARD_HEALTH].save,guardSave));
    clearGuards();
    assert(!guardSubject(GUARD_HEALTH,&hpObject));

    VitalRequest edit;char text[80];int32_t result;bool has;
    snprintf(text,sizeof(text),"match_vital:%s:health:4",match.healthOwner);
    MGTMailboxRequest req={1,(const unsigned char *)text,strlen(text)};
    assert(parseVital(&req,&edit)&&executeVital(edit,&result,&has)==MATCH_CONFIRMED&&has&&result==4);
    assert(hpObject.ints[0]==4&&hpObject.ints[1]==6&&calls[3]==1);
    snprintf(text,sizeof(text),"match_vital:%s:maxHealth:2",match.healthOwner);req.length=strlen(text);
    assert(parseVital(&req,&edit)&&executeVital(edit,&result,&has)==MATCH_CONFIRMED&&result==2);
    assert(hpObject.ints[0]==2&&hpObject.ints[1]==2&&saver.ints[1]==2);
    VitalRequest old=edit,oldSoul;
    snprintf(text,sizeof(text),"match_vital:%s:soul:16",match.soulOwner);req.length=strlen(text);
    assert(parseVital(&req,&oldSoul));
    gameSaver.ints[0]=1;
    assert(executeVital(old,&result,&has)==MATCH_NOT_STARTED&&!has);
    assert(executeVital(oldSoul,&result,&has)==MATCH_NOT_STARTED&&!has&&calls[6]==0);
    observeVitals(&match);
    assert(strcmp(old.owner,match.healthOwner)&&strcmp(oldSoul.owner,match.soulOwner));
    snprintf(text,sizeof(text),"match_vital:%s:soul:16",match.soulOwner);req.length=strlen(text);
    assert(parseVital(&req,&edit)&&executeVital(edit,&result,&has)==MATCH_CONFIRMED&&result==16&&calls[6]==1);
    snprintf(text,sizeof(text),"match_vital:%s:maxSoul:15",match.soulOwner);req.length=strlen(text);
    assert(parseVital(&req,&edit)&&executeVital(edit,&result,&has)==MATCH_CONFIRMED&&result==15&&calls[7]==1);
    assert(soulObject.ints[1]==10); // presentation has not yet applied queued cap
    observeVitals(&match);assert(match.maxSoul.value==15);
    snprintf(text,sizeof(text),"match_vital:%s:soul:14",match.soulOwner);req.length=strlen(text);
    assert(parseVital(&req,&edit)&&executeVital(edit,&result,&has)==MATCH_CONFIRMED&&result==14);
    snprintf(text,sizeof(text),"match_vital:%s:soul:16",match.soulOwner);req.length=strlen(text);
    assert(parseVital(&req,&edit)&&executeVital(edit,&result,&has)==MATCH_NOT_STARTED&&!has);
    snprintf(text,sizeof(text),"match_vital:%s:maxHealth:3",match.healthOwner);req.length=strlen(text);
    assert(parseVital(&req,&edit));replaceOnMax=true;
    assert(executeVital(edit,&result,&has)==MATCH_UNCONFIRMED&&!has&&saver.ints[1]==2);
    clearVitalsBinding();
    puts("demonic_mahjong_vitals_state_ok");
}
