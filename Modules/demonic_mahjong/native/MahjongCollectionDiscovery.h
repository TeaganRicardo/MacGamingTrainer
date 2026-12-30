#ifndef MGT_MAHJONG_COLLECTION_DISCOVERY_H
#define MGT_MAHJONG_COLLECTION_DISCOVERY_H
#include "MahjongRoleUnlock.h"
#include "MahjongInventory.h"

enum { DISC_FIGURE, DISC_RELIC, DISC_TRIBUTE, DISC_TILE, DISC_COUNT, DISC_ALL = DISC_COUNT };
static const char *discoveryNames[] = {"spirit","relic","offering","tile","all"};
typedef struct {
    Field *field;
    Class *list, *element;
    const Method *count,*item;
} DiscoverySource;
typedef struct {
    Class *idType, *payload, *foundType[2];
    Field *id,*level,*kind,*term,*found[2];
    const Method *defaultPayload,*contains[2],*add[2];
    DiscoverySource sources[2];
    int sourceCount,foundCount;
    bool ready;
} DiscoveryAPI;
static DiscoveryAPI discoveryAPI[DISC_COUNT];
static Field *discoveryDirty;

static DiscoverySource discoverySource(const char *field,Class *element) {
    DiscoverySource s={.element=element};
    if(!element) return s;
    s.list=roleReferenceClass(api.global,field,false,&s.field);
    if(!s.list) return s;
    Field *items=managed.class_get_field_from_name(s.list,"_items");
    Class *array=items?managed.class_from_type(managed.field_get_type(items)):NULL;
    if(!array||managed.class_get_rank(array)!=1||managed.class_get_element_class(array)!=element)
        return (DiscoverySource){0};
    s.count=getter(s.list,"get_Count",false,api.integer);
    s.item=signature(s.list,"get_Item",false,element,1,(Class *[]){api.integer});
    return s;
}
static bool discoveryFound(DiscoveryAPI *d,int index,const char *field,const char *add) {
    d->foundType[index]=roleReferenceClass(api.saver,field,false,&d->found[index]);
    if(!d->foundType[index]) return false;
    d->contains[index]=signature(d->foundType[index],"Contains",false,api.boolean,1,(Class *[]){d->idType});
    d->add[index]=signature(api.saver,add,false,api.boolean,1,(Class *[]){d->idType});
    return d->contains[index]&&d->add[index];
}
static bool bindCollectionDiscovery(const Image *game,const Image *core) {
    (void)core;
    memset(discoveryAPI,0,sizeof(discoveryAPI));
    discoveryDirty=typedField(api.global,"_dlcMergedDirty",api.boolean,false);
    if(!discoveryDirty)return false;
    DiscoveryAPI *s=&discoveryAPI[DISC_FIGURE],*r=&discoveryAPI[DISC_RELIC],
                 *o=&discoveryAPI[DISC_TRIBUTE],*t=&discoveryAPI[DISC_TILE];
    s->payload=managed.class_from_name(game,"MaJiang.DataConstruct.XiaoChouPai","XiaoChouPaiPayload");
    s->idType=managed.class_from_name(game,"MaJiang.DataConstruct.XiaoChouPai","XiaoChou");
    r->payload=managed.class_from_name(game,"MaJiang.PlayMaJiang.Player.Relic","RelicDisplay");
    r->idType=managed.class_from_name(game,"MaJiang.DataConstruct.Relic","RelicId");
    o->payload=managed.class_from_name(game,"MaJiang.DataConstruct.Offering","OfferingPayload");
    o->idType=managed.class_from_name(game,"MaJiang.DataConstruct.Offering","Offering");
    Class *display=managed.class_from_name(game,"MaJiang.PlayMaJiang.Player.Offering","OfferingDisplay");
    t->payload=managed.class_from_name(game,"MaJiang.DataConstruct.BaoLingPai","BaoLingPayload");
    t->idType=managed.class_from_name(game,"MaJiang.DataConstruct.BaoLingPai","BaoLing");
    Field *kindField=t->payload?managed.class_get_field_from_name(t->payload,"baoLingType"):NULL;
    Class *kind=kindField?managed.class_from_type(managed.field_get_type(kindField)):NULL;
    if(s->payload&&s->idType) {
        s->id=typedField(s->payload,"id",s->idType,false);
        s->level=typedField(s->payload,"skillLevel",api.integer,false);
        s->sources[0]=discoverySource("_cachedMergedXiaoChouPaiList",s->payload);
        s->sourceCount=1;s->foundCount=1;
        s->ready=s->level&&discoveryFound(s,0,"_hadXiaoChouList","TryAddHadXiaoChou");
    }
    if(r->payload&&r->idType) {
        r->id=typedField(r->payload,"displayId",r->idType,false);
        r->sources[0]=discoverySource("_cachedMergedRelicDisplayList",r->payload);
        r->sources[1]=discoverySource("_cachedMergedRelicDisplayMysteriousList",r->payload);
        r->sourceCount=2;r->foundCount=1;
        r->ready=discoveryFound(r,0,"_hadRelicList","TryAddHadRelic");
    }
    if(o->payload&&o->idType&&display) {
        o->id=typedField(o->payload,"displayId",o->idType,false);
        o->level=typedField(o->payload,"level",api.integer,false);
        o->defaultPayload=getter(display,"get_DefaultPayload",false,o->payload);
        o->sources[0]=discoverySource("_cachedMergedOfferingDisplayList",display);
        o->sourceCount=1;o->foundCount=1;
        o->ready=o->defaultPayload&&o->level&&discoveryFound(o,0,"_hadOfferingList","TryAddHadOffering");
    }
    if(t->payload&&t->idType&&kind&&!strcmp(managed.class_get_name(kind),"BaoLingType")&&managed.class_is_enum(kind)&&exactType(managed.class_enum_basetype(kind),api.integer)) {
        t->id=typedField(t->payload,"id",t->idType,false);
        t->kind=typedField(t->payload,"baoLingType",kind,false);
        t->sources[0]=discoverySource("_cachedMergedBaoLingPayloadList",t->payload);
        t->sourceCount=1;t->foundCount=2;
        t->ready=t->kind&&discoveryFound(t,0,"_discoveredBaoIds","AddHadBaoPai")&&
            discoveryFound(t,1,"_discoveredLingIds","AddHadPaiLing");
    }
    bool any=false;
    for(int i=0;i<DISC_COUNT;++i) {
        DiscoveryAPI *d=&discoveryAPI[i];
        d->ready=d->ready&&d->id&&d->idType&&managed.class_is_enum(d->idType)&&exactType(managed.class_enum_basetype(d->idType),api.integer);
        for(int j=0;j<d->sourceCount;++j)d->ready=d->ready&&d->sources[j].count&&d->sources[j].item;
        if(d->payload&&inventoryAPI.localizedString)d->term=typedField(d->payload,"displayNameTerm",inventoryAPI.localizedString,false);
        any|=d->ready;
    }
    return any;
}
typedef struct {
    PatternCatalog rows;
    Object *sources[2],*found[2];
    uint8_t bucket[PATTERN_LIMIT];
    int32_t level[PATTERN_LIMIT];
    char terms[PATTERN_LIMIT][96];
} DiscoveryCatalog;
static bool discoveryCurrent(MahjongLiveProfile p,Object *handle,int domain,DiscoveryCatalog *c) {
    DiscoveryAPI *d=&discoveryAPI[domain];Object *global,*ref;uint8_t dirty=1;
    if(!profileCurrent(p,handle)||!staticObject(api.global,api.globalInstance,api.global,&global)||global!=c->rows.global)
        return false;
    managed.field_get_value(global,discoveryDirty,&dirty);
    if(dirty)return false;
    for(int i=0;i<d->sourceCount;++i)
        if(!objectField(global,d->sources[i].field,d->sources[i].list,&ref)||ref!=c->sources[i])return false;
    for(int i=0;i<d->foundCount;++i)
        if(!objectField(p.saver,d->found[i],d->foundType[i],&ref)||ref!=c->found[i])return false;
    return true;
}
static bool readDiscovery(MahjongObservation observation,MahjongLiveProfile p,Object *handle,int domain,DiscoveryCatalog *c) {
    DiscoveryAPI *d=&discoveryAPI[domain];int32_t globalID;uint8_t dirty=1;
    if(!d->ready||!handle||observation.globalObservation!=OWNER_PRESENT||!profileCurrent(p,handle)||
       !staticObject(api.global,api.globalInstance,api.global,&c->rows.global)||
       unityIdentity(c->rows.global,api.global,&globalID)!=OWNER_PRESENT||globalID!=observation.globalInstance)return false;
    managed.field_get_value(c->rows.global,discoveryDirty,&dirty);
    if(dirty)return false;
    for(int i=0;i<d->foundCount;++i)
        if(!objectField(p.saver,d->found[i],d->foundType[i],&c->found[i])||!c->found[i])return false;
    for(int i=0;i<d->sourceCount;++i) {
        DiscoverySource s=d->sources[i];int32_t count;
        if(!objectField(c->rows.global,s.field,s.list,&c->sources[i])||!c->sources[i]||
           !readInt(s.count,c->sources[i],&count)||count<0||count>4096)return false;
        for(int32_t j=0;j<count;++j) {
            Object *payload;int32_t index=j,id,level=1,kind=0;
            if(!callChecked(s.item,c->sources[i],(void *[]){&index},&payload)||!isObject(payload,s.element))return false;
            if(d->defaultPayload) {
                Object *base;
                if(!callChecked(d->defaultPayload,payload,NULL,&base)||!isObject(base,d->payload))return false;
                payload=base;
            }
            managed.field_get_value(payload,d->id,&id);
            if(id<=0)continue;
            if(d->level)managed.field_get_value(payload,d->level,&level);
            if(d->kind)managed.field_get_value(payload,d->kind,&kind);
            if(kind<0||kind>2)return false;
            uint8_t bucket=kind?1:0;
            int slot=patternIndex(c->rows.ids,c->rows.count,id);
            if(slot>=0) {
                if(c->bucket[slot]!=bucket)return false;
                if(level>=c->level[slot])continue;
            }else{
                if(c->rows.count==PATTERN_LIMIT)return false;
                slot=c->rows.count++;
                c->rows.ids[slot]=id;c->bucket[slot]=bucket;
                if(!roleBool(d->contains[bucket],c->found[bucket],(void *[]){&id},&c->rows.unlocked[slot]))return false;
            }
            c->level[slot]=level;
            c->terms[slot][0]=0;
            inventoryNameTerm(payload,d->term,c->terms[slot]);
        }
    }
    return c->rows.count>0&&discoveryCurrent(p,handle,domain,c);
}
#include "MahjongCollectionEligibility.h"

