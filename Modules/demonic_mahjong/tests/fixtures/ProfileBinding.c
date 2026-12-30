#define _DEFAULT_SOURCE 1
#include <assert.h>
#include <stddef.h>
#include <stdio.h>
#include "MailboxProtocol.h"
#include "MahjongManaged.h"
#include "MahjongProgression.h"
#include "MahjongPatternUnlock.h"
#include "MahjongRoleLevels.h"
#include "MahjongRoleUnlock.h"
#include "MahjongCollectionDiscovery.h"
#include "MahjongTalentProgression.h"
#include "MahjongDifficulty.h"

static Object *targets[64];
static uintptr_t nextHandle = 1;
static uintptr_t weakRef(Object *object, bool trackResurrection) {
    assert(!trackResurrection && object && nextHandle < sizeof(targets)/sizeof(*targets));
    uintptr_t h = nextHandle++;
    targets[h] = object;
    return h;
}
static Object *getTarget(uintptr_t h) { return targets[h]; }
static void freeHandle(uintptr_t h) { assert(h < nextHandle); targets[h] = NULL; }
static bool parse(const char *text, CurrencyRequest *request) {
    MGTMailboxRequest packet = {1, (const unsigned char *)text, strlen(text)};
    return parseCurrency(&packet, request);
}
static bool parsePattern(const char *text, PatternRequest *request) {
    MGTMailboxRequest packet = {1, (const unsigned char *)text, strlen(text)};
    return parsePatternUnlock(&packet, request);
}
static bool parseRole(const char *text, RoleLevelRequest *request) {
    MGTMailboxRequest packet = {1, (const unsigned char *)text, strlen(text)};
    return parseRoleLevels(&packet,request);
}
static bool parseUnlock(const char *text, PatternRequest *request) {
    MGTMailboxRequest packet={1,(const unsigned char *)text,strlen(text)};
    return parseRoleUnlock(&packet,request);
}
static bool parseDiscoveryText(const char *text,DiscoveryRequest *request){
    MGTMailboxRequest packet={1,(const unsigned char*)text,strlen(text)};
    return parseDiscovery(&packet,request);
}
static bool parseEligibilityText(const char *text,EligibilityRequest *request){
    MGTMailboxRequest packet={1,(const unsigned char*)text,strlen(text)};
    return parseEligibility(&packet,request);
}
static bool parseTalentText(const char *text,TalentRequest *request){
    MGTMailboxRequest packet={1,(const unsigned char*)text,strlen(text)};
    return parseTalent(&packet,request);
}
static bool parseDifficultyText(const char *text,DifficultyRequest *request){
    MGTMailboxRequest packet={1,(const unsigned char*)text,strlen(text)};
    return parseDifficulty(&packet,request);
}
int main(void) {
    managed.gchandle_new_weakref = weakRef;
    managed.gchandle_get_target = getTarget;
    managed.gchandle_free = freeHandle;
    // Signal a regression if stale-command preflight invokes any runtime API.
    int objects[7] = {0};
    MahjongLiveProfile owner = {(Object *)&objects[0], (Object *)&objects[1],
        (Object *)&objects[2], (Object *)&objects[3], (Object *)&objects[4], 0};
    Object *handle = (Object *)&objects[5];
    assert(bindProfile(owner, handle));
    char original[33]; strcpy(original, profileBinding.token);
    assert(strlen(original) == 32 && bindProfile(owner, handle) && !strcmp(original, profileBinding.token));
    // Same address but expired weak ref is not the same live managed object.
    targets[profileBinding.refs[3]] = NULL;
    assert(!sameProfileBinding(owner, handle));
    assert(bindProfile(owner, handle) && strcmp(original, profileBinding.token));
    char beforeSlot[33]; strcpy(beforeSlot, profileBinding.token);
    owner.slot = 2;
    assert(bindProfile(owner, handle) && strcmp(beforeSlot, profileBinding.token));
    char beforeAccount[33]; strcpy(beforeAccount, profileBinding.token);
    owner.account = (Object *)&objects[6];
    assert(bindProfile(owner, handle) && strcmp(beforeAccount, profileBinding.token));
    CurrencyRequest request;
    char text[128];
    snprintf(text, sizeof(text), "currency:%s:merit:2147483647", profileBinding.token);
    assert(parse(text, &request) && request.field == 3 && request.type == 3 && request.requested == INT32_MAX);
    snprintf(text, sizeof(text), "currency:%s:essence:0", profileBinding.token);
    assert(parse(text, &request) && request.field == 4 && request.type == 4 && request.requested == 0);
    snprintf(text, sizeof(text), "currency:%s:cash:1", profileBinding.token); assert(!parse(text, &request));
    snprintf(text, sizeof(text), "currency:%s:merit:-1", profileBinding.token); assert(!parse(text, &request));
    snprintf(text, sizeof(text), "currency:%s:merit:2147483648", profileBinding.token); assert(!parse(text, &request));
    snprintf(text, sizeof(text), "currency:%s:merit:12junk", profileBinding.token); assert(!parse(text, &request));
    snprintf(text, sizeof(text), "currency:%s:merit:1", original);
    assert(parse(text, &request));
    int32_t actual = -1; bool hasActual = false;
    assert(executeCurrency(request, &actual, &hasActual) == CURRENCY_NOT_STARTED && !hasActual);
    PatternRequest pattern;
    snprintf(text, sizeof(text), "pattern:%s:0:1,2,140", profileBinding.token);
    assert(parsePattern(text, &pattern) && pattern.requested == 0 && pattern.count == 3);
    PatternCatalog c = {.count=3,.ids={1,2,140},.unlocked={true,true,false}};
    assert(patternMatches(pattern,c) && !patternsConfirmed(pattern,c));
    c.unlocked[2]=true;
    assert(patternsConfirmed(pattern,c));
    c.ids[2]=139;
    assert(!patternMatches(pattern,c) && !patternsConfirmed(pattern,c));
    snprintf(text, sizeof(text), "pattern:%s:2:1,2,140", profileBinding.token);
    assert(parsePattern(text, &pattern));
    c.ids[2]=140; c.unlocked[2]=false;
    assert(patternsConfirmed(pattern,c));
    snprintf(text, sizeof(text), "pattern:%s:3:1,2,140", profileBinding.token);
    assert(!parsePattern(text, &pattern));
    snprintf(text, sizeof(text), "pattern:%s:0:1,1", profileBinding.token);
    assert(!parsePattern(text, &pattern));
    snprintf(text, sizeof(text), "pattern:%s:0:1,02", profileBinding.token);
    assert(!parsePattern(text, &pattern));
    snprintf(text, sizeof(text), "pattern:%s:0:1,2147483648", profileBinding.token);
    assert(!parsePattern(text, &pattern));
    snprintf(text, sizeof(text), "pattern:%s:0:1,", profileBinding.token);
    assert(!parsePattern(text, &pattern));
    snprintf(text, sizeof(text), "pattern:%s:0:1,2", original);
    assert(parsePattern(text, &pattern));
    assert(executePatternUnlock(pattern, &actual, &hasActual) == CURRENCY_NOT_STARTED && !hasActual);
    RoleLevelRequest roles;
    snprintf(text,sizeof(text),"role_level:%s:0:7:1,4,33",profileBinding.token);
    assert(parseRole(text,&roles) && roles.id == 0 && roles.target == 7 && roles.count == 3);
    RoleLevel base = {.id=1,.level=1,.active=1,.passive=1};
    RoleLevel expected = base;
    for (int i=2;i<=7;++i) expected=expectedRoleStep(expected);
    assert(expected.level==7 && expected.active==3 && expected.passive==3 && expected.pool && expected.exclusive);
    RoleLevels steps = {.count=3,.rows={expected,{.id=4,.level=7,.active=3,.passive=3},{.id=33,.level=6,.active=3,.passive=3}}};
    assert(roleLevelsMatch(roles,steps) && !roleLevelsConfirmed(roles,steps));
    steps.rows[2].level=7;
    assert(roleLevelsConfirmed(roles,steps));
    steps.rows[2].id=34;
    assert(!roleLevelsConfirmed(roles,steps));
    snprintf(text,sizeof(text),"role_level:%s:1:5:1,4,33",profileBinding.token);
    assert(parseRole(text,&roles));
    steps.rows[0].level=5;steps.rows[2].id=33;
    assert(roleLevelsConfirmed(roles,steps));
    snprintf(text,sizeof(text),"role_level:%s:0:6:1,4,33",profileBinding.token);assert(!parseRole(text,&roles));
    snprintf(text,sizeof(text),"role_level:%s:1:8:1,4,33",profileBinding.token);assert(!parseRole(text,&roles));
    snprintf(text,sizeof(text),"role_level:%s:2:7:1,4,33",profileBinding.token);assert(!parseRole(text,&roles));
    snprintf(text,sizeof(text),"role_level:%s:0:7:4,1,33",profileBinding.token);assert(!parseRole(text,&roles));
    snprintf(text,sizeof(text),"role_level:%s:0:7:1,4,33",original);assert(parseRole(text,&roles));
    assert(executeRoleLevels(roles,&actual,&hasActual) == CURRENCY_NOT_STARTED && !hasActual);
    PatternRequest unlock;
    snprintf(text,sizeof(text),"role_unlock:%s:4:33,1,4",profileBinding.token);
    assert(parseUnlock(text,&unlock)&&unlock.requested==4&&unlock.count==3);
    assert(!parsePattern(text,&unlock));
    snprintf(text,sizeof(text),"role_unlock:%s:5:33,1,4",profileBinding.token);assert(!parseUnlock(text,&unlock));
    snprintf(text,sizeof(text),"role_unlock:%s:0:33,1,1",profileBinding.token);assert(!parseUnlock(text,&unlock));
    snprintf(text,sizeof(text),"role_unlock:%s:0:33,1,4",original);assert(parseUnlock(text,&unlock));
    assert(executeRoleUnlock(unlock,&actual,&hasActual)==CURRENCY_NOT_STARTED&&!hasActual);
    DiscoveryRequest discovery;
    snprintf(text,sizeof(text),"discover:%s:3:18:1,18,35",profileBinding.token);
    assert(parseDiscoveryText(text,&discovery)&&discovery.domain==DISC_TILE&&discovery.requested==18&&discovery.catalog[DISC_TILE].count==3);
    snprintf(text,sizeof(text),"discover:%s:4:0:1,2;4;5,6;7,8",profileBinding.token);
    assert(parseDiscoveryText(text,&discovery)&&discovery.domain==DISC_ALL&&discovery.catalog[DISC_RELIC].ids[0]==4);
    snprintf(text,sizeof(text),"discover:%s:4:0:1,2;4;5,6",profileBinding.token);assert(!parseDiscoveryText(text,&discovery));
    snprintf(text,sizeof(text),"discover:%s:4:1:1,2;4;5,6;7,8",profileBinding.token);assert(!parseDiscoveryText(text,&discovery));
    snprintf(text,sizeof(text),"discover:%s:0:3:1,2",profileBinding.token);assert(!parseDiscoveryText(text,&discovery));
    snprintf(text,sizeof(text),"discover:%s:0:1:1,1",profileBinding.token);assert(!parseDiscoveryText(text,&discovery));
    snprintf(text,sizeof(text),"discover:%s:4:0:1,2;4;5,6;7,8",original);assert(parseDiscoveryText(text,&discovery));
    assert(executeDiscovery(discovery,&actual,&hasActual)==CURRENCY_NOT_STARTED&&!hasActual);
    EligibilityRequest availability;
    snprintf(text,sizeof(text),"eligibility:%s:1:18:1,18,35",profileBinding.token);
    assert(parseEligibilityText(text,&availability)&&availability.domain==AVAIL_RELIC&&availability.requested==18);
    assert(!strcmp(eligibilityNames[availability.domain],"relic"));
    snprintf(text,sizeof(text),"eligibility:%s:2:0:1,2;4",profileBinding.token);
    assert(parseEligibilityText(text,&availability)&&availability.domain==AVAIL_ALL&&availability.catalog[AVAIL_RELIC].ids[0]==4);
    snprintf(text,sizeof(text),"eligibility:%s:2:0:1,2",profileBinding.token);assert(!parseEligibilityText(text,&availability));
    snprintf(text,sizeof(text),"eligibility:%s:3:0:1,2;4",profileBinding.token);assert(!parseEligibilityText(text,&availability));
    snprintf(text,sizeof(text),"eligibility:%s:1:2:1,18,35",profileBinding.token);assert(!parseEligibilityText(text,&availability));
    snprintf(text,sizeof(text),"eligibility:%s:2:0:1,2;4",original);assert(parseEligibilityText(text,&availability));
    assert(executeEligibility(availability,&actual,&hasActual)==CURRENCY_NOT_STARTED&&!hasActual);
    TalentRequest talent;
    snprintf(text,sizeof(text),"talent:%s:200:4:0:10,200,240",profileBinding.token);
    assert(parseTalentText(text,&talent)&&talent.id==200&&talent.target==4&&!talent.unlock);
    TalentRow row={.id=200,.level=1,.maximum=4,.cost=200,.prices={200,400,1000,1500}};
    assert(talentCost(row,0)==0&&talentCost(row,4)==3100&&talentCost(row,5)==-1);
    TalentStatus talents={.count=3,.rows={{.id=10},row,{.id=240}}};
    assert(talentRowIndex(talent,&talents)==1);
    talents.rows[2].id=250;assert(talentRowIndex(talent,&talents)<0);
    snprintf(text,sizeof(text),"talent:%s:500:1:0:10,200,500",profileBinding.token);assert(!parseTalentText(text,&talent));
    snprintf(text,sizeof(text),"talent:%s:200:2:1:10,200",profileBinding.token);assert(!parseTalentText(text,&talent));
    snprintf(text,sizeof(text),"talent:%s:200:1:1:10,200",profileBinding.token);assert(parseTalentText(text,&talent)&&talent.unlock);
    snprintf(text,sizeof(text),"talent:%s:200:1:1:10,200",original);assert(parseTalentText(text,&talent));
    assert(executeTalent(talent,&actual,&hasActual)==CURRENCY_NOT_STARTED&&!hasActual);
    RoleLevelRequest fullRole={.id=0,.target=7,.count=2,.ids={1,2},.kind=ROLE_LEVEL};
    RoleLevels fullRoles={.count=2,.rows={{.id=1,.level=7,.active=1,.passive=3},{.id=2,.level=7,.active=3,.passive=3}}};
    assert(!roleLevelsConfirmed(fullRole,fullRoles));fullRoles.rows[0].active=3;
    assert(roleLevelsConfirmed(fullRole,fullRoles));
    // Single owned-role receipts must also preserve the other roles and
    // the exact independent skill/pool values after the native callback.
    RoleLevels changedRole=fullRoles;
    changedRole.rows[1].passive=2;
    assert(!sameRoleLevels(&fullRoles,&changedRole));
    assert(sameRoleLevels(&fullRoles,&fullRoles));
    TalentStatus expectedTalents={.count=2,.rows={{.id=10,.level=1,.maximum=2,.cost=500,.prices={500,1000}},
        {.id=200,.level=1,.maximum=2,.cost=200,.prices={200,400}}}};
    TalentStatus rebuiltTalents=expectedTalents;
    rebuiltTalents.rows[0].runtime=(Object*)&objects[0];
    rebuiltTalents.rows[0].saved=(Object*)&objects[1];
    assert(sameTalentValues(&expectedTalents,&rebuiltTalents)); // legitimate native rebuild
    rebuiltTalents.rows[1].level=2;rebuiltTalents.rows[1].cost=600;
    assert(!sameTalentValues(&expectedTalents,&rebuiltTalents)); // target alone still matches
    rebuiltTalents=expectedTalents;rebuiltTalents.rows[1].prices[1]=401;
    assert(!sameTalentValues(&expectedTalents,&rebuiltTalents));

    RoleLevelRequest skill;
    snprintf(text,sizeof(text),"role_skill_active:%s:2:3:1,2",profileBinding.token);
    assert(parseRole(text,&skill)&&skill.kind==ROLE_ACTIVE&&skill.id==2&&skill.target==3&&!strcmp(roleLevelCommand(skill),"role_skill_active"));
    snprintf(text,sizeof(text),"role_skill_passive:%s:2:1:1,2",profileBinding.token);
    assert(parseRole(text,&skill)&&skill.kind==ROLE_PASSIVE&&!strcmp(roleLevelCommand(skill),"role_skill_passive"));
    snprintf(text,sizeof(text),"role_skill_passive:%s:0:3:1,2",profileBinding.token);assert(!parseRole(text,&skill));
    snprintf(text,sizeof(text),"role_skill_active:%s:2:4:1,2",profileBinding.token);assert(!parseRole(text,&skill));
    snprintf(text,sizeof(text),"role_skill_active:%s:2:3:1,2",original);assert(parseRole(text,&skill));
    assert(executeRoleLevels(skill,&actual,&hasActual)==CURRENCY_NOT_STARTED&&!hasActual);
    DifficultyRequest difficulty;
    snprintf(text,sizeof(text),"difficulty:%s:12:21",profileBinding.token);
    assert(parseDifficultyText(text,&difficulty)&&difficulty.requested==12&&difficulty.count==21);
    assert(difficultyEnabled((DifficultyStatus){.highest=-1,.count=21})==0);
    assert(difficultyEnabled((DifficultyStatus){.highest=5,.count=21})==6);
    assert(difficultyEnabled((DifficultyStatus){.highest=30,.count=21})==20);
    snprintf(text,sizeof(text),"difficulty:%s:21:21",profileBinding.token);assert(!parseDifficultyText(text,&difficulty));
    snprintf(text,sizeof(text),"difficulty:%s:012:21",profileBinding.token);assert(!parseDifficultyText(text,&difficulty));
    snprintf(text,sizeof(text),"difficulty:%s:0:21",profileBinding.token);assert(parseDifficultyText(text,&difficulty));
    snprintf(text,sizeof(text),"difficulty:%s:12:21",original);assert(parseDifficultyText(text,&difficulty));
    assert(executeDifficulty(difficulty,&actual,&hasActual)==CURRENCY_NOT_STARTED&&!hasActual);
    clearProfileBinding();
    assert(!profileBinding.token[0]);
    puts("mahjong_profile_binding_ok");
}
