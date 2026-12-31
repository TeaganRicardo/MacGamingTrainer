#ifndef MGT_MAHJONG_SHOP_H
#define MGT_MAHJONG_SHOP_H
#include "MahjongEconomy.h"
#include "MahjongMatchMutations.h"

static struct {
    bool ready;
    Class *mapMgr,*controller,*shop,*event,*eventType,*baseUI,*shopUI,*shopInterface,*panel,*refresh,*button,*coroutine,*goods,*refreshCount;
    Field *mapInstance,*curController,*curUI,*eventField,*eventKind,*uiController,*shopUIField,*panelField,*refreshField,*buttonField,
        *generation,*randomGoods,*goodsSize,*goodsVersion,*passing,*refreshValue,*savedCount;
    const Method *active,*interactable,*sufficient,*refreshCall;
} shopAPI;
static MatchBinding shopBinding;
static int32_t shopBindingCount,shopBindingVersion;
static void clearShopBinding(void){clearMatchBinding(&shopBinding);}
static Class *shopFieldClass(Class *owner,const char *name) {
    Field *field=owner?managed.class_get_field_from_name(owner,name):NULL;
    return field?managed.class_from_type(managed.field_get_type(field)):NULL;
}
static void bindShop(const Image *game,const Image *core) {
    const Image *unity=NULL,*ui=NULL;size_t count=0;
    const Assembly **all=managed.domain_get_assemblies(managed.domain_get(),&count);
    for(size_t i=0;all&&i<count;++i) {
        const Image *image=managed.assembly_get_image(all[i]);
        const char *name=image?managed.image_get_name(image):NULL;
        if(name&&!strcmp(name,"UnityEngine.CoreModule.dll"))unity=image;
        if(name&&!strcmp(name,"UnityEngine.UI.dll"))ui=image;
    }
    if(!unity||!ui)return;
    shopAPI.mapMgr=managed.class_from_name(game,"MaJiang.GameMap","GameMapMgr");
    shopAPI.controller=managed.class_from_name(game,"MaJiang.GameEvent.Runtime.Controller","NodeStateMachine");
    shopAPI.shop=managed.class_from_name(game,"MaJiang.GameEvent.Runtime.Controller","NodeShop");
    shopAPI.event=managed.class_from_name(game,"MaJiang.DataConstruct.GameEvent","GameEvent");
    shopAPI.eventType=shopFieldClass(shopAPI.event,"eventType");
    shopAPI.baseUI=managed.class_from_name(game,"MaJiang.GameMap","BaseNodeUI");
    shopAPI.shopUI=managed.class_from_name(game,"MaJiang.UI.GameEvent.Shop","ShopUI");
    shopAPI.shopInterface=managed.class_from_name(game,"MaJiang.UI.GameEvent.Shop","INodeShopUI");
    shopAPI.panel=managed.class_from_name(game,"MaJiang.UI.GameEvent.Shop","ShopPanel");
    shopAPI.refresh=managed.class_from_name(game,"MaJiang.UI","RefreshButton");
    Class *buttonWithPrice=managed.class_from_name(game,"MaJiang.UI","ButtonWithPrice");
    shopAPI.button=managed.class_from_name(ui,"UnityEngine.UI","Button");
    Class *selectable=managed.class_from_name(ui,"UnityEngine.UI","Selectable");
    Class *behaviour=managed.class_from_name(unity,"UnityEngine","Behaviour");
    shopAPI.coroutine=managed.class_from_name(unity,"UnityEngine","Coroutine");
    shopAPI.goods=shopFieldClass(shopAPI.shop,"<RandomGoods>k__BackingField");
    shopAPI.refreshCount=managed.class_from_name(game,"MaJiang.ValueClasses","GvCurRefreshCount");
    if(!shopAPI.eventType||!managed.class_is_enum(shopAPI.eventType)||!exactType(managed.class_enum_basetype(shopAPI.eventType),api.integer))return;
#define SHOP_FIELD(member,cls,name,type,isStatic) shopAPI.member=typedField(cls,name,type,isStatic);if(!shopAPI.member)return
    SHOP_FIELD(mapInstance,shopAPI.mapMgr,"Instance",shopAPI.mapMgr,true);
    SHOP_FIELD(curController,shopAPI.mapMgr,"curController",shopAPI.controller,false);
    SHOP_FIELD(curUI,shopAPI.mapMgr,"curNodeUI",shopAPI.baseUI,false);
    SHOP_FIELD(eventField,shopAPI.controller,"gameEvent",shopAPI.event,false);
    SHOP_FIELD(eventKind,shopAPI.event,"eventType",shopAPI.eventType,false);
    SHOP_FIELD(uiController,shopAPI.baseUI,"<Controller>k__BackingField",shopAPI.controller,false);
    SHOP_FIELD(shopUIField,shopAPI.shop,"shopUI",shopAPI.shopInterface,false);
    SHOP_FIELD(panelField,shopAPI.shopUI,"shopPanel",shopAPI.panel,false);
    SHOP_FIELD(refreshField,shopAPI.panel,"refreshButton",shopAPI.refresh,false);
    SHOP_FIELD(buttonField,buttonWithPrice,"button",shopAPI.button,false);
    SHOP_FIELD(generation,shopAPI.shop,"<GenerateCoroutine>k__BackingField",shopAPI.coroutine,false);
    SHOP_FIELD(randomGoods,shopAPI.shop,"<RandomGoods>k__BackingField",shopAPI.goods,false);
    SHOP_FIELD(goodsSize,shopAPI.goods,"_size",api.integer,false);
    SHOP_FIELD(goodsVersion,shopAPI.goods,"_version",api.integer,false);
    SHOP_FIELD(passing,shopAPI.controller,"<Passing>k__BackingField",api.boolean,false);
    SHOP_FIELD(refreshValue,shopAPI.refreshCount,"Value",api.integer,false);
    SHOP_FIELD(savedCount,api.saver,"_mapCurRefreshCount",api.integer,false);
#undef SHOP_FIELD
    shopAPI.active=getter(behaviour,"get_isActiveAndEnabled",false,api.boolean);
    shopAPI.interactable=getter(selectable,"IsInteractable",false,api.boolean);
    shopAPI.sufficient=getter(shopAPI.shop,"get_SufficientCoinRefresh",false,api.boolean);
    shopAPI.refreshCall=getter(shopAPI.shop,"PayedRefresh",false,managed.class_from_name(core,"System","Void"));
    shopAPI.ready=shopAPI.active&&shopAPI.interactable&&shopAPI.sufficient&&shopAPI.refreshCall;
}
static bool shopReadBool(const Method *method,Object *object) {
    Object *box;
    if(!callChecked(method,object,NULL,&box)||!isObject(box,api.boolean))return false;
    const uint8_t *value=managed.object_unbox(box);
    return value&&*value!=0;
}
typedef struct {
    MatchOwner owner;
    int32_t count,version,goodsSize;
    Object *button,*generation;
    bool available,sufficient;
} MahjongShopObservation;
static bool readShop(MahjongShopObservation *out) {
    *out=(MahjongShopObservation){0};
    MahjongMapOwner map;int32_t seed,identity,kind,current,saved;
    Object *mapMgr,*ctrl,*event,*ui,*shopUI,*panel,*refresh,*button,*goods,*counter,*generation,*again;
    uint8_t passing;
    if(!shopAPI.ready||!readMapOwner(&map)||!economyRun(map,&seed)||
        !staticObject(shopAPI.mapMgr,shopAPI.mapInstance,shopAPI.mapMgr,&mapMgr)||
        unityIdentity(mapMgr,shopAPI.mapMgr,&identity)!=OWNER_PRESENT||
        !objectField(mapMgr,shopAPI.curController,shopAPI.controller,&ctrl)||!ctrl||
        managed.object_get_class(ctrl)!=shopAPI.shop||unityIdentity(ctrl,shopAPI.shop,&identity)!=OWNER_PRESENT||
        !objectField(ctrl,shopAPI.eventField,shopAPI.event,&event)||!event||
        !objectField(mapMgr,shopAPI.curUI,shopAPI.baseUI,&ui)||!ui||
        unityIdentity(ui,shopAPI.shopUI,&identity)!=OWNER_PRESENT||
        !objectField(ctrl,shopAPI.shopUIField,shopAPI.shopInterface,&shopUI)||shopUI!=ui||
        !matchCurrentField(ui,shopAPI.uiController,shopAPI.controller,ctrl)||
        !objectField(ui,shopAPI.panelField,shopAPI.panel,&panel)||unityIdentity(panel,shopAPI.panel,&identity)!=OWNER_PRESENT||
        !objectField(panel,shopAPI.refreshField,shopAPI.refresh,&refresh)||unityIdentity(refresh,shopAPI.refresh,&identity)!=OWNER_PRESENT||
        !objectField(refresh,shopAPI.buttonField,shopAPI.button,&button)||unityIdentity(button,shopAPI.button,&identity)!=OWNER_PRESENT||
        !objectField(ctrl,shopAPI.generation,shopAPI.coroutine,&generation)||
        !objectField(ctrl,shopAPI.randomGoods,shopAPI.goods,&goods)||!goods||
        !(counter=mapValue(map,14,shopAPI.refreshCount)))return false;
    managed.field_get_value(event,shopAPI.eventKind,&kind);
    managed.field_get_value(ctrl,shopAPI.passing,&passing);
    managed.field_get_value(counter,shopAPI.refreshValue,&current);
    managed.field_get_value(map.saver,shopAPI.savedCount,&saved);
    managed.field_get_value(goods,shopAPI.goodsSize,&out->goodsSize);
    managed.field_get_value(goods,shopAPI.goodsVersion,&out->version);
    if(kind!=1001||current!=saved||current<0||out->goodsSize<0||
        !staticObject(shopAPI.mapMgr,shopAPI.mapInstance,shopAPI.mapMgr,&again)||again!=mapMgr||
        !matchCurrentField(mapMgr,shopAPI.curController,shopAPI.controller,ctrl)||
        !matchCurrentField(mapMgr,shopAPI.curUI,shopAPI.baseUI,ui)||
        !matchCurrentField(ctrl,shopAPI.randomGoods,shopAPI.goods,goods)||
        !matchCurrentField(ctrl,shopAPI.eventField,shopAPI.event,event)||
        !sameMapOwner(map)||mapValue(map,14,shopAPI.refreshCount)!=counter)return false;
    out->count=current;out->button=button;out->generation=generation;
    out->owner=(MatchOwner){{map.global,map.manager,map.saver,map.gameSaver,mapMgr,ctrl,event,ui,goods,counter},10,
        ((uint64_t)(uint32_t)seed<<32)|(uint32_t)map.slot};
    out->available=!passing&&!generation&&current<INT32_MAX&&shopReadBool(shopAPI.active,ctrl)&&
        shopReadBool(shopAPI.active,button)&&shopReadBool(shopAPI.interactable,button);
    out->sufficient=out->available&&shopReadBool(shopAPI.sufficient,ctrl);
    return true;
}
static void formatShop(char text[256]) {
    MahjongShopObservation shop;
    bool present=readShop(&shop);
    bool available=present&&shop.available;
    if(available) {
        if(shopBindingCount!=shop.count||shopBindingVersion!=shop.version)clearShopBinding();
        available=bindRunOwner(&shopBinding,shop.owner);
        shopBindingCount=shop.count;shopBindingVersion=shop.version;
    }
    if(!available)clearShopBinding();
    char token[36]="null",count[24]="null";
    if(available)snprintf(token,sizeof(token),"\"%s\"",shopBinding.token);
    if(present)snprintf(count,sizeof(count),"%d",shop.count);
    snprintf(text,256,"\"shopOwner\":%s,\"shopRefreshCount\":%s,\"shopRefreshAvailable\":%s,\"shopRefreshSufficient\":%s",
        token,count,available?"true":"false",(available&&shop.sufficient)?"true":"false");
}
typedef struct {char owner[33];int32_t requested;} ShopRefreshRequest;
static bool parseShopRefresh(const MGTMailboxRequest *request,ShopRefreshRequest *out) {
    const char prefix[]="refresh_shop:";size_t n=sizeof(prefix)-1;
    if(request->length<n+34||request->length>n+43||memcmp(request->source,prefix,n))return false;
    const unsigned char *owner=request->source+n;
    for(size_t i=0;i<32;++i)if(!((owner[i]>='0'&&owner[i]<='9')||(owner[i]>='a'&&owner[i]<='f')))return false;
    if(owner[32]!=':'||owner[33]=='0')return false;
    int64_t count=0;
    for(size_t i=n+33;i<request->length;++i){unsigned char c=request->source[i];if(c<'0'||c>'9')return false;count=count*10+c-'0';}
    if(count<1||count>INT32_MAX)return false;
    memcpy(out->owner,owner,32);out->owner[32]=0;out->requested=(int32_t)count;return true;
}
static MatchOutcome executeShopRefresh(ShopRefreshRequest request,int32_t *actual,bool *hasActual) {
    *hasActual=false;
    MahjongShopObservation before,after;
    if(strcmp(request.owner,shopBinding.token)||!readShop(&before)||!before.available||
        !sameRunBinding(&shopBinding,before.owner)||shopBindingCount!=before.count||
        shopBindingVersion!=before.version||before.count+1!=request.requested||
        !shopReadBool(shopAPI.sufficient,before.owner.refs[5]))return MATCH_NOT_STARTED;
    if(!readShop(&after)||!after.available||!sameRunBinding(&shopBinding,after.owner)||
        before.count!=after.count||before.version!=after.version)return MATCH_NOT_STARTED;
    Object *ignored;
    if(!callChecked(shopAPI.refreshCall,before.owner.refs[5],NULL,&ignored))return MATCH_UNCONFIRMED;
    if(!readShop(&after)||after.count!=request.requested||after.owner.seed!=before.owner.seed||
        memcmp(after.owner.refs,before.owner.refs,8*sizeof(Object*))||
        after.owner.refs[9]!=before.owner.refs[9]||
        (after.owner.refs[8]==before.owner.refs[8]&&after.version==before.version))return MATCH_UNCONFIRMED;
    *actual=after.count;*hasActual=true;return MATCH_CONFIRMED;
}
#endif
