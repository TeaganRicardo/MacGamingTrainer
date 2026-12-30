#ifndef MGT_MAHJONG_STOCK_ITEMS_H
#define MGT_MAHJONG_STOCK_ITEMS_H
#include "MahjongMapRelics.h"
static struct {
    Class *item,*enumerable,*iterator,*disposable,*object;
    const Method *getEnumerator,*moveNext,*current,*dispose;
    Field *dirty;
} stockItemsAPI;
static void bindStockItems(const Image *game,const Image *core) {
    stockItemsAPI.item=managed.class_from_name(game,"MaJiang.DataConstruct","IItemInfo");
    stockItemsAPI.enumerable=managed.class_from_name(core,"System.Collections","IEnumerable");
    stockItemsAPI.iterator=managed.class_from_name(core,"System.Collections","IEnumerator");
    stockItemsAPI.disposable=managed.class_from_name(core,"System","IDisposable");
    stockItemsAPI.object=managed.class_from_name(core,"System","Object");
    stockItemsAPI.dirty=typedField(api.global,"_dlcMergedDirty",api.boolean,false);
    stockItemsAPI.getEnumerator=getter(stockItemsAPI.enumerable,"GetEnumerator",false,stockItemsAPI.iterator);
    stockItemsAPI.moveNext=getter(stockItemsAPI.iterator,"MoveNext",false,api.boolean);
    stockItemsAPI.current=getter(stockItemsAPI.iterator,"get_Current",false,stockItemsAPI.object);
    stockItemsAPI.dispose=getter(stockItemsAPI.disposable,"Dispose",false,managed.class_from_name(core,"System","Void"));
}
static bool stockItemsReady(void) {
    return stockItemsAPI.item&&stockItemsAPI.dirty&&stockItemsAPI.getEnumerator&&stockItemsAPI.moveNext&&stockItemsAPI.current&&stockItemsAPI.dispose;
}
static bool stockItemInvoke(const Method *method,Object *subject,Object **result) {
    return callChecked(managed.object_get_virtual_method(subject,method),subject,NULL,result);
}
static const Method *stockPoolGetter(const char *name) {
    Class *result=NULL;
    const Method *method=mapRelicGetter(name,&result);
    return method&&result&&managed.class_is_assignable_from(stockItemsAPI.enumerable,result)?method:NULL;
}
typedef bool (*StockItemVisitor)(Object *,void *);
static bool visitStockPool(MahjongMapOwner map,const Method *pool,StockItemVisitor visit,void *context) {
    Object *sequence,*iterator;uint8_t dirty;
    if(!stockItemsReady()||!sameMapOwner(map))return false;
    // Dirty native cache reconstruction actually persists AccountGameData.
    managed.field_get_value(map.global,stockItemsAPI.dirty,&dirty);
    if(dirty||!callChecked(pool,map.global,NULL,&sequence)||!isObject(sequence,stockItemsAPI.enumerable)||
        !stockItemInvoke(stockItemsAPI.getEnumerator,sequence,&iterator)||!isObject(iterator,stockItemsAPI.iterator))return false;
    bool finished=false;
    for(size_t i=0;i<=1024;++i) {
        Object *box,*item;
        if(!stockItemInvoke(stockItemsAPI.moveNext,iterator,&box)||!isObject(box,api.boolean))break;
        const uint8_t *more=managed.object_unbox(box);
        if(!more)break;
        if(!*more){finished=true;break;}
        if(i==1024||!stockItemInvoke(stockItemsAPI.current,iterator,&item)||!item||!visit(item,context))break;
    }
    if(isObject(iterator,stockItemsAPI.disposable)) {Object *ignored;if(!stockItemInvoke(stockItemsAPI.dispose,iterator,&ignored))finished=false;}
    managed.field_get_value(map.global,stockItemsAPI.dirty,&dirty);
    return finished&&!dirty&&sameMapOwner(map);
}
static const Method *stockArrayMethod(const char *name,Class *element,Class *result,Class **arrayOut) {
    const Method *selected=NULL,*m;void *cursor=NULL;
    while((m=managed.class_get_methods(api.global,&cursor))) {
        uint32_t impl;
        if(strcmp(managed.method_get_name(m),name)||managed.method_is_generic(m)||
            !mgtManagedMethodKindMatches((MGTManagedMethodShape){1,false},managed.method_get_flags(m,&impl))||
            managed.method_get_param_count(m)!=1||!exactType(managed.method_get_return_type(m),result))continue;
        const Type *parameter=managed.method_get_param(m,0);
        Class *array=parameter&&!managed.type_is_byref(parameter)?managed.class_from_type(parameter):NULL;
        if(!array||managed.class_get_rank(array)!=1||managed.class_get_element_class(array)!=element)continue;
        if(selected)return NULL;
        selected=m;*arrayOut=array;
    }
    return selected;
}
static Object *singleStockItemArray(Class *arrayType,Object *item) {
    if(!item||!isObject(item,stockItemsAPI.item)||!arrayType)return NULL;
    Object *array=managed.array_new(stockItemsAPI.item,1);
    uint32_t header=managed.array_object_header_size();
    if(!array||managed.object_get_class(array)!=arrayType||managed.array_length(array)!=1||
        managed.array_get_byte_length(array)!=sizeof(Object*)||managed.array_element_size(arrayType)!=(int32_t)sizeof(Object*)||
        !header||header%_Alignof(Object*))return NULL;
    managed.gc_wbarrier_set_field(array,(void**)((unsigned char*)array+header),item);
    return array;
}
#endif
