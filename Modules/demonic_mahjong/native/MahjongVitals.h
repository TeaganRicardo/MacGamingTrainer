#ifndef MGT_MAHJONG_VITALS_H
#define MGT_MAHJONG_VITALS_H
#include "MahjongMatchMutations.h"

static struct {
    bool ready;
    Class *pipeline, *soulAnimation;
    Field *scenePipeline, *playerPipeline, *pipelinePlayer, *pipelineHP, *pipelineSoul, *sceneHP;
    Field *savedMaxHealth, *animIsMax, *animTarget;
    const Method *changeHP, *changeHPMax, *saveHPMax, *addSoul, *setSoulMax, *lastSoulAnimation;
} vitalAPI;
static MatchBinding healthBinding, soulBinding;
static void clearVitalsBinding(void) {
    clearMatchBinding(&healthBinding);
    clearMatchBinding(&soulBinding);
}
static bool bindVitals(const Image *game, const Image *core) {
    vitalAPI.ready = false;
    if (!matchAPI.ready) return false;
    vitalAPI.pipeline = managed.class_from_name(game, "MaJiang.PlayMaJiang.Player", "PlayerPipeline");
    vitalAPI.soulAnimation = managed.class_from_name(game, "MaJiang.PlayMaJiang.DelayAnimation", "DelayAnimationSoul");
    Class *empty = managed.class_from_name(core, "System", "Void");
    if (!vitalAPI.pipeline || !managed.class_is_assignable_from(api.unityObject, vitalAPI.pipeline) || !empty) return false;
    vitalAPI.scenePipeline = typedField(matchAPI.scene, "playerPipeline", vitalAPI.pipeline, false);
    vitalAPI.playerPipeline = typedField(matchAPI.player, "<PlayerPipeline>k__BackingField", vitalAPI.pipeline, false);
    vitalAPI.pipelinePlayer = typedField(vitalAPI.pipeline, "_playerManager", matchAPI.player, false);
    vitalAPI.pipelineHP = typedField(vitalAPI.pipeline, "_playerHp", matchAPI.hp, false);
    vitalAPI.pipelineSoul = typedField(vitalAPI.pipeline, "_playerSoul", matchAPI.soul, false);
    vitalAPI.sceneHP = typedField(matchAPI.scene, "playerHp", matchAPI.hp, false);
    vitalAPI.savedMaxHealth = typedField(api.saver, "_hpMax", api.integer, false);
    vitalAPI.changeHP = signature(matchAPI.hp, "ChangedHp", false, empty, 1, (Class *[]){api.integer});
    vitalAPI.changeHPMax = signature(matchAPI.hp, "ChangedHpMax", false, empty, 1, (Class *[]){api.integer});
    vitalAPI.saveHPMax = signature(api.saver, "set_HpMax", false, empty, 1, (Class *[]){api.integer});
    vitalAPI.addSoul = signature(matchAPI.soul, "AddSoul", false, api.integer, 1, (Class *[]){api.integer});
    vitalAPI.setSoulMax = signature(matchAPI.soul, "SetMaxSoul", false, empty, 1, (Class *[]){api.integer});
    if (vitalAPI.soulAnimation && !managed.class_is_valuetype(vitalAPI.soulAnimation)) {
        vitalAPI.lastSoulAnimation = signature(matchAPI.soul, "GetLastAnim", false, vitalAPI.soulAnimation, 1,
            (Class *[]){api.boolean});
        vitalAPI.animIsMax = typedField(vitalAPI.soulAnimation, "IsMax", api.boolean, false);
        vitalAPI.animTarget = typedField(vitalAPI.soulAnimation, "ToValue", api.integer, false);
    }
    vitalAPI.ready = vitalAPI.scenePipeline && vitalAPI.playerPipeline && vitalAPI.pipelinePlayer;
    return vitalAPI.ready;
}

typedef struct {
    int32_t sceneInstance;
    MatchInt health, maxHealth, savedMaxHealth, soul, maxSoul, soulBase;
    MatchOwner healthOwner, soulOwner;
} VitalObservation;

static bool currentVitalSave(Object **manager, Object **saver, Object **gameSaver, int32_t *slot) {
    int32_t id = 0;
    if (!staticObject(api.manager, api.managerInstance, api.manager, manager) ||
        unityIdentity(*manager, api.manager, &id) != OWNER_PRESENT ||
        !objectField(*manager, api.managerSaver, api.saver, saver) || !*saver ||
        !objectField(*manager, api.managerGameSaver, api.gameSaver, gameSaver) || !*gameSaver ||
        !api.gameSaverSlot) return false;
    managed.field_get_value(*gameSaver, api.gameSaverSlot, slot);
    return *slot >= 0 && sameSave(*manager, *saver, *gameSaver, *slot);
}

