#ifndef MGT_MAHJONG_ROLE_LEVELS_H
#define MGT_MAHJONG_ROLE_LEVELS_H
#include "MahjongPatternUnlock.h"

enum { ROLE_LIMIT = 128 };
static struct {
    Class *role, *idType, *listType;
    Field *id, *level, *active, *passive, *pool, *exclusive;
    const Method *getRoles, *count, *item, *getRole, *raise;
    bool ready;
} roleAPI;

// Derive the closed list class from the one exact no-argument native getter;
// verify its concrete generic element before accepting its methods.
static Class *roleListClass(Class *owner, Class *element) {
    void *cursor = NULL; const Method *method; Class *result = NULL;
    while ((method = managed.class_get_methods(owner, &cursor))) {
        uint32_t impl;
        if (strcmp(managed.method_get_name(method), "GetPlayerCharcterSaveDatas") ||
            managed.method_get_param_count(method) || managed.method_is_generic(method) ||
            (managed.method_get_flags(method, &impl) & 0x10)) continue;
        const Type *type = managed.method_get_return_type(method);
        Class *list = type && !managed.type_is_byref(type) ? managed.class_from_type(type) : NULL;
        if (!list || result) return NULL;
        result = list;
    }
    if (!result || managed.class_is_valuetype(result) ||
        strcmp(managed.class_get_name(result), "List`1") ||
        strcmp(managed.class_get_namespace(result), "System.Collections.Generic")) return NULL;
    Field *items = managed.class_get_field_from_name(result, "_items");
    Class *array = items ? managed.class_from_type(managed.field_get_type(items)) : NULL;
    return array && managed.class_get_rank(array) == 1 && managed.class_get_element_class(array) == element ? result : NULL;
}
static bool bindRoleLevels(const Image *game, const Image *core) {
    (void)core;
    memset(&roleAPI, 0, sizeof(roleAPI));
    roleAPI.role = managed.class_from_name(game, "MaJiang.DataConstruct.Character", "CharacterSaveData");
    roleAPI.idType = managed.class_from_name(game, "MaJiang.DataConstruct.Character", "CharacterID");
    if (!progression.handle || !roleAPI.role || !roleAPI.idType ||
        !managed.class_is_enum(roleAPI.idType) || !exactType(managed.class_enum_basetype(roleAPI.idType), api.integer))
        return false;
    roleAPI.listType = roleListClass(progression.handle, roleAPI.role);
    if (!roleAPI.listType) return false;
    roleAPI.getRoles = getter(progression.handle, "GetPlayerCharcterSaveDatas", false, roleAPI.listType);
    roleAPI.count = getter(roleAPI.listType, "get_Count", false, api.integer);
    roleAPI.item = signature(roleAPI.listType, "get_Item", false, roleAPI.role, 1, (Class *[]){api.integer});
    roleAPI.getRole = signature(progression.handle, "GetCharacterSaveData", false, roleAPI.role, 1, (Class *[]){roleAPI.idType});
    roleAPI.raise = signature(progression.handle, "CharacterLevelUp", false, api.boolean, 2, (Class *[]){roleAPI.idType, api.integer});
    roleAPI.id = typedField(roleAPI.role, "CharacterID", roleAPI.idType, false);
    roleAPI.level = typedField(roleAPI.role, "level", api.integer, false);
    roleAPI.active = typedField(roleAPI.role, "activeSkillLevel", api.integer, false);
    roleAPI.passive = typedField(roleAPI.role, "passiveSkillLevel", api.integer, false);
    roleAPI.pool = typedField(roleAPI.role, "relicPoolEnable", api.boolean, false);
    roleAPI.exclusive = typedField(roleAPI.role, "exclusiveRelicPoolEnable", api.boolean, false);
    return roleAPI.ready = roleAPI.getRoles && roleAPI.count && roleAPI.item && roleAPI.getRole &&
        roleAPI.raise && roleAPI.id && roleAPI.level && roleAPI.active && roleAPI.passive &&
        roleAPI.pool && roleAPI.exclusive;
}
typedef struct {
    int32_t id, level, active, passive;
    uint8_t pool, exclusive;
} RoleLevel;
typedef struct {
    int32_t count;
    RoleLevel rows[ROLE_LIMIT];
} RoleLevels;
static bool readRoleLevel(Object *role, RoleLevel *out) {
    if (!isObject(role, roleAPI.role)) return false;
    managed.field_get_value(role, roleAPI.id, &out->id);
    managed.field_get_value(role, roleAPI.level, &out->level);
    managed.field_get_value(role, roleAPI.active, &out->active);
    managed.field_get_value(role, roleAPI.passive, &out->passive);
    managed.field_get_value(role, roleAPI.pool, &out->pool);
    managed.field_get_value(role, roleAPI.exclusive, &out->exclusive);
    return out->id > 0 && out->level >= 1 && out->level <= 7 &&
        out->active >= 1 && out->active <= 3 && out->passive >= 1 && out->passive <= 3 &&
        out->pool <= 1 && out->exclusive <= 1;
}
static bool sameRoleLevel(RoleLevel a, RoleLevel b) {
    return a.id == b.id && a.level == b.level && a.active == b.active && a.passive == b.passive &&
        a.pool == b.pool && a.exclusive == b.exclusive;
}
static bool sameRoleLevels(const RoleLevels *expected,const RoleLevels *actual) {
    if(expected->count!=actual->count)return false;
    for(int32_t i=0;i<expected->count;++i)
        if(!sameRoleLevel(expected->rows[i],actual->rows[i]))return false;
    return true;
}
static bool readRoleLevels(MahjongLiveProfile p, Object *handle, RoleLevels *out) {
    Object *list;
    if (!roleAPI.ready || !handle || !profileCurrent(p, handle) ||
        !callChecked(roleAPI.getRoles, handle, NULL, &list) || !isObject(list, roleAPI.listType) ||
        !readInt(roleAPI.count, list, &out->count) || out->count < 0 || out->count > ROLE_LIMIT) return false;
    // Canonical unique ID order. Native getter may materialize the hash set
    // in an arbitrary order, but a business owner is set membership.
    for (int32_t i = 0; i < out->count; ++i) {
        int32_t index = i;
        Object *role; RoleLevel row = {0};
        if (!callChecked(roleAPI.item, list, (void *[]){&index}, &role) || !readRoleLevel(role, &row)) return false;
        int32_t position = i;
        while (position > 0 && out->rows[position - 1].id > row.id) {
            out->rows[position] = out->rows[position - 1]; --position;
        }
        if (position > 0 && out->rows[position - 1].id == row.id) return false;
        out->rows[position] = row;
    }
    return profileCurrent(p, handle);
}
static int formatRoleLevels(MahjongObservation o, MahjongLiveProfile p, char *out, size_t capacity) {
    RoleLevels levels = {0};
    if (!readRoleLevels(p, profileHandle(o), &levels)) return snprintf(out, capacity, "null");
    size_t used = 0;
#define APPEND(...) do { int n = snprintf(out+used, capacity-used, __VA_ARGS__); \
    if (n < 0 || (size_t)n >= capacity-used) return -1; \
    used += (size_t)n; } while(0)
    APPEND("[");
    for (int32_t i = 0; i < levels.count; ++i) {
        RoleLevel r = levels.rows[i];
        APPEND("%s{\"id\":%d,\"level\":%d,\"active\":%d,\"passive\":%d,\"pool\":%s,\"exclusive\":%s}",
            i ? "," : "", r.id, r.level, r.active, r.passive, r.pool ? "true" : "false", r.exclusive ? "true" : "false");
    }
    APPEND("]");
