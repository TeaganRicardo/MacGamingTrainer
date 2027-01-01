#ifndef MGT_DAVE_MANAGED_H
#define MGT_DAVE_MANAGED_H
#include "DaveRuntime.h"
#include "ManagedMethodMetadata.h"
#include <math.h>
#include <string.h>

// A small subset of the IL2CPP embedding API. All managed values are opaque.
// Only keep class and method metadata between samples, never scene objects.
#include "ManagedApi.h"

typedef struct {
    Class *player, *gun;
    const Method *find, *identity, *instance, *enabled, *initialized, *itemsLoaded;
    const Method *breath, *surface, *tutorial, *depleting, *immune;
    const Method *inventory, *handler, *spec, *base;
    int32_t gunSlot;
    bool hasGun;
} Dive;
static MGTManagedApi engine;
static Dive dive;
// One native getter/setter pair per metric. The specialized accessors
// still own conversion, dynamic bounds and multi-argument writes.
static const Method *metricGet[METRIC_COUNT], *metricSet[METRIC_COUNT];

// Nested C# declarations have no top-level entry in the assembly name index.
// Restrict lookup to the declaring class, including when names are reused.
static Class *nestedClass(Class *owner, const char *name) {
    if (!owner || !engine.class_get_nested_types || !engine.class_get_name) return NULL;
    void *cursor = NULL;
    Class *candidate;
    while ((candidate = engine.class_get_nested_types(owner, &cursor))) {
        const char *candidateName = engine.class_get_name(candidate);
        if (mgtManagedNameMatches(candidateName, name)) return candidate;
    }
    return NULL;
}

// Match overloads by arity and signature. A NULL result class is only used
// for closed generic return values whose concrete class is checked on use.
static const Method *signature(Class *owner, const char *name, bool isStatic, Class *result,
                               unsigned count, Class *const params[]) {
    if (!owner) return NULL;
    void *cursor = NULL;
    const MGTManagedMethodShape shape = {count, isStatic};
    const Method *m;
    while ((m = engine.class_get_methods(owner, &cursor))) {
        uint32_t implementation;
        if (!mgtManagedNameMatches(engine.method_get_name(m), name) || engine.method_is_generic(m)) continue;
        const uint32_t flags = engine.method_get_flags(m, &implementation);
        if (!mgtManagedMethodKindMatches(shape, flags) || !mgtManagedParameterCountMatches(shape, engine.method_get_param_count(m)) ||
            (result && engine.class_from_type(engine.method_get_return_type(m)) != result)) continue;
        unsigned i = 0;
        while (i < count && params[i] && engine.class_from_type(engine.method_get_param(m, i)) == params[i]) ++i;
        if (i == count) return m;
    }
    return NULL;
}

static const Method *method(Class *owner, const char *name, bool isStatic, Class *result, Class *input) {
    return result ? signature(owner, name, isStatic, result, input ? 1 : 0, &input) : NULL;
}

static void bindProperty(DaveMetric key, Class *owner, Class *type, Class *empty,
                         const char *get, const char *set) {
    metricGet[key] = method(owner, get, false, type, NULL);
    metricSet[key] = method(owner, set, false, empty, type);
}

static Object *call(const Method *method, Object *target, void **args) {
    Object *result;
    return mgtManagedInvoke(&engine, method, target, args, &result) ? result : NULL;
}

static bool readValue(const Method *method, Object *target, void *value, size_t size) {
    return mgtManagedCallValue(&engine, method, target, NULL, value, size);
}

static bool flag(Object *target, const Method *method, bool expected) {
    uint8_t result;
    return readValue(method, target, &result, sizeof(result)) && result == expected;
}

typedef struct {
    Object *player, *breath, *gun, *loot, *signal, *save, *movement, *grater, *tools, *goldPanel;
    Object *owner[METRIC_COUNT];
    float staminaMax, batteryDuration;
    DaveFlags locks;
} Scene;

static bool invoke(const Method *m, Object *target, void **args) {
    return mgtManagedInvoke(&engine, m, target, args, NULL);
}

static bool setValue(const Method *setter, Object *target, void *value) {
    return invoke(setter, target, (void *[]){value});
}

static uint32_t identity(Object *target) {
    uint32_t id;
    return target && readValue(dive.identity, target, &id, sizeof(id)) ? id : 0;
}

// Active-only searches omit pooled and off-screen objects. A null result
// from Unity means an old instance is gone. An exception is not evidence of
// destruction. Keep only numeric identities between samples.
static bool recordedInstance(uint32_t id, Class *type, Object **value) {
    if (!id || !type || !dive.instance) return false;
    Exception *error = NULL;
    Object *found = engine.runtime_invoke(dive.instance, NULL, (void *[]){&id}, &error);
    if (error) return false;
    *value = found && engine.class_is_assignable_from(type, engine.object_get_class(found)) ? found : NULL;
    return !*value || identity(*value) == id;
}

#endif
