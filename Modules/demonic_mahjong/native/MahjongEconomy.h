#ifndef MGT_MAHJONG_ECONOMY_H
#define MGT_MAHJONG_ECONOMY_H
#include "MailboxProtocol.h"
#include "MahjongMapOwner.h"
#include "MahjongMatch.h"
#include <stdlib.h>
#include <math.h>
#include <errno.h>

// Map currency and capacities are GDC values with an independent Saver
// mirror and native value-change events; match-only display lists are not
// authority for these persistent map controls.
typedef enum { ECONOMY_COINS, ECONOMY_SPIRIT, ECONOMY_STORAGE, ECONOMY_OFFERING, ECONOMY_DRAWS_PER_TURN, ECONOMY_COUNT } EconomyKind;
static const struct {
    const char *id, *wrapperName, *saverName, *capName, *countMethod;
    int32_t dataKind;
} economyKeys[ECONOMY_COUNT] = {
    {"coins","GvCoins","_coin",NULL,NULL,0},
    {"spiritSlots","GvLingyongSlotNum","_xiaoChouSlot","lingYongNumLimit","GetCurLingYongCount",9},
    {"spiritStorageSlots","GvLingYongRepositorySlotNum","_xiaoChouRepositorySlot","lingYongRepositoryNumLimit","GetCurLingYongRepositoryCount",19},
    {"offeringSlots","GvOfferingSlotNum","_offeringSlot","offeringNumLimit","GetCurOfferingsCount",10},
    {"drawsPerTurn","GvDrawCount","_swapPaiTurnTotal",NULL,NULL,5},
};
typedef struct {
    Class *wrapper;
    Field *value, *saved, *cap;
    const Method *count;
    MatchBinding binding;
} EconomyField;
static struct {
    Class *single, *staticData, *config;
    Field *globalStaticData, *gameConfig, *runActive, *runSeed;
    EconomyField field[ECONOMY_COUNT];
} economyAPI;
typedef struct {
    bool present;
    int32_t value, minimum, maximum, runSeed;
    char owner[33];
} EconomyReading;
typedef struct { EconomyReading row[ECONOMY_COUNT]; } MahjongEconomyObservation;

