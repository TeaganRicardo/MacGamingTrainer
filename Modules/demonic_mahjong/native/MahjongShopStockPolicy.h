#ifndef MGT_MAHJONG_SHOP_STOCK_POLICY_H
#define MGT_MAHJONG_SHOP_STOCK_POLICY_H
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <limits.h>
typedef struct {int32_t type,id,rarity;} ShopStock;
typedef enum {STOCK_NONE,STOCK_QUEUED,STOCK_APPLIED,STOCK_MISSED} ShopStockOutcome;
static bool sameStock(ShopStock a,ShopStock b){return a.type==b.type&&a.id==b.id&&a.rarity==b.rarity;}
static bool validStock(ShopStock x){return x.type>=1&&x.type<=5&&x.id>0&&x.rarity>=0;}
static void stockKey(ShopStock x,char out[40]){snprintf(out,40,"%d:%d:%d",x.type,x.id,x.rarity);}
static bool stockMayChoose(bool sameOwner,ShopStockOutcome outcome,bool returned,int32_t from,int32_t generation,ShopStock native,ShopStock target){
    return sameOwner&&outcome==STOCK_QUEUED&&!returned&&from<INT32_MAX&&generation==from+1&&
        validStock(native)&&validStock(target)&&native.rarity==target.rarity;
}
static bool stockCanCancel(bool sameOwner,ShopStockOutcome outcome,bool returned,int32_t from,int32_t generation){
    return sameOwner&&outcome==STOCK_QUEUED&&!returned&&from<INT32_MAX&&
        (generation==from||generation==from+1);
}
static ShopStockOutcome stockAfterGeneration(ShopStockOutcome outcome,int32_t from,int32_t generation,bool settled,bool actuallyOffered){
    if(outcome!=STOCK_QUEUED||from==INT32_MAX||generation<=from)return outcome;
    if(generation>from+1)return STOCK_MISSED;
    return settled?(actuallyOffered?STOCK_APPLIED:STOCK_MISSED):STOCK_QUEUED;
}
#endif
