#ifndef MGT_MAHJONG_TILES_H
#define MGT_MAHJONG_TILES_H
#include "MahjongMatch.h"
#include "MahjongTileFaces.h"
#include "MailboxProtocol.h"
#include <errno.h>

enum { TILE_HAND, TILE_DECK, TILE_ZONE_COUNT, TILE_FACE_COUNT=34, TILE_MAX_ROWS=512, TILE_MAX_ATTACHMENTS=64 };
typedef struct {
    Class *type;
    Field *reference,*size,*version;
    const Method *item,*count,*setItem;
} TileList;
typedef struct {
    Object *physical,*payload;
    int32_t instance,face;
    Object *variant,*spirit;
    int32_t variantID,spiritID;
} TileRow;
typedef struct { Object *payload; int32_t id,type; } TileAttachment;
typedef struct {
    bool present,writable,replaceAvailable,attachmentsObserved,attachmentsAvailable,addHandAvailable,removeHandAvailable;
    int32_t version,count;
    MatchOwner owner;
    TileRow *rows;
    Object *catalog[TILE_FACE_COUNT+1];
    TileAttachment attachments[TILE_MAX_ATTACHMENTS];
    int32_t attachmentCount;
} TileZone;
typedef struct { TileZone rows[TILE_ZONE_COUNT]; } MahjongTileObservation;
static struct {
    Class *deck,*display,*payload,*catalog,*face;
    Class *attachment,*attachmentCatalog,*playerBind,*handCountArray,*gameObject;
    Field *sceneDeck,*playerDeck,*handDeck,*handPlayer,*deckCatalog,*handCatalog,*swapDeck,*swapPlayer,*swapFetching;
    Field *faceField,*suit,*number,*wind,*dragon,*displayPayload,*displayPlayer,*playable,*pendingHu,*pendingSplit;
    Field *playerBindings,*handBindings,*attachmentList,*attachmentType,*attachmentID,*displayVariant,*displaySpirit;
    const Method *catalogCount,*catalogItem,*replaceHand,*removeDeck,*addDeck;
    const Method *attachmentCount,*attachmentItem,*bindAttachment,*refreshVariant,*refreshSpirit;
    Field *validHandCounts;
    const Method *createHand,*addHand,*removeHand,*handListConstructor,*handListAdd,*sortHand,*refreshHand,*getGameObject,*destroyGameObject;
    TileList list[TILE_ZONE_COUNT];
    MatchBinding binding[TILE_ZONE_COUNT];
} tileAPI;

