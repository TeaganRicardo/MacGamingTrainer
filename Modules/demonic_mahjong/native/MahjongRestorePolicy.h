#ifndef MGT_MAHJONG_RESTORE_POLICY_H
#define MGT_MAHJONG_RESTORE_POLICY_H
#include "MailboxProtocol.h"
#include <string.h>
#define RESTORE_PREFIX "restore_preferences:\n"
#define RESTORE_LIMIT 12
#define RESTORE_LINE_CAPACITY 80
typedef struct { char source[RESTORE_LINE_CAPACITY]; size_t length; } RestoreLine;
static bool splitRestoreLines(const MGTMailboxRequest *request, RestoreLine lines[RESTORE_LIMIT], size_t *count) {
    size_t offset=sizeof(RESTORE_PREFIX)-1;
    *count=0;
    if(request->length<=offset||request->length>offset+RESTORE_LIMIT*RESTORE_LINE_CAPACITY||
        memcmp(request->source,RESTORE_PREFIX,offset))return false;
    while(offset<request->length){
        if(*count==RESTORE_LIMIT)return false;
        RestoreLine *line=&lines[*count];size_t len=0;
        while(offset<request->length&&request->source[offset]!='\n'){
            unsigned char c=request->source[offset++];
            // Exact native preference syntax; safe to echo in JSON.
            if(!((c>='a'&&c<='z')||(c>='0'&&c<='9')||c=='_'||c==':')||
                len+1>=RESTORE_LINE_CAPACITY)return false;
            line->source[len++]=(char)c;
        }
        if(!len)return false;
        line->source[len]=0;line->length=len;++*count;
        if(offset<request->length&&++offset==request->length)return false;
    }
    return true;
}
// The Swift aggregate packet window is 8s. An HP/Soul suboperation may
// install three distinct hooks (one second each); reserve another second
// for the common status/receipt. Queue latency counts from submission.
static bool restoreMayStart(uint64_t submitted,uint64_t now){
    return submitted&&now>=submitted&&now-submitted<UINT64_C(4000000000);
}
static bool admitRestoreKey(uint32_t *seen,unsigned key){
    if(key>=RESTORE_LIMIT)return false;
    uint32_t bit=UINT32_C(1)<<key;
    if(*seen&bit)return false;
    *seen|=bit;return true;
}
#endif
