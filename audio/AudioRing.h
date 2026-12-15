#pragma once
#include <stdatomic.h>
#include <stdint.h>
#include <string.h>

// A single writer and a single reader. All positions count interleaved samples.
// Publishing only complete frames preserves channel order on wrap or overrun.
enum { ringCapacity = 32768, ringMask = ringCapacity - 1 };
typedef struct {
    _Atomic uint32_t read, written;
    float samples[ringCapacity];
} AudioRing;
_Static_assert(ATOMIC_INT_LOCK_FREE == 2, "realtime audio requires lock-free counters");

static inline uint32_t buffered(AudioRing *r) {
    uint32_t pos = atomic_load_explicit(&r->read, memory_order_acquire);
    return atomic_load_explicit(&r->written, memory_order_acquire) - pos;
}
static inline void discard(AudioRing *r) {
    atomic_store(&r->read, atomic_load(&r->written));
}
static inline uint32_t produce(AudioRing *r, const float *samples, uint32_t count) {
    uint32_t pos = atomic_load_explicit(&r->written, memory_order_relaxed);
    uint32_t space = ringCapacity - (pos - atomic_load_explicit(&r->read, memory_order_acquire));
    if (count > space) count = space;
    uint32_t offset = pos & ringMask;
    uint32_t head = ringCapacity - offset;
    if (head > count) head = count;
    memcpy(r->samples + offset, samples, head * sizeof(float));
    memcpy(r->samples, samples + head, (count - head) * sizeof(float));
    atomic_store_explicit(&r->written, pos + count, memory_order_release);
    return count;
}
static inline uint32_t consume(AudioRing *r, float *samples, uint32_t count) {
    uint32_t pos = atomic_load_explicit(&r->read, memory_order_relaxed);
    uint32_t available = atomic_load_explicit(&r->written, memory_order_acquire) - pos;
    if (count > available) count = available;
    uint32_t offset = pos & ringMask;
    uint32_t head = ringCapacity - offset;
    if (head > count) head = count;
    memcpy(samples, r->samples + offset, head * sizeof(float));
    memcpy(samples + head, r->samples, (count - head) * sizeof(float));
    atomic_store_explicit(&r->read, pos + count, memory_order_release);
    return count;
}
static inline void play(AudioRing *r, float *samples, uint32_t count) {
    uint32_t n = consume(r, samples, count);
    memset(samples + n, 0, (count - n) * sizeof(float));
}
