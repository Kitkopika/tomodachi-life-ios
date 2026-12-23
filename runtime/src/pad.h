#pragma once
#include <stdint.h>
#include <math.h>

typedef struct {
    uint64_t buttons;
    int32_t left[2], right[2];
} NxPad;

typedef struct {
    NxPad held;
    uint64_t taps;
} NxPadQueue;

static inline NxPad nx_pad_combine(NxPad physical, NxPad screen) {
    physical.buttons |= screen.buttons;
    for (int i = 0; i < 2; i++) {
        if (screen.left[0] || screen.left[1]) physical.left[i] = screen.left[i];
        if (screen.right[0] || screen.right[1]) physical.right[i] = screen.right[i];
    }
    return physical;
}

static inline void nx_pad_update(NxPadQueue *q, NxPad next) {
    q->taps |= next.buttons & ~q->held.buttons;
    q->held = next;
}

static inline NxPad nx_pad_sample(NxPadQueue *q) {
    NxPad p = q->held;
    p.buttons |= q->taps;
    q->taps = 0;
    return p;
}

static inline void nx_pad_axis(int32_t out[2], float x, float y, float dead, float gain, int invertY) {
    float r = hypotf(x, y);
    out[0] = out[1] = 0;
    if (!isfinite(r) || r <= dead || dead < 0 || dead >= 1) return;
    float scale = fminf(1, (r - dead) * gain / (1 - dead)) / r;
    out[0] = (int32_t)(32767 * (x * scale));
    out[1] = (int32_t)(32767 * ((invertY ? -y : y) * scale));
}

static inline uint64_t nx_pad_map(uint16_t raw, const uint8_t map[16]) {
    uint64_t buttons = 0;
    for (int i = 0; i < 16; i++)
        if ((raw & (1u << i)) && map[i] < 16) buttons |= UINT64_C(1) << map[i];
    return buttons;
}

// A gesture takes over only its own stick. Derive directions from the stick actually sent.
static inline uint64_t nx_pad_merge(int32_t out[2], const int32_t fallback[2], const int32_t axis[2], int touch, int shift) {
    int active = !touch && (axis[0] || axis[1]);
    out[0] = active ? axis[0] : fallback[0];
    out[1] = active ? axis[1] : fallback[1];
    if (!active) return 0;
    unsigned bits = (out[0] < -16384) | ((out[1] > 16384) << 1) |
                    ((out[0] > 16384) << 2) | ((out[1] < -16384) << 3);
    return (uint64_t)bits << shift;
}

void nx_hid_pad(const NxPad *pad);
