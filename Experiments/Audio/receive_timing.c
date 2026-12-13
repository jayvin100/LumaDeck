// Pure receiver accounting. No network, decoder, or device access.
#include <assert.h>
#include <stdio.h>
#include <chiaki/ld_timing.h>

int main(void)
{
    LDReceiveClock state = {0};
    state.pending.has_loss = true;
    state.pending.expiries = 1;
    assert(!ld_take_observation(&state).delivered); // Parameter sets.
    ld_arriving(&state, 65535, 1000, true);
    ld_arriving(&state, 0, 1800, false);
    ld_arriving(&state, 65535, 2900, true);
    ld_releasing(&state, 65535, 1000, 17000);
    ld_releasing(&state, 65535, 2900, 17000);
    ld_delivering(&state, 65535, 17100, false);
    LDFrameObservation a = ld_take_observation(&state);
    assert(a.delivered && a.matched && a.no_parity && !a.repaired);
    assert(a.queue_us == 16000 && a.assembly_us == 16100);
    assert(a.expiries == 1 && a.has_loss && a.loss == 0 && !a.has_target);
    ld_releasing(&state, 0, 1800, 17500);
    ld_delivering(&state, 0, 18000, true);
    LDFrameObservation b = ld_take_observation(&state);
    assert(b.matched && b.repaired && !b.no_parity);
    assert(!b.expiries && !b.has_loss && b.assembly_us == 16200);
    ld_arriving(&state, 1, 19000, false);
    ld_arriving(&state, 17, 20000, false);
    ld_delivering(&state, 1, 20500, false);
    assert(!ld_take_observation(&state).matched);
    ld_delivering(&state, 17, 21000, false);
    assert(ld_take_observation(&state).assembly_us == 1000);
    ld_arriving(&state, 2, 30000, false);
    ld_delivering(&state, 2, 1100000, false);
    assert(!ld_take_observation(&state).matched);
    puts("Verified queue and assembly timing, headers, wrapping, collisions and stale observations.");
    return 0;
}
