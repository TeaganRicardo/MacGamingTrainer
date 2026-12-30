#ifndef MGT_MAHJONG_DIFFICULTY_H
#define MGT_MAHJONG_DIFFICULTY_H
#include "MahjongProgression.h"

enum { DIFFICULTY_LIMIT = 128 };
static struct {
    Class *achievements, *info, *character, *manager, *list, *payload;
    Field *profileAchievements, *difficultyInfo, *highest, *highestCharacter, *guide, *instance, *payloadList;
    const Method *count, *item, *id, *update;
    bool ready;
} difficultyAPI;

static bool bindDifficulty(const Image *game, const Image *core) {
    (void)core;
    memset(&difficultyAPI, 0, sizeof(difficultyAPI));
    difficultyAPI.achievements = managed.class_from_name(game, "MaJiang", "AchievementsData");
    difficultyAPI.info = managed.class_from_name(game, "MaJiang", "DifficultyInfo");
    difficultyAPI.character = managed.class_from_name(game, "MaJiang.DataConstruct.Character", "CharacterID");
    difficultyAPI.manager = managed.class_from_name(game, "MaJiang.Difficulty", "DifficultyManager");
    difficultyAPI.list = managed.class_from_name(game, "MaJiang.DataConstruct.Difficulty", "DifficultyPayloadList");
    difficultyAPI.payload = managed.class_from_name(game, "MaJiang.DataConstruct.Difficulty", "DifficultyPayload");
    if (!difficultyAPI.character || !managed.class_is_enum(difficultyAPI.character) ||
        !exactType(managed.class_enum_basetype(difficultyAPI.character), api.integer)) return false;
    difficultyAPI.profileAchievements = typedField(api.account, "achievements", difficultyAPI.achievements, false);
    difficultyAPI.difficultyInfo = typedField(difficultyAPI.achievements, "_difficultyInfo", difficultyAPI.info, false);
    difficultyAPI.highest = typedField(difficultyAPI.info, "highestDifficulty", api.integer, false);
    difficultyAPI.highestCharacter = typedField(difficultyAPI.info, "highestDifficulty_Character", difficultyAPI.character, false);
    difficultyAPI.guide = typedField(api.saver, "_isGameGuide", api.boolean, false);
    difficultyAPI.instance = typedField(difficultyAPI.manager, "<Instance>k__BackingField", difficultyAPI.manager, true);
    difficultyAPI.payloadList = typedField(difficultyAPI.manager, "difficultyPayloadList", difficultyAPI.list, false);
    difficultyAPI.count = getter(difficultyAPI.list, "get_Count", false, api.integer);
    difficultyAPI.item = signature(difficultyAPI.list, "get_Item", false, difficultyAPI.payload, 1, (Class *[]){api.integer});
    difficultyAPI.id = getter(difficultyAPI.payload, "get_ID", false, api.integer);
    difficultyAPI.update = signature(progression.handle, "UpdateDifficultyInfo", false, api.boolean, 2,
        (Class *[]){api.integer, difficultyAPI.character});
    return difficultyAPI.ready = difficultyAPI.profileAchievements && difficultyAPI.difficultyInfo &&
        difficultyAPI.highest && difficultyAPI.highestCharacter && difficultyAPI.guide && difficultyAPI.instance &&
        difficultyAPI.payloadList && difficultyAPI.count && difficultyAPI.item && difficultyAPI.id && difficultyAPI.update;
}

typedef struct {
    Object *info, *manager, *list;
    int32_t count, highest, character;
} DifficultyStatus;

