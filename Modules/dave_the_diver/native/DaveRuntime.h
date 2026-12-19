#ifndef MGT_DAVE_RUNTIME_H
#define MGT_DAVE_RUNTIME_H
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

enum {
    DAVE_OXYGEN = 1, DAVE_AMMO = 2, DAVE_SPEED = 4, DAVE_DRONES = 8,
    DAVE_RESET = 16, DAVE_DAMAGE = 32, DAVE_TRAPS = 64,
    DAVE_EDIT = 128
};

// Numeric fields are sent by index. Availability is independent of the value,
// so zero rounds or zero remaining calls can still be edited.
typedef enum {
    AIR, CAPACITY, ROUNDS, MAGAZINE, DRONES, TRAPS, SWIM, DEPTH, HIT_GRACE,
    BREATH_TIME, SPEED, METRIC_COUNT
} DaveMetric;

typedef struct {
    uint64_t diver, weapon;
    float value[METRIC_COUNT];
    uint32_t metrics;
    int32_t base_rounds;
    uint8_t protected;
} DaveFrame;

static inline void daveRecord(DaveFrame *frame, DaveMetric key, float value) {
    frame->value[key] = value;
    frame->metrics |= 1u << key;
}

typedef struct {
    DaveFrame (*read)(void);
    bool (*protect)(uint64_t diver, uint8_t bit, bool enabled);
    bool (*edit)(uint64_t diver, uint64_t weapon, DaveMetric key, float value);
    bool (*scale)(float rate);
} DaveRuntime;

int MGTDaveStart(const char *path, DaveRuntime api, char *diagnostic, size_t size);
void MGTDaveUpdate(void);
#endif
