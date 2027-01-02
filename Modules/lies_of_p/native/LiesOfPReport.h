#ifndef MGT_LOP_REPORT_H
#define MGT_LOP_REPORT_H

#include "LiesOfPRuntime.h"

// Bounded numeric-only JSON with room for every currently declared field.
#define LOP_REPORT_CAPACITY 1536u

// Numeric fields and optional readings only. Float bit patterns avoid the
// decimal separator of the game's current locale and preserve exact speed.
static inline bool lop_report(const LOPSession *session, const LOPScene *scene, char *output, size_t capacity) {
    const LOPCombatReport *combat = &scene->combat;
    const LOPStatValue *v = scene->stats.values;
    uint32_t speed = 0,gain=0,damage=0,defense=0,movement=0,guard=0,attack_speed=0,enemy_anim=0;
    memcpy(&speed, &scene->speed, sizeof speed);
    memcpy(&gain,&scene->ergo_gain,sizeof gain);
    memcpy(&damage,&scene->damage,sizeof damage);memcpy(&defense,&scene->defense,sizeof defense);
    memcpy(&movement,&scene->movement,4);memcpy(&guard,&scene->guard,4);memcpy(&attack_speed,&scene->attack_speed,4);memcpy(&enemy_anim,&scene->enemy_anim,4);
    size_t offset = 0;
#define LOP_PRINT(...) do { \
        int n = snprintf(output + offset, capacity - offset, __VA_ARGS__); \
        if (n < 0 || (size_t)n >= capacity - offset) return false; \
        offset += (size_t)n; \
    } while (0)
    LOP_PRINT("{\"binding\":\"%llu\",\"vitals\":[[%d,%d],[%d,%d],[%d,%d],[%d,%d]],"
              "\"valid\":%u,\"active\":%u,\"capabilities\":%u,\"intentCapabilities\":%u,\"dilation\":%u,\"speedOwned\":%s,\"ergoGain\":%u,\"damageFactor\":%u,\"defenseFactor\":%u,\"movementFactor\":%u,\"guardFactor\":%u,\"attackSpeedFactor\":%u,\"enemyAnimationFactor\":%u,\"activeAttributes\":%u,\"weapon\":%s",
              (unsigned long long)session->token, v[0].current, v[0].maximum, v[1].current, v[1].maximum,
              v[2].current, v[2].maximum, v[3].current, v[3].maximum, scene->stats.valid, scene->active, scene->capabilities, scene->intent_capabilities,
              speed, scene->speed_owned?"true":"false", gain, damage, defense, movement, guard, attack_speed, enemy_anim, combat->active_attributes, combat->can_repair ? "true" : "false");
    if (scene->capabilities & LOP_CAP_CRITICAL_RATE)
        LOP_PRINT(",\"criticalRate\":%d", scene->critical_rate);
    LOP_PRINT(",\"weightArmed\":%s,\"weightPending\":%s",scene->weight_armed?"true":"false",scene->weight_pending?"true":"false");
    if(scene->weight_active_valid)LOP_PRINT(",\"weightActive\":%s",scene->weight_active?"true":"false");
    LOP_PRINT(",\"durabilityOrdinaryVerified\":%s",scene->durability_ordinary_verified?"true":"false");
    if(scene->light_dash_observed_valid)LOP_PRINT(",\"lightDashObserved\":%s",scene->light_dash_observed?"true":"false");
    if (combat->can_repair)
        LOP_PRINT(",\"sharpness\":%d,\"maxSharpness\":%d,\"weaponOwner\":\"%llu\"",
                  combat->sharpness, combat->max_sharpness, (unsigned long long)combat->weapon_owner);
    if (lop_ergo_valid(scene->ergo)) LOP_PRINT(",\"ergo\":%d", scene->ergo);
    if (scene->balance_supported) LOP_PRINT(",\"ergoTarget\":%d", scene->ergo_target);
    if (scene->factor_locks) LOP_PRINT(",\"factorLocks\":%u", scene->factor_locks);
    if (combat->data_valid) {
        LOP_PRINT(",\"level\":%d,\"humanity\":%d,\"humanityLevel\":%d",
                  combat->level, combat->humanity, combat->humanity_level);
        if (combat->next_level_ergo > 0) LOP_PRINT(",\"nextLevel\":%d", combat->next_level_ergo);
    }
    if (combat->attributes_valid) {
        const int32_t *a = combat->attributes;
        LOP_PRINT(",\"attributes\":[%d,%d,%d,%d,%d,%d]", a[0], a[1], a[2], a[3], a[4], a[5]);
    }
    if (combat->progression_valid) {
        LOP_PRINT(",\"levelRange\":[%d,%d],\"attributeRanges\":[", combat->level_range.lowest, combat->level_range.highest);
        for (unsigned i = 0; i < LOP_ATTRIBUTE_COUNT; ++i)
            LOP_PRINT("%s[%d,%d]", i ? "," : "", combat->attribute_ranges[i].lowest, combat->attribute_ranges[i].highest);
        LOP_PRINT("]");
    }
    if((unsigned)scene->selected_valid+(unsigned)scene->acq_humanity_valid+(unsigned)scene->wheel_valid>1)return false;
    if(scene->selected_valid) {
        if(!session->token || !(scene->capabilities&LOP_CAP_SELECTED_ITEM) ||
           !scene->selected_rule || scene->selected_rule>29 || scene->selected_count<1 ||
           scene->selected_count>scene->selected_cap || scene->selected_cap>30 || scene->selected_stored<0 ||
           (scene->selected_save_pending == (scene->selected_nonce!=0))) return false;
        LOP_PRINT(",\"selectedRule\":%u,\"selectedCount\":%d,\"selectedCap\":%d,\"selectedStored\":%d,\"selectedSavePending\":%s",
            scene->selected_rule,scene->selected_count,scene->selected_cap,scene->selected_stored,
            scene->selected_save_pending?"true":"false");
        if(scene->selected_nonce)LOP_PRINT(",\"selectedNonce\":\"%llu\"", (unsigned long long)scene->selected_nonce);
    }
    if(scene->acq_humanity_valid){
        if(!session->token||!(scene->capabilities&LOP_CAP_HUMANITY)||
           scene->acq_humanity_points<0||scene->acq_humanity_points>1800||
           scene->acq_humanity_band<1||scene->acq_humanity_band>10||
           (scene->acq_humanity_pending==(scene->acq_humanity_nonce!=0)))return false;
        LOP_PRINT(",\"acqHumanityPoints\":%d,\"acqHumanityBand\":%d,\"acqHumanitySavePending\":%s",
            scene->acq_humanity_points,scene->acq_humanity_band,scene->acq_humanity_pending?"true":"false");
        if(scene->acq_humanity_nonce)LOP_PRINT(",\"acqHumanityNonce\":\"%llu\"", (unsigned long long)scene->acq_humanity_nonce);
    }
    if(scene->wheel_valid){
        if(!session->token||!(scene->capabilities&LOP_CAP_WHEEL)||scene->wheel_count<1||
           scene->wheel_count>scene->wheel_cap||scene->wheel_cap>30||scene->wheel_stored<0||
           (scene->wheel_pending==(scene->wheel_nonce!=0)))return false;
        LOP_PRINT(",\"wheelCount\":%d,\"wheelCap\":%d,\"wheelStored\":%d,\"wheelSavePending\":%s",
            scene->wheel_count,scene->wheel_cap,scene->wheel_stored,scene->wheel_pending?"true":"false");
        if(scene->wheel_nonce)LOP_PRINT(",\"wheelNonce\":\"%llu\"", (unsigned long long)scene->wheel_nonce);
    }
    LOP_PRINT("}");
#undef LOP_PRINT
    return true;
}
#endif