static int32_t difficultyEnabled(DifficultyStatus s) {
    return s.highest >= s.count - 2 ? s.count - 1 : s.highest + 1;
}
static bool readDifficulty(MahjongLiveProfile p, Object *handle, DifficultyStatus *out) {
    Object *achievements;
    uint8_t guide = 0;
    if (!difficultyAPI.ready || !handle || !profileCurrent(p, handle)) return false;
    managed.field_get_value(p.saver, difficultyAPI.guide, &guide);
    // The actual pre-war UI gates all additional choices during the tutorial.
    if (guide || !objectField(p.account, difficultyAPI.profileAchievements, difficultyAPI.achievements, &achievements) ||
        !objectField(achievements, difficultyAPI.difficultyInfo, difficultyAPI.info, &out->info) || !out->info ||
        !staticObject(difficultyAPI.manager, difficultyAPI.instance, difficultyAPI.manager, &out->manager) || !out->manager ||
        !objectField(out->manager, difficultyAPI.payloadList, difficultyAPI.list, &out->list) ||
        !out->list || !readInt(difficultyAPI.count, out->list, &out->count) ||
        out->count <= 0 || out->count > DIFFICULTY_LIMIT) return false;
    managed.field_get_value(out->info, difficultyAPI.highest, &out->highest);
    managed.field_get_value(out->info, difficultyAPI.highestCharacter, &out->character);
    if (out->highest < -1) return false;
    // The game selector is a native list index. Verify actual payload IDs;
    // the list length alone never licenses an invented choice.
    for (int32_t i=0; i<out->count; ++i) {
        int32_t index=i, id; Object *payload;
        if (!callChecked(difficultyAPI.item, out->list, (void *[]){&index}, &payload) ||
            !isObject(payload, difficultyAPI.payload) || !readInt(difficultyAPI.id, payload, &id) || id != i)
            return false;
    }
    return profileCurrent(p, handle);
}
static int formatDifficultyStatus(MahjongObservation o, MahjongLiveProfile p, char *text, size_t size) {
    DifficultyStatus status={0};
    if (!readDifficulty(p, profileHandle(o), &status)) return -1;
    int n=snprintf(text,size,"{\"count\":%d,\"highest\":%d,\"enabled\":%d}",
        status.count,status.highest,difficultyEnabled(status));
    return n>=0&&(size_t)n<size?n:-1;
}

typedef struct {char owner[33]; int32_t requested, count;} DifficultyRequest;
static bool parseDifficulty(const MGTMailboxRequest *packet, DifficultyRequest *out) {
    const char prefix[]="difficulty:";
    const size_t offset=sizeof(prefix)-1;
    if (packet->length <= offset+34 || packet->length >= 96 || memcmp(packet->source,prefix,offset)) return false;
    char text[96]; memcpy(text,packet->source,packet->length);text[packet->length]=0;
    if (strlen(text)!=packet->length || text[offset+32]!=':') return false;
    for (size_t i=offset;i<offset+32;++i) if (!((text[i]>='0'&&text[i]<='9')||(text[i]>='a'&&text[i]<='f'))) return false;
    char *values=text+offset+33,*sep=strchr(values,':');
    if (!sep || strchr(sep+1,':')) return false;
    *sep=0;
    char *end;long target=strtol(values,&end,10);
    if (*end || end==values || target<0 || target>=DIFFICULTY_LIMIT) return false;
    long count=strtol(sep+1,&end,10);
    if (*end || end==sep+1 || count<=target || count>DIFFICULTY_LIMIT) return false;
    char canonical[32];snprintf(canonical,sizeof(canonical),"%ld:%ld",target,count);*sep=':';
    if (strcmp(values,canonical)) return false;
    memcpy(out->owner,text+offset,32);out->owner[32]=0;out->requested=(int32_t)target;out->count=(int32_t)count;return true;
}
static CurrencyOutcome executeDifficulty(DifficultyRequest req,int32_t *actual,bool *hasActual) {
    *hasActual=false;
    MahjongObservation o={0};MahjongLiveProfile p={0};
    DifficultyStatus before={0},after={0};
    if (strcmp(profileBinding.token,req.owner)||!observeMahjong(&o,&p)) return CURRENCY_NOT_STARTED;
    Object *handle=profileHandle(o);
    if (!readDifficulty(p,handle,&before)||before.count!=req.count||req.requested>=before.count)
        return CURRENCY_NOT_STARTED;
    if (difficultyEnabled(before)>=req.requested) {
        *actual=difficultyEnabled(before);*hasActual=true;return CURRENCY_CONFIRMED;
    }
    // This exact native method raises the global difficulty unlock threshold and
    // enters the ordinary game save path; preserve the historic character ID.
    // It never fabricates a particular character's completed difficulty record.
    int32_t desired=req.requested-1,character=before.character;
    Object *result;
    bool invoked=callChecked(difficultyAPI.update,handle,(void *[]){&desired,&character},&result);
    if (!invoked || !isObject(result,api.boolean) || !managed.object_unbox(result) ||
        !*(uint8_t *)managed.object_unbox(result)) return CURRENCY_UNCONFIRMED;
    if (!readDifficulty(p,handle,&after)||after.info!=before.info||after.manager!=before.manager||
        after.list!=before.list||after.count!=before.count||after.character!=before.character)
        return CURRENCY_UNCONFIRMED;
    *actual=difficultyEnabled(after);*hasActual=true;
    return after.highest==desired&&*actual>=req.requested ? CURRENCY_CONFIRMED:CURRENCY_UNCONFIRMED;
}
#endif