// The pinned GetLastAnim body builds a local predicate and reads the last
// existing DelayAnimationSoul by IsMax. It does not change any gameplay state.
static bool queuedSoul(Object *soul, bool isMax, MatchInt *reading) {
    *reading = (MatchInt){0};
    if (!vitalAPI.lastSoulAnimation || !vitalAPI.animIsMax || !vitalAPI.animTarget) return false;
    uint8_t flag = isMax;
    Object *animation;
    if (!callChecked(vitalAPI.lastSoulAnimation, soul, (void *[]){&flag}, &animation)) return false;
    if (!animation) return true;
    if (!isObject(animation, vitalAPI.soulAnimation)) return false;
    uint8_t actual;
    managed.field_get_value(animation, vitalAPI.animIsMax, &actual);
    if ((actual != 0) != isMax) return false;
    *reading = matchReadInt(animation, vitalAPI.animTarget);
    return reading->present;
}
static bool vitalSameScene(Object *scene, Object *player, Object *pipeline, int32_t id, int32_t seed) {
    Object *now;
    int32_t sceneID = 0;
    uint8_t ended;
    if (!staticObject(matchAPI.scene, matchAPI.instance, matchAPI.scene, &now) || now != scene ||
        unityIdentity(now, matchAPI.scene, &sceneID) != OWNER_PRESENT || id != sceneID ||
        !matchCurrentField(scene, matchAPI.scenePlayer, matchAPI.player, player) ||
        !matchCurrentField(scene, vitalAPI.scenePipeline, vitalAPI.pipeline, pipeline) ||
        !matchCurrentField(player, vitalAPI.playerPipeline, vitalAPI.pipeline, pipeline) ||
        !matchCurrentField(pipeline, vitalAPI.pipelinePlayer, matchAPI.player, player)) return false;
    managed.field_get_value(scene, matchAPI.roundEnded, &ended);
    MatchInt currentSeed = matchReadInt(scene, matchAPI.battleSeed);
    return !ended && currentSeed.present && currentSeed.value == seed;
}

static bool readVitals(VitalObservation *out) {
    *out = (VitalObservation){0};
    if (!vitalAPI.ready || !managed.thread_current()) return false;
    Object *scene;
    if (!staticObject(matchAPI.scene, matchAPI.instance, matchAPI.scene, &scene) ||
        unityIdentity(scene, matchAPI.scene, &out->sceneInstance) != OWNER_PRESENT) return false;
    uint8_t ended;
    managed.field_get_value(scene, matchAPI.roundEnded, &ended);
    MatchInt seed = matchReadInt(scene, matchAPI.battleSeed);
    Object *player = matchChild(scene, matchAPI.scenePlayer, matchAPI.player, NULL);
    Object *pipeline = matchChild(scene, vitalAPI.scenePipeline, vitalAPI.pipeline, NULL);
    if (ended || !seed.present || !player || !pipeline ||
        !vitalSameScene(scene, player, pipeline, out->sceneInstance, seed.value)) return false;

    // The active PlayerPipeline consumes these exact physical components and
    // writes their actual HP/Soul values into Saver during round settlement.
    Object *hp = matchChild(player, matchAPI.playerHP, matchAPI.hp, NULL);
    if (hp && matchCurrentField(scene, vitalAPI.sceneHP, matchAPI.hp, hp) &&
        matchCurrentField(pipeline, vitalAPI.pipelineHP, matchAPI.hp, hp)) {
        out->health = matchReadInt(hp, matchAPI.hpValue);
        out->maxHealth = matchReadInt(hp, matchAPI.hpMax);
        Object *manager, *saver, *gameSaver; int32_t slot;
        if (out->health.present && out->maxHealth.present &&
            currentVitalSave(&manager, &saver, &gameSaver, &slot)) {
            out->savedMaxHealth = matchReadInt(saver, vitalAPI.savedMaxHealth);
            if (out->savedMaxHealth.present)
                out->healthOwner = (MatchOwner){{scene, player, pipeline, hp, manager, saver, gameSaver},
                    7, ((uint64_t)(uint32_t)seed.value << 32) | (uint32_t)slot};
        }
    }
    Object *soul = matchChild(player, matchAPI.playerSoul, matchAPI.soul, NULL);
    if (soul && matchCurrentField(pipeline, vitalAPI.pipelineSoul, matchAPI.soul, soul)) {
        out->soul = matchReadInt(soul, matchAPI.soulValue);
        out->maxSoul = matchReadInt(soul, matchAPI.soulMax);
        MatchInt pendingMax, pendingSoul;
        if (out->soul.present && out->maxSoul.present && queuedSoul(soul, true, &pendingMax) &&
            queuedSoul(soul, false, &pendingSoul)) {
            // AddSoul consults the queued cap immediately, even before its
            // presentation animation updates the backing maxSoul field.
            if (pendingMax.present) out->maxSoul = pendingMax;
            out->soulBase = pendingSoul.present && pendingSoul.value < out->maxSoul.value ? pendingSoul :
                pendingSoul.present ? out->maxSoul : out->soul;
            out->soulOwner = (MatchOwner){{scene, player, pipeline, soul}, 4, (uint64_t)seed.value};
        } else out->maxSoul.present = false;
    }

    if (!vitalSameScene(scene, player, pipeline, out->sceneInstance, seed.value)) return false;
    if (out->health.present && (!matchCurrentField(player, matchAPI.playerHP, matchAPI.hp, hp) ||
        !matchCurrentField(scene, vitalAPI.sceneHP, matchAPI.hp, hp) ||
        !matchCurrentField(pipeline, vitalAPI.pipelineHP, matchAPI.hp, hp))) {
        out->health.present = out->maxHealth.present = out->savedMaxHealth.present = false;
        out->healthOwner = (MatchOwner){0};
    }
    if (out->healthOwner.count && !sameSave(out->healthOwner.refs[4], out->healthOwner.refs[5], out->healthOwner.refs[6],
        (int32_t)(uint32_t)out->healthOwner.seed)) out->healthOwner = (MatchOwner){0};
    if (out->soul.present && (!matchCurrentField(player, matchAPI.playerSoul, matchAPI.soul, soul) ||
        !matchCurrentField(pipeline, vitalAPI.pipelineSoul, matchAPI.soul, soul))) {
        out->soul.present = out->maxSoul.present = out->soulBase.present = false;
        out->soulOwner = (MatchOwner){0};
    }
    return true;
}

