#ifndef MGT_MAHJONG_ROLE_UNLOCK_H
#define MGT_MAHJONG_ROLE_UNLOCK_H
#include "MahjongRoleLevels.h"

static struct {
    Class *data, *order, *payload, *cache, *bans, *accountManager;
    Field *dataField, *dirty, *cacheField, *id, *base, *bansField, *accountInstance;
    const Method *getOrder, *orderCount, *orderItem, *cacheCount, *cacheItem,
                 *containsBan, *isDemo, *add;
    bool ready;
} roleUnlockAPI;
static Class *roleReferenceClass(Class *owner, const char *name, bool isStatic, Field **field) {
    Field *f = managed.class_get_field_from_name(owner,name);
    Class *type = f ? managed.class_from_type(managed.field_get_type(f)) : NULL;
    if (!type || managed.class_is_valuetype(type) || typedField(owner,name,type,isStatic) != f) return NULL;
    *field = f;
    return type;
}
static bool bindRoleUnlock(const Image *game, const Image *core) {
    (void)core;
    memset(&roleUnlockAPI,0,sizeof(roleUnlockAPI));
    if (!roleAPI.ready) return false;
    roleUnlockAPI.data = managed.class_from_name(game,"MaJiang","GlobalStaticDataManager");
    roleUnlockAPI.order = managed.class_from_name(game,"MaJiang","PlayerCharacterOrder");
    roleUnlockAPI.payload = managed.class_from_name(game,"MaJiang.DataConstruct.Character","CharacterPayload");
    roleUnlockAPI.accountManager = managed.class_from_name(game,"MaJiang.Account","AccountManager");
    if (!roleUnlockAPI.data || !roleUnlockAPI.order || !roleUnlockAPI.payload || !roleUnlockAPI.accountManager) return false;
    roleUnlockAPI.dataField = typedField(api.global,"staticDataMgr",roleUnlockAPI.data,false);
    roleUnlockAPI.dirty = typedField(api.global,"_dlcMergedDirty",api.boolean,false);
    roleUnlockAPI.cache = roleReferenceClass(api.global,"_cachedMergedCharacterPayloadList",false,&roleUnlockAPI.cacheField);
    roleUnlockAPI.bans = roleReferenceClass(progression.handle,"characterBanIDs",false,&roleUnlockAPI.bansField);
    if (!roleUnlockAPI.cache || !roleUnlockAPI.bans) return false;
    // The initialized merged cache is a typed List<CharacterPayload>.
    Field *items = managed.class_get_field_from_name(roleUnlockAPI.cache,"_items");
    Class *array = items ? managed.class_from_type(managed.field_get_type(items)) : NULL;
    if (!array || managed.class_get_rank(array) != 1 || managed.class_get_element_class(array) != roleUnlockAPI.payload)
        return false;
    roleUnlockAPI.id = typedField(roleUnlockAPI.payload,"characterID",roleAPI.idType,false);
    roleUnlockAPI.base = typedField(roleUnlockAPI.payload,"baseCharacterID",roleAPI.idType,false);
    roleUnlockAPI.getOrder = getter(roleUnlockAPI.data,"get_CharacterOrderList",false,roleUnlockAPI.order);
    roleUnlockAPI.orderCount = getter(roleUnlockAPI.order,"get_Count",false,api.integer);
    roleUnlockAPI.orderItem = signature(roleUnlockAPI.order,"get_Item",false,roleAPI.idType,1,(Class *[]){api.integer});
    roleUnlockAPI.cacheCount = getter(roleUnlockAPI.cache,"get_Count",false,api.integer);
    roleUnlockAPI.cacheItem = signature(roleUnlockAPI.cache,"get_Item",false,roleUnlockAPI.payload,1,(Class *[]){api.integer});
    roleUnlockAPI.containsBan = signature(roleUnlockAPI.bans,"Contains",false,api.boolean,1,(Class *[]){roleAPI.idType});
    roleUnlockAPI.accountInstance = typedField(roleUnlockAPI.accountManager,"_instance",roleUnlockAPI.accountManager,true);
    roleUnlockAPI.isDemo = getter(roleUnlockAPI.accountManager,"get_IsDemoMode",false,api.boolean);
    roleUnlockAPI.add = signature(progression.handle,"TryAddCharacter",false,api.boolean,2,(Class *[]){roleAPI.idType,api.boolean});
    return roleUnlockAPI.ready = roleUnlockAPI.dataField && roleUnlockAPI.dirty && roleUnlockAPI.id &&
        roleUnlockAPI.base && roleUnlockAPI.getOrder && roleUnlockAPI.orderCount && roleUnlockAPI.orderItem &&
        roleUnlockAPI.cacheCount && roleUnlockAPI.cacheItem && roleUnlockAPI.containsBan &&
        roleUnlockAPI.accountInstance && roleUnlockAPI.isDemo && roleUnlockAPI.add;
}

