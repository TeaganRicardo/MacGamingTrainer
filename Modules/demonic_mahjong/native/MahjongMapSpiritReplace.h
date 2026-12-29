#ifndef MGT_MAHJONG_MAP_SPIRIT_REPLACE_H
#define MGT_MAHJONG_MAP_SPIRIT_REPLACE_H
#include "MahjongMapSpirits.h"
#include "MailboxPinnedEntry.h"

// Stock map figurine removal awaits the real native item effect. Only its
// exact parent state-machine terminal permits a replacement continuation.
static struct {Class *list,*array;const Method *ctor,*listAdd,*remove;} spiritReplaceAPI;
static uintptr_t spiritReplaceImage;
static bool spiritReplaceInstalled[3];
__attribute__((used)) static uintptr_t mahjong_spirit_replace_resume,mahjong_spirit_replace_failed_resume,mahjong_spirit_replace_begin_resume;
static const uintptr_t spiritReplaceEntry[]={0x3a36540,0x3a366cc,0x3a35fe8};
static const uint8_t spiritReplaceOriginal[][16]={
    {0x28,0x00,0x80,0x12,0x68,0x02,0x00,0xb9,0x7f,0x16,0x00,0xf9,0xe0,0x03,0x14,0xaa},
    {0x28,0x00,0x80,0x12,0x68,0x02,0x00,0xb9,0xe0,0x03,0x13,0xaa,0x1f,0x8c,0x02,0xf8},
    {0xff,0x03,0x02,0xd1,0xfc,0x6f,0x02,0xa9,0xfa,0x67,0x03,0xa9,0xf8,0x5f,0x04,0xa9}
};
typedef struct {char owner[33],selection[96];int32_t version,index,oldId,newId,term,count;} MapSpiritReplaceRequest;
typedef void (*SpiritReplacementCompletion)(uint64_t);
static struct {
    uint64_t epoch;MatchBinding owner,oldPayload,removalArray;
    int32_t owned[MAP_RELIC_LIMIT];MapSpiritReplaceRequest request;
    SpiritReplacementCompletion completion;bool starting,queued,success;
} pendingSpiritReplacement;
static void cancelMapSpiritReplace(uint64_t epoch) {
    if(epoch&&epoch!=pendingSpiritReplacement.epoch)return;
    clearMatchBinding(&pendingSpiritReplacement.owner);clearMatchBinding(&pendingSpiritReplacement.oldPayload);
    clearMatchBinding(&pendingSpiritReplacement.removalArray);memset(&pendingSpiritReplacement,0,sizeof(pendingSpiritReplacement));
}
static void bindMapSpiritReplace(const Image *core) {
    Class *empty=managed.class_from_name(core,"System","Void");
    void *cursor=NULL;const Method *method;
    while((method=managed.class_get_methods(api.global,&cursor))) {
        const char *name=managed.method_get_name(method);uint32_t impl;
        if(managed.method_is_generic(method))continue;
        if(!strcmp(name,"RemoveXiaoChouFormBag")&&
            mgtManagedMethodKindMatches((MGTManagedMethodShape){1,false},managed.method_get_flags(method,&impl))&&
            managed.method_get_param_count(method)==1&&exactType(managed.method_get_return_type(method),empty)) {
            const Type *parameter=managed.method_get_param(method,0);
            Class *list=parameter&&!managed.type_is_byref(parameter)?managed.class_from_type(parameter):NULL;
            MapRelicList layout=mapRelicList(list,mapSpiritAPI.payload);
            if(!layout.type)continue;
            if(spiritReplaceAPI.remove){spiritReplaceAPI.remove=NULL;return;}
            spiritReplaceAPI.list=list;spiritReplaceAPI.remove=method;
        } else if(!strcmp(name,"RemoveXiaoChouFormBagAsync")&&
            mgtManagedMethodKindMatches((MGTManagedMethodShape){2,false},managed.method_get_flags(method,&impl))&&
            managed.method_get_param_count(method)==2&&exactType(managed.method_get_param(method,0),api.manager)) {
            const Type *p=managed.method_get_param(method,1);
            Class *array=p&&!managed.type_is_byref(p)?managed.class_from_type(p):NULL;
            if(array&&managed.class_get_rank(array)==1&&managed.class_get_element_class(array)==mapSpiritAPI.payload)spiritReplaceAPI.array=array;
        }
    }
    if(spiritReplaceAPI.list) {
        spiritReplaceAPI.ctor=getter(spiritReplaceAPI.list,".ctor",false,empty);
        spiritReplaceAPI.listAdd=signature(spiritReplaceAPI.list,"Add",false,empty,1,(Class *[]){mapSpiritAPI.payload});
    }
}
static void bindSpiritReplaceImage(uintptr_t image){spiritReplaceImage=image;}
static void spiritReplacementEvent(void *value) {
    uint64_t epoch=(uint64_t)(uintptr_t)value;
    if(pendingSpiritReplacement.epoch==epoch&&pendingSpiritReplacement.completion)pendingSpiritReplacement.completion(epoch);
}
static Object *spiritReplacementArray(void *state) {
    Object *array,*global,*manager;
    memcpy(&array,(unsigned char*)state+0x18,sizeof(array));memcpy(&global,(unsigned char*)state+0x20,sizeof(global));
    memcpy(&manager,(unsigned char*)state+0x30,sizeof(manager));
    MatchBinding *owner=&pendingSpiritReplacement.owner;
    if(!array||managed.object_get_class(array)!=spiritReplaceAPI.array||managed.array_length(array)!=1||
        managed.array_get_byte_length(array)!=sizeof(Object*)||
        managed.gchandle_get_target(owner->refs[0])!=global||managed.gchandle_get_target(owner->refs[2])!=manager)return NULL;
    Object *payload;memcpy(&payload,(unsigned char*)array+managed.array_object_header_size(),sizeof(payload));
    if(!payload||managed.gchandle_get_target(pendingSpiritReplacement.oldPayload.refs[0])!=payload)return NULL;
    return array;
}
__attribute__((used,noinline)) static void mahjongSpiritReplaceStarted(void *state,uintptr_t caller) {
    if(caller!=spiritReplaceImage+0x3a2a660||!pthread_main_np()||!pendingSpiritReplacement.epoch||
        !pendingSpiritReplacement.starting||pendingSpiritReplacement.removalArray.count)return;
    Object *array=spiritReplacementArray(state);
    if(array)bindMatchOwner(&pendingSpiritReplacement.removalArray,(MatchOwner){{array},1,0});
}
__attribute__((used,noinline)) static void mahjongSpiritReplaceCompleted(void *state,int32_t success) {
    if(!pthread_main_np()||!pendingSpiritReplacement.epoch||pendingSpiritReplacement.queued)return;
    Object *array=spiritReplacementArray(state);
    if(!array||!sameMatchBinding(&pendingSpiritReplacement.removalArray,(MatchOwner){{array},1,0}))return;
    pendingSpiritReplacement.queued=true;pendingSpiritReplacement.success=success!=0;
    dispatch_async_f(dispatch_get_main_queue(),(void*)(uintptr_t)pendingSpiritReplacement.epoch,spiritReplacementEvent);
}
__attribute__((used,naked,noinline)) static void spiritReplacementTerminal(void) {
    __asm__ volatile("str x30,[sp,#-16]!\nmov x0,x19\nmov w1,#1\nbl _mahjongSpiritReplaceCompleted\nldr x30,[sp],#16\n"
        ".long 0x12800028\n.long 0xb9000268\n.long 0xf900167f\n.long 0xaa1403e0\n"
        "adrp x16,_mahjong_spirit_replace_resume@PAGE\nldr x16,[x16,_mahjong_spirit_replace_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,naked,noinline)) static void spiritReplacementFailedTerminal(void) {
    __asm__ volatile("str x30,[sp,#-16]!\nmov x0,x19\nmov w1,#0\nbl _mahjongSpiritReplaceCompleted\nldr x30,[sp],#16\n"
        ".long 0x12800028\n.long 0xb9000268\n.long 0xaa1303e0\n.long 0xf8028c1f\n"
        "adrp x16,_mahjong_spirit_replace_failed_resume@PAGE\nldr x16,[x16,_mahjong_spirit_replace_failed_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,naked,noinline)) static void spiritReplacementBegin(void) {
    __asm__ volatile("sub sp,sp,#32\nstp x0,x1,[sp]\nstr x30,[sp,#16]\nmov x1,x30\nbl _mahjongSpiritReplaceStarted\n"
        "ldp x0,x1,[sp]\nldr x30,[sp,#16]\nadd sp,sp,#32\n"
        ".long 0xd10203ff\n.long 0xa9026ffc\n.long 0xa90367fa\n.long 0xa9045ff8\n"
        "adrp x16,_mahjong_spirit_replace_begin_resume@PAGE\nldr x16,[x16,_mahjong_spirit_replace_begin_resume@PAGEOFF]\nbr x16\n");
}
static uintptr_t spiritReplacementWrapper(size_t i) {
    return i==0?(uintptr_t)spiritReplacementTerminal:i==1?(uintptr_t)spiritReplacementFailedTerminal:(uintptr_t)spiritReplacementBegin;
}
static bool spiritReplaceAvailable(void) {
    if(!spiritReplaceImage||!mapSpiritAPI.ready||!spiritReplaceAPI.array||!spiritReplaceAPI.remove||!spiritReplaceAPI.ctor||!spiritReplaceAPI.listAdd)return false;
    for(size_t i=0;i<3;++i) {
        uint8_t observed[16],expected[16];
        if(spiritReplaceInstalled[i])mgtArm64AbsoluteJump(expected,spiritReplacementWrapper(i));
        else memcpy(expected,spiritReplaceOriginal[i],16);
        if(!readSelf(spiritReplaceImage+spiritReplaceEntry[i],observed,16)||memcmp(expected,observed,16))return false;
    }
    return true;
}
static bool installSpiritReplace(void) {
    if(!spiritReplaceAvailable())return false;
    for(size_t i=0;i<3;++i)if(!spiritReplaceInstalled[i]) {
        uintptr_t *resume=i==0?&mahjong_spirit_replace_resume:i==1?&mahjong_spirit_replace_failed_resume:&mahjong_spirit_replace_begin_resume;
        uint64_t now=mgt_mailbox_monotonic_ns();
        if(!now||!mgtInstallPinnedArm64Entry(spiritReplaceImage+spiritReplaceEntry[i],spiritReplaceOriginal[i],
            spiritReplacementWrapper(i),resume,now+UINT64_C(1000000000)))return false;
        spiritReplaceInstalled[i]=true;
    }
    return spiritReplaceAvailable();
}
static bool parseMapSpiritReplace(const MGTMailboxRequest *request,MapSpiritReplaceRequest *out) {
    const char prefix[]="map_spirit_replace:";size_t n=sizeof(prefix)-1;
    if(request->length<=n+33||request->length>=160||memcmp(request->source,prefix,n))return false;
    char buf[160];memcpy(buf,request->source,request->length);buf[request->length]=0;
    if(strlen(buf)!=request->length)return false;
    char *owner=buf+n,*fields=owner+33;
    if(owner[32]!=':'||strlen(fields)>=sizeof(out->selection))return false;
    for(size_t i=0;i<32;++i)if(!((owner[i]>='0'&&owner[i]<='9')||(owner[i]>='a'&&owner[i]<='f')))return false;
    memcpy(out->owner,owner,32);out->owner[32]=0;strcpy(out->selection,fields);
    int32_t *values[]={&out->version,&out->index,&out->oldId,&out->newId,&out->term,&out->count};
    for(size_t i=0;i<6;++i) {if(!*fields||(*fields!='-'&&(*fields<'0'||*fields>'9')))return false;
        char *end;errno=0;long long v=strtoll(fields,&end,10);
        if(errno||v<INT32_MIN||v>INT32_MAX||(i<5?*end!=':':*end!=0))return false;
        *values[i]=(int32_t)v;fields=end+1;}
    return out->count>0&&out->count<=MAP_RELIC_LIMIT&&out->index>=0&&out->index<out->count&&out->oldId>0&&out->oldId<10000&&
        ((out->newId==0&&out->term==-1)||(out->newId>0&&out->newId<10000&&out->oldId!=out->newId&&out->term>=0&&(size_t)out->term<sizeof(spiritTerms)/sizeof(*spiritTerms)));
}
static MatchOutcome beginMapSpiritReplace(MapSpiritReplaceRequest req,uint64_t epoch,SpiritReplacementCompletion completion) {
    if(!epoch||pendingSpiritReplacement.epoch||!completion||strcmp(req.owner,mapSpiritBinding.token)||req.version!=mapSpiritVersion)return MATCH_NOT_STARTED;
    MapSpiritObservation before;if(!readMapSpirits(&before,true))return MATCH_NOT_STARTED;
    bool ready=sameMatchBinding(&mapSpiritBinding,before.owner)&&before.version==req.version&&before.count==req.count&&
        before.owned[req.index]==req.oldId&&(!req.newId||before.catalogKnown);
    unsigned duplicates=0;Object *replacement=NULL,*oldPayload=NULL,*ignored;
    for(int32_t i=0;i<before.count;++i)if(before.owned[i]==req.oldId)++duplicates;
    if(ready)for(int32_t i=0;i<before.catalogCount;++i)if(before.catalog[i].id==req.newId&&before.catalog[i].term==req.term)replacement=before.catalog[i].payload;
    uint8_t dirty=1;if(ready)managed.field_get_value(before.global,stockItemsAPI.dirty,&dirty);
    ready=ready&&!dirty&&duplicates==1&&(!req.newId||replacement)&&callChecked(mapSpiritAPI.canonical,before.global,(void *[]){&req.oldId},&oldPayload)&&
        isObject(oldPayload,mapSpiritAPI.payload)&&installSpiritReplace();
    Object *list=ready?managed.object_new(spiritReplaceAPI.list):NULL;
    ready=ready&&list&&callChecked(spiritReplaceAPI.ctor,list,NULL,&ignored)&&callChecked(spiritReplaceAPI.listAdd,list,(void *[]){oldPayload},&ignored)&&
        bindMatchOwner(&pendingSpiritReplacement.owner,before.owner)&&bindMatchOwner(&pendingSpiritReplacement.oldPayload,(MatchOwner){{oldPayload},1,0});
    if(!ready){disposeMapSpirits(&before);cancelMapSpiritReplace(0);return MATCH_NOT_STARTED;}
    pendingSpiritReplacement.request=req;pendingSpiritReplacement.completion=completion;
    memcpy(pendingSpiritReplacement.owned,before.owned,(size_t)before.count*sizeof(int32_t));pendingSpiritReplacement.epoch=epoch;
    Object *global=before.global;disposeMapSpirits(&before);
    // Even if the wrapper throws after launching UniTask, only an actual
    // native terminal or physical-unknown deadline can finish the claim.
    pendingSpiritReplacement.starting=true;
    (void)callChecked(spiritReplaceAPI.remove,global,(void *[]){list},&ignored);
    pendingSpiritReplacement.starting=false;return MATCH_CONFIRMED;
}
static MatchOutcome completeMapSpiritReplace(uint64_t epoch,bool (*mayContinue)(uint64_t)) {
    if(!epoch||pendingSpiritReplacement.epoch!=epoch||!pendingSpiritReplacement.queued)return MATCH_NOT_STARTED;
    if(!pendingSpiritReplacement.success||!mayContinue||!mayContinue(epoch)){cancelMapSpiritReplace(epoch);return MATCH_UNCONFIRMED;}
    MapSpiritReplaceRequest req=pendingSpiritReplacement.request;MapSpiritObservation current,after={0};
    bool ready=readMapSpirits(&current,true)&&sameMatchBinding(&pendingSpiritReplacement.owner,current.owner)&&
        mapSpiritExactlyRemoved((MapSpiritObservation){.owned=pendingSpiritReplacement.owned,.count=req.count,.version=req.version},current,req.index);
    if(!req.newId){disposeMapSpirits(&current);cancelMapSpiritReplace(epoch);return ready?MATCH_CONFIRMED:MATCH_UNCONFIRMED;}
    ready=ready&&current.catalogKnown&&current.canAdd;Object *payload=NULL,*result;
    if(ready)for(int32_t i=0;i<current.catalogCount;++i)if(current.catalog[i].id==req.newId&&current.catalog[i].term==req.term)payload=current.catalog[i].payload;
    Object *array=singleStockItemArray(mapSpiritAPI.itemArray,payload);
    bool admits=ready&&array&&callChecked(mapSpiritAPI.canAdd,current.global,(void *[]){array},&result)&&isObject(result,api.boolean);
    const uint8_t *can=admits?managed.object_unbox(result):NULL;
    // Producer may close while native catalog/preflight runs. Do not add
    // unless the exact live claimed ticket still authorizes another write.
    bool invoked=can&&*can&&mayContinue(epoch)&&callChecked(mapSpiritAPI.add,current.global,(void *[]){array},&result)&&isObject(result,api.boolean);
    const uint8_t *added=invoked?managed.object_unbox(result):NULL;
    bool confirmed=added&&*added&&readMapSpirits(&after,false)&&sameMatchBinding(&pendingSpiritReplacement.owner,after.owner)&&mapSpiritExactlyAdded(current,after,req.newId);
    disposeMapSpirits(&current);disposeMapSpirits(&after);cancelMapSpiritReplace(epoch);
    return confirmed?MATCH_CONFIRMED:MATCH_UNCONFIRMED;
}
#endif
