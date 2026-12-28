#ifndef MGT_MANAGED_METHOD_METADATA_H
#define MGT_MANAGED_METHOD_METADATA_H
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

// Pure IL2CPP metadata checks for native adapters. Inputs are immutable
// descriptions, not a runtime, target object, address or method to invoke.
static inline bool mgtManagedNameMatches(const char *observed, const char *expected) {
    return observed && expected && strcmp(observed, expected) == 0;
}

typedef struct {
    uint32_t parameterCount;
    bool isStatic;
} MGTManagedMethodShape;

// Keep the checks separate: an adapter can reject the wrong method kind
// without querying parameter metadata on that candidate.
static inline bool mgtManagedMethodKindMatches(MGTManagedMethodShape expected, uint32_t flags) {
    const uint32_t staticAttribute = UINT32_C(0x0010);
    return expected.isStatic == ((flags & staticAttribute) != 0);
}

static inline bool mgtManagedParameterCountMatches(MGTManagedMethodShape expected, uint32_t parameterCount) {
    return expected.parameterCount == parameterCount;
}
#endif
