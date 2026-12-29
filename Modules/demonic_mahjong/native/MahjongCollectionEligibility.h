#ifndef MGT_MAHJONG_COLLECTION_ELIGIBILITY_H
#define MGT_MAHJONG_COLLECTION_ELIGIBILITY_H

enum { AVAIL_FIGURE, AVAIL_RELIC, AVAIL_COUNT, AVAIL_ALL=AVAIL_COUNT };
static const char *eligibilityNames[]={"spirit","relic","all"};
typedef struct {
    Class *data,*need,*needItemType,*unlocked,*tempList,*unlockParameter,*string;
    Field *dataField,*unlockedField;
    const Method *getNeed,*needCount,*needItem,*contains,*constructor,*add,*unlock,*enumName;
    bool ready;
} EligibilityAPI;
static EligibilityAPI eligibilityAPI[AVAIL_COUNT];

static const Method *eligibilityUnlockMethod(const char *name,Class *list,Class *empty,Class **parameter) {
    void *cursor=NULL;const Method *m,*selected=NULL;Class *type=NULL;
    while((m=managed.class_get_methods(api.saver,&cursor))) {
        uint32_t impl;
        if(strcmp(managed.method_get_name(m),name)||managed.method_is_generic(m)||
           managed.method_get_param_count(m)!=1||(managed.method_get_flags(m,&impl)&0x10)||
           !exactType(managed.method_get_return_type(m),empty))continue;
        const Type *p=managed.method_get_param(m,0);
        Class *candidate=p&&!managed.type_is_byref(p)?managed.class_from_type(p):NULL;
        if(!candidate||!managed.class_is_assignable_from(candidate,list)||selected)return NULL;
        selected=m;type=candidate;
    }
    if(selected)*parameter=type;
    return selected;
}
static bool bindCollectionEligibility(const Image *game,const Image *core) {
    memset(eligibilityAPI,0,sizeof(eligibilityAPI));
    Class *empty=managed.class_from_name(core,"System","Void");
    Class *enumeration=managed.class_from_name(core,"System","Enum");
    Class *string=managed.class_from_name(core,"System","String");
    Class *data=managed.class_from_name(game,"MaJiang","GlobalStaticDataManager");
    if(!empty||!enumeration||!string||!data)return false;
    bool any=false;
    for(int d=0;d<AVAIL_COUNT;++d){
        EligibilityAPI *e=&eligibilityAPI[d];DiscoveryAPI *disc=&discoveryAPI[d];
        if(!disc->ready)continue;
        e->data=data;e->string=string;
        e->dataField=typedField(api.global,"staticDataMgr",data,false);
        e->need=managed.class_from_name(game,"MaJiang",d==AVAIL_FIGURE?"XiaoChouPaiNeedUnLockedList":"RelicNeedUnLockedList");
        e->needItemType=d==AVAIL_FIGURE?disc->idType:api.integer;
        if(!e->need||!e->dataField)continue;
        e->getNeed=getter(data,d==AVAIL_FIGURE?"get_XiaoChouPaiNeedUnLockedList":"get_RelicNeedUnLockedList",false,e->need);
        e->needCount=getter(e->need,"get_Count",false,api.integer);
        e->needItem=signature(e->need,"get_Item",false,e->needItemType,1,(Class *[]){api.integer});
        e->unlocked=roleReferenceClass(api.saver,d==AVAIL_FIGURE?"_unlockedLingYongList":"_unlockedRelicList",false,&e->unlockedField);
        if(!e->unlocked)continue;
        e->contains=signature(e->unlocked,"Contains",false,api.boolean,1,(Class *[]){d==AVAIL_FIGURE?disc->idType:string});
        if(d==AVAIL_RELIC)e->enumName=getter(enumeration,"ToString",false,string);
        // Use the same exact concrete List<enum> type the game uses for
        // discovery IDs as a temporary argument to the normal unlock method.
        e->tempList=disc->foundType[0];
        e->constructor=getter(e->tempList,".ctor",false,empty);
        e->add=signature(e->tempList,"Add",false,empty,1,(Class *[]){disc->idType});
        e->unlock=eligibilityUnlockMethod(d==AVAIL_FIGURE?"UnlockLingYong":"UnlockRelic",e->tempList,empty,&e->unlockParameter);
        e->ready=e->getNeed&&e->needCount&&e->needItem&&e->contains&&e->constructor&&e->add&&e->unlock&&
            (d==AVAIL_FIGURE||e->enumName);
        any|=e->ready;
    }
    return any;
}
typedef struct {
    PatternCatalog rows;
    Object *data,*need,*unlocked;
} EligibilityCatalog;
static bool eligibilityContains(int domain,EligibilityCatalog *c,int32_t id,bool *found) {
    EligibilityAPI *e=&eligibilityAPI[domain];
    if(domain==AVAIL_FIGURE)return roleBool(e->contains,c->unlocked,(void *[]){&id},found);
    // Saver.UnlockRelic stores the native enum's ToString representation.
    // Query the same real enum name, not translated text or a guessed ID.
    Object *box=managed.value_box(discoveryAPI[domain].idType,&id),*name;
    return isObject(box,discoveryAPI[domain].idType)&&callChecked(e->enumName,box,NULL,&name)&&
        isObject(name,e->string)&&roleBool(e->contains,c->unlocked,(void *[]){name},found);
}
static bool eligibilityCurrent(MahjongLiveProfile p,Object *handle,int domain,DiscoveryCatalog *disc,EligibilityCatalog *e) {
    EligibilityAPI *apiE=&eligibilityAPI[domain];Object *data,*need,*unlocked;
    return discoveryCurrent(p,handle,domain,disc)&&
        objectField(disc->rows.global,apiE->dataField,apiE->data,&data)&&data==e->data&&
        callChecked(apiE->getNeed,data,NULL,&need)&&need==e->need&&
        objectField(p.saver,apiE->unlockedField,apiE->unlocked,&unlocked)&&unlocked==e->unlocked;
}
static bool readEligibility(MahjongLiveProfile p,Object *handle,int domain,DiscoveryCatalog *disc,EligibilityCatalog *out) {
    if(domain<0||domain>=AVAIL_COUNT)return false;
    EligibilityAPI *e=&eligibilityAPI[domain];int32_t count;
    if(!e->ready||!discoveryCurrent(p,handle,domain,disc)||
        !objectField(disc->rows.global,e->dataField,e->data,&out->data)||!out->data||
        !callChecked(e->getNeed,out->data,NULL,&out->need)||!isObject(out->need,e->need)||
        !objectField(p.saver,e->unlockedField,e->unlocked,&out->unlocked)||!out->unlocked||
        !readInt(e->needCount,out->need,&count)||count<0||count>PATTERN_LIMIT)return false;
    // Native debug unlock paths use the actual NeedUnlocked list intersected
    // with the currently enabled merged catalog. Do not unlock paid DLC,
    // already-available defaults, or raw enum entries.
    int32_t needed[PATTERN_LIMIT],n=0;
    for(int32_t i=0;i<count;++i){
        int32_t index=i,id;Object *box;
        if(!callChecked(e->needItem,out->need,(void *[]){&index},&box))return false;
        void *raw=isObject(box,e->needItemType)?managed.object_unbox(box):NULL;
        if(!raw)return false;
        memcpy(&id,raw,sizeof(id));
        if(id>0&&patternIndex(needed,n,id)<0)needed[n++]=id;
    }
    for(int32_t i=0;i<disc->rows.count;++i){
        int32_t id=disc->rows.ids[i];
        if(patternIndex(needed,n,id)<0)continue;
        int32_t slot=out->rows.count++;
        out->rows.ids[slot]=id;
        if(!eligibilityContains(domain,out,id,&out->rows.unlocked[slot]))return false;
    }
    return out->rows.count>0&&eligibilityCurrent(p,handle,domain,disc,out);
}
static int formatEligibilityDomain(MahjongLiveProfile p,Object *handle,int domain,DiscoveryCatalog *disc,char *out,size_t cap) {
    EligibilityCatalog e={0};
    if(domain>=AVAIL_COUNT||!readEligibility(p,handle,domain,disc,&e))return snprintf(out,cap,"null");
    size_t used=0;
#define APPEND(...) do{int n=snprintf(out+used,cap-used,__VA_ARGS__); \
    if(n<0||(size_t)n>=cap-used)return -1; \
    used+=(size_t)n;}while(0)
    APPEND("{\"catalog\":[");
    for(int32_t i=0;i<e.rows.count;++i)APPEND("%s%d",i?",":"",e.rows.ids[i]);
    APPEND("],\"unlocked\":[");
    bool first=true;
    for(int32_t i=0;i<e.rows.count;++i)if(e.rows.unlocked[i]){APPEND("%s%d",first?"":",",e.rows.ids[i]);first=false;}
    APPEND("]}");
