#ifndef MGT_MAHJONG_SHOP_STOCK_H
#define MGT_MAHJONG_SHOP_STOCK_H
#include "MahjongShop.h"
#include "MahjongInventory.h"
#include "MailboxPinnedEntry.h"
#include "MahjongShopStockPolicy.h"

enum { SHOP_STOCK_LIMIT=1024 };
static struct {
    Class *item,*rarity,*itemType,*iterator,*enumerator,*disposable,*string;
    Field *savedNode,*nodeIndex;
    const Method *itemID,*itemKind,*itemRarity,*poolEnumerator,*iteratorCurrent,*moveNext,*dispose,*goodsItem,*getRandom,*drawRarity;
    bool ready,installed[2];
    uintptr_t image;
} shopStockAPI;
static MatchBinding stockPoolOwner,stockIntentOwner;
static ShopStock stockPool[SHOP_STOCK_LIMIT],stockIntent;
static char stockPoolTerms[SHOP_STOCK_LIMIT][96],stockIntentTerm[96];
static bool stockPoolAmbiguous[SHOP_STOCK_LIMIT];
static size_t stockPoolSize;
static int32_t stockPoolCount,stockIntentCount;
static ShopStockOutcome stockOutcome;
static bool stockReturned;
static Object *stockGenerating;
static void clearShopStockIntent(void){
    clearMatchBinding(&stockIntentOwner);stockOutcome=STOCK_NONE;stockReturned=false;stockIntentTerm[0]=0;
}
static void clearShopStockLease(void){
    clearShopStockIntent();clearMatchBinding(&stockPoolOwner);stockPoolSize=0;stockGenerating=NULL;
}
static const Method *stockVirtual(Object *object,const Method *method) {
    return object&&method?managed.object_get_virtual_method(object,method):NULL;
}
static bool stockReadInt(Object *object,const Method *method,Class *type,int32_t *out){
    Object *box;
    if(!callChecked(stockVirtual(object,method),object,NULL,&box)||!isObject(box,type))return false;
    const void *raw=managed.object_unbox(box);if(!raw)return false;
    memcpy(out,raw,sizeof(*out));return true;
}
static bool stockItem(Object *object,ShopStock *out){
    return isObject(object,shopStockAPI.item)&&isObject(object,shopStockAPI.rarity)&&
        stockReadInt(object,shopStockAPI.itemID,api.integer,&out->id)&&
        stockReadInt(object,shopStockAPI.itemKind,shopStockAPI.itemType,&out->type)&&
        stockReadInt(object,shopStockAPI.itemRarity,api.integer,&out->rarity)&&validStock(*out);
}
// The actual pool object, not an inferred numeric-ID prefix, identifies
// the installed bilingual term. Some display and payload forms differ.
static void stockNameTerm(Object *item,ShopStock stock,char term[96]){
    term[0]=0;
    InventoryDisplay binding={0};
    if(stock.type==1)binding=inventoryAPI.spiritItem;
    else if(stock.type==4)binding=inventoryAPI.relicItem;
    else if(stock.type==5)binding=inventoryAPI.offeringItem;
    else return; // exact BaoPai/PaiLing IDs have their own signed catalog
    Object *subject=item;
    if(binding.payload&&!isObject(item,binding.payload)){
        if(!isObject(item,binding.type)||!objectField(item,binding.payloadField,binding.payload,&subject)||!subject)return;
    }else if(!binding.payload&&!isObject(item,binding.type))return;
    inventoryNameTerm(subject,binding.nameTerm,term);
}
// Unlike readShop, generation can precede publication of RandomGoods and
// button readiness. Its authority is the exact current standard shop event.
static bool stockEventOwner(MatchOwner *owner,int32_t *count){
    MahjongMapOwner map;int32_t seed,id,kind,saved;
    Object *mgr,*ctrl,*event,*ui,*shopUI,*counter,*again,*node;
    int32_t nodeIndex;
    uint8_t passing;
    if(!shopAPI.ready||!readMapOwner(&map)||!economyRun(map,&seed)||
        !staticObject(shopAPI.mapMgr,shopAPI.mapInstance,shopAPI.mapMgr,&mgr)||
        unityIdentity(mgr,shopAPI.mapMgr,&id)!=OWNER_PRESENT||
        !objectField(mgr,shopAPI.curController,shopAPI.controller,&ctrl)||!ctrl||
        managed.object_get_class(ctrl)!=shopAPI.shop||unityIdentity(ctrl,shopAPI.shop,&id)!=OWNER_PRESENT||
        !objectField(ctrl,shopAPI.eventField,shopAPI.event,&event)||!event||
        !objectField(mgr,shopAPI.curUI,shopAPI.baseUI,&ui)||unityIdentity(ui,shopAPI.shopUI,&id)!=OWNER_PRESENT||
        !objectField(ctrl,shopAPI.shopUIField,shopAPI.shopInterface,&shopUI)||shopUI!=ui||
        !matchCurrentField(ui,shopAPI.uiController,shopAPI.controller,ctrl)||
        !(counter=mapValue(map,14,shopAPI.refreshCount))||
        !objectField(map.saver,shopStockAPI.savedNode,shopStockAPI.string,&node)||!node)return false;
    managed.field_get_value(event,shopAPI.eventKind,&kind);managed.field_get_value(ctrl,shopAPI.passing,&passing);
    managed.field_get_value(ctrl,shopStockAPI.nodeIndex,&nodeIndex);
    managed.field_get_value(counter,shopAPI.refreshValue,count);managed.field_get_value(map.saver,shopAPI.savedCount,&saved);
    if(kind!=1001||passing||nodeIndex<0||*count<0||*count!=saved||
        !staticObject(shopAPI.mapMgr,shopAPI.mapInstance,shopAPI.mapMgr,&again)||again!=mgr||
        !matchCurrentField(mgr,shopAPI.curController,shopAPI.controller,ctrl)||
        !matchCurrentField(mgr,shopAPI.curUI,shopAPI.baseUI,ui)||
        !matchCurrentField(ctrl,shopAPI.eventField,shopAPI.event,event)||!sameMapOwner(map)||
        mapValue(map,14,shopAPI.refreshCount)!=counter||
        !matchCurrentField(map.saver,shopStockAPI.savedNode,shopStockAPI.string,node))return false;
    int32_t againIndex;managed.field_get_value(ctrl,shopStockAPI.nodeIndex,&againIndex);
    if(againIndex!=nodeIndex)return false;
    *owner=(MatchOwner){{map.global,map.manager,map.saver,map.gameSaver,mgr,ctrl,event,ui,counter,node},10,
        ((uint64_t)(uint32_t)seed<<32)|(uint32_t)map.slot};
    return true;
}
static int stockPoolIndex(ShopStock target){
    for(size_t i=0;i<stockPoolSize;++i)if(sameStock(stockPool[i],target))return (int)i;
    return -1;
}
static bool stockPoolHasChoices(void){
    for(size_t i=0;i<stockPoolSize;++i)if(!stockPoolAmbiguous[i])return true;
    return false;
}
static void rememberStock(ShopStock target,const char term[96]){
    int found=stockPoolIndex(target);
    if(found>=0){
        if(!stockMergeTerm(stockPoolTerms[found],term))stockPoolAmbiguous[found]=true;
        return;
    }
    if(stockPoolSize<SHOP_STOCK_LIMIT){
        size_t i=stockPoolSize++;
        stockPool[i]=target;stockPoolAmbiguous[i]=false;memcpy(stockPoolTerms[i],term,96);
    }
}
static bool bindStockAPI(const Image *game,const Image *core){
    if(!shopAPI.ready)return false;
    Class *extend=managed.class_from_name(game,"MaJiang.DataConstruct","RarityExtend");
    Class *goods=managed.class_from_name(game,"MaJiang.GameEvent.Shop","Goods");
    Class *inventory=managed.class_from_name(game,"MaJiang.DataConstruct","IItemInfo");
    Class *rarity=managed.class_from_name(game,"MaJiang.DataConstruct","IRarity");
    Class *random=managed.class_from_name(core,"System","Random");
    Class *enumerator=managed.class_from_name(core,"System.Collections","IEnumerator");
    Class *disposable=managed.class_from_name(core,"System","IDisposable");
    Class *empty=managed.class_from_name(core,"System","Void");
    Class *kind=managed.class_from_name(game,"MaJiang","ItemType");
    shopStockAPI.string=managed.class_from_name(core,"System","String");
    shopStockAPI.savedNode=typedField(api.saver,"_mapCurEnterMapNode",shopStockAPI.string,false);
    shopStockAPI.nodeIndex=typedField(shopAPI.controller,"<NodeIndex>k__BackingField",api.integer,false);
    if(!extend||!goods||!inventory||!rarity||!random||!enumerator||!disposable||!empty||!kind||
        !managed.class_is_enum(kind)||!exactType(managed.class_enum_basetype(kind),api.integer))return false;
    shopStockAPI.item=inventory;shopStockAPI.rarity=rarity;shopStockAPI.itemType=kind;
    shopStockAPI.enumerator=enumerator;shopStockAPI.disposable=disposable;
    shopStockAPI.itemID=getter(inventory,"get_ID",false,api.integer);
    shopStockAPI.itemKind=getter(inventory,"get_ItemType",false,kind);
    shopStockAPI.itemRarity=getter(rarity,"get_Rarity",false,api.integer);
    shopStockAPI.moveNext=getter(enumerator,"MoveNext",false,api.boolean);
    shopStockAPI.dispose=getter(disposable,"Dispose",false,empty);
    shopStockAPI.goodsItem=signature(shopAPI.goods,"get_Item",false,inventory,1,(Class *[]){api.integer});
    // Resolve the unique exact pinned static method's closed enumerable and
    // instance method's exclusion-list type, rather than assuming generic IDs.
    void *cursor=NULL;const Method *m;
    while((m=managed.class_get_methods(extend,&cursor))){
        uint32_t impl;
        if(strcmp(managed.method_get_name(m),"GetRandom")||managed.method_get_param_count(m)!=3||
            managed.method_is_generic(m)||!(managed.method_get_flags(m,&impl)&0x10)||
            !exactType(managed.method_get_return_type(m),rarity)||
            !exactType(managed.method_get_param(m,2),random))continue;
        Class *pool=managed.class_from_type(managed.method_get_param(m,0));
        if(!pool||managed.type_is_byref(managed.method_get_param(m,0))||shopStockAPI.drawRarity)return false;
        void *methods=NULL;const Method *get;
        while((get=managed.class_get_methods(pool,&methods))){
            if(strcmp(managed.method_get_name(get),"GetEnumerator")||managed.method_get_param_count(get)!=0)continue;
            Class *iter=managed.class_from_type(managed.method_get_return_type(get));
            const Method *current=iter?getter(iter,"get_Current",false,rarity):NULL;
            if(!current||!managed.class_is_assignable_from(enumerator,iter))continue;
            if(shopStockAPI.poolEnumerator)return false;
            shopStockAPI.poolEnumerator=get;shopStockAPI.iteratorCurrent=current;shopStockAPI.iterator=iter;
        }
        shopStockAPI.drawRarity=m;
    }
    cursor=NULL;
    while((m=managed.class_get_methods(shopAPI.shop,&cursor))){
        uint32_t impl;
        if(strcmp(managed.method_get_name(m),"GetRandom")||managed.method_get_param_count(m)!=2||
            managed.method_is_generic(m)||(managed.method_get_flags(m,&impl)&0x10)||
            !exactType(managed.method_get_return_type(m),inventory)||
            !exactType(managed.method_get_param(m,0),goods))continue;
        if(shopStockAPI.getRandom||managed.type_is_byref(managed.method_get_param(m,1)))return false;
        shopStockAPI.getRandom=m;
    }
    return shopStockAPI.ready=shopStockAPI.savedNode&&shopStockAPI.nodeIndex&&shopStockAPI.itemID&&shopStockAPI.itemKind&&shopStockAPI.itemRarity&&
        shopStockAPI.poolEnumerator&&shopStockAPI.iteratorCurrent&&shopStockAPI.moveNext&&shopStockAPI.dispose&&
        shopStockAPI.goodsItem&&shopStockAPI.getRandom&&shopStockAPI.drawRarity;
}
__attribute__((used)) static uintptr_t mahjong_shop_draw_resume,mahjong_shop_rarity_resume;
static const uintptr_t stockEntries[]={0x3d96fd0,0x3ea482c};
static const uint8_t stockOriginal[][16]={
    {0xff,0x43,0x02,0xd1,0xe9,0x23,0x02,0x6d,0xfc,0x6f,0x03,0xa9,0xfa,0x67,0x04,0xa9},
    {0xff,0x43,0x03,0xd1,0xe9,0x23,0x06,0x6d,0xfc,0x6f,0x07,0xa9,0xfa,0x67,0x08,0xa9}
};
__attribute__((used,naked,noinline)) static Object *stockDrawOriginal(Object *shop,Object *goods,Object *exclusive,const Method *method){
    __asm__ volatile(".long 0xd10243ff\n.long 0x6d0223e9\n.long 0xa9036ffc\n.long 0xa90467fa\n"
        "adrp x16,_mahjong_shop_draw_resume@PAGE\nldr x16,[x16,_mahjong_shop_draw_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,naked,noinline)) static Object *stockRarityOriginal(Object *pool,Object *weights,Object *random,const Method *method){
    __asm__ volatile(".long 0xd10343ff\n.long 0x6d0623e9\n.long 0xa9076ffc\n.long 0xa90867fa\n"
        "adrp x16,_mahjong_shop_rarity_resume@PAGE\nldr x16,[x16,_mahjong_shop_rarity_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,noinline)) static Object *stockDrawHook(Object *shop,Object *goods,Object *exclusive,const Method *method){
    if(!pthread_main_np()||!mahjongEffectLeaseCurrent())return stockDrawOriginal(shop,goods,exclusive,method);
    Object *previous=stockGenerating;stockGenerating=NULL;
    MatchOwner owner;int32_t count;
    if(shopStockAPI.installed[0]&&shopStockAPI.installed[1]&&
        stockEventOwner(&owner,&count)&&owner.refs[5]==shop){
        if(!sameRunBinding(&stockPoolOwner,owner)||stockPoolCount!=count){
            stockPoolSize=0;stockPoolCount=count;
            if(!bindRunOwner(&stockPoolOwner,owner)){
                Object *unbound=stockDrawOriginal(shop,goods,exclusive,method);stockGenerating=previous;return unbound;
            }
        }
        stockGenerating=shop;
    }
    Object *result=stockDrawOriginal(shop,goods,exclusive,method);
    stockGenerating=previous;return result;
}
__attribute__((used,noinline)) static Object *stockRarityHook(Object *pool,Object *weights,Object *random,const Method *method){
    uintptr_t caller=(uintptr_t)__builtin_return_address(0);
    Object *stock=stockRarityOriginal(pool,weights,random,method);
    if(caller!=shopStockAPI.image+0x3d97710||!pthread_main_np()||!stockGenerating||!mahjongEffectLeaseCurrent())return stock;
    MatchOwner owner;int32_t count;
    if(!stockEventOwner(&owner,&count)||owner.refs[5]!=stockGenerating||
        !sameRunBinding(&stockPoolOwner,owner)||count!=stockPoolCount)return stock;
    ShopStock original;
    bool selecting=stockItem(stock,&original)&&stockMayChoose(sameRunBinding(&stockIntentOwner,owner),
        stockOutcome,stockReturned,stockIntentCount,count,original,stockIntent);
    Object *iter=NULL;
    if(!callChecked(stockVirtual(pool,shopStockAPI.poolEnumerator),pool,NULL,&iter)||!isObject(iter,shopStockAPI.iterator))return stock;
    Object *desired=NULL;bool complete=false,ambiguous=false;
    for(size_t i=0;i<=SHOP_STOCK_LIMIT;++i){
        Object *box;bool has;
        if(!callChecked(stockVirtual(iter,shopStockAPI.moveNext),iter,NULL,&box)||!isObject(box,api.boolean))break;
        const uint8_t *raw=managed.object_unbox(box);if(!raw)break;has=*raw!=0;
        if(!has){complete=true;break;}
        Object *item;ShopStock candidate;
        if(!callChecked(stockVirtual(iter,shopStockAPI.iteratorCurrent),iter,NULL,&item))break;
        if(!stockItem(item,&candidate))continue;
        char term[96]={0};stockNameTerm(item,candidate,term);
        rememberStock(candidate,term);
        if(selecting&&sameStock(candidate,stockIntent)&&stockTermMatches(stockIntentTerm,term)){
            if(desired&&desired!=item&&!stockIntentTerm[0])ambiguous=true;
            if(!desired)desired=item;
        }
    }
    Object *ignored;
    if(isObject(iter,shopStockAPI.disposable)) (void)callChecked(stockVirtual(iter,shopStockAPI.dispose),iter,NULL,&ignored);
    MatchOwner again;int32_t after;
    char originalTerm[96]={0};
    if(selecting)stockNameTerm(stock,original,originalTerm);
    bool originalMatches=selecting&&sameStock(original,stockIntent)&&stockTermMatches(stockIntentTerm,originalTerm);
    if(complete&&selecting&&desired&&(!ambiguous||originalMatches)&&
        stockEventOwner(&again,&after)&&after==count&&sameRunBinding(&stockIntentOwner,again)&&mahjongEffectLeaseCurrent()){
        stockReturned=true;
        return originalMatches?stock:desired;
    }
    return stock;
}
static uintptr_t stockWrapper(size_t i){return i==0?(uintptr_t)stockDrawHook:(uintptr_t)stockRarityHook;}
static bool stockHooksAvailable(void){
    if(!shopStockAPI.image||!shopStockAPI.ready)return false;
    for(size_t i=0;i<2;++i){
        uint8_t observed[16],expected[16];
        if(shopStockAPI.installed[i])mgtArm64AbsoluteJump(expected,stockWrapper(i));
        else memcpy(expected,stockOriginal[i],16);
        if(!readSelf(shopStockAPI.image+stockEntries[i],observed,16)||memcmp(observed,expected,16))return false;
    }
    return true;
}
static void bindShopStock(const Image *game,const Image *core,uintptr_t base){
    shopStockAPI.image=base;
    if(!bindStockAPI(game,core)||!stockHooksAvailable())return;
    // Neutral observers capture the game's own first real stock generation.
    // No RNG, refresh or item acquisition is executed by observation.
    for(size_t i=0;i<2;++i)if(!shopStockAPI.installed[i]){
        uint64_t now=mgt_mailbox_monotonic_ns();
        uintptr_t *resume=i==0?&mahjong_shop_draw_resume:&mahjong_shop_rarity_resume;
        if(!now||mgtInstallPinnedArm64Entry(base+stockEntries[i],stockOriginal[i],stockWrapper(i),resume,
            now+UINT64_C(1000000000)))return;
        shopStockAPI.installed[i]=true;
    }
}
static bool stockActuallyOffered(MahjongShopObservation shop,ShopStock requested){
    if(!shopStockAPI.goodsItem||shop.goodsSize<0||shop.goodsSize>SHOP_STOCK_LIMIT)return false;
    bool found=false;
    for(int32_t i=0;i<shop.goodsSize;++i){
        Object *item;ShopStock observed;
        if(!callChecked(shopStockAPI.goodsItem,shop.owner.refs[8],(void *[]){&i},&item))return false;
        if(stockItem(item,&observed)&&sameStock(observed,requested)){
            char term[96]={0};stockNameTerm(item,observed,term);
            if(stockTermMatches(stockIntentTerm,term)){found=true;break;}
        }
    }
    MahjongShopObservation after;
    return found&&readShop(&after)&&!after.generation&&after.count==shop.count&&after.version==shop.version&&
        after.owner.seed==shop.owner.seed&&!memcmp(after.owner.refs,shop.owner.refs,shop.owner.count*sizeof(Object*));
}
static bool stockSelectionAvailable(MatchOwner *event,int32_t *count,MahjongShopObservation *shop){
    return shopStockAPI.installed[0]&&shopStockAPI.installed[1]&&stockHooksAvailable()&&
        stockEventOwner(event,count)&&readShop(shop)&&shop->available&&shop->count==*count&&
        sameRunBinding(&shopBinding,shop->owner)&&sameRunBinding(&stockPoolOwner,*event)&&
        stockPoolCount==*count&&stockPoolHasChoices();
}
static bool stockCancellationAvailable(MatchOwner owner,int32_t count){
    return stockCanCancel(sameRunBinding(&stockIntentOwner,owner),stockOutcome,stockReturned,stockIntentCount,count);
}
static MatchOutcome executeShopStock(ShopStockRequest req,int32_t *actual,bool *hasActual){
    *hasActual=false;MatchOwner event;int32_t count;MahjongShopObservation shop;
    if(req.cancel){
        if(strcmp(stockIntentOwner.token,req.owner)||!stockEventOwner(&event,&count)||
            !stockCancellationAvailable(event,count))return MATCH_NOT_STARTED;
        clearShopStockIntent();*actual=0;*hasActual=true;return MATCH_CONFIRMED;
    }
    if(strcmp(shopBinding.token,req.owner)||!stockSelectionAvailable(&event,&count,&shop)||
        count==INT32_MAX||(stockOutcome==STOCK_QUEUED&&sameRunBinding(&stockIntentOwner,event)))return MATCH_NOT_STARTED;
    int selected=stockPoolIndex(req.stock);
    if(selected<0||stockPoolAmbiguous[selected]||!bindRunOwner(&stockIntentOwner,event))return MATCH_NOT_STARTED;
    memcpy(stockIntentTerm,stockPoolTerms[selected],sizeof(stockIntentTerm));
    stockIntent=req.stock;stockIntentCount=count;stockOutcome=STOCK_QUEUED;stockReturned=false;
    *actual=1;*hasActual=true;return MATCH_CONFIRMED; // confirms queued intent only
}
static int formatShopStock(char *text,size_t capacity,bool includeChoices){
    MatchOwner event;int32_t count;
    bool present=stockEventOwner(&event,&count);
    if(present&&stockIntentOwner.token[0]&&!sameRunBinding(&stockIntentOwner,event))clearShopStockIntent();
    if(present&&stockPoolOwner.token[0]&&!sameRunBinding(&stockPoolOwner,event)){
        clearMatchBinding(&stockPoolOwner);stockPoolSize=0;
    }
    if(present&&stockIntentOwner.token[0]&&(count<stockIntentCount||
        (stockOutcome!=STOCK_QUEUED&&count!=stockIntentCount+1)))clearShopStockIntent();
    MahjongShopObservation shop;
    if(present&&stockOutcome==STOCK_QUEUED&&sameRunBinding(&stockIntentOwner,event)&&count>stockIntentCount){
        bool settled=readShop(&shop)&&!shop.generation&&shop.count==count;
        bool offered=settled&&stockActuallyOffered(shop,stockIntent);
        stockOutcome=stockAfterGeneration(stockOutcome,stockIntentCount,count,settled,offered);
    }
    bool available=includeChoices&&present&&stockSelectionAvailable(&event,&count,&shop);
    char token[36]="null",pendingOwner[36]="null",pending[48]="null",actual[48]="null",
        pendingTerm[100]="null",actualTerm[100]="null";
    if(present&&stockCancellationAvailable(event,count))snprintf(pendingOwner,sizeof(pendingOwner),"\"%s\"",stockIntentOwner.token);
    if(available)snprintf(token,sizeof(token),"\"%s\"",shopBinding.token);
    if(present&&(stockOutcome==STOCK_QUEUED||stockOutcome==STOCK_APPLIED)){
        char key[40];stockKey(stockIntent,key);
        snprintf(stockOutcome==STOCK_QUEUED?pending:actual,48,"\"%s\"",key);
        if(stockIntentTerm[0])snprintf(stockOutcome==STOCK_QUEUED?pendingTerm:actualTerm,100,"\"%s\"",stockIntentTerm);
    }
    const char *result=!present?"none":stockOutcome==STOCK_QUEUED?"queued":stockOutcome==STOCK_APPLIED?"applied":stockOutcome==STOCK_MISSED?"missed":"none";
    int n=snprintf(text,capacity,"\"shopStockOwner\":%s,\"shopStockPendingOwner\":%s,\"shopStockPending\":%s,\"shopStockActual\":%s,\"shopStockPendingTerm\":%s,\"shopStockActualTerm\":%s,\"shopStockResult\":\"%s\",\"shopStockChoices\":[",
        token,pendingOwner,pending,actual,pendingTerm,actualTerm,result);
    if(n<0||(size_t)n>=capacity)return -1;
    size_t used=(size_t)n;
    bool first=true;
    if(available)for(size_t i=0;i<stockPoolSize;++i){
        if(stockPoolAmbiguous[i])continue;
        char key[40];stockKey(stockPool[i],key);
        n=snprintf(text+used,capacity-used,"%s\"%s\"",first?"":",",key);
        if(n<0||(size_t)n>=capacity-used)return -1;
        used+=(size_t)n;first=false;
    }
    n=snprintf(text+used,capacity-used,"],\"shopStockTerms\":{");
    if(n<0||(size_t)n>=capacity-used)return -1;
    used+=(size_t)n;first=true;
    if(available)for(size_t i=0;i<stockPoolSize;++i){
        if(stockPoolAmbiguous[i]||!stockPoolTerms[i][0])continue;
        char key[40];stockKey(stockPool[i],key);
        n=snprintf(text+used,capacity-used,"%s\"%s\":\"%s\"",first?"":",",key,stockPoolTerms[i]);
        if(n<0||(size_t)n>=capacity-used)return -1;
        used+=(size_t)n;first=false;
    }
    n=snprintf(text+used,capacity-used,"}");
    return n<0||(size_t)n>=capacity-used?-1:(int)(used+n);
}
#endif
