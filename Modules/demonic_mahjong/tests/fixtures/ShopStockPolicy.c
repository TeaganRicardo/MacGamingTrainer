#define _DEFAULT_SOURCE 1
#include <assert.h>
#include <string.h>
#include "MahjongShopStockPolicy.h"
#include "MahjongMutationReceipt.h"
int main(void){
    ShopStock original={1,10001,2},target={1,10002,2},otherRarity={1,10002,3},otherKind={4,10002,2};
    assert(validStock(target)&&!validStock((ShopStock){0,1,0}));
    assert(!sameStock(target,otherKind)&&!sameStock(target,otherRarity));
    char key[40];stockKey(target,key);assert(!strcmp(key,"1:10002:2"));
    assert(stockMayChoose(true,STOCK_QUEUED,false,4,5,original,target));
    assert(!stockMayChoose(false,STOCK_QUEUED,false,4,5,original,target));
    assert(!stockMayChoose(true,STOCK_QUEUED,true,4,5,original,target));
    assert(!stockMayChoose(true,STOCK_QUEUED,false,4,4,original,target));
    assert(!stockMayChoose(true,STOCK_QUEUED,false,4,6,original,target));
    assert(!stockMayChoose(true,STOCK_QUEUED,false,4,5,original,otherRarity));
    assert(stockAfterGeneration(STOCK_QUEUED,4,5,false,true)==STOCK_QUEUED);
    assert(stockAfterGeneration(STOCK_QUEUED,4,5,true,false)==STOCK_MISSED);
    assert(stockAfterGeneration(STOCK_QUEUED,4,5,true,true)==STOCK_APPLIED);
    assert(stockAfterGeneration(STOCK_QUEUED,4,6,true,true)==STOCK_MISSED);
    assert(stockAfterGeneration(STOCK_NONE,4,5,true,true)==STOCK_NONE);
    assert(stockCanCancel(true,STOCK_QUEUED,false,4,4));
    assert(stockCanCancel(true,STOCK_QUEUED,false,4,5));
    assert(!stockCanCancel(false,STOCK_QUEUED,false,4,5));
    assert(!stockCanCancel(true,STOCK_QUEUED,true,4,5));
    assert(!stockCanCancel(true,STOCK_QUEUED,false,4,6));
    assert(!stockCanCancel(true,STOCK_APPLIED,false,4,5));
    char unknown[96]={0},term[96]="LingYong/Individual/exact/Name",other[96]="LingYong/Individual/other/Name";
    assert(stockMergeTerm(unknown,term)&&!strcmp(unknown,term));
    assert(stockMergeTerm(unknown,term)&&!stockMergeTerm(unknown,other));
    assert(stockTermMatches(term,term)&&!stockTermMatches(term,other)&&!stockTermMatches(term,""));
    assert(stockTermMatches("",term));
    // Real native packet parser, requested argument and mutation envelope:
    // the cancel receipt cannot silently retain the queue's requested=1.
    const char cancelPacket[]="choose_shop_stock:11112222333344445555666677778888:cancel";
    MGTMailboxRequest request={1,(const unsigned char*)cancelPacket,strlen(cancelPacket)};
    ShopStockRequest parsed;
    assert(parseShopStock(&request,&parsed)&&parsed.cancel);
    char envelope[512];
    assert(formatMahjongMutationReceipt(envelope,sizeof(envelope),"choose_shop_stock",parsed.owner,"stock",parsed.key,
        stockMutationRequested(parsed),"0","{}")>0);
    assert(!strcmp(envelope,"{\"command\":\"choose_shop_stock\",\"owner\":\"11112222333344445555666677778888\",\"stock\":\"cancel\",\"requested\":0,\"actual\":0,\"status\":{}}"));
    const char queuePacket[]="choose_shop_stock:11112222333344445555666677778888:1:10002:2";
    request.source=(const unsigned char*)queuePacket;request.length=strlen(queuePacket);
    assert(parseShopStock(&request,&parsed)&&!parsed.cancel);
    assert(formatMahjongMutationReceipt(envelope,sizeof(envelope),"choose_shop_stock",parsed.owner,"stock",parsed.key,
        stockMutationRequested(parsed),"1","{}")>0);
    assert(strstr(envelope,"\"requested\":1,\"actual\":1"));
    puts("demonic_mahjong_shop_stock_generation_policy_ok");
    return 0;
}
