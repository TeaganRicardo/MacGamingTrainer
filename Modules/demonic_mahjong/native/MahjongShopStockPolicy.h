#ifndef MGT_MAHJONG_SHOP_STOCK_POLICY_H
#define MGT_MAHJONG_SHOP_STOCK_POLICY_H
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <limits.h>
#include <string.h>
#include <stdlib.h>
#include <errno.h>
#include "MailboxProtocol.h"
typedef struct {int32_t type,id,rarity;} ShopStock;
typedef enum {STOCK_NONE,STOCK_QUEUED,STOCK_APPLIED,STOCK_MISSED} ShopStockOutcome;
static bool sameStock(ShopStock a,ShopStock b){return a.type==b.type&&a.id==b.id&&a.rarity==b.rarity;}
static bool validStock(ShopStock x){return x.type>=1&&x.type<=5&&x.id>0&&x.rarity>=0;}
static void stockKey(ShopStock x,char out[40]){snprintf(out,40,"%d:%d:%d",x.type,x.id,x.rarity);}
typedef struct {char owner[33],key[40];ShopStock stock;bool cancel;} ShopStockRequest;
static bool parseShopStock(const MGTMailboxRequest *request,ShopStockRequest *out){
    const char prefix[]="choose_shop_stock:";size_t n=sizeof(prefix)-1;
    if(request->length<n+38||request->length>=n+73||memcmp(request->source,prefix,n))return false;
    char text[96];memcpy(text,request->source,request->length);text[request->length]=0;
    if(strlen(text)!=request->length)return false;
    char *owner=text+n,*tail=owner+33;
    if(owner[32]!=':')return false;
    for(size_t i=0;i<32;++i)if(!((owner[i]>='0'&&owner[i]<='9')||(owner[i]>='a'&&owner[i]<='f')))return false;
    out->cancel=!strcmp(tail,"cancel");
    if(out->cancel){memcpy(out->owner,owner,32);out->owner[32]=0;memcpy(out->key,"cancel",7);return true;}
    char *end;long value[3];
    for(size_t i=0;i<3;++i){
        if(*tail<'0'||*tail>'9')return false;
        errno=0;value[i]=strtol(tail,&end,10);
        if(errno||value[i]<0||value[i]>INT32_MAX||(i<2?*end!=':':*end!=0))return false;
        tail=end+1;
    }
    out->stock=(ShopStock){(int32_t)value[0],(int32_t)value[1],(int32_t)value[2]};
    if(!validStock(out->stock))return false;
    stockKey(out->stock,out->key);if(strcmp(owner+33,out->key))return false;
    memcpy(out->owner,owner,32);out->owner[32]=0;return true;
}
static int32_t stockMutationRequested(ShopStockRequest request){return request.cancel?0:1;}
static bool stockMayChoose(bool sameOwner,ShopStockOutcome outcome,bool returned,int32_t from,int32_t generation,ShopStock native,ShopStock target){
    return sameOwner&&outcome==STOCK_QUEUED&&!returned&&from<INT32_MAX&&generation==from+1&&
        validStock(native)&&validStock(target)&&native.rarity==target.rarity;
}
static bool stockTermMatches(const char *expected,const char *actual){
    return !expected[0]||!strcmp(expected,actual);
}
static bool stockMergeTerm(char known[96],const char observed[96]){
    if(known[0]&&observed[0])return !strcmp(known,observed);
    if(!known[0]&&observed[0])memcpy(known,observed,96);
    return true;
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
