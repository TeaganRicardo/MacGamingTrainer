#ifndef MGT_MAHJONG_MANAGED_H
#define MGT_MAHJONG_MANAGED_H
#include "ManagedMethodMetadata.h"
#include <dlfcn.h>
#include <string.h>

// Metadata remains valid for this loaded IL2CPP image; scene objects are
// resolved anew on the main thread, never cached across commands.
#include "ManagedApi.h"
static MGTManagedApi managed;

static const Image *gameImage, *coreImage;
static const char *currencyNames[] = {
    "cashTokenCount", "pullTokenCount", "fragmentCount", "lowTokenCount", "premiumTokenCount"
};
enum { CURRENCY_COUNT = sizeof(currencyNames) / sizeof(*currencyNames) };
static struct {
    Class *unityObject, *manager, *global, *saver, *gameSaver, *account, *currency, *integer, *boolean;
    const Method *identity, *isAlive;
    Field *managerInstance, *globalInstance, *managerSaver, *managerGameSaver, *gameSaverSlot,
          *saverAccount, *accountCurrency, *currencies[CURRENCY_COUNT];
} api;
static bool resolveManaged(void *image) {
    if (!mgtManagedResolveCommon(&managed, image)) return false;
#define BIND(name) MGT_MANAGED_BIND(&managed, image, name)
    BIND(get_corlib); BIND(class_get_interfaces);
    BIND(class_get_element_class); BIND(class_get_rank); BIND(class_get_name); BIND(class_get_namespace);
    BIND(string_length); BIND(string_chars);
    BIND(array_new); BIND(gc_wbarrier_set_field); BIND(array_length); BIND(array_get_byte_length); BIND(array_element_size); BIND(array_object_header_size);
    BIND(type_is_byref); BIND(class_is_inited); BIND(class_is_valuetype); BIND(class_value_size);
    BIND(object_new); BIND(string_new); BIND(value_box);
    BIND(field_get_value); BIND(field_set_value); BIND(field_get_offset); BIND(field_get_flags); BIND(object_get_virtual_method);
    BIND(field_get_value_object); BIND(class_is_enum); BIND(class_enum_basetype);
    BIND(gchandle_new_weakref); BIND(gchandle_get_target); BIND(gchandle_free);
#undef BIND
    return true;
}
static bool exactType(const Type *type, Class *expected) {
    return type && expected && !managed.type_is_byref(type) && managed.class_from_type(type) == expected;
}
static const Method *signature(Class *owner, const char *name, bool isStatic, Class *result,
                               unsigned count, Class *const params[]) {
    if (!owner || !result) return NULL;
    void *cursor = NULL;
    const Method *selected = NULL, *m;
    const MGTManagedMethodShape shape = {count, isStatic};
    while ((m = managed.class_get_methods(owner, &cursor))) {
        uint32_t implementation;
        if (!mgtManagedNameMatches(managed.method_get_name(m), name) || managed.method_is_generic(m) ||
            !mgtManagedMethodKindMatches(shape, managed.method_get_flags(m, &implementation)) ||
            !mgtManagedParameterCountMatches(shape, managed.method_get_param_count(m)) ||
            !exactType(managed.method_get_return_type(m), result)) continue;
        unsigned i = 0;
        while (i < count && exactType(managed.method_get_param(m, i), params[i])) ++i;
        if (i == count) {
            if (selected) return NULL; // ambiguity is not a callable binding
            selected = m;
        }
    }
    return selected;
}
static const Method *getter(Class *owner, const char *name, bool isStatic, Class *result) {
    return signature(owner, name, isStatic, result, 0, NULL);
}
static Field *typedField(Class *owner, const char *name, Class *expected, bool isStatic) {
    if (!owner || !expected) return NULL;
    Field *field = managed.class_get_field_from_name(owner, name);
    const uint32_t staticAttribute = UINT32_C(0x0010);
    return field && exactType(managed.field_get_type(field), expected) &&
        isStatic == ((managed.field_get_flags(field) & staticAttribute) != 0) ? field : NULL;
}
static bool isObject(Object *value, Class *type) {
    return mgtManagedIsObject(&managed, value, type);
}
static bool callChecked(const Method *method, Object *object, void **args, Object **result) {
    return mgtManagedInvoke(&managed, method, object, args, result);
}
static bool readInt(const Method *method, Object *object, int32_t *out) {
    Object *box;
    if (!callChecked(method, object, NULL, &box)) return false;
    void *raw = isObject(box, api.integer) ? managed.object_unbox(box) : NULL;
    if (!raw) return false;
    memcpy(out, raw, sizeof(*out));
    return true;
}
typedef enum { OWNER_UNKNOWN, OWNER_ABSENT, OWNER_PRESENT } OwnerObservation;
static const char *ownerObservationName(OwnerObservation observation) {
    switch (observation) {
    case OWNER_ABSENT: return "absent";
    case OWNER_PRESENT: return "present";
    default: return "unknown";
    }
}
static OwnerObservation unityIdentity(Object *value, Class *type, int32_t *identity) {
    if (!value) return OWNER_ABSENT;
    if (!isObject(value, type) || !isObject(value, api.unityObject)) return OWNER_UNKNOWN;
    Object *box;
    if (!callChecked(api.isAlive, NULL, (void *[]){value}, &box)) return OWNER_UNKNOWN;
    void *raw = isObject(box, api.boolean) ? managed.object_unbox(box) : NULL;
    if (!raw) return OWNER_UNKNOWN;
    if (!*(uint8_t *)raw) return OWNER_ABSENT;
    return readInt(api.identity, value, identity) && *identity != 0 ? OWNER_PRESENT : OWNER_UNKNOWN;
}
// No game-specific property getter is invoked for a pure observation. In
// particular do not trigger class initialization when a game is still loading.
static bool staticObject(Class *owner, Field *field, Class *type, Object **value) {
    if (!field || !managed.class_is_inited(owner)) return false;
    *value = NULL;
    managed.field_static_get_value(field, value);
    return !*value || isObject(*value, type);
}
static bool objectField(Object *owner, Field *field, Class *type, Object **value) {
    if (!owner || !field) return false;
    *value = NULL;
    managed.field_get_value(owner, field, value);
    return !*value || isObject(*value, type);
}
static bool bindManaged(void) {
    Domain *domain = managed.domain_get();
    const Image *core = managed.get_corlib(), *unity = NULL, *game = NULL;
    if (!domain || !core || !managed.thread_current()) return false;
    const Image *images[2] = {0};
    mgtManagedImages(&managed, domain, (const char *[]){"UnityEngine.CoreModule.dll", "MaJiang.dll"}, images, 2);
    unity = images[0]; game = images[1];
    if (!unity || !game) return false;
    gameImage = game; coreImage = core;
    api.unityObject = managed.class_from_name(unity, "UnityEngine", "Object");
    api.manager = managed.class_from_name(game, "MaJiang.GM", "GameManager");
    api.global = managed.class_from_name(game, "MaJiang", "GlobalDataCenter");
    api.saver = managed.class_from_name(game, "MaJiang.GM", "Saver");
    api.gameSaver = managed.class_from_name(game, "MaJiang.GM", "GameSaver");
    api.account = managed.class_from_name(game, "MaJiang", "AccountGameData");
    api.currency = managed.class_from_name(game, "MaJiang", "CurrencyData");
    api.integer = managed.class_from_name(core, "System", "Int32");
    api.boolean = managed.class_from_name(core, "System", "Boolean");
    if (!api.unityObject || !api.manager || !api.global || !api.saver || !api.gameSaver ||
        !api.account || !api.currency || !api.integer || !api.boolean) return false;
    // Parent relationships and reference shape are runtime metadata facts,
    // not assumptions from C# names or a pointer's presence.
    if (!managed.class_is_assignable_from(api.unityObject, api.manager) ||
        !managed.class_is_assignable_from(api.unityObject, api.global) ||
        managed.class_is_valuetype(api.saver) || managed.class_is_valuetype(api.gameSaver) ||
        managed.class_is_valuetype(api.account) || managed.class_is_valuetype(api.currency)) return false;
    api.identity = getter(api.unityObject, "GetInstanceID", false, api.integer);
    api.isAlive = signature(api.unityObject, "op_Implicit", true, api.boolean, 1, (Class *[]){api.unityObject});
    api.managerInstance = typedField(api.manager, "<Instance>k__BackingField", api.manager, true);
    api.globalInstance = typedField(api.global, "<Instance>k__BackingField", api.global, true);
    api.managerSaver = typedField(api.manager, "<Saver>k__BackingField", api.saver, false);
    api.managerGameSaver = typedField(api.manager, "<GameSaver>k__BackingField", api.gameSaver, false);
    api.gameSaverSlot = typedField(api.gameSaver, "_saverSlotIndex", api.integer, false);
    api.saverAccount = typedField(api.saver, "_accountGameData", api.account, false);
    api.accountCurrency = typedField(api.account, "currency", api.currency, false);
    for (size_t i = 0; i < CURRENCY_COUNT; ++i)
        api.currencies[i] = typedField(api.currency, currencyNames[i], api.integer, false);
    return api.identity && api.isAlive && api.managerInstance && api.globalInstance &&
           api.managerSaver && api.managerGameSaver && api.gameSaverSlot;
}
typedef struct {
    OwnerObservation managerObservation, globalObservation, saveObservation;
    bool hasCurrencies;
    int32_t managerInstance, globalInstance, saveSlot, currencies[CURRENCY_COUNT];
} MahjongObservation;
static bool sameSave(Object *manager, Object *saver, Object *gameSaver, int32_t slot) {
    Object *now, *saveNow, *slotOwnerNow;
    int32_t slotAgain;
    if (!staticObject(api.manager, api.managerInstance, api.manager, &now) || now != manager ||
        !objectField(manager, api.managerSaver, api.saver, &saveNow) || saveNow != saver ||
        !objectField(manager, api.managerGameSaver, api.gameSaver, &slotOwnerNow) || slotOwnerNow != gameSaver)
        return false;
    managed.field_get_value(gameSaver, api.gameSaverSlot, &slotAgain);
    return slotAgain == slot;
}
static bool currentNativeSave(Object **manager, Object **saver, Object **gameSaver, int32_t *slot) {
    int32_t id = 0;
    if (!staticObject(api.manager, api.managerInstance, api.manager, manager) ||
        unityIdentity(*manager, api.manager, &id) != OWNER_PRESENT ||
        !objectField(*manager, api.managerSaver, api.saver, saver) || !*saver ||
        !objectField(*manager, api.managerGameSaver, api.gameSaver, gameSaver) || !*gameSaver ||
        !api.gameSaverSlot) return false;
    managed.field_get_value(*gameSaver, api.gameSaverSlot, slot);
    return *slot >= 0 && sameSave(*manager, *saver, *gameSaver, *slot);
}
typedef struct {
    Object *manager, *saver, *gameSaver, *account, *currency;
    int32_t slot;
} MahjongLiveProfile;
static bool observeMahjong(MahjongObservation *out, MahjongLiveProfile *profile) {
    if (!managed.thread_current()) return false;
    Object *manager, *global;
    if (staticObject(api.manager, api.managerInstance, api.manager, &manager))
        out->managerObservation = unityIdentity(manager, api.manager, &out->managerInstance);
    if (staticObject(api.global, api.globalInstance, api.global, &global))
        out->globalObservation = unityIdentity(global, api.global, &out->globalInstance);
    if (out->managerObservation != OWNER_PRESENT) return true;
    Object *saver, *gameSaver;
    if (!objectField(manager, api.managerSaver, api.saver, &saver) ||
        !objectField(manager, api.managerGameSaver, api.gameSaver, &gameSaver)) return true;
    if (!saver || !gameSaver) {
        Object *now, *saveNow, *slotNow;
        if (staticObject(api.manager, api.managerInstance, api.manager, &now) && now == manager &&
            objectField(manager, api.managerSaver, api.saver, &saveNow) && saveNow == saver &&
            objectField(manager, api.managerGameSaver, api.gameSaver, &slotNow) && slotNow == gameSaver)
            out->saveObservation = OWNER_ABSENT;
        return true;
    }
    int32_t slot;
    managed.field_get_value(gameSaver, api.gameSaverSlot, &slot);
    if (slot < 0 || !sameSave(manager, saver, gameSaver, slot)) return true;
    out->saveSlot = slot;
    out->saveObservation = OWNER_PRESENT;
    Object *account, *currency;
    if (!objectField(saver, api.saverAccount, api.account, &account) ||
        !objectField(account, api.accountCurrency, api.currency, &currency) || !currency) return true;
    for (size_t i = 0; i < CURRENCY_COUNT; ++i) {
        if (!api.currencies[i]) return true;
        managed.field_get_value(currency, api.currencies[i], &out->currencies[i]);
    }
    Object *accountAgain, *currencyAgain;
    out->hasCurrencies = sameSave(manager, saver, gameSaver, slot) &&
        objectField(saver, api.saverAccount, api.account, &accountAgain) && accountAgain == account &&
        objectField(account, api.accountCurrency, api.currency, &currencyAgain) && currencyAgain == currency;
    if (!out->hasCurrencies && !sameSave(manager, saver, gameSaver, slot))
        out->saveObservation = OWNER_UNKNOWN;
    if (out->hasCurrencies && profile)
        *profile = (MahjongLiveProfile){manager, saver, gameSaver, account, currency, slot};
    return true;
}
#endif
