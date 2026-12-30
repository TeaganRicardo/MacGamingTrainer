#ifndef MGT_MAHJONG_TALENT_PROGRESSION_H
#define MGT_MAHJONG_TALENT_PROGRESSION_H
#include "MahjongRoleUnlock.h"
#include <math.h>
enum { TALENT_LIMIT=32, TALENT_LEVEL_LIMIT=16 };
typedef struct {
    Field *field;
    Class *type,*element;
    const Method *count,*item;
} TalentList;
static struct {
    Class *manager,*runtime,*payload,*saved,*param,*paramArray,*idType,*single;
    Field *instance,*runtimeManager,*runtimePayload,*runtimeSaved,*runtimeLevel,*payloadID,*payloadParams,
          *savedID,*savedLevel,*savedCost,*price;
    TalentList runtimes,saves;
    const Method *totalLevel,*save,*initialize;
    bool ready;
} talentAPI;
static TalentList bindTalentList(Class *owner,const char *name,Class *element) {
    TalentList list={.element=element};
    list.type=roleReferenceClass(owner,name,false,&list.field);
    if(!list.type)return (TalentList){0};
    Field *items=managed.class_get_field_from_name(list.type,"_items");
    Class *array=items?managed.class_from_type(managed.field_get_type(items)):NULL;
    if(!array||managed.class_get_rank(array)!=1||managed.class_get_element_class(array)!=element)
        return (TalentList){0};
    list.count=getter(list.type,"get_Count",false,api.integer);
    list.item=signature(list.type,"get_Item",false,element,1,(Class *[]){api.integer});
    return list;
}
static bool bindTalentProgression(const Image *game,const Image *core) {
    memset(&talentAPI,0,sizeof(talentAPI));
    Class *empty=managed.class_from_name(core,"System","Void");
    talentAPI.single=managed.class_from_name(core,"System","Single");
    talentAPI.manager=managed.class_from_name(game,"MaJiang.Talent","TalentManager");
    talentAPI.runtime=managed.class_from_name(game,"MaJiang.Talent.Runtime","TalentRuntime");
    talentAPI.payload=managed.class_from_name(game,"MaJiang.DataConstruct.Talent","TalentPayload");
    talentAPI.saved=managed.class_from_name(game,"MaJiang.DataConstruct.Talent","TalentSaveData");
    talentAPI.param=managed.class_from_name(game,"MaJiang.DataConstruct.Talent","TalentLevelParam");
    talentAPI.idType=managed.class_from_name(game,"MaJiang.Talent","TalentType");
    if(!empty||!talentAPI.single||!talentAPI.manager||!talentAPI.runtime||!talentAPI.payload||
       !talentAPI.saved||!talentAPI.param||!talentAPI.idType||!managed.class_is_valuetype(talentAPI.param)||
       !managed.class_is_enum(talentAPI.idType)||!exactType(managed.class_enum_basetype(talentAPI.idType),api.integer))
        return false;
    talentAPI.instance=typedField(talentAPI.manager,"<Instance>k__BackingField",talentAPI.manager,true);
    talentAPI.runtimes=bindTalentList(talentAPI.manager,"runtimeTalents",talentAPI.runtime);
    talentAPI.saves=bindTalentList(api.saver,"_talentSaveDataList",talentAPI.saved);
    talentAPI.runtimeManager=typedField(talentAPI.runtime,"<Manager>k__BackingField",talentAPI.manager,false);
    talentAPI.runtimePayload=typedField(talentAPI.runtime,"<Payload>k__BackingField",talentAPI.payload,false);
    talentAPI.runtimeSaved=typedField(talentAPI.runtime,"<SaveData>k__BackingField",talentAPI.saved,false);
    talentAPI.runtimeLevel=typedField(talentAPI.runtime,"curLevel",api.integer,false);
    talentAPI.payloadID=typedField(talentAPI.payload,"id",talentAPI.idType,false);
    talentAPI.paramArray=roleReferenceClass(talentAPI.payload,"paramArray",false,&talentAPI.payloadParams);
    if(!talentAPI.paramArray||managed.class_get_rank(talentAPI.paramArray)!=1||
       managed.class_get_element_class(talentAPI.paramArray)!=talentAPI.param)return false;
    talentAPI.savedID=typedField(talentAPI.saved,"type",talentAPI.idType,false);
    talentAPI.savedLevel=typedField(talentAPI.saved,"Level",api.integer,false);
    talentAPI.savedCost=typedField(talentAPI.saved,"tokenCost",api.integer,false);
    talentAPI.price=typedField(talentAPI.param,"price",talentAPI.single,false);
    talentAPI.totalLevel=getter(talentAPI.runtime,"get_TotalLevel",false,api.integer);
    talentAPI.save=signature(api.saver,"SaveTalentData",false,talentAPI.saved,3,
        (Class *[]){talentAPI.idType,api.integer,api.integer});
    talentAPI.initialize=getter(talentAPI.manager,"Init",false,empty);
    return talentAPI.ready=talentAPI.instance&&talentAPI.runtimes.count&&talentAPI.runtimes.item&&
        talentAPI.saves.count&&talentAPI.saves.item&&talentAPI.runtimeManager&&talentAPI.runtimePayload&&
        talentAPI.runtimeSaved&&talentAPI.runtimeLevel&&talentAPI.payloadID&&talentAPI.payloadParams&&
        talentAPI.savedID&&talentAPI.savedLevel&&talentAPI.savedCost&&talentAPI.price&&talentAPI.totalLevel&&
        talentAPI.save&&talentAPI.initialize;
}
static bool ordinaryTalent(int32_t id) {
    // Exact ordinary full-edition payload IDs in this supported build.
    // Repeatable Essence Exchange and figurine-ban selections differ.
    switch(id){
        case 10:case 100:case 110:case 121:case 122:case 130:case 150:case 160:
        case 200:case 210:case 211:case 212:case 220:case 230:case 240:case 250:
        case 300:case 311:case 320:return true;
        default:return false;
    }
}
typedef struct {
    int32_t id,level,maximum,cost,prices[TALENT_LEVEL_LIMIT];
    Object *runtime,*saved;
} TalentRow;
typedef struct {
    int32_t count,managerID;
    TalentRow rows[TALENT_LIMIT];
    Object *manager,*runtimeList,*saveList;
} TalentStatus;
// Runtime objects are rebuilt by the game's Init, so compare the full
// exact profile value roster rather than requiring stale object identity.
static bool sameTalentValues(const TalentStatus *expected,const TalentStatus *actual) {
    if(expected->count!=actual->count)return false;
    for(int32_t i=0;i<expected->count;++i){
        const TalentRow *a=&expected->rows[i],*b=&actual->rows[i];
        if(a->id!=b->id||a->level!=b->level||a->maximum!=b->maximum||a->cost!=b->cost||
           memcmp(a->prices,b->prices,(size_t)a->maximum*sizeof(a->prices[0])))return false;
    }
    return true;
}
static int32_t talentCost(TalentRow row,int32_t level) {
    if(level<0||level>row.maximum)return -1;
    int64_t sum=0;
    for(int32_t i=0;i<level;++i){sum+=row.prices[i];if(sum>INT32_MAX)return -1;}
    return (int32_t)sum;
}
static bool talentOwnerCurrent(MahjongLiveProfile p,Object *handle,TalentStatus *status) {
    Object *manager,*runtimes,*saves;int32_t identity;
    return profileCurrent(p,handle)&&staticObject(talentAPI.manager,talentAPI.instance,talentAPI.manager,&manager)&&
        manager==status->manager&&unityIdentity(manager,talentAPI.manager,&identity)==OWNER_PRESENT&&identity==status->managerID&&
        objectField(manager,talentAPI.runtimes.field,talentAPI.runtimes.type,&runtimes)&&runtimes==status->runtimeList&&
        objectField(p.saver,talentAPI.saves.field,talentAPI.saves.type,&saves)&&saves==status->saveList;
}
static bool talentPrices(Object *payload,TalentRow *row) {
    Object *array;
    if(!objectField(payload,talentAPI.payloadParams,talentAPI.paramArray,&array)||!array)return false;
    uint32_t count=managed.array_length(array),bytes=managed.array_get_byte_length(array),
             header=managed.array_object_header_size();
    int32_t stride=managed.array_element_size(talentAPI.paramArray);
    if(count<2||count>TALENT_LEVEL_LIMIT+1||stride<=0||!header||(uint64_t)count*(uint32_t)stride!=bytes)
        return false;
    row->maximum=(int32_t)count-1;
    for(uint32_t i=0;i<count;++i) {
        Object *box=managed.value_box(talentAPI.param,(unsigned char*)array+header+(size_t)i*(size_t)stride);
        float price;
        if(!isObject(box,talentAPI.param))return false;
        managed.field_get_value(box,talentAPI.price,&price);
        if(!isfinite(price)||price<0||price>=2147483648.0f||(float)(int32_t)price!=price)return false;
        if(i==count-1){if(price!=0)return false;}
        else row->prices[i]=(int32_t)price;
    }
    return talentCost(*row,row->maximum)>=0;
}
static bool readTalentStatus(MahjongLiveProfile p,Object *handle,TalentStatus *out) {
    int32_t runtimeCount,savedCount;
    if(!talentAPI.ready||!handle||!profileCurrent(p,handle)||
       !staticObject(talentAPI.manager,talentAPI.instance,talentAPI.manager,&out->manager)||
       unityIdentity(out->manager,talentAPI.manager,&out->managerID)!=OWNER_PRESENT||
       !objectField(out->manager,talentAPI.runtimes.field,talentAPI.runtimes.type,&out->runtimeList)||!out->runtimeList||
       !objectField(p.saver,talentAPI.saves.field,talentAPI.saves.type,&out->saveList)||!out->saveList||
       !readInt(talentAPI.runtimes.count,out->runtimeList,&runtimeCount)||runtimeCount<0||runtimeCount>128||
       !readInt(talentAPI.saves.count,out->saveList,&savedCount)||savedCount<0||savedCount>128)return false;
    int32_t savedIDs[128];Object *saved[128];
    for(int32_t i=0;i<savedCount;++i) {
        int32_t index=i;
        if(!callChecked(talentAPI.saves.item,out->saveList,(void *[]){&index},&saved[i])||
           !isObject(saved[i],talentAPI.saved))return false;
        managed.field_get_value(saved[i],talentAPI.savedID,&savedIDs[i]);
        if(patternIndex(savedIDs,i,savedIDs[i])>=0)return false;
    }
    for(int32_t i=0;i<runtimeCount;++i) {
        int32_t index=i;Object *runtime,*payload,*manager,*linked;
        if(!callChecked(talentAPI.runtimes.item,out->runtimeList,(void *[]){&index},&runtime)||
           !isObject(runtime,talentAPI.runtime)||
           !objectField(runtime,talentAPI.runtimePayload,talentAPI.payload,&payload)||!payload)return false;
        TalentRow row={.runtime=runtime};
        managed.field_get_value(payload,talentAPI.payloadID,&row.id);
        if(!ordinaryTalent(row.id))continue;
        // Only the current runtime belonging to this manager and current
        // Saver is editable. A malformed optional row cannot authorize writes.
        if(!objectField(runtime,talentAPI.runtimeManager,talentAPI.manager,&manager)||manager!=out->manager||
           !objectField(runtime,talentAPI.runtimeSaved,talentAPI.saved,&linked)||
           !talentPrices(payload,&row))continue;
        int32_t cap;
        if(!readInt(talentAPI.totalLevel,runtime,&cap)||cap!=row.maximum)continue;
        managed.field_get_value(runtime,talentAPI.runtimeLevel,&row.level);
        if(row.level<0||row.level>row.maximum)continue;
        int savedIndex=patternIndex(savedIDs,savedCount,row.id);
        if(savedIndex>=0) {
            row.saved=saved[savedIndex];
            int32_t level;
            if(linked!=row.saved)continue;
            managed.field_get_value(row.saved,talentAPI.savedLevel,&level);
            managed.field_get_value(row.saved,talentAPI.savedCost,&row.cost);
            if(level!=row.level||row.cost!=talentCost(row,row.level))continue;
        }else if(linked||row.level!=0)continue;
        if(out->count==TALENT_LIMIT)return false;
        int32_t position=out->count;
        while(position>0&&out->rows[position-1].id>row.id){out->rows[position]=out->rows[position-1];--position;}
        if(position>0&&out->rows[position-1].id==row.id)return false;
        out->rows[position]=row;out->count++;
    }
    return talentOwnerCurrent(p,handle,out);
}
static int formatTalentStatus(MahjongObservation o,MahjongLiveProfile p,char *out,size_t cap) {
    TalentStatus status={0};
    if(!readTalentStatus(p,profileHandle(o),&status))return snprintf(out,cap,"null");
    size_t used=0;
#define APPEND(...) do{int n=snprintf(out+used,cap-used,__VA_ARGS__); \
    if(n<0||(size_t)n>=cap-used)return -1; \
    used+=(size_t)n;}while(0)
    APPEND("[");
    for(int i=0;i<status.count;++i) {
        TalentRow r=status.rows[i];
        APPEND("%s{\"id\":%d,\"level\":%d,\"maximum\":%d,\"cost\":%d,\"prices\":[",i?",":"",r.id,r.level,r.maximum,r.cost);
        for(int j=0;j<r.maximum;++j)APPEND("%s%d",j?",":"",r.prices[j]);
        APPEND("]}");
    }
    APPEND("]");
