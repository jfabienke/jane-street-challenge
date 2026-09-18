// ============================================================================
// File: sim/sbb03_tb.cpp
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Description: Verilator C++ testbench for SBB-03 Sequencer & Branch Control Engine.
// ============================================================================

#include <iostream>
#include <cassert>
#include <memory>
#include "Vsbb03_seq.h"
#include "verilated.h"

static void tick(Vsbb03_seq* top) {
    top->clk = 0;
    top->eval();
    top->clk = 1;
    top->eval();
}

static void reset(Vsbb03_seq* top) {
    top->rst_n = 0;
    top->core_run = 1;
    top->next_addr_sel = 0;
    top->cond_code = 0; // COND_ALWAYS
    top->loop_ctrl = 0;
    top->branch_target = 0;
    top->imm_val = 0;
    top->imm_dest = 0;
    top->uio_in = 0;
    top->csr_cond_pin_sel = 0;
    top->timer0_zero = 0;
    top->timer1_zero = 0;
    top->crc_valid = 0;
    top->tx_fifo_empty = 0;
    top->tx_fifo_full = 0;
    top->rx_fifo_empty = 0;
    top->rx_fifo_full = 0;
    top->stuff_err = 0;
    top->arb_lost = 0;
    top->glitch_trig = 0;
    top->tx_frame_done = 0;
    top->tx_frame_busy = 0;
    top->rx_frame_done = 0;
    top->csr_trap_vector = 0x80;

    for (int i = 0; i < 5; i++) tick(top);
    top->rst_n = 1;
    tick(top);
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto top = std::make_unique<Vsbb03_seq>();

    std::cout << "=== Running SBB-03 Verilator Testbench ===" << std::endl;
    reset(top.get());

    // ------------------------------------------------------------------------
    // Test 1: Sequential PC Stepping
    // ------------------------------------------------------------------------
    std::cout << "[Test 1] Sequential stepping (PC+1)..." << std::endl;
    for (int i = 0; i < 5; i++) {
        std::cout << "  Cycle " << i << ": fetch pc=" << (int)top->pc << " exec_pc=" << (int)top->exec_pc << std::endl;
        tick(top.get());
    }
    assert(top->exec_pc > 0);
    std::cout << "  -> Sequential fetch passed!" << std::endl;

    // ------------------------------------------------------------------------
    // Test 2: Relative Branch with Delay Slot Rule 0
    // ------------------------------------------------------------------------
    std::cout << "[Test 2] Relative branch (+4) from exec_pc..." << std::endl;
    // Set up relative branch +4
    uint8_t branch_from = top->exec_pc;
    top->next_addr_sel = 1; // BRANCH_REL
    top->cond_code = 0;     // COND_ALWAYS
    top->branch_target = 4; // +4 offset
    tick(top.get());

    // Next cycle: delay slot executes
    top->next_addr_sel = 0; // NOP in delay slot
    top->branch_target = 0;
    assert(top->in_delay_slot == 1);
    assert(top->exec_pc == (uint8_t)(branch_from + 1));
    std::cout << "  -> Delay slot executed at exec_pc=" << (int)top->exec_pc << " (in_delay_slot=1)" << std::endl;

    // Next cycle: target executes! Target should be branch_from + 4
    tick(top.get());
    assert(top->in_delay_slot == 0);
    assert(top->exec_pc == (uint8_t)(branch_from + 4));
    std::cout << "  -> Branch target landed at exec_pc=" << (int)top->exec_pc << " (expected " << (int)(branch_from + 4) << ")" << std::endl;

    // ------------------------------------------------------------------------
    // Test 3: Absolute Branch via IMM
    // ------------------------------------------------------------------------
    std::cout << "[Test 3] Absolute branch to 0x50..." << std::endl;
    top->next_addr_sel = 2; // BRANCH_ABS
    top->cond_code = 0;     // COND_ALWAYS
    top->imm_val = 0x50;
    top->imm_dest = 2;      // BRANCH_ABS destination
    tick(top.get());

    // Delay slot
    top->next_addr_sel = 0;
    assert(top->in_delay_slot == 1);
    tick(top.get());

    // Target
    assert(top->exec_pc == 0x50);
    std::cout << "  -> Absolute branch landed at exec_pc=0x" << std::hex << (int)top->exec_pc << std::dec << std::endl;

    // ------------------------------------------------------------------------
    // Test 4: Illegal Instruction Trap on Delay Slot Branch
    // ------------------------------------------------------------------------
    std::cout << "[Test 4] Illegal branch inside delay slot detection..." << std::endl;
    // Cycle 1: Branch
    top->next_addr_sel = 1; // BRANCH_REL
    top->branch_target = 2;
    tick(top.get());

    // Cycle 2: Attempt another branch in delay slot (ILLEGAL!)
    top->next_addr_sel = 1; // BRANCH_REL in delay slot!
    top->branch_target = 3;
    tick(top.get());

    assert(top->illegal_insn_trap == 1);
    std::cout << "  -> illegal_insn_trap correctly asserted on delay slot branch!" << std::endl;

    // Clear branch request
    top->next_addr_sel = 0;
    top->branch_target = 0;
    tick(top.get());
    assert(top->illegal_insn_trap == 0);

    // ------------------------------------------------------------------------
    // Test 5: Hardware Loop Counter Priority
    // ------------------------------------------------------------------------
    std::cout << "[Test 5] Hardware Loop Subsystem (count=3)..." << std::endl;
    // Load counter with 3
    top->loop_ctrl = 1; // LOOP_LOAD
    top->imm_val = 3;
    top->imm_dest = 0;  // LOOP_COUNT destination
    tick(top.get());
    assert(top->loop_cnt == 3);

    // Decrement & branch loop
    top->loop_ctrl = 2; // LOOP_DECR_BRANCH
    top->branch_target = 0xFE; // -2 offset (6-bit signed)
    tick(top.get());
    assert(top->loop_cnt == 2);

    tick(top.get());
    assert(top->loop_cnt == 1);

    tick(top.get());
    assert(top->loop_cnt == 0);
    std::cout << "  -> Hardware loop completed 3 iterations successfully!" << std::endl;

    std::cout << "[SUCCESS] SBB-03 All Verilator test assertions passed cleanly!" << std::endl;
    return 0;
}
