#ifndef MGT_MAHJONG_READY_DRAW_H
#define MGT_MAHJONG_READY_DRAW_H
#include "MahjongNextDrawProof.h"

enum { NEXT_LEGAL_READY = TILE_FACE_COUNT+1 };
typedef struct { int32_t instance, face, variant, spirit; } ReadyTile;
typedef struct {
    MatchBinding owner;
    int32_t count,version;
    ReadyTile rows[TILE_MAX_ROWS];
} ReadyHand;
static ReadyHand readyDrawHand;
static Class *readyDictionaryType,*readyResultType;
static Field *readyDictionary;
static void bindLegalReadyDraw(void) {
    if(!matchAPI.hand||!gameImage)return;
    Field *field=managed.class_get_field_from_name(matchAPI.hand,"_canHuPaiMianPayloads");
    Class *type=field?managed.class_from_type(managed.field_get_type(field)):NULL;
    if(type&&typedField(matchAPI.hand,"_canHuPaiMianPayloads",type,false)==field) {
        readyDictionary=field;readyDictionaryType=type;
    }
    readyResultType=managed.class_from_name(gameImage,"MaJiang.PlayMaJiang","HuResult");
}
static void clearReadyDrawHand(void) {
    clearMatchBinding(&readyDrawHand.owner);
    readyDrawHand.count=0;
}
static ReadyTile readyTileIdentity(TileRow row) {
    return (ReadyTile){row.instance,row.face,row.variantID,row.spiritID};
}
static bool sameReadyTile(ReadyTile a,ReadyTile b) {
    return a.instance==b.instance&&a.face==b.face&&a.variant==b.variant&&a.spirit==b.spirit;
}
static bool sameReadyDrawHand(ReadyHand *expected,const TileZone *hand) {
    if(!hand->present||hand->count!=expected->count||hand->version!=expected->version||
        !sameMatchBinding(&expected->owner,hand->owner))return false;
    for(int32_t i=0;i<hand->count;++i)
        if(!sameReadyTile(expected->rows[i],readyTileIdentity(hand->rows[i])))return false;
    return true;
}
static bool captureReadyDrawHand(ReadyHand *out,const TileZone *hand) {
    if(!hand->present||!bindMatchOwner(&out->owner,hand->owner))return false;
    out->count=hand->count;out->version=hand->version;
    for(int32_t i=0;i<hand->count;++i)out->rows[i]=readyTileIdentity(hand->rows[i]);
    return true;
}
static bool readReadyResults(Object *hand,Object **dictionary,const Method **find,Class **result) {
    if(!readyResultType||!tileFlag(hand,tileAPI.pendingHu,false)||!tileFlag(hand,tileAPI.pendingSplit,false)||
       !objectField(hand,readyDictionary,readyDictionaryType,dictionary)||!*dictionary)return false;
    Class *actual=managed.object_get_class(*dictionary);
    const char *name=actual?managed.class_get_name(actual):NULL,*space=actual?managed.class_get_namespace(actual):NULL;
    if(!name||strcmp(name,"Dictionary`2")||!space||strcmp(space,"System.Collections.Generic"))return false;
    *find=NULL;*result=NULL;
    void *cursor=NULL;const Method *method;
    const MGTManagedMethodShape shape={2,false};
    while((method=managed.class_get_methods(actual,&cursor))) {
        uint32_t impl;
        if(!mgtManagedNameMatches(managed.method_get_name(method),"TryGetValue")||managed.method_is_generic(method)||
           !mgtManagedMethodKindMatches(shape,managed.method_get_flags(method,&impl))||
           !mgtManagedParameterCountMatches(shape,managed.method_get_param_count(method))||
           !exactType(managed.method_get_return_type(method),api.boolean)||
           !exactType(managed.method_get_param(method,0),tileAPI.payload))continue;
        const Type *out=managed.method_get_param(method,1);
        Class *type=out&&managed.type_is_byref(out)?managed.class_from_type(out):NULL;
        if(!type||managed.class_is_valuetype(type)||*find)return false;
        *find=method;*result=type;
    }
    return *find!=NULL;
}
static bool realReadyResult(Object *dictionary,const Method *find,Class *resultType,Object *payload) {
    Object *list=NULL,*box;
    if(!callChecked(find,dictionary,(void *[]){payload,&list},&box)||!isObject(box,api.boolean))return false;
    uint8_t *found=managed.object_unbox(box);
    if(!found||!*found||!isObject(list,resultType))return false;
    Class *actual=managed.object_get_class(list);
    const char *name=actual?managed.class_get_name(actual):NULL,*space=actual?managed.class_get_namespace(actual):NULL;
    if(!name||strcmp(name,"List`1")||!space||strcmp(space,"System.Collections.Generic"))return false;
    Field *items=managed.class_get_field_from_name(actual,"_items");
    Class *array=items?managed.class_from_type(managed.field_get_type(items)):NULL;
    if(!array||managed.class_get_rank(array)!=1||managed.class_get_element_class(array)!=readyResultType||
       typedField(actual,"_items",array,false)!=items)return false;
    int32_t count;
    return readInt(getter(actual,"get_Count",false,api.integer),list,&count)&&count>0;
}
static int32_t nativeLegalReadyIndex(const TileZone *wall) {
    Object *hand=matchChild(wall->owner.refs[1],matchAPI.playerHand,matchAPI.hand,NULL),*dictionary;
    const Method *find;Class *result;
    if(!hand||!readReadyResults(hand,&dictionary,&find,&result))return -1;
    for(int32_t i=0;i<wall->count;++i)
        if(wall->rows[i].face>0&&realReadyResult(dictionary,find,result,wall->rows[i].payload))return i;
    return -1;
}
#endif