#undef APPEND
    return (int)used;
}
typedef enum { ROLE_LEVEL, ROLE_ACTIVE, ROLE_PASSIVE } RoleLevelKind;
typedef struct {
    char owner[33];
    int32_t id, target, count, ids[ROLE_LIMIT];
    RoleLevelKind kind;
} RoleLevelRequest;
static const char *roleLevelCommand(RoleLevelRequest request) {
    switch (request.kind) {
        case ROLE_ACTIVE: return "role_skill_active";
        case ROLE_PASSIVE: return "role_skill_passive";
        default: return "role_level";
    }
}
static bool parseRoleLevels(const MGTMailboxRequest *request, RoleLevelRequest *out) {
    const char *prefixes[] = {"role_level:", "role_skill_active:", "role_skill_passive:"};
    size_t length = request->length, prefixLength=0;
    if (length >= PATTERN_PACKET_LIMIT) return false;
    for (size_t i=0;i<sizeof(prefixes)/sizeof(*prefixes);++i) {
        size_t n=strlen(prefixes[i]);
        if(length>=n+32+6&&!memcmp(request->source,prefixes[i],n)){
            out->kind=(RoleLevelKind)i;prefixLength=n;break;
        }
    }
    if(!prefixLength)return false;
    char text[PATTERN_PACKET_LIMIT];
    memcpy(text, request->source, length); text[length] = 0;
    if (strlen(text) != length) return false;
    const char *p = text + prefixLength;
    for (int32_t i = 0; i < 32; ++i)
        if (!((p[i] >= '0' && p[i] <= '9') || (p[i] >= 'a' && p[i] <= 'f'))) return false;
    if (p[32] != ':') return false;
    memcpy(out->owner, p, 32); out->owner[32] = 0; p += 33;
    if (!patternNumber(&p, &out->id) || *p++ != ':' || !patternNumber(&p, &out->target) ||
        *p++ != ':' || out->target < 1 ||
        (out->kind == ROLE_LEVEL ? (out->target > 7 || (!out->id && out->target != 7)) :
            (!out->id || out->target > 3))) return false;
    out->count = 0;
    do {
        int32_t id;
        if (out->count == ROLE_LIMIT || !patternNumber(&p, &id) || id <= 0 ||
            (out->count && out->ids[out->count-1] >= id)) return false;
        out->ids[out->count++] = id;
        if (!*p) break;
        if (*p++ != ',') return false;
    } while (true);
    return out->id == 0 || patternIndex(out->ids, out->count, out->id) >= 0;
}
static bool roleLevelsMatch(RoleLevelRequest r, RoleLevels l) {
    if (r.count != l.count) return false;
    for (int32_t i = 0; i < r.count; ++i) if (r.ids[i] != l.rows[i].id) return false;
    return true;
}
static bool roleLevelsConfirmed(RoleLevelRequest r, RoleLevels l) {
    if (!roleLevelsMatch(r,l)) return false;
    for (int32_t i = 0; i < r.count; ++i) {
        RoleLevel row=l.rows[i];
        if ((!r.id || r.id == row.id) &&
            (r.kind==ROLE_ACTIVE ? row.active : r.kind==ROLE_PASSIVE ? row.passive : row.level) != r.target)
            return false;
        if (!r.id && r.kind==ROLE_LEVEL && (row.active!=3||row.passive!=3)) return false;
    }
    return true;
}
static RoleLevel expectedRoleStep(RoleLevel row) {
    switch (++row.level) {
        case 2: row.pool = 1; break;
        case 3: row.active = 2; break;
        case 4: row.passive = 2; break;
        case 5: row.exclusive = 1; break;
        case 6: row.active = 3; break;
        case 7: row.passive = 3; break;
    }
    return row;
}
static bool readRoleByID(MahjongLiveProfile p, Object *handle, int32_t id, RoleLevel *row) {
    Object *role;
    return profileCurrent(p, handle) && callChecked(roleAPI.getRole, handle, (void *[]){&id}, &role) &&
        readRoleLevel(role, row) && row->id == id && profileCurrent(p, handle);
}
static CurrencyOutcome executeRoleSkill(RoleLevelRequest r, MahjongLiveProfile p,Object *handle,
                                       RoleLevels before,int32_t *actual,bool *hasActual) {
    int index=patternIndex(r.ids,r.count,r.id);
    if(index<0||!profileCurrent(p,handle))return CURRENCY_NOT_STARTED;
    RoleLevel expected=before.rows[index],current={0};
    int32_t id=r.id;
    Object *role;
    if(!callChecked(roleAPI.getRole,handle,(void *[]){&id},&role)||
       !readRoleLevel(role,&current)||!sameRoleLevel(expected,current)||!profileCurrent(p,handle))
        return CURRENCY_NOT_STARTED;
    Field *field=r.kind==ROLE_ACTIVE?roleAPI.active:roleAPI.passive;
    int32_t *value=r.kind==ROLE_ACTIVE?&expected.active:&expected.passive;
    if(*value==r.target){*actual=r.target;*hasActual=true;return CURRENCY_CONFIRMED;}
    *value=r.target;
    // The installed role record owns these independent typed Int32 fields.
    // Stock CharacterLevelUp writes the same object, but would also change
    // level/pools. Do not touch active battle instances or a second role.
    managed.field_set_value(role,field,value);
    if(!readRoleLevel(role,&current)||!sameRoleLevel(expected,current)||!profileCurrent(p,handle))
        return CURRENCY_UNCONFIRMED;
    MahjongObservation after={0};MahjongLiveProfile next={0};RoleLevels updated={0};
    if(!observeMahjong(&after,&next)||!readRoleLevels(next,handle,&updated)||!roleLevelsMatch(r,updated))
        return CURRENCY_UNCONFIRMED;
    before.rows[index]=expected;
    if(!sameRoleLevels(&before,&updated))return CURRENCY_UNCONFIRMED;
    *actual=r.target;*hasActual=true;return CURRENCY_CONFIRMED;
}
static CurrencyOutcome executeRoleLevels(RoleLevelRequest r, int32_t *actual, bool *hasActual) {
    MahjongObservation o = {0}; MahjongLiveProfile p = {0}; RoleLevels before = {0};
    if (!profileBinding.token[0] || strcmp(profileBinding.token,r.owner) || !observeMahjong(&o,&p))
        return CURRENCY_NOT_STARTED;
    Object *handle = profileHandle(o);
    if (!readRoleLevels(p,handle,&before) || !roleLevelsMatch(r,before)) return CURRENCY_NOT_STARTED;
    if (r.kind != ROLE_LEVEL) return executeRoleSkill(r,p,handle,before,actual,hasActual);
    for (int32_t i = 0; i < before.count; ++i)
        if ((!r.id || r.id == before.rows[i].id) && before.rows[i].level > r.target) return CURRENCY_NOT_STARTED;
    bool started = false;
    for (int32_t i = 0; i < before.count; ++i) {
        RoleLevel row = before.rows[i];
        if (r.id && r.id != row.id) continue;
        while (row.level < r.target) {
            RoleLevel current = {0};
            if (!readRoleByID(p,handle,row.id,&current) || !sameRoleLevel(current,row))
                return started ? CURRENCY_UNCONFIRMED : CURRENCY_NOT_STARTED;
            RoleLevel expected = expectedRoleStep(row);
            Object *box; int32_t id = row.id, level = expected.level;
            started = true;
            // The normal character operation applies only that target level
            // milestone and ordinary game saves; perform each crossed level.
            bool invoked = callChecked(roleAPI.raise, handle, (void *[]){&id,&level}, &box);
            void *raw = invoked && isObject(box,api.boolean) ? managed.object_unbox(box) : NULL;
            RoleLevel next = {0};
            if (!raw || !*(uint8_t *)raw || !readRoleByID(p,handle,id,&next) || !sameRoleLevel(expected,next))
                return CURRENCY_UNCONFIRMED;
            row = next;
        }
        // Bulk max includes already level-seven roles with separately lowered skills.
        if (!r.id && (row.active != 3 || row.passive != 3)) {
            RoleLevel current={0}; Object *role; int32_t id=row.id;
            if(!profileCurrent(p,handle)||!callChecked(roleAPI.getRole,handle,(void *[]){&id},&role)||
               !readRoleLevel(role,&current)||!sameRoleLevel(row,current)||!profileCurrent(p,handle))
                return started?CURRENCY_UNCONFIRMED:CURRENCY_NOT_STARTED;
            int32_t maximum=3;
            started=true;
            if(row.active!=maximum) managed.field_set_value(role,roleAPI.active,&maximum);
            if(row.passive!=maximum) managed.field_set_value(role,roleAPI.passive,&maximum);
            row.active=row.passive=maximum;
            if(!readRoleLevel(role,&current)||!sameRoleLevel(row,current)||!profileCurrent(p,handle))
                return CURRENCY_UNCONFIRMED;
        }
        before.rows[i]=row;
    }
    MahjongObservation after = {0}; MahjongLiveProfile next = {0}; RoleLevels updated = {0};
    *hasActual = observeMahjong(&after,&next) && readRoleLevels(next,handle,&updated) && roleLevelsConfirmed(r,updated);
    if (*hasActual && !sameRoleLevels(&before,&updated)) *hasActual=false;
    if (*hasActual) *actual = r.target;
    return *hasActual ? CURRENCY_CONFIRMED : started ? CURRENCY_UNCONFIRMED : CURRENCY_NOT_STARTED;
}
#endif