static Field *tileEnumField(Class *owner,const char *name) {
    Field *f=managed.class_get_field_from_name(owner,name);
    Class *type=f?managed.class_from_type(managed.field_get_type(f)):NULL;
    return type&&managed.class_is_enum(type)&&exactType(managed.class_enum_basetype(type),api.integer)&&
        typedField(owner,name,type,false)==f?f:NULL;
}
static TileList bindTileList(Class *container,const char *name,Class *element) {
    TileList list={0};
    Field *ref=managed.class_get_field_from_name(container,name);
    Class *type=ref?managed.class_from_type(managed.field_get_type(ref)):NULL;
    const char *simple=type?managed.class_get_name(type):NULL,*space=type?managed.class_get_namespace(type):NULL;
    if(!type||managed.class_is_valuetype(type)||typedField(container,name,type,false)!=ref||
        !simple||strcmp(simple,"List`1")||!space||strcmp(space,"System.Collections.Generic"))return list;
    list.reference=ref;list.type=type;
    list.size=typedField(type,"_size",api.integer,false);
    list.version=typedField(type,"_version",api.integer,false);
    list.item=signature(container,"get_Item",false,element,1,(Class *[]){api.integer});
    list.count=getter(container,"get_Count",false,api.integer);
    Class *empty=managed.class_from_name(coreImage,"System","Void");
    list.setItem=signature(type,"set_Item",false,empty,2,(Class *[]){api.integer,element});
    return list;
}
static void bindTileHandSize(const Image *core,Class *empty) {
    (void)core;
    const Image *unity=NULL,*tween=NULL,*task=NULL;
    size_t count=0;const Assembly **assemblies=managed.domain_get_assemblies(managed.domain_get(),&count);
    for(size_t i=0;assemblies&&i<count;++i) {
        const Image *img=managed.assembly_get_image(assemblies[i]);const char *name=img?managed.image_get_name(img):NULL;
        if(!name)continue;
        if(!strcmp(name,"UnityEngine.CoreModule.dll"))unity=img;
        else if(!strcmp(name,"DOTween.dll"))tween=img;
        else if(!strcmp(name,"UniTask.dll"))task=img;
    }
    Class *sequence=tween?managed.class_from_name(tween,"DG.Tweening","Tween"):NULL,
        *unitask=task?managed.class_from_name(task,"Cysharp.Threading.Tasks","UniTask"):NULL,
        *component=unity?managed.class_from_name(unity,"UnityEngine","Component"):NULL;
    tileAPI.gameObject=unity?managed.class_from_name(unity,"UnityEngine","GameObject"):NULL;
    Field *counts=managed.class_get_field_from_name(matchAPI.hand,"ValideHandPaiCount");
    Class *array=counts?managed.class_from_type(managed.field_get_type(counts)):NULL;
    if(array&&managed.class_get_rank(array)==1&&managed.class_get_element_class(array)==api.integer&&
       managed.array_element_size(array)==sizeof(int32_t)&&typedField(matchAPI.hand,"ValideHandPaiCount",array,true)==counts) {
        tileAPI.handCountArray=array;tileAPI.validHandCounts=counts;
    }
    Class *list=tileAPI.list[TILE_HAND].type;
    tileAPI.createHand=signature(matchAPI.hand,"CreateExtraPaiMianDisplay",false,tileAPI.display,2,(Class *[]){tileAPI.payload,api.boolean});
    tileAPI.addHand=signature(matchAPI.hand,"AddPai",false,sequence,1,(Class *[]){list});
    tileAPI.handListConstructor=getter(list,".ctor",false,empty);
    tileAPI.handListAdd=signature(list,"Add",false,empty,1,(Class *[]){tileAPI.display});
    tileAPI.removeHand=signature(matchAPI.hand,"RemoveDisplay",false,empty,1,(Class *[]){tileAPI.display});
    tileAPI.sortHand=getter(matchAPI.hand,"SortBySaverIsHuaSeTween",false,sequence);
    tileAPI.refreshHand=getter(matchAPI.hand,"RefreshCheckTing",false,unitask);
    tileAPI.getGameObject=getter(component,"get_gameObject",false,tileAPI.gameObject);
    tileAPI.destroyGameObject=signature(api.unityObject,"Destroy",true,empty,1,(Class *[]){api.unityObject});
}
static void bindTiles(const Image *game,const Image *core) {
    if(!matchAPI.ready)return;
    tileAPI.deck=managed.class_from_name(game,"MaJiang.PlayMaJiang","AllPaiMianContainer");
    tileAPI.display=managed.class_from_name(game,"MaJiang.DataConstruct.MaJiang","PaiMianDisplay");
    tileAPI.payload=managed.class_from_name(game,"MaJiang.DataConstruct.MaJiang","PaiMianPayload");
    tileAPI.catalog=managed.class_from_name(game,"MaJiang.DataConstruct.MaJiang","PaiMianPayloadList");
    tileAPI.face=managed.class_from_name(game,"MaJiang.DataConstruct.MaJiang","PaiMian");
    Class *empty=managed.class_from_name(core,"System","Void");
    if(!tileAPI.deck||!tileAPI.display||!tileAPI.payload||!tileAPI.catalog||!tileAPI.face||!empty||
        !managed.class_is_valuetype(tileAPI.face)||
        !managed.class_is_assignable_from(api.unityObject,tileAPI.deck)||
        !managed.class_is_assignable_from(api.unityObject,tileAPI.display))return;
    tileAPI.sceneDeck=typedField(matchAPI.scene,"allPaiMianContainer",tileAPI.deck,false);
    tileAPI.playerDeck=typedField(matchAPI.player,"_allPaiMian",tileAPI.deck,false);
    tileAPI.handDeck=typedField(matchAPI.hand,"_allPaiMian",tileAPI.deck,false);
    tileAPI.handPlayer=typedField(matchAPI.hand,"_playerManager",matchAPI.player,false);
    tileAPI.swapDeck=typedField(matchAPI.swap,"_allPaiMian",tileAPI.deck,false);
    tileAPI.swapPlayer=typedField(matchAPI.swap,"_playerManager",matchAPI.player,false);
    tileAPI.swapFetching=typedField(matchAPI.swap,"_swapFetchProcessing",api.boolean,false);
    tileAPI.deckCatalog=typedField(tileAPI.deck,"_paiMianPayloadList",tileAPI.catalog,false);
    tileAPI.handCatalog=typedField(matchAPI.hand,"_paiMianPayloadList",tileAPI.catalog,false);
    tileAPI.faceField=typedField(tileAPI.payload,"paiMian",tileAPI.face,false);
    tileAPI.suit=tileEnumField(tileAPI.face,"huaSe");
    tileAPI.number=typedField(tileAPI.face,"number",api.integer,false);
    tileAPI.wind=tileEnumField(tileAPI.face,"feng");
    tileAPI.dragon=tileEnumField(tileAPI.face,"jian");
    tileAPI.displayPayload=typedField(tileAPI.display,"<PaiMianPayload>k__BackingField",tileAPI.payload,false);
    tileAPI.displayPlayer=typedField(tileAPI.display,"<IsPlayerPai>k__BackingField",api.boolean,false);
    tileAPI.playable=typedField(matchAPI.hand,"_playable",api.boolean,false);
    tileAPI.pendingHu=typedField(matchAPI.hand,"_pendingCheckHuWork",api.boolean,false);
    tileAPI.pendingSplit=typedField(matchAPI.hand,"_pendingSplitWork",api.boolean,false);
    tileAPI.catalogCount=getter(tileAPI.catalog,"get_Count",false,api.integer);
    tileAPI.catalogItem=signature(tileAPI.catalog,"get_Item",false,tileAPI.payload,1,(Class *[]){api.integer});
    tileAPI.list[TILE_HAND]=bindTileList(matchAPI.hand,"_paiMianDisplays",tileAPI.display);
    tileAPI.list[TILE_DECK]=bindTileList(tileAPI.deck,"_sharedPaiMianPayloads",tileAPI.payload);
    tileAPI.replaceHand=signature(matchAPI.hand,"ChangeBindPayload",false,empty,2,(Class *[]){tileAPI.display,tileAPI.face});
    tileAPI.removeDeck=signature(tileAPI.deck,"RemoveAndGet",false,tileAPI.payload,1,(Class *[]){api.integer});
    tileAPI.addDeck=signature(tileAPI.deck,"InsertBackEnd",false,empty,1,(Class *[]){tileAPI.payload});
    bindTileHandSize(core,empty);
    tileAPI.attachment=managed.class_from_name(game,"MaJiang.DataConstruct.BaoLingPai","BaoLingPayload");
    tileAPI.attachmentCatalog=managed.class_from_name(game,"MaJiang.DataConstruct.BaoLingPai","BaoLingPayloadList");
    tileAPI.playerBind=managed.class_from_name(game,"MaJiang.PlayMaJiang.Player","PlayerPaiMianBind");
    if(!tileAPI.attachment||!tileAPI.attachmentCatalog||!tileAPI.playerBind)return;
    tileAPI.playerBindings=typedField(matchAPI.player,"_playerPaiMianBind",tileAPI.playerBind,false);
    tileAPI.handBindings=typedField(matchAPI.hand,"_playerPaiMianBind",tileAPI.playerBind,false);
    tileAPI.attachmentList=typedField(tileAPI.playerBind,"_baoLingPrefabList",tileAPI.attachmentCatalog,false);
    tileAPI.attachmentType=tileEnumField(tileAPI.attachment,"baoLingType");
    tileAPI.attachmentID=tileEnumField(tileAPI.attachment,"id");
    tileAPI.displayVariant=typedField(tileAPI.display,"<BaoPaiPayload>k__BackingField",tileAPI.attachment,false);
    tileAPI.displaySpirit=typedField(tileAPI.display,"<PaiLingPayload>k__BackingField",tileAPI.attachment,false);
    tileAPI.attachmentCount=getter(tileAPI.attachmentCatalog,"get_Count",false,api.integer);
    tileAPI.attachmentItem=signature(tileAPI.attachmentCatalog,"get_Item",false,tileAPI.attachment,1,(Class *[]){api.integer});
    tileAPI.bindAttachment=signature(tileAPI.display,"BindBaoPaiPaiLing",false,empty,3,
        (Class *[]){tileAPI.attachment,tileAPI.attachment,api.integer});
    tileAPI.refreshVariant=getter(tileAPI.display,"RefreshBaoAppearance",false,empty);
    tileAPI.refreshSpirit=getter(tileAPI.display,"RefreshLingAppearance",false,empty);
}
static void clearTileBinding(void) {
    for(size_t i=0;i<TILE_ZONE_COUNT;++i)clearMatchBinding(&tileAPI.binding[i]);
}
static int32_t payloadFace(Object *payload) {
    if(!isObject(payload,tileAPI.payload)||!tileAPI.faceField||!tileAPI.suit||!tileAPI.number||!tileAPI.wind||!tileAPI.dragon)return 0;
    Object *box=managed.field_get_value_object(tileAPI.faceField,payload);
    if(!isObject(box,tileAPI.face))return 0;
    int32_t suit,number,wind,dragon;
    managed.field_get_value(box,tileAPI.suit,&suit);
    managed.field_get_value(box,tileAPI.number,&number);
    managed.field_get_value(box,tileAPI.wind,&wind);
    managed.field_get_value(box,tileAPI.dragon,&dragon);
    return tileFaceCode(suit,number,wind,dragon);
}
static bool tileFlag(Object *owner,Field *field,bool expected) {
    if(!owner||!field)return false;
    uint8_t flag;
    managed.field_get_value(owner,field,&flag);
    return (flag!=0)==expected;
}
static bool tileHandReady(Object *hand) {
    return tileFlag(hand,tileAPI.playable,true)&&tileFlag(hand,tileAPI.pendingHu,false)&&tileFlag(hand,tileAPI.pendingSplit,false);
}
static bool nativeLegalHandCount(int32_t count) {
    Object *array;
    if(count<1||!tileAPI.validHandCounts||
       !staticObject(matchAPI.hand,tileAPI.validHandCounts,tileAPI.handCountArray,&array)||!array)return false;
    uint32_t length=managed.array_length(array),bytes=managed.array_get_byte_length(array),header=managed.array_object_header_size();
    if(!length||length>32||bytes!=length*sizeof(int32_t)||header<sizeof(void *)*2)return false;
    for(uint32_t i=0;i<length;++i) {
        int32_t valid;
        memcpy(&valid,(const unsigned char *)array+header+i*sizeof(valid),sizeof(valid));
        // Native Hu counts and their immediately preceding waiting hands.
        if(valid>0&&(count==valid||count==valid-1))return true;
    }
    return false;
}
static bool tileDeckReady(Object *player,Object *deck,Object *hand) {
    Object *swap=matchChild(player,matchAPI.playerSwap,matchAPI.swap,NULL);
    return tileHandReady(hand)&&swap&&matchCurrentField(swap,tileAPI.swapDeck,tileAPI.deck,deck)&&
        matchCurrentField(swap,tileAPI.swapPlayer,matchAPI.player,player)&&tileFlag(swap,tileAPI.swapFetching,false);
}
static bool readTileCatalog(Object *catalog,Object *out[TILE_FACE_COUNT+1]) {
    int32_t count;
    if(!readInt(tileAPI.catalogCount,catalog,&count)||count<1||count>128)return false;
    bool duplicated[TILE_FACE_COUNT+1]={0};
    for(int32_t i=0;i<count;++i) {
        Object *payload;
        if(!callChecked(tileAPI.catalogItem,catalog,(void *[]){&i},&payload))return false;
        int32_t face=payloadFace(payload);
        if(!face||duplicated[face])continue;
        if(out[face]&&out[face]!=payload) {
            // Omit only a genuinely ambiguous catalog face. All other exact
            // faces, and ordered removal, remain independently available.
            duplicated[face]=true;out[face]=NULL;
        } else out[face]=payload;
    }
    return true;
}
static bool tileAttachmentInfo(Object *payload,int32_t *id,int32_t *type) {
    if(!payload){*id=0;*type=0;return true;}
    if(!isObject(payload,tileAPI.attachment)||!tileAPI.attachmentID||!tileAPI.attachmentType)return false;
    managed.field_get_value(payload,tileAPI.attachmentID,id);
    managed.field_get_value(payload,tileAPI.attachmentType,type);
    return *id>=0&&*type>=0&&*type<=2;
}
static bool tileAttachmentRoot(Object *player,Object *hand,Object **binding,Object **catalog) {
    return tileAPI.displayVariant&&tileAPI.displaySpirit&&
        objectField(player,tileAPI.playerBindings,tileAPI.playerBind,binding)&&*binding&&
        matchCurrentField(hand,tileAPI.handBindings,tileAPI.playerBind,*binding)&&
        objectField(*binding,tileAPI.attachmentList,tileAPI.attachmentCatalog,catalog)&&*catalog;
}
static bool readTileAttachmentCatalog(Object *catalog,TileZone *zone) {
    int32_t count;
    if(!readInt(tileAPI.attachmentCount,catalog,&count)||count<0||count>TILE_MAX_ATTACHMENTS)return false;
    for(int32_t i=0;i<count;++i) {
        TileAttachment row={0};
        if(!callChecked(tileAPI.attachmentItem,catalog,(void *[]){&i},&row.payload)||
           !tileAttachmentInfo(row.payload,&row.id,&row.type))return false;
        if(!row.id)continue;
        bool ambiguous=false;
        for(int32_t j=0;j<zone->attachmentCount;++j)
            if(zone->attachments[j].id==row.id){zone->attachments[j].payload=NULL;ambiguous=true;break;}
        if(!ambiguous)zone->attachments[zone->attachmentCount++]=row;
    }
    int32_t kept=0;
    for(int32_t i=0;i<zone->attachmentCount;++i)
        if(zone->attachments[i].payload)zone->attachments[kept++]=zone->attachments[i];
    zone->attachmentCount=kept;
    return kept>0;
}
static bool readTileAttachmentRow(TileRow *row) {
    int32_t type;
    return objectField(row->physical,tileAPI.displayVariant,tileAPI.attachment,&row->variant)&&
        tileAttachmentInfo(row->variant,&row->variantID,&type)&&(!row->variant||type==0)&&
        objectField(row->physical,tileAPI.displaySpirit,tileAPI.attachment,&row->spirit)&&
        tileAttachmentInfo(row->spirit,&row->spiritID,&type)&&(!row->spirit||type!=0);
}
static const TileAttachment *tileFindAttachment(const TileZone *zone,int32_t id,bool spirit) {
    for(int32_t i=0;i<zone->attachmentCount;++i)
        if(zone->attachments[i].id==id&&(zone->attachments[i].type!=0)==spirit)return &zone->attachments[i];
    return NULL;
}
static bool tileReadRoot(Object **scene,Object **player,Object **hand,Object **deck,Object **catalog,int32_t *seed) {
    int32_t id=0;
    Object *other;
    if(!tileAPI.deck||!tileAPI.display||!tileAPI.catalog||
        !staticObject(matchAPI.scene,matchAPI.instance,matchAPI.scene,scene)||
        unityIdentity(*scene,matchAPI.scene,&id)!=OWNER_PRESENT||!tileFlag(*scene,matchAPI.roundEnded,false))return false;
    MatchInt battle=matchReadInt(*scene,matchAPI.battleSeed);
    if(!battle.present)return false;
    *seed=battle.value;
    *player=matchChild(*scene,matchAPI.scenePlayer,matchAPI.player,NULL);
    *deck=matchChild(*scene,tileAPI.sceneDeck,tileAPI.deck,NULL);
    *hand=matchChild(*player,matchAPI.playerHand,matchAPI.hand,NULL);
    return *player&&*deck&&*hand&&
        matchCurrentField(*player,tileAPI.playerDeck,tileAPI.deck,*deck)&&
        matchCurrentField(*hand,tileAPI.handDeck,tileAPI.deck,*deck)&&
        matchCurrentField(*hand,tileAPI.handPlayer,matchAPI.player,*player)&&
        objectField(*deck,tileAPI.deckCatalog,tileAPI.catalog,catalog)&&*catalog&&
        objectField(*hand,tileAPI.handCatalog,tileAPI.catalog,&other)&&other==*catalog;
}
static void disposeTileZone(TileZone *zone) {
    free(zone->rows);*zone=(TileZone){0};
}
static bool readTileZone(unsigned kind,TileZone *zone) {
    *zone=(TileZone){0};
    Object *scene,*player,*hand,*deck,*catalog,*manager,*saver,*gameSaver,*list;
    int32_t seed,slot;
    if(kind>=TILE_ZONE_COUNT||!currentNativeSave(&manager,&saver,&gameSaver,&slot)||
        !tileReadRoot(&scene,&player,&hand,&deck,&catalog,&seed))return false;
    Object *container=kind==TILE_HAND?hand:deck;
    Object *attachmentBinding=NULL,*attachmentCatalog=NULL;
    bool attachmentRoot=kind==TILE_HAND&&tileAttachmentRoot(player,hand,&attachmentBinding,&attachmentCatalog);
    bool attachmentRows=kind==TILE_HAND&&tileAPI.displayVariant&&tileAPI.displaySpirit;
    bool attachmentChoices=attachmentRoot&&readTileAttachmentCatalog(attachmentCatalog,zone);
    TileList binding=tileAPI.list[kind];
    if(!binding.reference||!binding.size||!binding.version||!binding.item||!binding.count||
        !objectField(container,binding.reference,binding.type,&list)||!list||
        !readTileCatalog(catalog,zone->catalog))return false;
    MatchInt count=matchReadInt(list,binding.size),version=matchReadInt(list,binding.version);
    int32_t nativeCount;
    if(!count.present||count.value<0||count.value>TILE_MAX_ROWS||!version.present||
        !readInt(binding.count,container,&nativeCount)||nativeCount!=count.value)return false;
    if(count.value&&!(zone->rows=calloc((size_t)count.value,sizeof(TileRow))))return false;
    zone->count=count.value;zone->version=version.value;
    for(int32_t i=0;i<count.value;++i) {
        TileRow *r=&zone->rows[i];
        if(!callChecked(binding.item,container,(void *[]){&i},&r->physical)||!r->physical)goto invalid;
        if(kind==TILE_HAND) {
            if(unityIdentity(r->physical,tileAPI.display,&r->instance)!=OWNER_PRESENT||
                !tileFlag(r->physical,tileAPI.displayPlayer,true)||
                !objectField(r->physical,tileAPI.displayPayload,tileAPI.payload,&r->payload)||!r->payload)goto invalid;
            for(int32_t j=0;j<i;++j)if(zone->rows[j].instance==r->instance)goto invalid;
            if(attachmentRows&&!readTileAttachmentRow(r))attachmentRows=false;
        } else r->payload=r->physical;
        if(!isObject(r->payload,tileAPI.payload))goto invalid;
        // Nonstandard faces remain opaque physical rows in the sequence.
        // They are not exposed as conventional selectable face numbers.
        r->face=payloadFace(r->payload);
    }
    Object *sceneNow,*playerNow,*handNow,*deckNow,*catalogNow;
    int32_t seedNow;
    if(!tileReadRoot(&sceneNow,&playerNow,&handNow,&deckNow,&catalogNow,&seedNow)||sceneNow!=scene||playerNow!=player||
        handNow!=hand||deckNow!=deck||catalogNow!=catalog||seedNow!=seed||
        !sameSave(manager,saver,gameSaver,slot)||!matchCurrentField(container,binding.reference,binding.type,list)||
        matchReadInt(list,binding.size).value!=count.value||matchReadInt(list,binding.version).value!=version.value)goto invalid;
    zone->owner=(MatchOwner){{scene,player,container,list,catalog,manager,saver,gameSaver},8,
        ((uint64_t)(uint32_t)seed<<32)|(uint32_t)slot};
    if(attachmentRoot) {
        Object *bindingNow=NULL,*catalogNowAttachment=NULL;
        if(!tileAttachmentRoot(player,hand,&bindingNow,&catalogNowAttachment)||
           bindingNow!=attachmentBinding||catalogNowAttachment!=attachmentCatalog)goto invalid;
        zone->owner.refs[8]=attachmentBinding;zone->owner.refs[9]=attachmentCatalog;zone->owner.count=10;
    }
    if(!attachmentRows) {
        for(int32_t i=0;i<zone->count;++i) {
            zone->rows[i].variant=zone->rows[i].spirit=NULL;
            zone->rows[i].variantID=zone->rows[i].spiritID=0;
        }
    }
    zone->attachmentsObserved=attachmentRows;
    zone->writable=kind==TILE_HAND?attachmentRows&&tileAPI.refreshHand&&tileHandReady(hand):
        tileAPI.removeDeck&&tileAPI.addDeck&&tileDeckReady(player,deck,hand);
    zone->replaceAvailable=zone->writable&&(kind==TILE_HAND?tileAPI.replaceHand!=NULL:binding.setItem!=NULL);
    if(!attachmentChoices)zone->attachmentCount=0;
    zone->attachmentsAvailable=attachmentRoot&&attachmentChoices&&zone->writable&&
        tileAPI.bindAttachment&&tileAPI.refreshVariant&&tileAPI.refreshSpirit;
    if(kind==TILE_HAND&&zone->writable&&tileAPI.refreshHand&&nativeLegalHandCount(zone->count)) {
        zone->addHandAvailable=tileAPI.createHand&&tileAPI.addHand&&tileAPI.handListConstructor&&tileAPI.handListAdd&&
            nativeLegalHandCount(zone->count+1);
        zone->removeHandAvailable=tileAPI.removeHand&&tileAPI.sortHand&&tileAPI.getGameObject&&tileAPI.destroyGameObject&&
            nativeLegalHandCount(zone->count-1);
    }
    zone->present=true;return true;
invalid:
    disposeTileZone(zone);return false;
}
static void observeTiles(MahjongTileObservation *out) {
    *out=(MahjongTileObservation){0};
    for(unsigned i=0;i<TILE_ZONE_COUNT;++i) {
        TileZone *z=&out->rows[i];
        if(!readTileZone(i,z)||!bindMatchOwner(&tileAPI.binding[i],z->owner))clearMatchBinding(&tileAPI.binding[i]);
    }
}
static int formatTileZone(unsigned kind,TileZone *z,char *text,size_t capacity) {
    if(!z->present)return snprintf(text,capacity,"null");
    const char *owner=tileAPI.binding[kind].token;
    char token[36]="null";if(owner[0])snprintf(token,sizeof(token),"\"%s\"",owner);
    bool available=z->writable;
    int n=snprintf(text,capacity,"{\"owner\":%s,\"version\":%d,\"writable\":%s,\"replaceAvailable\":%s,\"addHandAvailable\":%s,\"removeHandAvailable\":%s,\"faces\":[",
        token,z->version,available?"true":"false",z->replaceAvailable?"true":"false",
        z->addHandAvailable?"true":"false",z->removeHandAvailable?"true":"false");
    if(n<=0||(size_t)n>=capacity)return -1;
    size_t used=(size_t)n;bool first=true;
    for(int i=1;i<=TILE_FACE_COUNT;++i)if(z->catalog[i]) {
        n=snprintf(text+used,capacity-used,"%s%d",first?"":",",i);
        if(n<0||(size_t)n>=capacity-used)return -1;
        used+=(size_t)n;first=false;
    }
    n=snprintf(text+used,capacity-used,"],\"attachmentsAvailable\":%s,\"variants\":[",z->attachmentsAvailable?"true":"false");
    if(n<0||(size_t)n>=capacity-used)return -1;
    used+=(size_t)n;
    for(unsigned k=0;k<2;++k) {
        bool initial=true;
        for(int32_t i=0;i<z->attachmentCount;++i)if((z->attachments[i].type!=0)==(k!=0)) {
            n=snprintf(text+used,capacity-used,"%s%d",initial?"":",",z->attachments[i].id);
            if(n<0||(size_t)n>=capacity-used)return -1;
            used+=(size_t)n;initial=false;
        }
        n=snprintf(text+used,capacity-used,k==0?"],\"spirits\":[":"],\"rows\":[");
        if(n<0||(size_t)n>=capacity-used)return -1;
        used+=(size_t)n;
    }
    for(int32_t i=0;i<z->count;++i) {
        n=snprintf(text+used,capacity-used,"%s{\"instance\":%d,\"face\":%d,\"variant\":%d,\"spirit\":%d}",i?",":"",
            z->rows[i].instance,z->rows[i].face,z->rows[i].variantID,z->rows[i].spiritID);
        if(n<0||(size_t)n>=capacity-used)return -1;
        used+=(size_t)n;
    }
    n=snprintf(text+used,capacity-used,"]}");
    return n<0||(size_t)n>=capacity-used?-1:(int)used+n;
}
static int formatTiles(MahjongTileObservation *out,char *text,size_t capacity) {
    int n=snprintf(text,capacity,"{\"hand\":");if(n<=0||(size_t)n>=capacity)return -1;
    size_t used=(size_t)n;
    n=formatTileZone(TILE_HAND,&out->rows[TILE_HAND],text+used,capacity-used);if(n<0||(size_t)n>=capacity-used)return -1;
    used+=(size_t)n;
    n=snprintf(text+used,capacity-used,",\"deck\":");if(n<0||(size_t)n>=capacity-used)return -1;
    used+=(size_t)n;
    n=formatTileZone(TILE_DECK,&out->rows[TILE_DECK],text+used,capacity-used);if(n<0||(size_t)n>=capacity-used)return -1;
    used+=(size_t)n;
    n=snprintf(text+used,capacity-used,"}");return n<0||(size_t)n>=capacity-used?-1:(int)used+n;
}
static void disposeTiles(MahjongTileObservation *out) {
    for(size_t i=0;i<TILE_ZONE_COUNT;++i)disposeTileZone(&out->rows[i]);
}

