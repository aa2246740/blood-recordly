// 在 C 内直接批量调用发布库，Python 的参数转换和调度在计时区间外。
#include <stdint.h>
#include <stddef.h>
#include <time.h>

typedef int32_t (*suggest_fn)(const uint32_t *, size_t, const uint32_t *, size_t,
                              uint32_t *, size_t, uint32_t);

uint64_t measure_batch(suggest_fn suggest, const uint32_t *clicks, size_t n,
                       const uint32_t *spans, size_t m, uint32_t *out, size_t cap,
                       uint32_t duration, int32_t expected, unsigned calls) {
    uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (unsigned i = 0; i < calls; ++i) {
        if (suggest(clicks, n, spans, m, out, cap, duration) != expected) return 0;
    }
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start;
}
