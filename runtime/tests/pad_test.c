// cc -std=c11 runtime/tests/pad_test.c -lm -o /tmp/pad_test && /tmp/pad_test
#include "../src/pad.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    uint8_t map[16];
    for (int i = 0; i < 16; i++) map[i] = (uint8_t)i;
    for (unsigned i = 0; i <= 65535; i++) assert(nx_pad_map((uint16_t)i, map) == i);
    map[0] = 1; map[1] = 0;
    assert(nx_pad_map(0x31, map) == 0x32); // both clicks stay held while A/B swap

    NxPadQueue q = {0};
    NxPad p = {0};
    p.buttons = 3;
    nx_pad_update(&q, p);
    p.buttons = 2;
    nx_pad_update(&q, p);
    assert(nx_pad_sample(&q).buttons == 3);
    assert(nx_pad_sample(&q).buttons == 2);
    p.buttons = 4;
    nx_pad_update(&q, p);
    q = (NxPadQueue){0};
    assert(nx_pad_sample(&q).buttons == 0);

    nx_pad_axis(p.left, .08f, .08f, .12f, 1, 0);
    assert(!p.left[0] && !p.left[1]);
    nx_pad_axis(p.left, .6f, 0, .2f, 1, 0);
    assert(p.left[0] >= 16383 && p.left[0] <= 16384);
    nx_pad_axis(p.right, 1, 1, .12f, 2, 1);
    assert(p.right[0] == 23169 && p.right[1] == -23169);
    nx_pad_axis(p.left, -1, 0, .12f, 1, 0);
    int32_t out[2], touch[2] = {3000, -2000};
    assert(nx_pad_merge(out, touch, p.left, 0, 16) == (1u << 16));
    assert(out[0] == -32767 && !out[1]);
    assert(nx_pad_merge(out, touch, p.right, 0, 20) == (12u << 20));
    assert(out[0] == 23169 && out[1] == -23169);
    assert(!nx_pad_merge(out, touch, p.right, 1, 20));
    assert(out[0] == 3000 && out[1] == -2000);
    NxPad physical = {1, {0, 16000}, {1000, 2000}};
    NxPad screen = {3, {10000, 0}, {0, 0}};
    NxPad merged = nx_pad_combine(physical, screen);
    assert(merged.buttons == 3 && merged.left[1] == 0 && merged.right[1] == 2000);
    merged = nx_pad_combine(physical, (NxPad){0});
    assert(merged.buttons == 1 && merged.left[1] == 16000);
    puts("Controller input tests passed.");
    return 0;
}
