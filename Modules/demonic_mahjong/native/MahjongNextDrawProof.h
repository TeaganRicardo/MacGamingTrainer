#ifndef MGT_MAHJONG_NEXT_DRAW_PROOF_H
#define MGT_MAHJONG_NEXT_DRAW_PROOF_H
#include "MahjongTiles.h"

static bool nextDrawPlayerCaller(uintptr_t caller) {
    return caller==0x39c3eb8||caller==0x3a07cd0;
}
static int32_t nextDrawIndex(const TileZone *wall,int32_t target) {
    for(int32_t i=0;i<wall->count;++i)if(wall->rows[i].face==target)return i;
    return -1;
}
static TileRow expectedNextDrawRow(const TileZone *before,int32_t selected,int32_t index) {
    // Two ordinary native reversals stably move the selected occurrence.
    // Every other row keeps its exact pre-command relative order.
    return before->rows[index==0?selected:index<=selected?index-1:index];
}
static bool nextDrawFirstReverseProof(const TileZone *before,const TileZone *after,int32_t selected) {
    if(selected<0||selected>=before->count||after->count!=before->count)return false;
    for(int32_t i=0;i<after->count;++i)
        if(!sameTileRow(after->rows[i],before->rows[i<=selected?selected-i:i]))return false;
    return true;
}
static bool nextDrawOrderedProof(const TileZone *before,const TileZone *after,int32_t selected,int32_t consumed) {
    if(selected<0||selected>=before->count||consumed<0||consumed>before->count||
       after->count!=before->count-consumed)return false;
    for(int32_t i=0;i<after->count;++i)
        if(!sameTileRow(after->rows[i],expectedNextDrawRow(before,selected,i+consumed)))return false;
    return true;
}
#endif
