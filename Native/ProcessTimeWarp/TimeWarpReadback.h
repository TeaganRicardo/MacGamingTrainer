/* Read-only ABI and receipt values, shared by the helper and its clients.
 * No dynamic loading, dispatch, installation or target selection lives here. */
#ifndef MGT_PROCESS_TIME_WARP_READBACK_H
#define MGT_PROCESS_TIME_WARP_READBACK_H

#include <math.h>
#include <stdbool.h>
#include <stdint.h>

#define MGT_TIME_WARP_ABI 2u
#define MGT_MIN_SPEED 0.0
#define MGT_MAX_SPEED 10.0

enum {
    MGT_TW_RESULT_OK = 0u,
    MGT_TW_RESULT_ABI_MISMATCH = 1u,
    MGT_TW_RESULT_INSTALL_ERR = 2u,
    MGT_TW_RESULT_STATE_UNKNOWN = 3u,
    MGT_TW_RESULT_NO_CLOCK_BINDINGS = 4u,
    MGT_TW_RESULT_SET_FAILED = 5u,
    MGT_TW_RESULT_HELPER_MISSING = 6u,
    MGT_TW_RESULT_LOAD_FAILED = 7u,
    MGT_TW_RESULT_LOADED_SYMBOLS_MISSING = 8u
};

static inline bool mgt_time_warp_compatible_abi(uint32_t observed) {
    return observed == MGT_TIME_WARP_ABI;
}
static inline bool mgt_time_warp_valid_coefficient(double observed) {
    return isfinite(observed) && observed >= MGT_MIN_SPEED && observed <= MGT_MAX_SPEED;
}
/* Evidence about an observed effective coefficient, not a policy for
 * choosing whether to send SET or RESET for a requested target. */
static inline bool mgt_time_warp_neutral_readback(double observed) {
    return mgt_time_warp_valid_coefficient(observed) && fabs(observed - 1.0) <= 1e-6;
}
#endif
