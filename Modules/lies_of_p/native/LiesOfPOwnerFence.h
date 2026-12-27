#ifndef MGT_LOP_OWNER_FENCE_H
#define MGT_LOP_OWNER_FENCE_H

#include <stdbool.h>

// A synchronous game delegate may replace the world or character before
// returning. Recheck the captured owner before and after each actual write.
typedef struct {
    bool (*current)(void *);
    void *context;
} LOPOwnerFence;

static inline bool lop_owner_current(LOPOwnerFence fence) {
    return !fence.current || fence.current(fence.context);
}

#endif
