#define _DEFAULT_SOURCE 1
#include <assert.h>
#include <stddef.h>
#include <stdio.h>
#include "MahjongReadyDraw.h"

static bool parse(const char *wire,TileRequest *req) {
    MGTMailboxRequest packet={1,(const unsigned char *)wire,strlen(wire)};
    return parseTile(&packet,req);
}
int main(void) {
    for(int32_t i=1;i<=3;++i)for(int32_t n=1;n<=9;++n)assert(tileFaceCode(i,n,0,0)==(i-1)*9+n);
    for(int32_t i=1;i<=4;++i)assert(tileFaceCode(0,0,i,0)==27+i);
    for(int32_t i=1;i<=3;++i)assert(tileFaceCode(0,0,0,i)==31+i);
    assert(!tileFaceCode(4,1,0,0)&&!tileFaceCode(1,5,1,0)&&!tileFaceCode(0,0,5,0));
    const char *owner="0123456789abcdef0123456789abcdef";
    char wire[128];TileRequest req;
    snprintf(wire,sizeof(wire),"remove_deck_tile:%s:7:1:0:12:0",owner);
    assert(parse(wire,&req)&&req.operation==TILE_REMOVE_DECK&&req.index==1&&req.face==12);
    // Same catalog payload can occur twice in the wall, but version/index is
    // an exact occurrence, not an instruction to remove all matching faces.
    Object *a=(Object *)(uintptr_t)1,*b=(Object *)(uintptr_t)2,*c=(Object *)(uintptr_t)3;
    TileRow beforeRows[]={{.physical=a,.payload=a,.instance=0,.face=1},{.physical=b,.payload=b,.instance=0,.face=12},{.physical=b,.payload=b,.instance=0,.face=12},{.physical=c,.payload=c,.instance=0,.face=34}};
    TileRow afterRows[]={{.physical=a,.payload=a,.instance=0,.face=1},{.physical=b,.payload=b,.instance=0,.face=12},{.physical=c,.payload=c,.instance=0,.face=34}};
    TileZone before={.present=true,.version=7,.rows=beforeRows,.count=4};
    TileZone after={.present=true,.version=8,.rows=afterRows,.count=3};
    assert(tileMutationProved(req,&before,&after));
    after.rows[1].face=9;assert(!tileMutationProved(req,&before,&after));after.rows[1].face=12;
    after.version=7;assert(!tileMutationProved(req,&before,&after));after.version=8;
    snprintf(wire,sizeof(wire),"add_deck_tile:%s:8:-1:0:0:34",owner);
    assert(parse(wire,&req)&&req.operation==TILE_ADD_DECK&&req.target==34);
    before=after;before.catalog[34]=c;
    TileRow added[]={{.physical=a,.payload=a,.instance=0,.face=1},{.physical=b,.payload=b,.instance=0,.face=12},{.physical=c,.payload=c,.instance=0,.face=34},{.physical=c,.payload=c,.instance=0,.face=34}};
    TileZone next={.present=true,.version=9,.rows=added,.count=4};
    assert(tileMutationProved(req,&before,&next));
    next.rows[0].payload=c;assert(!tileMutationProved(req,&before,&next));
    snprintf(wire,sizeof(wire),"replace_deck_tile:%s:8:1:0:12:34",owner);
    assert(parse(wire,&req)&&req.operation==TILE_REPLACE_DECK);
    TileRow replaced[]={{.physical=a,.payload=a,.instance=0,.face=1},{.physical=c,.payload=c,.instance=0,.face=34},{.physical=c,.payload=c,.instance=0,.face=34}};
    next=(TileZone){.present=true,.version=9,.rows=replaced,.count=3};
    assert(tileMutationProved(req,&before,&next));
    next.rows[0].physical=c;assert(!tileMutationProved(req,&before,&next));
    snprintf(wire,sizeof(wire),"replace_hand_tile:%s:9:0:123:1:34",owner);
    assert(parse(wire,&req)&&req.operation==TILE_REPLACE_HAND);
    TileRow hands[]={{.physical=a,.payload=a,.instance=123,.face=1},{.physical=b,.payload=b,.instance=456,.face=12}};
    TileRow edited[]={{.physical=a,.payload=c,.instance=123,.face=34},{.physical=b,.payload=b,.instance=456,.face=12}};
    before=(TileZone){.present=true,.attachmentsObserved=true,.version=9,.rows=hands,.count=2};before.catalog[34]=c;
    after=(TileZone){.present=true,.attachmentsObserved=true,.version=9,.rows=edited,.count=2};
    assert(tileMutationProved(req,&before,&after));
    after.attachmentsObserved=false;assert(!tileMutationProved(req,&before,&after));after.attachmentsObserved=true;
    edited[0].payload=b;assert(!tileMutationProved(req,&before,&after));edited[0].payload=c;
    edited[0].spirit=c;edited[0].spiritID=10014;assert(!tileMutationProved(req,&before,&after));
    edited[0].spirit=NULL;edited[0].spiritID=0;
    edited[0].variant=b;edited[0].variantID=1;assert(!tileMutationProved(req,&before,&after));
    edited[0].variant=NULL;edited[0].variantID=0;
    edited[0].physical=c;assert(!tileMutationProved(req,&before,&after));
    int32_t actual=-1;bool has=true;
    // Stale capability is refused before any managed API is invoked.
    assert(executeTile(req,&actual,&has)==TILE_NOT_STARTED&&!has);
    assert(!parse("remove_deck_tile:0123456789abcdef0123456789abcdef:7:-1:0:12:0",&req));
    assert(!parse("add_deck_tile:0123456789abcdef0123456789abcdef:7:-1:0:0:35",&req));
    snprintf(wire,sizeof(wire),"set_hand_tile_spirit:%s:4:0:123:1:10014",owner);
    assert(parse(wire,&req)&&req.operation==TILE_HAND_SPIRIT&&req.target==10014);
    before.rows=hands;before.count=2;before.version=4;before.attachmentsAvailable=true;
    before.attachmentCount=1;before.attachments[0]=(TileAttachment){c,10014,1};
    TileRow attached[]={hands[0],hands[1]};attached[0].spirit=c;attached[0].spiritID=10014;
    after=before;after.rows=attached;
    assert(tileMutationProved(req,&before,&after));
    attached[1].variant=c;attached[1].variantID=1;
    assert(!tileMutationProved(req,&before,&after));
    snprintf(wire,sizeof(wire),"add_hand_tile:%s:4:-1:0:0:34",owner);
    assert(parse(wire,&req)&&req.operation==TILE_ADD_HAND);
    before=(TileZone){.present=true,.attachmentsObserved=true,.version=4,.rows=hands,.count=2};before.catalog[34]=c;
    TileRow larger[]={hands[1],{.physical=c,.payload=c,.instance=789,.face=34},hands[0]};
    after=(TileZone){.present=true,.attachmentsObserved=true,.version=5,.rows=larger,.count=3};
    assert(tileMutationProved(req,&before,&after));
    larger[1].instance=123;assert(!tileMutationProved(req,&before,&after));larger[1].instance=789;
    snprintf(wire,sizeof(wire),"remove_hand_tile:%s:5:0:456:12:0",owner);
    assert(parse(wire,&req)&&req.operation==TILE_REMOVE_HAND&&removeTileOperation(req.operation));
    before=after;TileRow smaller[]={larger[2],larger[1]};
    after.rows=smaller;after.count=2;after.version=6;
    assert(tileMutationProved(req,&before,&after));
    smaller[0]=larger[0];assert(!tileMutationProved(req,&before,&after));
    assert(nextDrawPlayerCaller(0x39c3eb8)&&nextDrawPlayerCaller(0x3a07cd0));
    assert(!nextDrawPlayerCaller(0x3cf530c)&&!nextDrawPlayerCaller(0x3cff2bc)&&!nextDrawPlayerCaller(0x3d0d45c));
    TileRow distinct[]={beforeRows[0],beforeRows[1],beforeRows[2],beforeRows[3]};distinct[2].face=23;
    before=(TileZone){.rows=distinct,.count=4,.version=7};
    assert(nextDrawIndex(&before,12)==1&&nextDrawIndex(&before,34)==3&&nextDrawIndex(&before,33)==-1);
    TileRow reversed[]={distinct[3],distinct[2],distinct[1],distinct[0]};
    after=(TileZone){.rows=reversed,.count=4,.version=8};
    assert(nextDrawFirstReverseProof(&before,&after,3));
    assert(!nextDrawOrderedProof(&before,&after,3,0));
    TileRow stable[]={distinct[3],distinct[0],distinct[1],distinct[2]};
    after.rows=stable;after.version=9;
    assert(nextDrawOrderedProof(&before,&after,3,0));
    after.rows=stable+2;after.count=2;
    assert(nextDrawOrderedProof(&before,&after,3,2));
    stable[2].face=3;assert(!nextDrawOrderedProof(&before,&after,3,2));
    ReadyTile ready=readyTileIdentity(hands[0]);
    assert(sameReadyTile(ready,readyTileIdentity(hands[0])));
    TileRow changedHand=hands[0];changedHand.spiritID=10014;
    assert(!sameReadyTile(ready,readyTileIdentity(changedHand)));
    changedHand=hands[0];changedHand.face=34;
    assert(!sameReadyTile(ready,readyTileIdentity(changedHand)));
    puts("demonic_mahjong_tile_state_ok");
}