static bool roleBool(const Method *method,Object *owner,void **arguments,bool *value) {
    Object *box;
    if (!callChecked(method,owner,arguments,&box)) return false;
    void *raw = isObject(box,api.boolean) ? managed.object_unbox(box) : NULL;
    if (!raw) return false;
    *value = *(uint8_t *)raw != 0;
    return true;
}
static bool roleFullEdition(Object **account) {
    bool demo;
    return staticObject(roleUnlockAPI.accountManager,roleUnlockAPI.accountInstance,roleUnlockAPI.accountManager,account) &&
        *account && roleBool(roleUnlockAPI.isDemo,*account,NULL,&demo) && !demo;
}
typedef struct {
    PatternCatalog rows;
    Object *order, *bans, *account;
} RoleUnlockCatalog;
static bool roleUnlockCurrent(MahjongLiveProfile p,Object *handle,RoleUnlockCatalog *c) {
    Object *global,*data,*cache,*order,*bans,*account;
    uint8_t dirty = 1;
    if (!profileCurrent(p,handle) || !roleFullEdition(&account) || account != c->account ||
        !staticObject(api.global,api.globalInstance,api.global,&global) || global != c->rows.global ||
        !objectField(global,roleUnlockAPI.dataField,roleUnlockAPI.data,&data) || data != c->rows.data ||
        !objectField(global,roleUnlockAPI.cacheField,roleUnlockAPI.cache,&cache) || cache != c->rows.catalog ||
        !callChecked(roleUnlockAPI.getOrder,data,NULL,&order) || order != c->order ||
        !objectField(handle,roleUnlockAPI.bansField,roleUnlockAPI.bans,&bans) || bans != c->bans) return false;
    managed.field_get_value(global,roleUnlockAPI.dirty,&dirty);
    return !dirty;
}
static bool readRoleUnlockCatalog(MahjongObservation o,MahjongLiveProfile p,Object *handle,RoleUnlockCatalog *c) {
    if (!roleUnlockAPI.ready || !handle || o.globalObservation != OWNER_PRESENT ||
        !profileCurrent(p,handle) || !roleFullEdition(&c->account)) return false;
    int32_t globalID, cacheCount, orderCount;
    uint8_t dirty = 1;
    if (!staticObject(api.global,api.globalInstance,api.global,&c->rows.global) ||
        unityIdentity(c->rows.global,api.global,&globalID) != OWNER_PRESENT || globalID != o.globalInstance)
        return false;
    managed.field_get_value(c->rows.global,roleUnlockAPI.dirty,&dirty);
    // GetMergedCharacterPayloadList is not observation-safe if dirty: it
    // performs native account updates. Read only the established cache.
    if (dirty || !objectField(c->rows.global,roleUnlockAPI.dataField,roleUnlockAPI.data,&c->rows.data) || !c->rows.data ||
        !objectField(c->rows.global,roleUnlockAPI.cacheField,roleUnlockAPI.cache,&c->rows.catalog) || !c->rows.catalog ||
        !callChecked(roleUnlockAPI.getOrder,c->rows.data,NULL,&c->order) || !isObject(c->order,roleUnlockAPI.order) ||
        !objectField(handle,roleUnlockAPI.bansField,roleUnlockAPI.bans,&c->bans) || !c->bans ||
        !readInt(roleUnlockAPI.cacheCount,c->rows.catalog,&cacheCount) || cacheCount <= 0 || cacheCount > 1024 ||
        !readInt(roleUnlockAPI.orderCount,c->order,&orderCount) || orderCount <= 0 || orderCount > ROLE_LIMIT) return false;
    int32_t roots[ROLE_LIMIT] = {0}, rootCount = 0, forms[ROLE_LIMIT] = {0}, formCount = 0;
    for (int32_t i = 0; i < cacheCount; ++i) {
        Object *payload; int32_t index=i, id, base;
        if (!callChecked(roleUnlockAPI.cacheItem,c->rows.catalog,(void *[]){&index},&payload) ||
            !isObject(payload,roleUnlockAPI.payload)) return false;
        managed.field_get_value(payload,roleUnlockAPI.id,&id);
        managed.field_get_value(payload,roleUnlockAPI.base,&base);
        if (id <= 0 || base < 0) continue;
        int32_t *ids = base ? forms : roots, *count = base ? &formCount : &rootCount;
        if (patternIndex(ids,*count,id) < 0) {
            if (*count == ROLE_LIMIT) return false;
            ids[(*count)++] = id;
        }
    }
    RoleLevels owned = {0};
    if (!readRoleLevels(p,handle,&owned)) return false;
    for (int32_t i = 0; i < orderCount; ++i) {
        Object *box; int32_t index=i,id;
        if (!callChecked(roleUnlockAPI.orderItem,c->order,(void *[]){&index},&box)) return false;
        void *raw = isObject(box,roleAPI.idType) ? managed.object_unbox(box) : NULL;
        if (!raw) return false;
        memcpy(&id,raw,sizeof(id));
        // Intersect the game's actual player-facing order with the current
        // DLC-resolved root payloads. Exclude alternate forms and native bans.
        if (patternIndex(roots,rootCount,id) < 0 || patternIndex(forms,formCount,id) >= 0) continue;
        bool banned;
        if (!roleBool(roleUnlockAPI.containsBan,c->bans,(void *[]){&id},&banned)) return false;
        if (banned || patternIndex(c->rows.ids,c->rows.count,id) >= 0) continue;
        int32_t slot=c->rows.count++;
        c->rows.ids[slot]=id;
        for (int32_t n=0;n<owned.count;++n) if (owned.rows[n].id == id) c->rows.unlocked[slot]=true;
    }
    return c->rows.count > 0 && roleUnlockCurrent(p,handle,c);
}
static int formatRoleUnlock(MahjongObservation o,MahjongLiveProfile p,char *out,size_t capacity) {
    RoleUnlockCatalog c = {0};
    if (!readRoleUnlockCatalog(o,p,profileHandle(o),&c)) return snprintf(out,capacity,"null");
    size_t used=0;
#define APPEND(...) do { int n=snprintf(out+used,capacity-used,__VA_ARGS__); \
    if(n<0||(size_t)n>=capacity-used) return -1; \
    used+=(size_t)n; } while(0)
    APPEND("{\"catalog\":[");
    for(int32_t i=0;i<c.rows.count;++i) APPEND("%s%d",i?",":"",c.rows.ids[i]);
    APPEND("],\"unlocked\":[");
    bool first=true;
    for(int32_t i=0;i<c.rows.count;++i) if(c.rows.unlocked[i]) {APPEND("%s%d",first?"":",",c.rows.ids[i]);first=false;}
    APPEND("]}");
