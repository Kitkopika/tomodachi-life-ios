#include "../src/audio_pacing.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    const char *invalid[] = {NULL, "", "0", "-3", "20ms", "301", "999999999999999"};
    for (size_t i = 0; i < sizeof invalid / sizeof invalid[0]; i++)
        assert(nx_latency_frames(invalid[i]) == 1920);
    assert(nx_latency_frames("5") == 240 && nx_latency_frames("300") == 14400);
    NxDrain d = {0};
    assert(nx_drain_check(&d, 1, 100, 0, 1) == NX_WAIT);
    assert(nx_drain_check(&d, 500000001, 100, 0, 1) == NX_DROP);
    assert(nx_drain_check(&d, 600000001, 101, 0, 1) == NX_WAIT);
    assert(nx_drain_check(&d, 700000001, 102, 0, 0) == NX_READY);
    assert(nx_drain_check(&d, 9000000000ull, 102, 1, 1) == NX_WAIT);
    assert(nx_drain_check(&d, 9000000001ull, 102, 0, 1) == NX_WAIT);
    assert(nx_drain_check(&d, 9600000001ull, 102, 0, 1) == NX_DROP);
    assert(nx_drain_check(&d, 9600000002ull, 103, 0, 0) == NX_READY);
    assert(!d.stalled);
    puts("Audio pacing tests passed.");
    return 0;
}
