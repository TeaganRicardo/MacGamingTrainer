#ifndef MGT_MAHJONG_MUTATION_RECEIPT_H
#define MGT_MAHJONG_MUTATION_RECEIPT_H
#include <inttypes.h>
#include <stdio.h>

static int formatMahjongMutationReceipt(char *reply,size_t capacity,const char *command,const char *owner,
    const char *selector,const char *selection,int64_t requested,const char *actual,const char *status) {
    char selectorText[128]="";
    if(selector){
        int n=snprintf(selectorText,sizeof(selectorText),",\"%s\":\"%s\"",selector,selection);
        if(n<0||(size_t)n>=sizeof(selectorText))return -1;
    }
    return snprintf(reply,capacity,
        "{\"command\":\"%s\",\"owner\":\"%s\"%s,\"requested\":%" PRId64 ",\"actual\":%s,\"status\":%s}",
        command,owner,selectorText,requested,actual,status);
}
#endif