static int formatCollectionDiscovery(MahjongObservation observation,MahjongLiveProfile p,char *out,size_t capacity) {
    static DiscoveryCatalog c; // one serialized observation; no state retained
    Object *handle=profileHandle(observation);
    size_t used=0;
#define APPEND(...) do{int n=snprintf(out+used,capacity-used,__VA_ARGS__); \
    if(n<0||(size_t)n>=capacity-used)return -1; \
    used+=(size_t)n;}while(0)
    APPEND("{");
    for(int d=0;d<DISC_COUNT;++d) {
        APPEND("%s\"%s\":",d?",":"",discoveryNames[d]);
        memset(&c,0,sizeof(c));
        if(!readDiscovery(observation,p,handle,d,&c)){APPEND("null");continue;}
        APPEND("{\"catalog\":[");
        for(int i=0;i<c.rows.count;++i)APPEND("%s%d",i?",":"",c.rows.ids[i]);
        APPEND("],\"discovered\":[");
        bool first=true;
        for(int i=0;i<c.rows.count;++i)if(c.rows.unlocked[i]){APPEND("%s%d",first?"":",",c.rows.ids[i]);first=false;}
        APPEND("],\"terms\":{");
        first=true;
        for(int i=0;i<c.rows.count;++i)if(c.terms[i][0]){
            APPEND("%s\"%d\":\"%s\"",first?"":",",c.rows.ids[i],c.terms[i]);first=false;
        }
        APPEND("},\"eligibility\":");
        char eligibility[16384];
        int length=formatEligibilityDomain(p,handle,d,&c,eligibility,sizeof(eligibility));
        APPEND("%s}",length>0&&(size_t)length<sizeof(eligibility)?eligibility:"null");
    }
    APPEND("}");
