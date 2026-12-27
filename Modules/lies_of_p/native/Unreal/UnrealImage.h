#ifndef MGT_UNREAL_IMAGE_H
#define MGT_UNREAL_IMAGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// Base of the verified executable, never the address of the pack library.
// The build tool resolves exact symbol names relative to __TEXT once.
typedef uintptr_t MGTUnrealImage;
static inline void *mgt_unreal_address(MGTUnrealImage image, uintptr_t rva) {
    return image && rva && rva <= UINTPTR_MAX - image ? (void *)(image + rva) : NULL;
}

#endif