static void bindEconomy(const Image *game, const Image *core) {
    economyAPI.single = managed.class_from_name(core,"System","Single");
    economyAPI.runActive=typedField(api.saver,"_mapHasUncompletedGame",api.boolean,false);
    economyAPI.runSeed=typedField(api.saver,"_mapCurGameRandomSeed",api.integer,false);
    economyAPI.staticData = managed.class_from_name(game,"MaJiang","GlobalStaticDataManager");
    economyAPI.config = managed.class_from_name(game,"MaJiang.DataConstruct","GameConfig");
    if(economyAPI.staticData&&economyAPI.config) {
        economyAPI.globalStaticData=typedField(api.global,"staticDataMgr",economyAPI.staticData,false);
        economyAPI.gameConfig=typedField(economyAPI.staticData,"_gameConfig",economyAPI.config,false);
    }
    for (size_t i=0;i<ECONOMY_COUNT;++i) {
        EconomyField *f = &economyAPI.field[i];
        f->wrapper = managed.class_from_name(game,"MaJiang.ValueClasses",economyKeys[i].wrapperName);
        Class *value = i==ECONOMY_COINS?economyAPI.single:api.integer;
        if(!f->wrapper||!value)continue;
        f->value=typedField(f->wrapper,"Value",value,false);
        f->saved=typedField(api.saver,economyKeys[i].saverName,value,false);
        if(economyKeys[i].capName&&economyAPI.config) {
            f->cap = typedField(economyAPI.config,economyKeys[i].capName,api.integer,false);
            f->count = getter(api.global,economyKeys[i].countMethod,false,api.integer);
        }
    }
}
static void clearEconomyBinding(void) {
    for(size_t i=0;i<ECONOMY_COUNT;++i) clearMatchBinding(&economyAPI.field[i].binding);
}
static bool economyRun(MahjongMapOwner owner,int32_t *seed) {
    uint8_t active;
    if(!economyAPI.runActive||!economyAPI.runSeed||!sameMapOwner(owner))return false;
    managed.field_get_value(owner.saver,economyAPI.runActive,&active);
    managed.field_get_value(owner.saver,economyAPI.runSeed,seed);
    return active&&sameMapOwner(owner);
}
static MatchOwner economyOwner(MahjongMapOwner owner,Object *wrapper,int32_t runSeed) {
    return (MatchOwner){{owner.global,owner.values,owner.manager,owner.saver,owner.gameSaver,wrapper},6,
        ((uint64_t)(uint32_t)runSeed<<32)|(uint32_t)owner.slot};
}
static bool economyCap(MahjongMapOwner owner,EconomyField field,int32_t *minimum,int32_t *maximum) {
    Object *manager,*config;
    int32_t count,cap;
    if (!field.cap||!field.count||!objectField(owner.global,economyAPI.globalStaticData,economyAPI.staticData,&manager)||!manager||
        !objectField(manager,economyAPI.gameConfig,economyAPI.config,&config)||!config||
        !readInt(field.count,owner.global,&count)||count<0) return false;
    managed.field_get_value(config,field.cap,&cap);
    if(cap<1||!matchCurrentField(owner.global,economyAPI.globalStaticData,economyAPI.staticData,manager)||
       !matchCurrentField(manager,economyAPI.gameConfig,economyAPI.config,config)||!sameMapOwner(owner)) return false;
    *minimum=count>1?count:1;
    *maximum=cap;
    return *minimum<=*maximum;
}
static bool economyRead(MahjongMapOwner owner,EconomyKind kind,EconomyReading *out,Object **wrapper) {
    *out=(EconomyReading){0};
    EconomyField field=economyAPI.field[kind];
    if(!field.value||!field.saved||!economyRun(owner,&out->runSeed)||
       !(*wrapper=mapValue(owner,economyKeys[kind].dataKind,field.wrapper)))return false;
    if(kind==ECONOMY_COINS) {
        float current,saved;
        managed.field_get_value(*wrapper,field.value,&current);
        managed.field_get_value(owner.saver,field.saved,&saved);
        if(!isfinite(current)||current!=saved||current<0||current>=2147483648.0f||current!=truncf(current)) return false;
        out->value=(int32_t)current;
        out->minimum=0;
        // Native Single has complete unit-integer precision through 2^24.
        out->maximum=16777216;
    } else {
        int32_t current,saved;
        managed.field_get_value(*wrapper,field.value,&current);
        managed.field_get_value(owner.saver,field.saved,&saved);
        if(current!=saved||current<0) return false;
        if(kind==ECONOMY_DRAWS_PER_TURN) {
            // This is the saved base allocation used by the next StartSwap,
            // not the current, already-clamped CanFetchNumber.
            out->minimum=0;
            out->maximum=99;
        } else if(current<1||!economyCap(owner,field,&out->minimum,&out->maximum)) return false;
        out->value=current;
    }
    int32_t seed;
    if(!economyRun(owner,&seed)||seed!=out->runSeed||mapValue(owner,economyKeys[kind].dataKind,field.wrapper)!=*wrapper)return false;
    out->present=true;
    return true;
}
static void observeEconomy(MahjongEconomyObservation *out) {
    *out=(MahjongEconomyObservation){0};
    MahjongMapOwner owner;
    if(!readMapOwner(&owner)) { clearEconomyBinding(); return; }
    for(size_t i=0;i<ECONOMY_COUNT;++i) {
        EconomyReading *row=&out->row[i]; Object *wrapper;
        if(economyRead(owner,(EconomyKind)i,row,&wrapper)&&mapWriteAvailable()&&
           bindMatchOwner(&economyAPI.field[i].binding,economyOwner(owner,wrapper,row->runSeed)))
            memcpy(row->owner,economyAPI.field[i].binding.token,sizeof(row->owner));
        else clearMatchBinding(&economyAPI.field[i].binding);
    }
}
static int formatEconomy(const MahjongEconomyObservation *out,char *text,size_t capacity) {
    size_t used=0;
    int n=snprintf(text,capacity,"{");
    if(n<0||(size_t)n>=capacity)return -1;
    used=(size_t)n;
    for(size_t i=0;i<ECONOMY_COUNT;++i) {
        EconomyReading row=out->row[i];
        const char *separator=i?",":"";
        if(row.present) {
            char owner[36]="null";
            if(row.owner[0])snprintf(owner,sizeof(owner),"\"%s\"",row.owner);
            n=snprintf(text+used,capacity-used,"%s\"%s\":{\"owner\":%s,\"value\":%d,\"minimum\":%d,\"maximum\":%d}",
                       separator,economyKeys[i].id,owner,row.value,row.minimum,row.maximum);
        } else n=snprintf(text+used,capacity-used,"%s\"%s\":null",separator,economyKeys[i].id);
        if(n<0||(size_t)n>=capacity-used)return -1;
        used+=(size_t)n;
    }
    n=snprintf(text+used,capacity-used,"}");
    return n<0||(size_t)n>=capacity-used?-1:(int)used+n;
}
typedef struct { EconomyKind kind; char owner[33]; int32_t requested; } EconomyRequest;
typedef enum { ECONOMY_NOT_STARTED, ECONOMY_CONFIRMED, ECONOMY_UNCONFIRMED } EconomyOutcome;
static bool parseEconomy(const MGTMailboxRequest *request,EconomyRequest *out) {
    static const char prefix[]="map_economy:";
    size_t offset=sizeof(prefix)-1;
    if(request->length<=offset+33||request->length>=96||
       memcmp(request->source,prefix,offset))return false;
    char wire[96];
    memcpy(wire,request->source,request->length);wire[request->length]=0;
    if(strlen(wire)!=request->length||wire[offset+32]!=':')return false;
    for(size_t i=0;i<32;++i) {
        char c=wire[offset+i];
        if(!((c>='0'&&c<='9')||(c>='a'&&c<='f')))return false;
    }
    memcpy(out->owner,wire+offset,32);out->owner[32]=0;
    char *field=wire+offset+33,*separator=strchr(field,':');
    if(!separator)return false;
    *separator=0;
    size_t i=0;
    while(i<ECONOMY_COUNT&&strcmp(field,economyKeys[i].id))++i;
    if(i==ECONOMY_COUNT)return false;
    char *amount=separator+1,*end;
    if(*amount<'0'||*amount>'9')return false;
    errno=0;
    long long value=strtoll(amount,&end,10);
    if(errno||*end||value<0||value>INT32_MAX)return false;
    out->kind=(EconomyKind)i;out->requested=(int32_t)value;
    return true;
}
static EconomyOutcome executeEconomy(EconomyRequest request,int32_t *actual,bool *hasActual) {
    *hasActual=false;
    if(request.kind<0||request.kind>=ECONOMY_COUNT||!mapWriteAvailable())return ECONOMY_NOT_STARTED;
    EconomyField f=economyAPI.field[request.kind];
    if(strcmp(f.binding.token,request.owner))return ECONOMY_NOT_STARTED;
    MahjongMapOwner owner;
    EconomyReading before;Object *wrapper;
    if(!readMapOwner(&owner)||!economyRead(owner,request.kind,&before,&wrapper)||
       !sameMatchBinding(&f.binding,economyOwner(owner,wrapper,before.runSeed))||
       request.requested<before.minimum||request.requested>before.maximum)return ECONOMY_NOT_STARTED;
    if(before.value==request.requested) {
        *actual=before.value;*hasActual=true;return ECONOMY_CONFIRMED;
    }
    float number=(float)request.requested;
    Object *boxed=request.kind==ECONOMY_COINS?managed.value_box(economyAPI.single,&number):
        managed.value_box(api.integer,&request.requested);
    MapSetOutcome result=mapSetValue(owner,economyKeys[request.kind].dataKind,f.wrapper,wrapper,boxed);
    if(result==MAP_NOT_STARTED)return ECONOMY_NOT_STARTED;
    EconomyReading after;Object *current;
    if(economyRead(owner,request.kind,&after,&current)&&current==wrapper&&
       sameMatchBinding(&f.binding,economyOwner(owner,current,after.runSeed))) {
        *actual=after.value;*hasActual=true;
    }
    return result==MAP_INVOKED&&*hasActual&&*actual==request.requested?ECONOMY_CONFIRMED:ECONOMY_UNCONFIRMED;
}
#endif