#undef APPEND
    return (int)used;
}
static bool parseRoleUnlock(const MGTMailboxRequest *request,PatternRequest *out) {
    return parseProfileCatalogRequest(request,"role_unlock:",out) && out->count <= ROLE_LIMIT;
}
static CurrencyOutcome executeRoleUnlock(PatternRequest request,int32_t *actual,bool *hasActual) {
    MahjongObservation o={0}; MahjongLiveProfile p={0}; RoleUnlockCatalog c={0};
    if(!profileBinding.token[0] || strcmp(profileBinding.token,request.owner) || !observeMahjong(&o,&p))
        return CURRENCY_NOT_STARTED;
    Object *handle=profileHandle(o);
    if(!readRoleUnlockCatalog(o,p,handle,&c)||!patternMatches(request,c.rows)) return CURRENCY_NOT_STARTED;
    bool started=false;
    for(int32_t i=0;i<c.rows.count;++i) {
        int32_t id=c.rows.ids[i];
        if((request.requested&&request.requested!=id)||c.rows.unlocked[i]) continue;
        if(!roleUnlockCurrent(p,handle,&c)) return started?CURRENCY_UNCONFIRMED:CURRENCY_NOT_STARTED;
        // Full-edition branch calls normal AddCharacterSaverData; do not
        // initiate explicit cloud/disk save or UI achievement callbacks.
        uint8_t saveNow=0; bool added=false;
        started=true;
        if(!roleBool(roleUnlockAPI.add,handle,(void *[]){&id,&saveNow},&added)||!added)
            return CURRENCY_UNCONFIRMED;
        RoleLevel newRole={0};
        if(!readRoleByID(p,handle,id,&newRole)) return CURRENCY_UNCONFIRMED;
    }
    MahjongObservation after={0}; MahjongLiveProfile next={0}; RoleUnlockCatalog updated={0};
    *hasActual=observeMahjong(&after,&next)&&readRoleUnlockCatalog(after,next,handle,&updated)&&patternsConfirmed(request,updated.rows);
    if(*hasActual)*actual=request.requested;
    return *hasActual?CURRENCY_CONFIRMED:started?CURRENCY_UNCONFIRMED:CURRENCY_NOT_STARTED;
}
#endif
