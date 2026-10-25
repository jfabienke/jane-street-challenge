// ============================================================================
// File: sim/sbb05_tb.cpp
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// SBB Block: SBB-05 (Timing, Pacing & Fractional-N Baud Engine-Let)
// Description: Rigorous C++ Verilator testbench for SBB-05 timing subsystem.
// ============================================================================

#include <iostream>
#include <cassert>
#include <memory>
#include <verilated.h>
#include "Vsbb05_time.h"

static void tick(Vsbb05_time* top, uint64_t& cycle) {
    top->clk = 0;
    top->eval();
    top->clk = 1;
    top->eval();
    cycle++;
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto top = std::make_unique<Vsbb05_time>();
    uint64_t cycle = 0;

    std::cout << "=== Running SBB-05 Rigorous Verilator Testbench ===" << std::endl;

    // Reset sequence
    top->clk = 0;
    top->rst_n = 0;
    top->core_paused = 0;
    top->ucode_timer_start = 0;
    top->ucode_timer_sel = 0;
    top->ucode_timer_mode = 1; // Periodic
    top->csr_timer0_reload_lo = 8;
    top->csr_timer0_reload_hi = 0;
    top->csr_timer0_frac = 0;
    top->csr_timer1_reload_lo = 10;
    top->csr_timer1_reload_hi = 0;
    top->csr_timer1_frac = 0;
    top->csr_timer_sample_pt = 2;
    top->csr_prescaler_div = 0;
    top->csr_glitch_width = 1;
    top->csr_glitch_trigger = 0;
    top->csr_timestamp_cfg = 0;
    top->csr_timer_resync = 0;
    top->csr_event_latch_ctrl = 0;
    top->csr_cond_pin_sel = 0;
    top->csr_deser_in_pin = 0;
    top->sync_uio_in = 0;
    top->tx_frame_busy = 0;
    top->timer1_arm_half_bit = 0;
    top->timer1_arm_full_bit = 0;
    top->timer1_abort_halt = 0;
    top->sfd_event = 0;
    top->hft_match = 0;
    top->glitch_arm_strobe = 0;
    top->clear_glitch_trig = 0;
    top->clear_event_latch = 0;

    for (int i = 0; i < 5; ++i) tick(top.get(), cycle);
    top->rst_n = 1;
    tick(top.get(), cycle);

    // ------------------------------------------------------------------------
    // Test 1: Timer 0 Periodic Integer Baud Countdown (N=8)
    // ------------------------------------------------------------------------
    std::cout << "[Test 1] Timer 0 Periodic Integer Baud Countdown (N=8)..." << std::endl;
    top->csr_timer0_reload_lo = 8;
    top->csr_timer0_frac = 0;
    top->ucode_timer_sel = 0;
    top->ucode_timer_mode = 1; // Periodic
    top->ucode_timer_start = 1;
    tick(top.get(), cycle);
    top->ucode_timer_start = 0;

    // Wait for first zero pulse
    while (!top->timer0_zero) tick(top.get(), cycle);
    uint64_t t1 = cycle;

    // Wait for second zero pulse
    tick(top.get(), cycle);
    while (!top->timer0_zero) tick(top.get(), cycle);
    uint64_t t2 = cycle;

    assert((t2 - t1) == 8);
    std::cout << "  -> Period exact 8 cycles verified!" << std::endl;

    // ------------------------------------------------------------------------
    // Test 2: Timer 0 Additive Fractional-N Cycle Stretching (N=4, F=128)
    // ------------------------------------------------------------------------
    std::cout << "[Test 2] Additive Fractional-N Cycle Stretching (N=4, F=128)..." << std::endl;
    top->csr_timer0_reload_lo = 4;
    top->csr_timer0_frac = 128; // 0.5 cycles -> alternating 4 and 5 cycles
    top->ucode_timer_start = 1;
    tick(top.get(), cycle);
    top->ucode_timer_start = 0;

    while (!top->timer0_zero) tick(top.get(), cycle);
    uint64_t last_t = cycle;
    uint64_t sum_intervals = 0;

    for (int i = 0; i < 4; ++i) {
        tick(top.get(), cycle);
        while (!top->timer0_zero) tick(top.get(), cycle);
        uint64_t dt = cycle - last_t;
        last_t = cycle;
        sum_intervals += dt;
        assert(dt == 4 || dt == 5);
    }
    assert(sum_intervals == 18);
    std::cout << "  -> Fractional-N 4-interval sum is exactly 18 cycles (average 4.5)!" << std::endl;

    // ------------------------------------------------------------------------
    // Test 3: CAN Sample-Point Strobe
    // ------------------------------------------------------------------------
    std::cout << "[Test 3] CAN Arbitration Sample-Point Strobe..." << std::endl;
    top->csr_timer0_reload_lo = 10;
    top->csr_timer0_frac = 0;
    top->csr_timer_sample_pt = 3;
    top->ucode_timer_start = 1;
    tick(top.get(), cycle);
    top->ucode_timer_start = 0;

    bool saw_sample_pt = false;
    while (!top->timer0_zero) {
        if (top->timer0_sample_strobe) {
            assert(top->timer0_cnt == 3);
            saw_sample_pt = true;
        }
        tick(top.get(), cycle);
    }
    assert(saw_sample_pt);
    std::cout << "  -> CAN sample point strobe correctly asserted at count = 3!" << std::endl;

    // ------------------------------------------------------------------------
    // Test 4: Timer 1 Asynchronous RX Pacing (Half-Bit Delay + Full-Bit Reload)
    // ------------------------------------------------------------------------
    std::cout << "[Test 4] Timer 1 RX Half-Bit Arming & Full-Bit Pacing..." << std::endl;
    top->csr_timer1_reload_lo = 10; // Half-bit = 5 cycles
    top->csr_timer1_reload_hi = 0;

    top->timer1_arm_half_bit = 1;
    tick(top.get(), cycle);
    top->timer1_arm_half_bit = 0;
    uint64_t arm_time = cycle;

    while (!top->timer1_zero) tick(top.get(), cycle);
    uint64_t half_time = cycle;
    assert((half_time - arm_time) == 5);
    std::cout << "  -> Half-bit delay is exact floor(10/2) = 5 cycles!" << std::endl;

    // Mid-bit check passed, arm full bit
    uint64_t arm_full_time = cycle;
    top->timer1_arm_full_bit = 1;
    tick(top.get(), cycle);
    top->timer1_arm_full_bit = 0;

    while (!top->timer1_zero) tick(top.get(), cycle);
    uint64_t full_time = cycle;
    assert((full_time - arm_full_time) == 10);
    std::cout << "  -> Full-bit period exact 10 cycles!" << std::endl;

    // Abort halt
    top->timer1_abort_halt = 1;
    tick(top.get(), cycle);
    top->timer1_abort_halt = 0;
    for (int i = 0; i < 20; ++i) {
        tick(top.get(), cycle);
        assert(!top->timer1_zero);
    }
    std::cout << "  -> Timer 1 remained halted after abort!" << std::endl;

    // ------------------------------------------------------------------------
    // Test 5: 20 ns Cycle-Exact Glitch Pulse Generation
    // ------------------------------------------------------------------------
    std::cout << "[Test 5] Cycle-Exact Glitch Pulse Generation..." << std::endl;
    top->csr_glitch_width = 1; // 1 clock cycle = 20 ns at 50 MHz
    top->csr_glitch_trigger = 1; // 1 = Manual arm strobe
    top->glitch_arm_strobe = 1;
    tick(top.get(), cycle);
    top->glitch_arm_strobe = 0;

    assert(top->glitch_pulse_out == 1);
    assert(top->glitch_trig == 1);
    tick(top.get(), cycle);
    assert(top->glitch_pulse_out == 0);
    std::cout << "  -> Glitch pulse width was exactly 1 cycle (20 ns)!" << std::endl;

    // ------------------------------------------------------------------------
    // Test 6: 32-Bit Hardware Timestamp Capture
    // ------------------------------------------------------------------------
    std::cout << "[Test 6] 32-Bit Hardware Timestamp Capture..." << std::endl;
    top->csr_timestamp_cfg = 0x04; // Pin edge: [1:0]=00, [3:2]=01 (rising edge on pin 2)
    top->csr_cond_pin_sel = 2;
    top->sync_uio_in = 0x00;
    tick(top.get(), cycle);
    top->sync_uio_in = 0x04; // Edge on pin 2
    tick(top.get(), cycle);
    tick(top.get(), cycle);

    uint32_t ts = top->csr_timestamp_b0 | (top->csr_timestamp_b1 << 8) |
                  (top->csr_timestamp_b2 << 16) | (top->csr_timestamp_b3 << 24);
    assert(ts > 0);
    assert(top->freerun_timestamp > 0);
    std::cout << "  -> Hardware timestamp captured non-zero count: " << ts << std::endl;

    // ------------------------------------------------------------------------
    // Test 7: Core Pause Freezes Counters
    // ------------------------------------------------------------------------
    std::cout << "[Test 7] Core Pause Freezes Counters..." << std::endl;
    top->csr_timer0_reload_lo = 10;
    top->ucode_timer_start = 1;
    tick(top.get(), cycle);
    top->ucode_timer_start = 0;
    tick(top.get(), cycle);

    top->core_paused = 1;
    tick(top.get(), cycle);
    uint16_t frozen = top->timer0_cnt;
    for (int i = 0; i < 5; ++i) {
        tick(top.get(), cycle);
        assert(top->timer0_cnt == frozen);
    }
    top->core_paused = 0;
    tick(top.get(), cycle);
    assert(top->timer0_cnt == (frozen - 1));
    std::cout << "  -> Core pause freeze and smooth resume confirmed!" << std::endl;

    std::cout << "[SUCCESS] SBB-05 Rigorous Verilator testbench passed 100%!" << std::endl;
    return 0;
}
