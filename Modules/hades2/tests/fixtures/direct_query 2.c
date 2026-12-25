/* Minimal query library fixture for Hades II Direct attach (#1488). */
#include <stddef.h>
#include <stdint.h>

__attribute__((visibility("default")))
int MGTNativeEffectQueryInstall(void *state, uintptr_t base, char *diagnostic, size_t capacity) {
    (void)state;
    (void)base;
    if (diagnostic != NULL && capacity != 0) diagnostic[0] = 0;
    return 0;
}
