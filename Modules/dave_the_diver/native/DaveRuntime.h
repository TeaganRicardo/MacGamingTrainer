#ifndef MGT_DAVE_RUNTIME_H
#define MGT_DAVE_RUNTIME_H
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

/* Engine-facing values are sampled together on the game main thread.
 * Zero identity means the corresponding action is not safe in this scene.
 * A replacement diver or weapon must get a fresh nonzero identity. */
typedef struct {
    uint64_t diver, weapon;
    float oxygen, capacity, time_scale;
    int32_t ammo, magazine;
} DaveFrame;

typedef struct {
    DaveFrame (*read)(void);
    void (*refill)(uint64_t diver, float amount);
    void (*reload)(uint64_t diver, uint64_t weapon, int32_t rounds);
    void (*scale)(float rate);
} DaveRuntime;

enum { DAVE_OXYGEN = 1, DAVE_AMMO = 2, DAVE_SLOW = 4, DAVE_FAST = 8, DAVE_RESET = 16 };

int MGTDaveStart(const char *path, DaveRuntime api, char *diagnostic, size_t size);
void MGTDaveUpdate(void);
#endif