typedef enum { TILE_REPLACE_HAND, TILE_REMOVE_DECK, TILE_ADD_DECK, TILE_REPLACE_DECK, TILE_HAND_SPIRIT, TILE_HAND_VARIANT, TILE_ADD_HAND, TILE_REMOVE_HAND } TileOperation;
static bool handTileOperation(TileOperation op) { return op==TILE_REPLACE_HAND||op==TILE_HAND_SPIRIT||op==TILE_HAND_VARIANT||op==TILE_ADD_HAND||op==TILE_REMOVE_HAND; }
static bool addTileOperation(TileOperation op) { return op==TILE_ADD_HAND||op==TILE_ADD_DECK; }
static bool removeTileOperation(TileOperation op) { return op==TILE_REMOVE_HAND||op==TILE_REMOVE_DECK; }
static bool attachmentTileOperation(TileOperation op) { return op==TILE_HAND_SPIRIT||op==TILE_HAND_VARIANT; }
typedef enum { TILE_NOT_STARTED, TILE_CONFIRMED, TILE_UNCONFIRMED } TileOutcome;
typedef struct {
    TileOperation operation;
    const char *command;
    char owner[33],selection[120];
    int32_t version,index,instance,face,target;
} TileRequest;

static bool parseTile(const MGTMailboxRequest *request,TileRequest *r) {
    static const char *const commands[]={"replace_hand_tile","remove_deck_tile","add_deck_tile","replace_deck_tile","set_hand_tile_spirit","set_hand_tile_variant","add_hand_tile","remove_hand_tile"};
    char text[128];if(request->length>=sizeof(text))return false;
    memcpy(text,request->source,request->length);text[request->length]=0;
    if(strlen(text)!=request->length)return false;
    char *owner=strchr(text,':');if(!owner||strlen(owner)<34)return false;
    *owner++=0;
    int kind=0;while(kind<8&&strcmp(text,commands[kind]))++kind;
    if(kind==8||owner[32]!=':')return false;
    for(size_t i=0;i<32;++i)if(!((owner[i]>='0'&&owner[i]<='9')||(owner[i]>='a'&&owner[i]<='f')))return false;
    memcpy(r->owner,owner,32);r->owner[32]=0;
    r->operation=(TileOperation)kind;r->command=commands[kind];
    char *rest=owner+33;if(strlen(rest)>=sizeof(r->selection))return false;
    strcpy(r->selection,rest);
    int32_t *parts[]={&r->version,&r->index,&r->instance,&r->face,&r->target};
    for(size_t i=0;i<5;++i) {
        char *end;errno=0;
        if(!*rest||(*rest!='-'&&(*rest<'0'||*rest>'9')))return false;
        long long v=strtoll(rest,&end,10);
        if(errno||v<INT32_MIN||v>INT32_MAX||(i==4?*end!=0:*end!=':'))return false;
        *parts[i]=(int32_t)v;rest=end+1;
    }
    return (addTileOperation(r->operation)?r->index==-1&&r->instance==0&&r->face==0:
        r->index>=0&&r->index<TILE_MAX_ROWS&&r->face>=1&&r->face<=TILE_FACE_COUNT&&
            (handTileOperation(r->operation)?r->instance!=0:r->instance==0))&&
        (removeTileOperation(r->operation)?r->target==0:attachmentTileOperation(r->operation)?r->target>=0:
            r->target>=1&&r->target<=TILE_FACE_COUNT);
}
static bool sameTileRow(TileRow a,TileRow b) {
    return a.physical==b.physical&&a.payload==b.payload&&a.face==b.face&&a.instance==b.instance&&
        a.variant==b.variant&&a.spirit==b.spirit&&a.variantID==b.variantID&&a.spiritID==b.spiritID;
}
static bool tileMutationProved(TileRequest req,const TileZone *before,const TileZone *after) {
    if(handTileOperation(req.operation)&&(!before->attachmentsObserved||!after->attachmentsObserved))return false;
    if(req.operation==TILE_ADD_HAND||req.operation==TILE_REMOVE_HAND) {
        bool add=req.operation==TILE_ADD_HAND;
        if(after->version==before->version||after->count!=before->count+(add?1:-1))return false;
        int32_t newIndex=-1;
        for(int32_t i=0;i<after->count;++i) {
            bool found=false;
            for(int32_t j=0;j<before->count;++j)if(add||j!=req.index) {
                if(sameTileRow(after->rows[i],before->rows[j])){found=true;break;}
            }
            if(!found) {
                if(!add||newIndex>=0||after->rows[i].payload!=before->catalog[req.target]||
                   after->rows[i].face!=req.target||!after->rows[i].instance)return false;
                for(int32_t j=0;j<before->count;++j)
                    if(before->rows[j].instance==after->rows[i].instance)return false;
                newIndex=i;
            }
        }
        return !add||newIndex>=0;
    }
    if(attachmentTileOperation(req.operation)) {
        if(!before->attachmentsAvailable||after->count!=before->count||after->version!=before->version)return false;
        for(int32_t i=0;i<before->count;++i) {
            TileRow expected=before->rows[i];
            if(i==req.index) {
                const TileAttachment *target=req.target?tileFindAttachment(before,req.target,req.operation==TILE_HAND_SPIRIT):NULL;
                if(req.target&&!target)return false;
                if(req.operation==TILE_HAND_SPIRIT){expected.spirit=target?target->payload:NULL;expected.spiritID=req.target;}
                else {expected.variant=target?target->payload:NULL;expected.variantID=req.target;}
            }
            if(!sameTileRow(expected,after->rows[i]))return false;
        }
        return true;
    }
    if(req.operation==TILE_REPLACE_HAND) {
        if(after->count!=before->count)return false;
        for(int32_t i=0;i<before->count;++i) {
            if(i==req.index) {
                TileRow expected=before->rows[i];
                expected.payload=before->catalog[req.target];expected.face=req.target;
                if(!expected.payload||expected.instance!=req.instance||!sameTileRow(expected,after->rows[i]))return false;
            } else if(!sameTileRow(before->rows[i],after->rows[i]))return false;
        }
        return true;
    }
    if(after->version==before->version)return false;
    if(req.operation==TILE_REMOVE_DECK) {
        if(after->count!=before->count-1)return false;
        for(int32_t i=0;i<before->count;++i)if(i!=req.index&&!sameTileRow(before->rows[i],after->rows[i<req.index?i:i-1]))return false;
        return true;
    }
    if(req.operation==TILE_REPLACE_DECK) {
        if(after->count!=before->count)return false;
        for(int32_t i=0;i<before->count;++i) {
            if(i==req.index) {
                if(after->rows[i].payload!=before->catalog[req.target]||after->rows[i].face!=req.target)return false;
            } else if(!sameTileRow(before->rows[i],after->rows[i]))return false;
        }
        return true;
    }
    if(after->count!=before->count+1||after->rows[before->count].payload!=before->catalog[req.target]||
        after->rows[before->count].face!=req.target)return false;
    for(int32_t i=0;i<before->count;++i)if(!sameTileRow(before->rows[i],after->rows[i]))return false;
    return true;
}
static TileOutcome executeTile(TileRequest request,int32_t *actual,bool *hasActual) {
    *hasActual=false;
    unsigned kind=handTileOperation(request.operation)?TILE_HAND:TILE_DECK;
    MatchBinding *binding=&tileAPI.binding[kind];
    if(strcmp(binding->token,request.owner))return TILE_NOT_STARTED;
    TileZone before={0},after={0};
    if(!readTileZone(kind,&before)||!sameMatchBinding(binding,before.owner)||!before.writable||before.version!=request.version)goto refused;
    if(!addTileOperation(request.operation)) {
        if(request.index<0||request.index>=before.count||before.rows[request.index].instance!=request.instance||
            before.rows[request.index].face!=request.face)goto refused;
    } else if(before.count>=TILE_MAX_ROWS)goto refused;
    Object *selected=addTileOperation(request.operation)?NULL:before.rows[request.index].physical,
        *container=before.owner.refs[2],*target=!attachmentTileOperation(request.operation)&&request.target?
        before.catalog[request.target]:NULL,*returned;
    bool called=false;
    if(request.operation==TILE_ADD_HAND) {
        if(!before.addHandAvailable||!target)goto refused;
        Object *list=managed.object_new(tileAPI.list[TILE_HAND].type),*created=NULL;
        uint8_t normalFetch=0;
        if(!list||!callChecked(tileAPI.handListConstructor,list,NULL,&returned))goto refused;
        called=callChecked(tileAPI.createHand,container,(void *[]){target,&normalFetch},&created)&&created&&
            isObject(created,tileAPI.display)&&callChecked(tileAPI.handListAdd,list,(void *[]){created},&returned)&&
            callChecked(tileAPI.addHand,container,(void *[]){list},&returned)&&callChecked(tileAPI.refreshHand,container,NULL,&returned);
    } else if(request.operation==TILE_REMOVE_HAND) {
        if(!before.removeHandAvailable)goto refused;
        Object *gameObject;
        if(!callChecked(tileAPI.getGameObject,selected,NULL,&gameObject)||!isObject(gameObject,tileAPI.gameObject))goto refused;
        called=callChecked(tileAPI.removeHand,container,(void *[]){selected},&returned)&&
            callChecked(tileAPI.destroyGameObject,NULL,(void *[]){gameObject},&returned)&&
            callChecked(tileAPI.sortHand,container,NULL,&returned)&&callChecked(tileAPI.refreshHand,container,NULL,&returned);
    } else if(attachmentTileOperation(request.operation)) {
        bool spirit=request.operation==TILE_HAND_SPIRIT;
        const TileAttachment *att=request.target?tileFindAttachment(&before,request.target,spirit):NULL;
        if(!before.attachmentsAvailable||(request.target&&!att))goto refused;
        TileRow row=before.rows[request.index];
        Object *desired=att?att->payload:NULL;
        if((spirit?row.spirit:row.variant)==desired) {
            *actual=request.target;*hasActual=true;disposeTileZone(&before);return TILE_CONFIRMED;
        }
        int32_t layer=0; // installed BindBaoPaiPaiLing does not use its layer input
        called=callChecked(tileAPI.bindAttachment,selected,(void *[]){spirit?row.variant:desired,
            spirit?desired:row.spirit,&layer},&returned)&&
            callChecked(spirit?tileAPI.refreshSpirit:tileAPI.refreshVariant,selected,NULL,&returned)&&
            callChecked(tileAPI.refreshHand,container,NULL,&returned);
    } else if(request.operation==TILE_REPLACE_HAND) {
        if(!before.replaceAvailable||!target||!tileHandReady(container))goto refused;
        Object *box=managed.field_get_value_object(tileAPI.faceField,target);
        void *face=isObject(box,tileAPI.face)?managed.object_unbox(box):NULL;
        if(!face)goto refused;
        if(request.face==request.target) {
            *actual=request.target;*hasActual=true;disposeTileZone(&before);return TILE_CONFIRMED;
        }
        called=callChecked(tileAPI.replaceHand,container,(void *[]){selected,face},&returned)&&
            callChecked(tileAPI.refreshHand,container,NULL,&returned);
    } else if(request.operation==TILE_REMOVE_DECK) {
        if(!tileAPI.removeDeck)goto refused;
        called=callChecked(tileAPI.removeDeck,container,(void *[]){&request.index},&returned)&&returned==selected;
    } else if(request.operation==TILE_REPLACE_DECK) {
        const Method *setter=tileAPI.list[TILE_DECK].setItem;
        if(!before.replaceAvailable||!setter||!target)goto refused;
        if(selected==target) {
            *actual=request.target;*hasActual=true;disposeTileZone(&before);return TILE_CONFIRMED;
        }
        // The wall's ChangedEvent carries count/fullCount only. Count-neutral
        // replacement preserves both and updates the actual List generation.
        called=callChecked(setter,before.owner.refs[3],(void *[]){&request.index,target},&returned);
    } else {
        if(!tileAPI.addDeck||!target)goto refused;
        called=callChecked(tileAPI.addDeck,container,(void *[]){target},&returned);
    }
    if(readTileZone(kind,&after)&&sameMatchBinding(binding,after.owner)&&tileMutationProved(request,&before,&after)) {
        *actual=removeTileOperation(request.operation)?request.face:request.target;*hasActual=true;
    }
    disposeTileZone(&before);disposeTileZone(&after);
    return called&&*hasActual?TILE_CONFIRMED:TILE_UNCONFIRMED;
refused:
    disposeTileZone(&before);return TILE_NOT_STARTED;
}
#endif
