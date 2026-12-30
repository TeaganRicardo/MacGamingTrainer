#ifndef MGT_DAVE_MANAGED_H
#define MGT_DAVE_MANAGED_H
#include "DaveRuntime.h"
#include "ManagedMethodMetadata.h"
#include <math.h>
#include <string.h>

// A small subset of the IL2CPP embedding API. All managed values are opaque.
// Only keep class and method metadata between samples, never scene objects.
typedef struct Il2CppClass Class;
typedef struct Il2CppDomain Domain;
typedef struct Il2CppAssembly Assembly;
typedef struct Il2CppImage Image;
typedef struct Il2CppType Type;
typedef struct MethodInfo Method;
typedef struct FieldInfo Field;
typedef struct Il2CppObject Object;
typedef struct Il2CppException Exception;

typedef struct {
    Domain *(*domain_get)(void);
    const Assembly **(*domain_get_assemblies)(Domain *, size_t *);
    const Image *(*assembly_get_image)(const Assembly *);
    const char *(*image_get_name)(const Image *);
    const Image *(*get_corlib)(void);
    Class *(*class_from_name)(const Image *, const char *, const char *);
    Class *(*class_get_nested_types)(Class *, void **);
    const char *(*class_get_name)(Class *);
    const Method *(*class_get_methods)(Class *, void **);
    const Type *(*class_get_type)(Class *);
    Class *(*class_from_type)(const Type *);
    bool (*type_is_byref)(const Type *);
    const char *(*method_get_name)(const Method *);
    uint32_t (*method_get_flags)(const Method *, uint32_t *);
    bool (*method_is_generic)(const Method *);
    uint32_t (*method_get_param_count)(const Method *);
    const Type *(*method_get_param)(const Method *, uint32_t);
    const Type *(*method_get_return_type)(const Method *);
    Object *(*type_get_object)(const Type *);
    Object *(*runtime_invoke)(const Method *, void *, void **, Exception **);
    void *(*object_unbox)(Object *);
    Field *(*class_get_field_from_name)(Class *, const char *);
    size_t (*field_get_offset)(Field *);
    const Type *(*field_get_type)(Field *);
    void (*field_static_get_value)(Field *, void *);
    Class *(*class_get_parent)(Class *);
    void (*field_set_value)(Object *, Field *, void *);
    Object *(*field_get_value_object)(Field *, Object *);
    Class *(*object_get_class)(Object *);
    bool (*class_is_assignable_from)(Class *, Class *);
    void *(*thread_current)(void);
} Engine;

typedef struct {
    Class *player, *gun;
    const Method *find, *identity, *instance, *enabled, *initialized, *itemsLoaded;
    const Method *breath, *surface, *tutorial, *depleting, *immune;
    const Method *inventory, *handler, *spec, *base;
    int32_t gunSlot;
    bool hasGun;
} Dive;
static Engine engine;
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
    if (!method) return NULL;
    Exception *exception = NULL;
    Object *result = engine.runtime_invoke(method, target, args, &exception);
    return exception ? NULL : result;
}

static bool readValue(const Method *method, Object *target, void *value, size_t size) {
    Object *box = call(method, target, NULL);
    void *raw = box ? engine.object_unbox(box) : NULL;
    if (!raw) return false;
    memcpy(value, raw, size);
    return true;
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
    if (!m) return false;
    Exception *exception = NULL;
    engine.runtime_invoke(m, target, args, &exception);
    return !exception;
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