static void observeVitals(MahjongMatchObservation *match) {
    match->healthOwner[0] = match->soulOwner[0] = 0;
    match->health = match->maxHealth = match->soul = match->maxSoul = (MatchInt){0};
    VitalObservation v;
    if (match->owner != OWNER_PRESENT || !readVitals(&v) || v.sceneInstance != match->sceneInstance) {
        clearVitalsBinding();
        return;
    }
    match->health = v.health; match->maxHealth = v.maxHealth;
    match->soul = v.soul; match->maxSoul = v.maxSoul;
    if (vitalAPI.changeHP && vitalAPI.changeHPMax && vitalAPI.saveHPMax && v.healthOwner.count &&
        bindMatchOwner(&healthBinding, v.healthOwner))
        memcpy(match->healthOwner, healthBinding.token, sizeof(match->healthOwner));
    else clearMatchBinding(&healthBinding);
    if (vitalAPI.addSoul && vitalAPI.setSoulMax && v.soulOwner.count && bindMatchOwner(&soulBinding, v.soulOwner))
        memcpy(match->soulOwner, soulBinding.token, sizeof(match->soulOwner));
    else clearMatchBinding(&soulBinding);
}

typedef enum { VITAL_HEALTH, VITAL_MAX_HEALTH, VITAL_SOUL, VITAL_MAX_SOUL } VitalKind;
typedef struct {
    char owner[33];
    const char *id;
    VitalKind kind;
    int32_t requested;
} VitalRequest;
static bool parseVital(const MGTMailboxRequest *request, VitalRequest *out) {
    const unsigned char prefix[] = "match_vital:";
    size_t offset = sizeof(prefix)-1;
    if (request->length < offset+39 || request->length >= 80 || memcmp(request->source,prefix,offset)) return false;
    char text[80];
    memcpy(text,request->source,request->length);text[request->length]=0;
    if (strlen(text) != request->length) return false;
    char *owner=text+offset,*id=owner+33;
    if (owner[32] != ':') return false;
    for (size_t i=0;i<32;++i)
        if (!((owner[i]>='0'&&owner[i]<='9')||(owner[i]>='a'&&owner[i]<='f'))) return false;
    memcpy(out->owner,owner,32);out->owner[32]=0;
    char *amount=strchr(id,':');
    if (!amount || !amount[1]) return false;
    *amount++=0;
    if (!strcmp(id,"health")) {out->kind=VITAL_HEALTH;out->id="health";}
    else if (!strcmp(id,"maxHealth")) {out->kind=VITAL_MAX_HEALTH;out->id="maxHealth";}
    else if (!strcmp(id,"soul")) {out->kind=VITAL_SOUL;out->id="soul";}
    else if (!strcmp(id,"maxSoul")) {out->kind=VITAL_MAX_SOUL;out->id="maxSoul";}
    else return false;
    for (char *p=amount;*p;++p) if(*p<'0'||*p>'9') return false;
    errno=0;char *end;long long n=strtoll(amount,&end,10);
    if(errno||*end||n<0||n>INT32_MAX) return false;
    if (out->kind==VITAL_MAX_HEALTH && (n<1||n>99)) return false;
    if (out->kind==VITAL_MAX_SOUL && n<1) return false;
    out->requested=(int32_t)n;
    return true;
}

