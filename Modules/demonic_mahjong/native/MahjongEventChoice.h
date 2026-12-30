#ifndef MGT_MAHJONG_EVENT_CHOICE_H
#define MGT_MAHJONG_EVENT_CHOICE_H
#include "MahjongInventory.h"
#include "MahjongEconomy.h"
#include "MahjongMatchMutations.h"
#include "MahjongEventChoicePolicy.h"
#include "MailboxPinnedEntry.h"

enum { EVENT_CHOICE_LIMIT=128 };
typedef struct { Object *row,*payload;int32_t index,prefix,weight;char term[96]; } EventChoiceRow;
typedef struct {
    MatchOwner owner; Object *controller,*list,*pool;
    int32_t count,version,total,choices;
    EventChoiceRow rows[EVENT_CHOICE_LIMIT];
} EventChoiceSnapshot;
static struct {
    Class *ctrl,*ctrlInterface,*row,*list,*pool,*payload,*dlc,*string;
    Field *items,*poolField,*size,*version,*name,*id,*weight,*enabled,*dlcId,*term,*dlcInstance;
    const Method *findCtrl,*findItem,*listItem,*dlcEnabled,*getEvent;
    bool ready;
} eventAPI;
static const Method *eventOutMethod(Class *owner,const char *name,Class *first,Class *outType){
    if(!owner||!first||!outType)return NULL;
    void *cursor=NULL;const Method *m,*found=NULL;
    while((m=managed.class_get_methods(owner,&cursor))){
        uint32_t impl;
        if(strcmp(managed.method_get_name(m),name)||managed.method_is_generic(m)||
            (managed.method_get_flags(m,&impl)&0x10)||managed.method_get_param_count(m)!=2||
            !exactType(managed.method_get_return_type(m),api.boolean)||!exactType(managed.method_get_param(m,0),first))continue;
        const Type *out=managed.method_get_param(m,1);
        if(!out||!managed.type_is_byref(out)||managed.class_from_type(out)!=outType)continue;
        if(found)return NULL;
        found=m;
    }
    return found;
}
static void bindEventChoice(const Image *game,const Image *core){
    eventAPI.ctrl=managed.class_from_name(game,"MaJiang","GlobalDataCtrlEventNodePool");
    eventAPI.ctrlInterface=managed.class_from_name(game,"MaJiang","IGlobalDataCtrlBase");
    eventAPI.row=managed.class_from_name(game,"MaJiang","SaveDataRandomItem");
    eventAPI.pool=managed.class_from_name(game,"MaJiang","MapNodeRandomPool");
    eventAPI.payload=managed.class_from_name(game,"MaJiang","MapRandomPoolItem");
    eventAPI.dlc=managed.class_from_name(game,"MaJiang.DLC","DlcManager");
    eventAPI.string=managed.class_from_name(core,"System","String");
    if(!eventAPI.ctrl||!eventAPI.ctrlInterface||!eventAPI.row||!eventAPI.pool||!eventAPI.payload||!eventAPI.dlc||!eventAPI.string)return;
    Field *items=managed.class_get_field_from_name(eventAPI.ctrl,"_items");
    eventAPI.list=items?managed.class_from_type(managed.field_get_type(items)):NULL;
    eventAPI.items=typedField(eventAPI.ctrl,"_items",eventAPI.list,false);
    eventAPI.poolField=typedField(eventAPI.ctrl,"allEventPool",eventAPI.pool,false);
    eventAPI.size=typedField(eventAPI.list,"_size",api.integer,false);
    eventAPI.version=typedField(eventAPI.list,"_version",api.integer,false);
    eventAPI.name=typedField(eventAPI.row,"itemName",eventAPI.string,false);
    eventAPI.id=typedField(eventAPI.row,"ID",eventAPI.string,false);
    eventAPI.weight=typedField(eventAPI.row,"weight",api.integer,false);
    eventAPI.enabled=typedField(eventAPI.row,"isEnable",api.boolean,false);
    eventAPI.dlcId=typedField(eventAPI.row,"dlcId",eventAPI.string,false);
    eventAPI.term=typedField(eventAPI.payload,"itemNameLocTerm",inventoryAPI.localizedString,false);
    eventAPI.dlcInstance=typedField(eventAPI.dlc,"_instance",eventAPI.dlc,true);
    eventAPI.findCtrl=eventOutMethod(api.global,"GetGlobalDataCtrl",mapAPI.kind,eventAPI.ctrlInterface);
    eventAPI.findItem=eventOutMethod(eventAPI.pool,"TryGetItemByName",eventAPI.string,eventAPI.payload);
    eventAPI.listItem=signature(eventAPI.list,"get_Item",false,eventAPI.row,1,(Class *[]){api.integer});
    eventAPI.dlcEnabled=signature(eventAPI.dlc,"IsDlcEnabled",false,api.boolean,1,(Class *[]){eventAPI.string});
    eventAPI.getEvent=getter(api.global,"GetOneEvent",false,eventAPI.payload);
    eventAPI.ready=eventAPI.items&&eventAPI.poolField&&eventAPI.size&&eventAPI.version&&eventAPI.name&&eventAPI.id&&eventAPI.weight&&
        eventAPI.enabled&&eventAPI.dlcId&&eventAPI.term&&eventAPI.dlcInstance&&eventAPI.findCtrl&&eventAPI.findItem&&
        eventAPI.listItem&&eventAPI.dlcEnabled&&eventAPI.getEvent;
}
static bool eventCallBool(const Method *method,Object *self,void **args,bool *value){
    Object *box;
    if(!callChecked(method,self,args,&box)||!isObject(box,api.boolean))return false;
    const uint8_t *v=managed.object_unbox(box);
    if(!v)return false;
    *value=*v!=0;return true;
}
static Object *eventController(MahjongMapOwner owner){
    Object *ctrl=NULL;bool found=false;int32_t kind=201;
    if(!eventCallBool(eventAPI.findCtrl,owner.global,(void *[]){&kind,&ctrl},&found)||!found||
        !isObject(ctrl,eventAPI.ctrl)||!sameMapOwner(owner))return NULL;
    return ctrl;
}
static bool eventDlcEligible(Object *row,bool *eligible){
    Object *dlc=NULL;
    if(!objectField(row,eventAPI.dlcId,eventAPI.string,&dlc))return false;
    if(!dlc||managed.string_length(dlc)==0){*eligible=true;return true;}
    Object *manager;int32_t id;
    // The native DLC singleton getter can search/initialize; pure observation
    // reads only the already existing owner and its exact dictionary predicate.
    return staticObject(eventAPI.dlc,eventAPI.dlcInstance,eventAPI.dlc,&manager)&&
        unityIdentity(manager,eventAPI.dlc,&id)==OWNER_PRESENT&&
        eventCallBool(eventAPI.dlcEnabled,manager,(void *[]){dlc},eligible);
}
static bool readEventChoices(EventChoiceSnapshot *out,bool labels){
    *out=(EventChoiceSnapshot){0};
    MahjongMapOwner map;int32_t seed,again;
    if(!eventAPI.ready||!readMapOwner(&map)||!economyRun(map,&seed)||
        !(out->controller=eventController(map))||
        !objectField(out->controller,eventAPI.items,eventAPI.list,&out->list)||!out->list||
        !objectField(out->controller,eventAPI.poolField,eventAPI.pool,&out->pool)||!out->pool)return false;
    MatchInt count=matchReadInt(out->list,eventAPI.size),version=matchReadInt(out->list,eventAPI.version);
    if(!count.present||count.value<0||count.value>EVENT_CHOICE_LIMIT||!version.present)return false;
    out->count=count.value;out->version=version.value;
    for(int32_t i=0;i<count.value;++i){
        Object *row;uint8_t enabled;int32_t weight;bool eligible=false;
        if(!callChecked(eventAPI.listItem,out->list,(void *[]){&i},&row)||!isObject(row,eventAPI.row))return false;
        managed.field_get_value(row,eventAPI.enabled,&enabled);
        if(!enabled)continue;
        if(!eventDlcEligible(row,&eligible))return false;
        if(!eligible)continue;
        managed.field_get_value(row,eventAPI.weight,&weight);
        if(weight<0||weight>INT32_MAX-out->total)return false;
        if(weight>0){
            EventChoiceRow *r=&out->rows[out->choices++];
            *r=(EventChoiceRow){.row=row,.index=i,.prefix=out->total,.weight=weight};
            Object *name;bool found=false;
            if(!objectField(row,eventAPI.name,eventAPI.string,&name)||!name||
                !eventCallBool(eventAPI.findItem,out->pool,(void *[]){name,&r->payload},&found))return false;
            if(!found||!isObject(r->payload,eventAPI.payload))r->payload=NULL;
            if(labels&&r->payload)inventoryNameTerm(r->payload,eventAPI.term,r->term);
        }
        out->total+=weight;
    }
    if(!economyRun(map,&again)||again!=seed||eventController(map)!=out->controller||
        !matchCurrentField(out->controller,eventAPI.items,eventAPI.list,out->list)||
        !matchCurrentField(out->controller,eventAPI.poolField,eventAPI.pool,out->pool)||
        matchReadInt(out->list,eventAPI.size).value!=out->count||matchReadInt(out->list,eventAPI.version).value!=out->version)return false;
    out->owner=(MatchOwner){{map.global,map.values,map.manager,map.saver,map.gameSaver,out->controller,out->list,out->pool},8,matchSaveSeed(seed,map.slot)};
    return true;
}
static EventChoiceRow *eventRow(EventChoiceSnapshot *s,int32_t selected){
    for(int32_t i=0;i<s->choices;++i)if(s->rows[i].index==selected&&s->rows[i].payload)return &s->rows[i];
    return NULL;
}
static bool eventNameTerm(const char *term){
    const char prefix[]="MapEventNode/Name_";
    size_t n=sizeof(prefix)-1;
    if(strncmp(term,prefix,n)||!term[n])return false;
    for(const char *p=term+n;*p;++p)if(*p<'0'||*p>'9')return false;
    return true;
}
static MatchBinding eventAuthority,eventIntent;
static uintptr_t eventTargetRef,eventPayloadRef,eventImage;
static bool eventInstalled[2],eventRootAdmitted;
static enum { EVENT_IDLE,EVENT_ARMED,EVENT_APPLIED,EVENT_EXPIRED,EVENT_UNCONFIRMED } eventState;
static int32_t eventTarget=-1,eventVersion,eventBeforeCount;
static char eventTargetTerm[96];
__attribute__((used)) static uintptr_t mahjong_event_root_resume,mahjong_event_roll_resume,mahjong_event_roll_null;
static void clearEventTarget(void){
    clearMatchBinding(&eventIntent);
    if(eventTargetRef)managed.gchandle_free(eventTargetRef);
    if(eventPayloadRef)managed.gchandle_free(eventPayloadRef);
    eventTargetRef=eventPayloadRef=0;eventTarget=-1;eventTargetTerm[0]=0;eventState=EVENT_IDLE;eventRootAdmitted=false;
}
static void clearEventChoice(void){clearEventTarget();clearMatchBinding(&eventAuthority);}
static bool eventSameIntent(EventChoiceSnapshot *s,EventChoiceRow **row){
    if(!sameRunBinding(&eventIntent,s->owner)||s->version!=eventVersion||
        !(*row=eventRow(s,eventTarget))||managed.gchandle_get_target(eventTargetRef)!=(*row)->row||
        managed.gchandle_get_target(eventPayloadRef)!=(*row)->payload)return false;
    return true;
}
static const uintptr_t eventEntries[]={0x3a1fe08,0x3a20460};
static const uint8_t eventOriginal[][16]={
    {0xff,0x43,0x01,0xd1,0xf8,0x5f,0x01,0xa9,0xf6,0x57,0x02,0xa9,0xf4,0x4f,0x03,0xa9},
    {0xf5,0x03,0x00,0xaa,0x60,0x1a,0x40,0xf9,0x20,0x0b,0x00,0xb4,0x21,0x03,0x40,0xf9}
};
__attribute__((used,noinline)) static int32_t eventRoll(Object *controller,int32_t stock,int32_t total){
    if(!eventInstalled[0]||!eventInstalled[1]||eventState!=EVENT_ARMED||!eventRootAdmitted||!pthread_main_np()||!mahjongEffectLeaseCurrent())return stock;
    EventChoiceSnapshot snapshot;EventChoiceRow *row;int32_t forced;
    if(!readEventChoices(&snapshot,false)||snapshot.controller!=controller||
        !eventSameIntent(&snapshot,&row)||snapshot.total!=total||
        !eventThreshold(row->prefix,row->weight,total,&forced)||!mahjongEffectLeaseCurrent()){
        eventState=EVENT_EXPIRED;return stock;
    }
    eventBeforeCount=snapshot.count;eventRootAdmitted=false;
    // Once the replacement threshold is used, never attempt it again.
    // Outer native outcome promotes this to APPLIED only after actual proof.
    eventState=EVENT_UNCONFIRMED;
    return forced;
}
__attribute__((used,naked,noinline)) static void eventRollEntry(void){
    __asm__ volatile(
        "str x30,[sp,#-16]!\nmov w1,w0\nmov x0,x19\nmov w2,w20\nbl _eventRoll\n"
        "ldr x30,[sp],#16\nmov x21,x0\nldr x0,[x19,#0x30]\ncbz x0,1f\nldr x1,[x25]\n"
        "adrp x16,_mahjong_event_roll_resume@PAGE\nldr x16,[x16,_mahjong_event_roll_resume@PAGEOFF]\nbr x16\n"
        "1:\nadrp x16,_mahjong_event_roll_null@PAGE\nldr x16,[x16,_mahjong_event_roll_null@PAGEOFF]\nbr x16\n");
}
__attribute__((used,naked,noinline)) static Object *eventRootOriginal(Object *global,const Method *method){
    __asm__ volatile(".long 0xd10143ff\n.long 0xa9015ff8\n.long 0xa90257f6\n.long 0xa9034ff4\n"
        "adrp x16,_mahjong_event_root_resume@PAGE\nldr x16,[x16,_mahjong_event_root_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,noinline)) static Object *eventRoot(Object *global,const Method *method){
    uintptr_t caller=(uintptr_t)__builtin_return_address(0);
    bool armed=caller==eventImage+0x37d14b4&&pthread_main_np()&&eventState==EVENT_ARMED&&mahjongEffectLeaseCurrent();
    eventRootAdmitted=armed;
    Object *result=eventRootOriginal(global,method);
    eventRootAdmitted=false;
    if(armed&&eventState==EVENT_UNCONFIRMED){
        EventChoiceSnapshot after;
        if(readEventChoices(&after,false)&&sameRunBinding(&eventIntent,after.owner)){
            Object *target=managed.gchandle_get_target(eventTargetRef),*payload=managed.gchandle_get_target(eventPayloadRef);
            bool retained=false;
            // Inspect every raw list row, not just the current enabled set.
            for(int32_t i=0;target&&i<after.count;++i){
                Object *row;
                if(!callChecked(eventAPI.listItem,after.list,(void *[]){&i},&row)){retained=true;break;}
                if(row==target){retained=true;break;}
            }
            if(eventConsumption(eventBeforeCount,after.count,eventVersion,after.version,retained,payload&&result==payload))
                eventState=EVENT_APPLIED;
        }
    } else if(armed&&eventState==EVENT_ARMED)eventState=EVENT_EXPIRED;
    return result;
}
static void bindEventImage(uintptr_t base){eventImage=base;}
static bool eventHooksAvailable(void){
    if(!eventImage||!eventAPI.ready)return false;
    for(size_t i=0;i<2;++i){
        uint8_t observed[16],expected[16];
        if(eventInstalled[i])mgtArm64AbsoluteJump(expected,i?(uintptr_t)eventRollEntry:(uintptr_t)eventRoot);
        else memcpy(expected,eventOriginal[i],16);
        if(!readSelf(eventImage+eventEntries[i],observed,16)||memcmp(observed,expected,16))return false;
    }
    return true;
}
static bool installEventChoice(void){
    if(!eventHooksAvailable())return false;
    mahjong_event_roll_null=eventImage+0x3a205cc;
    for(size_t i=0;i<2;++i)if(!eventInstalled[i]){
        uint64_t now=mgt_mailbox_monotonic_ns();
        if(!now||mgtInstallPinnedArm64Entry(eventImage+eventEntries[i],eventOriginal[i],
            i?(uintptr_t)eventRollEntry:(uintptr_t)eventRoot,
            i?&mahjong_event_roll_resume:&mahjong_event_root_resume,now+UINT64_C(1000000000)))return false;
        eventInstalled[i]=true;
    }
    return eventHooksAvailable();
}
typedef struct {char owner[33];int32_t version,target;} EventChoiceRequest;
static bool parseEventChoice(const MGTMailboxRequest *request,EventChoiceRequest *out){
    const char prefix[]="next_event:";size_t off=sizeof(prefix)-1;
    if(request->length<=off+34||request->length>=off+60||memcmp(request->source,prefix,off))return false;
    char text[64];size_t n=request->length-off;memcpy(text,request->source+off,n);text[n]=0;
    if(strlen(text)!=n||text[32]!=':')return false;
    for(size_t i=0;i<32;++i)if(!((text[i]>='0'&&text[i]<='9')||(text[i]>='a'&&text[i]<='f')))return false;
    char *end,*p=text+33;errno=0;
    long long version=strtoll(p,&end,10);
    if(errno||p==end||*end!=':'||version<INT32_MIN||version>INT32_MAX)return false;
    p=end+1;errno=0;long long target=strtoll(p,&end,10);
    if(errno||p==end||*end||target<-1||target>=EVENT_CHOICE_LIMIT)return false;
    memcpy(out->owner,text,32);out->owner[32]=0;out->version=(int32_t)version;out->target=(int32_t)target;return true;
}
static MatchOutcome executeEventChoice(EventChoiceRequest req,int32_t *actual,bool *hasActual){
    *hasActual=false;
    if(req.target==-1){
        if(eventState!=EVENT_ARMED||strcmp(eventIntent.token,req.owner)||eventVersion!=req.version)return MATCH_NOT_STARTED;
        clearEventTarget();*actual=-1;*hasActual=true;return MATCH_CONFIRMED;
    }
    EventChoiceSnapshot before,after;EventChoiceRow *row,*now;
    if(strcmp(eventAuthority.token,req.owner)||!readEventChoices(&before,true)||
        !sameRunBinding(&eventAuthority,before.owner)||before.version!=req.version||
        !(row=eventRow(&before,req.target))||!eventNameTerm(row->term)||!installEventChoice()||
        !readEventChoices(&after,true)||!sameRunBinding(&eventAuthority,after.owner)||after.version!=req.version||
        !(now=eventRow(&after,req.target))||now->row!=row->row||now->payload!=row->payload||strcmp(now->term,row->term))return MATCH_NOT_STARTED;
    clearEventTarget();
    if(!bindRunOwner(&eventIntent,after.owner))return MATCH_NOT_STARTED;
    eventTargetRef=managed.gchandle_new_weakref(now->row,false);
    eventPayloadRef=managed.gchandle_new_weakref(now->payload,false);
    if(!eventTargetRef||!eventPayloadRef){clearEventTarget();return MATCH_NOT_STARTED;}
    eventTarget=req.target;eventVersion=req.version;
    memcpy(eventTargetTerm,now->term,sizeof(eventTargetTerm));eventState=EVENT_ARMED;
    *actual=req.target;*hasActual=true;return MATCH_CONFIRMED;
}
static int formatEventChoice(char *text,size_t capacity,bool includeChoices){
    static EventChoiceSnapshot s;
    bool present=readEventChoices(&s,true);
    if(present&&eventIntent.token[0]&&!sameRunBinding(&eventIntent,s.owner))clearEventTarget();
    if(present&&eventState==EVENT_ARMED){
        EventChoiceRow *row;
        if(!eventSameIntent(&s,&row))eventState=EVENT_EXPIRED;
    }
    bool named=false;
    if(present)for(int32_t i=0;i<s.choices;++i)named|=s.rows[i].payload&&eventNameTerm(s.rows[i].term);
    bool authority=present&&named&&eventHooksAvailable()&&bindRunOwner(&eventAuthority,s.owner);
    bool available=authority&&includeChoices;
    if(!authority)clearMatchBinding(&eventAuthority);
    const char *states[]={"idle","armed","applied","expired","unconfirmed"};
    char token[36]="null",term[100]="null",pendingOwner[36]="null",pendingVersion[16]="null";
    if(eventState==EVENT_ARMED){
        snprintf(pendingOwner,sizeof(pendingOwner),"\"%s\"",eventIntent.token);
        snprintf(pendingVersion,sizeof(pendingVersion),"%d",eventVersion);
    }
    if(authority&&(available||eventState==EVENT_ARMED))snprintf(token,sizeof(token),"\"%s\"",eventAuthority.token);
    if(eventTargetTerm[0])snprintf(term,sizeof(term),"\"%s\"",eventTargetTerm);
    int n=snprintf(text,capacity,"{\"owner\":%s,\"version\":%d,\"available\":%s,\"target\":%d,\"term\":%s,\"state\":\"%s\",\"pendingOwner\":%s,\"pendingVersion\":%s,\"choices\":[",
        token,present?s.version:0,available?"true":"false",eventTarget,term,states[eventState],pendingOwner,pendingVersion);
    if(n<0||(size_t)n>=capacity)return -1;size_t used=(size_t)n;bool first=true;
    if(available)for(int32_t i=0;i<s.choices;++i)if(s.rows[i].payload&&eventNameTerm(s.rows[i].term)){
        n=snprintf(text+used,capacity-used,"%s{\"index\":%d,\"term\":\"%s\"}",first?"":",",s.rows[i].index,s.rows[i].term);
        if(n<0||(size_t)n>=capacity-used)return -1;used+=(size_t)n;first=false;
    }
    n=snprintf(text+used,capacity-used,"]}");
    return n<0||(size_t)n>=capacity-used?-1:(int)(used+n);
}
#endif
