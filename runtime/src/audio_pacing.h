#pragma once
#include <stdint.h>
#include <stdlib.h>

static inline uint32_t nx_latency_frames(const char *value) {
    if (!value) return 40 * 48;
    char *end;
    long ms = strtol(value, &end, 10);
    if (*end || ms < 5 || ms > 300) ms = 40;
    return (uint32_t)ms * 48;
}

typedef struct { uint64_t read, since; int stalled; } NxDrain;
enum { NX_READY, NX_WAIT, NX_DROP };
static inline int nx_drain_check(NxDrain *d, uint64_t now, uint64_t read, int paused, int full) {
    if (!full || paused || read != d->read || !d->since) {
        d->since = now;
        d->read = read;
        d->stalled = 0;
    }
    if (!full) return NX_READY;
    if (paused || now - d->since < 500000000ull) return NX_WAIT;
    d->stalled = 1;
    return NX_DROP;
}
