#ifndef MGT_MANAGED_API_H
#define MGT_MANAGED_API_H
#include <dlfcn.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

// Opaque Unity IL2CPP embedding API. The table describes the supported
// ARM64 ABI; each Pack binds only its own required and optional symbols.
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
    Class *(*class_get_element_class)(Class *);
    uint32_t (*class_get_rank)(const Class *);
    const char *(*class_get_namespace)(Class *);
    int32_t (*string_length)(Object *);
    const uint16_t *(*string_chars)(Object *);
    Object *(*array_new)(Class *, uintptr_t);
    void (*gc_wbarrier_set_field)(Object *, void **, void *);
    uint32_t (*array_length)(Object *);
    uint32_t (*array_get_byte_length)(Object *);
    int32_t (*array_element_size)(const Class *);
    uint32_t (*array_object_header_size)(void);
    Class *(*class_get_interfaces)(Class *, void **);
    bool (*class_is_inited)(Class *);
    bool (*class_is_valuetype)(Class *);
    int32_t (*class_value_size)(Class *, uint32_t *);
    bool (*class_is_enum)(Class *);
    const Type *(*class_enum_basetype)(Class *);
    Object *(*object_new)(Class *);
    Object *(*string_new)(const char *);
    Object *(*value_box)(Class *, void *);
    void (*field_get_value)(Object *, Field *, void *);
    uint32_t (*field_get_flags)(Field *);
    const Method *(*object_get_virtual_method)(Object *, const Method *);
    uintptr_t (*gchandle_new_weakref)(Object *, bool);
    Object *(*gchandle_get_target)(uintptr_t);
    void (*gchandle_free)(uintptr_t);
    Field *(*class_get_fields)(Class *, void **);
    const char *(*field_get_name)(Field *);
} MGTManagedApi;

// No superset of required exports: only the common 21 are resolved here.
// A Pack's remaining exports retain its own required/optional policy.
#define MGT_MANAGED_BIND(api, image, name) \
    if (!((api)->name = dlsym(image, "il2cpp_" #name))) return false

static inline bool mgtManagedResolveCommon(MGTManagedApi *api, void *image) {
#define BIND(name) MGT_MANAGED_BIND(api, image, name)
    BIND(domain_get); BIND(domain_get_assemblies); BIND(assembly_get_image);
    BIND(image_get_name); BIND(class_from_name); BIND(class_get_methods);
    BIND(class_from_type); BIND(method_get_name); BIND(method_get_flags);
    BIND(method_is_generic); BIND(method_get_param_count); BIND(method_get_param);
    BIND(method_get_return_type); BIND(runtime_invoke); BIND(object_unbox);
    BIND(class_get_field_from_name); BIND(field_get_type); BIND(field_static_get_value);
    BIND(object_get_class); BIND(class_is_assignable_from); BIND(thread_current);
#undef BIND
    return true;
}

// Find the requested assembly images in one scan; later matching entries
// replace earlier ones, as in all three Pack binders.
static inline void mgtManagedImages(const MGTManagedApi *api, Domain *domain,
        const char *const names[], const Image *images[], size_t length) {
    size_t count = 0;
    const Assembly **assemblies = api->domain_get_assemblies(domain, &count);
    for (size_t i = 0; assemblies && i < count; ++i) {
        const Image *image = api->assembly_get_image(assemblies[i]);
        const char *name = image ? api->image_get_name(image) : NULL;
        if (!name) continue;
        for (size_t j = 0; j < length; ++j)
            if (!strcmp(name, names[j])) images[j] = image;
    }
}

static inline bool mgtManagedIsObject(const MGTManagedApi *api, Object *value, Class *type) {
    return value && type && api->class_is_assignable_from(type, api->object_get_class(value));
}

// Transport success means the invocation did not throw. It says nothing
// about the game effect. Keep the raw returned object for callers that
// distinguish it; the caller must check success before consuming it.
static inline bool mgtManagedInvoke(const MGTManagedApi *api, const Method *method,
        Object *owner, void **args, Object **result) {
    if (!method) return false;
    Exception *exception = NULL;
    Object *value = api->runtime_invoke(method, owner, args, &exception);
    if (result) *result = value;
    return exception == NULL;
}

static inline bool mgtManagedCallValue(const MGTManagedApi *api, const Method *method,
        Object *owner, void **args, void *out, size_t size) {
    Object *box;
    if (!mgtManagedInvoke(api, method, owner, args, &box) || !box) return false;
    void *raw = api->object_unbox(box);
    if (!raw) return false;
    memcpy(out, raw, size);
    return true;
}
#endif