#undef APPEND
    return (int)used;
}
typedef struct {
    char owner[33];int32_t id,target,unlock,count,ids[TALENT_LIMIT];
} TalentRequest;
static bool parseTalent(const MGTMailboxRequest *request,TalentRequest *out) {
    const char prefix[]="talent:";
    size_t length=request->length;
    if(length<sizeof(prefix)-1+32+8||length>=1024||memcmp(request->source,prefix,sizeof(prefix)-1))return false;
    char text[1024];memcpy(text,request->source,length);text[length]=0;
    if(strlen(text)!=length)return false;
    const char *p=text+sizeof(prefix)-1;
    for(int i=0;i<32;++i)if(!((p[i]>='0'&&p[i]<='9')||(p[i]>='a'&&p[i]<='f')))return false;
    if(p[32]!=':')return false;
    memcpy(out->owner,p,32);out->owner[32]=0;p+=33;
    if(!patternNumber(&p,&out->id)||*p++!=':'||!ordinaryTalent(out->id)||
       !patternNumber(&p,&out->target)||*p++!=':'||out->target>TALENT_LEVEL_LIMIT||
       !patternNumber(&p,&out->unlock)||*p++!=':'||out->unlock>1||(out->unlock&&out->target!=1))return false;
    out->count=0;
    do {
        int32_t id;
        if(out->count==TALENT_LIMIT||!patternNumber(&p,&id)||!ordinaryTalent(id)||
           (out->count&&out->ids[out->count-1]>=id))return false;
        out->ids[out->count++]=id;
        if(!*p)break;
        if(*p++!=',')return false;
    }while(true);
    return patternIndex(out->ids,out->count,out->id)>=0;
}
static int talentRowIndex(TalentRequest request,TalentStatus *status) {
    if(request.count!=status->count)return -1;
    int index=-1;
    for(int i=0;i<request.count;++i){
        if(request.ids[i]!=status->rows[i].id)return -1;
        if(request.id==status->rows[i].id)index=i;
    }
    return index;
}
static CurrencyOutcome executeTalent(TalentRequest request,int32_t *actual,bool *hasActual) {
    MahjongObservation o={0};MahjongLiveProfile p={0};TalentStatus before={0};
    if(!profileBinding.token[0]||strcmp(profileBinding.token,request.owner)||!observeMahjong(&o,&p))
        return CURRENCY_NOT_STARTED;
    Object *handle=profileHandle(o);
    if(!readTalentStatus(p,handle,&before))return CURRENCY_NOT_STARTED;
    int index=talentRowIndex(request,&before);
    if(index<0)return CURRENCY_NOT_STARTED;
    TalentRow row=before.rows[index];
    int32_t target=request.unlock&&row.level>0?row.level:request.target;
    int32_t cost=talentCost(row,target);
    if(cost<0||!talentOwnerCurrent(p,handle,&before))return CURRENCY_NOT_STARTED;
    if(target==row.level){*actual=target;*hasActual=true;return CURRENCY_CONFIRMED;}
    int32_t delta=cost-row.cost,id=row.id,level=target;Object *saved;
    // This is the exact local game save operation used by the developer's
    // TestMaxAllTalent, with the real cumulative cost delta (not a payment).
    bool invoked=callChecked(talentAPI.save,p.saver,(void *[]){&id,&level,&delta},&saved);
    if(!invoked||!isObject(saved,talentAPI.saved)||!profileCurrent(p,handle))
        return CURRENCY_UNCONFIRMED;
    int32_t savedID,savedLevel,savedCost;
    managed.field_get_value(saved,talentAPI.savedID,&savedID);
    managed.field_get_value(saved,talentAPI.savedLevel,&savedLevel);
    managed.field_get_value(saved,talentAPI.savedCost,&savedCost);
    if(savedID!=id||savedLevel!=target||savedCost!=cost)return CURRENCY_UNCONFIRMED;
    Object *manager,*ignored;int32_t identity;
    if(!staticObject(talentAPI.manager,talentAPI.instance,talentAPI.manager,&manager)||manager!=before.manager||
       unityIdentity(manager,talentAPI.manager,&identity)!=OWNER_PRESENT||identity!=before.managerID||
       !profileCurrent(p,handle)||!callChecked(talentAPI.initialize,manager,NULL,&ignored))
        return CURRENCY_UNCONFIRMED;
    // Init is the native rehydrate path, not a trainer timer. Verify both
    // rebuilt runtime and serialized owner data after it has returned.
    MahjongObservation after={0};MahjongLiveProfile next={0};TalentStatus updated={0};
    if(!observeMahjong(&after,&next)||!readTalentStatus(next,handle,&updated)||
       updated.manager!=before.manager||updated.managerID!=before.managerID)return CURRENCY_UNCONFIRMED;
    int verified=talentRowIndex(request,&updated);
    before.rows[index].level=target;before.rows[index].cost=cost;
    if(verified<0||!sameTalentValues(&before,&updated))return CURRENCY_UNCONFIRMED;
    *actual=target;*hasActual=true;return CURRENCY_CONFIRMED;
}
#endif