#undef APPEND
    return (int)used;
}
typedef struct {
    char owner[33];int32_t domain,requested;
    PatternRequest catalog[AVAIL_COUNT];
} EligibilityRequest;
static bool parseEligibility(const MGTMailboxRequest *request,EligibilityRequest *out) {
    const char prefix[]="eligibility:";
    size_t length=request->length;
    if(length<sizeof(prefix)-1+32+6||length>=16384||memcmp(request->source,prefix,sizeof(prefix)-1))return false;
    char text[16384];memcpy(text,request->source,length);text[length]=0;
    if(strlen(text)!=length)return false;
    const char *p=text+sizeof(prefix)-1;
    for(int i=0;i<32;++i)if(!((p[i]>='0'&&p[i]<='9')||(p[i]>='a'&&p[i]<='f')))return false;
    if(p[32]!=':')return false;
    memcpy(out->owner,p,32);out->owner[32]=0;p+=33;
    if(!patternNumber(&p,&out->domain)||*p++!=':'||out->domain>AVAIL_ALL||
       !patternNumber(&p,&out->requested)||*p++!=':'||
       ((out->domain==AVAIL_ALL)!=(out->requested==0)))return false;
    int start=out->domain==AVAIL_ALL?0:out->domain,end=out->domain==AVAIL_ALL?AVAIL_COUNT:start+1;
    for(int d=start;d<end;++d){
        PatternRequest *c=&out->catalog[d];c->count=0;c->requested=out->requested;
        do{
            int32_t id;
            if(c->count==PATTERN_LIMIT||!patternNumber(&p,&id)||id<=0||patternIndex(c->ids,c->count,id)>=0)return false;
            c->ids[c->count++]=id;if(*p!=',')break;++p;
        }while(true);
        if(c->requested&&patternIndex(c->ids,c->count,c->requested)<0)return false;
        if(d+1<end){if(*p++!=';')return false;}else if(*p)return false;
    }
    return true;
}
static CurrencyOutcome executeEligibility(EligibilityRequest request,int32_t *actual,bool *hasActual) {
    MahjongObservation observation={0};MahjongLiveProfile p={0};
    if(!profileBinding.token[0]||strcmp(profileBinding.token,request.owner)||!observeMahjong(&observation,&p))
        return CURRENCY_NOT_STARTED;
    Object *handle=profileHandle(observation);
    int start=request.domain==AVAIL_ALL?0:request.domain,end=request.domain==AVAIL_ALL?AVAIL_COUNT:start+1;
    DiscoveryCatalog *discovery=calloc(AVAIL_COUNT,sizeof(*discovery));
    EligibilityCatalog eligible[AVAIL_COUNT]={0};
    if(!discovery)return CURRENCY_NOT_STARTED;
    bool started=false;CurrencyOutcome outcome=CURRENCY_NOT_STARTED;
    for(int d=start;d<end;++d)
        if(!readDiscovery(observation,p,handle,d,&discovery[d])||
           !readEligibility(p,handle,d,&discovery[d],&eligible[d])||
           !patternMatches(request.catalog[d],eligible[d].rows))goto done;
    for(int d=start;d<end;++d){
        EligibilityAPI *e=&eligibilityAPI[d];EligibilityCatalog *c=&eligible[d];
        if(patternsConfirmed(request.catalog[d],c->rows))continue;
        Object *list=managed.object_new(e->tempList),*ignored;
        if(!list||!callChecked(e->constructor,list,NULL,&ignored)){outcome=started?CURRENCY_UNCONFIRMED:CURRENCY_NOT_STARTED;goto done;}
        for(int32_t i=0;i<c->rows.count;++i){
            int32_t id=c->rows.ids[i];
            if((request.requested&&request.requested!=id)||c->rows.unlocked[i])continue;
            if(!callChecked(e->add,list,(void *[]){&id},&ignored)){outcome=started?CURRENCY_UNCONFIRMED:CURRENCY_NOT_STARTED;goto done;}
        }
        if(!eligibilityCurrent(p,handle,d,&discovery[d],c)){outcome=started?CURRENCY_UNCONFIRMED:CURRENCY_NOT_STARTED;goto done;}
        // One native union mutation per category; new-unlock staging is the
        // game's own effect, separate from discovery lists and inventory.
        started=true;
        if(!callChecked(e->unlock,p.saver,(void *[]){list},&ignored)){outcome=CURRENCY_UNCONFIRMED;goto done;}
    }
    {
        MahjongObservation after={0};MahjongLiveProfile next={0};
        if(!observeMahjong(&after,&next)){outcome=started?CURRENCY_UNCONFIRMED:CURRENCY_NOT_STARTED;goto done;}
        for(int d=start;d<end;++d){
            memset(&discovery[d],0,sizeof(discovery[d]));memset(&eligible[d],0,sizeof(eligible[d]));
            if(!readDiscovery(after,next,handle,d,&discovery[d])||
                !readEligibility(next,handle,d,&discovery[d],&eligible[d])||
                !patternsConfirmed(request.catalog[d],eligible[d].rows)){
                outcome=started?CURRENCY_UNCONFIRMED:CURRENCY_NOT_STARTED;goto done;
            }
        }
    }
    *actual=request.requested;*hasActual=true;outcome=CURRENCY_CONFIRMED;
done:
    free(discovery);return outcome;
}
#endif
