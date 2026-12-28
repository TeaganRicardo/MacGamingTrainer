#ifndef MGT_LOP_PERCENT_H
#define MGT_LOP_PERCENT_H

#include <stdint.h>

// The workbench declares whole percentages and the packet carries Float32.
// Recover that exact integer before multiplying or dividing a count. Widening
// 1.30f to double and truncating 100 * factor otherwise settles 129.
// A 64-bit product covers every signed game count at all admitted rates.
static inline int64_t lop_factor_percent(double factor) {
    if (!(factor > 0 && factor <= 10)) return 0;
    int32_t percent = (int32_t)(factor * 100 + 0.5);
    return factor == percent / 100.0 || factor == percent / 100.f ? percent : 0;
}

#endif