#undef APPEND
    return (int)used;
}
typedef struct {
    char owner[33];
    int32_t domain,requested;
    PatternRequest catalog[DISC_COUNT];
} DiscoveryRequest;
static bool parseDiscovery(const MGTMailboxRequest *request,DiscoveryRequest *out) {
    const char prefix[]="discover:";
    size_t length=request->length;
    if(length<sizeof(prefix)-1+32+6||length>=32768||memcmp(request->source,prefix,sizeof(prefix)-1))return false;
    char text[32768];memcpy(text,request->source,length);text[length]=0;
    if(strlen(text)!=length)return false;
    const char *p=text+sizeof(prefix)-1;
    for(int i=0;i<32;++i)if(!((p[i]>='0'&&p[i]<='9')||(p[i]>='a'&&p[i]<='f')))return false;
    if(p[32]!=':')return false;
    memcpy(out->owner,p,32);out->owner[32]=0;p+=33;
    if(!patternNumber(&p,&out->domain)||*p++!=':'||out->domain>DISC_ALL||
       !patternNumber(&p,&out->requested)||*p++!=':'||
       ((out->domain==DISC_ALL)!=(out->requested==0)))return false;
    int start=out->domain==DISC_ALL?0:out->domain,end=out->domain==DISC_ALL?DISC_COUNT:start+1;
    for(int d=start;d<end;++d){
        PatternRequest *c=&out->catalog[d];c->count=0;c->requested=out->requested;
        do{
            int32_t id;
            if(c->count==PATTERN_LIMIT||!patternNumber(&p,&id)||id<=0||patternIndex(c->ids,c->count,id)>=0)return false;
            c->ids[c->count++]=id;
            if(*p!=',')break;
            ++p;
        }while(true);
        if(c->requested&&patternIndex(c->ids,c->count,c->requested)<0)return false;
        if(d+1<end){if(*p++!=';')return false;}else if(*p)return false;
    }
    return true;
}
static CurrencyOutcome executeDiscovery(DiscoveryRequest request,int32_t *actual,bool *hasActual) {
    MahjongObservation observation={0};MahjongLiveProfile p={0};
    if(!profileBinding.token[0]||strcmp(profileBinding.token,request.owner)||!observeMahjong(&observation,&p))
        return CURRENCY_NOT_STARTED;
    Object *handle=profileHandle(observation);
    int start=request.domain==DISC_ALL?0:request.domain,end=request.domain==DISC_ALL?DISC_COUNT:start+1;
    DiscoveryCatalog *catalogs=calloc(DISC_COUNT,sizeof(*catalogs));
    if(!catalogs)return CURRENCY_NOT_STARTED;
    bool started=false;CurrencyOutcome outcome=CURRENCY_NOT_STARTED;
    for(int d=start;d<end;++d)
        if(!readDiscovery(observation,p,handle,d,&catalogs[d])||!patternMatches(request.catalog[d],catalogs[d].rows))goto done;
    for(int d=start;d<end;++d){
        DiscoveryCatalog *c=&catalogs[d];DiscoveryAPI *apiD=&discoveryAPI[d];
        for(int i=0;i<c->rows.count;++i){
            int32_t id=c->rows.ids[i];
            if((request.requested&&request.requested!=id)||c->rows.unlocked[i])continue;
            if(!discoveryCurrent(p,handle,d,c)){outcome=started?CURRENCY_UNCONFIRMED:CURRENCY_NOT_STARTED;goto done;}
            bool added=false;started=true;uint8_t b=c->bucket[i];
            if(!roleBool(apiD->add[b],p.saver,(void *[]){&id},&added)||!added){outcome=CURRENCY_UNCONFIRMED;goto done;}
            bool found=false;
            if(!discoveryCurrent(p,handle,d,c)||!roleBool(apiD->contains[b],c->found[b],(void *[]){&id},&found)||!found){
                outcome=CURRENCY_UNCONFIRMED;goto done;
            }
        }
    }
    {
        MahjongObservation after={0};MahjongLiveProfile next={0};
        if(!observeMahjong(&after,&next)){outcome=started?CURRENCY_UNCONFIRMED:CURRENCY_NOT_STARTED;goto done;}
        for(int d=start;d<end;++d){
            memset(&catalogs[d],0,sizeof(catalogs[d]));
            if(!readDiscovery(after,next,handle,d,&catalogs[d])||!patternsConfirmed(request.catalog[d],catalogs[d].rows)){
                outcome=started?CURRENCY_UNCONFIRMED:CURRENCY_NOT_STARTED;goto done;
            }
        }
    }
    *actual=request.requested;*hasActual=true;outcome=CURRENCY_CONFIRMED;
done:
    free(catalogs);return outcome;
}
#endif