static MatchOutcome executeVital(VitalRequest request, int32_t *actual, bool *hasActual) {
    VitalObservation before;
    *hasActual=false;
    bool health = request.kind == VITAL_HEALTH || request.kind == VITAL_MAX_HEALTH;
    MatchBinding *binding = health ? &healthBinding : &soulBinding;
    if (!binding->token[0] || strcmp(binding->token,request.owner) || !readVitals(&before))
        return MATCH_NOT_STARTED;
    MatchOwner owner = health ? before.healthOwner : before.soulOwner;
    if (!sameMatchBinding(binding,owner)) return MATCH_NOT_STARTED;
    Object *subject=owner.refs[3],*ignored;
    int32_t value=request.requested;
    bool invoked=false;
    switch(request.kind) {
    case VITAL_HEALTH:
        if (!vitalAPI.changeHP || value>before.maxHealth.value) return MATCH_NOT_STARTED;
        if(value==before.health.value){*actual=value;*hasActual=true;return MATCH_CONFIRMED;}
        invoked=callChecked(vitalAPI.changeHP,subject,(void *[]){&value},&ignored);
        break;
    case VITAL_MAX_HEALTH:
        if (!vitalAPI.changeHPMax || !vitalAPI.changeHP || !vitalAPI.saveHPMax) return MATCH_NOT_STARTED;
        if(value==before.maxHealth.value && before.savedMaxHealth.value==value && before.health.value<=value) {
            *actual=value;*hasActual=true;return MATCH_CONFIRMED;
        }
        invoked=callChecked(vitalAPI.changeHPMax,subject,(void *[]){&value},&ignored);
        // Preserve game semantics when a reduced cap is below current HP.
        VitalObservation mid;
        if(invoked && before.health.value>value) {
            invoked = readVitals(&mid) && sameMatchBinding(binding,mid.healthOwner) &&
                callChecked(vitalAPI.changeHP,subject,(void *[]){&value},&ignored);
        }
        if(invoked) {
            // The normal run's max HP is also stored on the exact current Saver.
            invoked = readVitals(&mid) && sameMatchBinding(binding,mid.healthOwner) &&
                callChecked(vitalAPI.saveHPMax,owner.refs[5],(void *[]){&value},&ignored);
        }
        break;
    case VITAL_SOUL: {
        if(!vitalAPI.addSoul || !before.soulBase.present || value>before.maxSoul.value) return MATCH_NOT_STARTED;
        if(value==before.soul.value){*actual=value;*hasActual=true;return MATCH_CONFIRMED;}
        int64_t wide=(int64_t)value-before.soulBase.value;
        if(wide<INT32_MIN||wide>INT32_MAX) return MATCH_NOT_STARTED;
        int32_t delta=(int32_t)wide;
        // A zero native delta returns without changing the raw reading.
        if(!delta) return MATCH_NOT_STARTED;
        invoked=callChecked(vitalAPI.addSoul,subject,(void *[]){&delta},&ignored);
        break;
    }
    case VITAL_MAX_SOUL:
        if(!vitalAPI.setSoulMax) return MATCH_NOT_STARTED;
        if(value==before.maxSoul.value){*actual=value;*hasActual=true;return MATCH_CONFIRMED;}
        invoked=callChecked(vitalAPI.setSoulMax,subject,(void *[]){&value},&ignored);
        break;
    }
    VitalObservation after;
    bool confirmedOtherFields=true;
    if(readVitals(&after) && sameMatchBinding(binding,health?after.healthOwner:after.soulOwner)) {
        MatchInt result={0};
        switch(request.kind) {
        case VITAL_HEALTH: result=after.health;confirmedOtherFields=after.maxHealth.value==before.maxHealth.value;break;
        case VITAL_MAX_HEALTH: result=after.maxHealth;confirmedOtherFields=after.savedMaxHealth.present&&after.savedMaxHealth.value==value&&after.health.value<=value;break;
        case VITAL_SOUL: result=after.soul;confirmedOtherFields=after.maxSoul.value==before.maxSoul.value;break;
        case VITAL_MAX_SOUL: result=after.maxSoul;break;
        }
        if(result.present){*actual=result.value;*hasActual=true;}
    }
    return invoked&&*hasActual&&*actual==value&&confirmedOtherFields?MATCH_CONFIRMED:MATCH_UNCONFIRMED;
}
#endif
