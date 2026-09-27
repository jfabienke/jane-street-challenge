// ============================================================================
// File: sim/sbb01_tb.cpp
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Description: Rigorous Verilator testbench for SBB-01 Shift & Serialization Datapath.
//              Tests TX idle-high holding, RX 10-bit 8N1 UART framing, right-aligned
//              holding register, framing error detection, overrun detection,
//              CRC autonomous auto-stepping, and CRC-to-serializer load path.
// ============================================================================

#include <iostream>
#include <cassert>
#include <memory>
#include "Vsbb01_shift.h"
#include "verilated.h"

static void tick(Vsbb01_shift* top) {
    top->clk = 0;
    top->eval();
    top->clk = 1;
    top->eval();
}

static void reset(Vsbb01_shift* top) {
    top->rst_n = 0;
    top->shift_en = 0;
    top->shift_dir = 0;
    top->shift_amt = 0;
    top->shift_load = 0;
    top->crc_en = 0;
    top->crc_reset = 0;
    top->rx_fifo_push_ucode = 0;
    top->timer0_strobe = 0;
    top->timer1_strobe = 0;
    top->sync_uio_in = 0xFF; // All lines high by default (idle bus)
    top->csr_crc_poly_b0 = 0; top->csr_crc_poly_b1 = 0; top->csr_crc_poly_b2 = 0; top->csr_crc_poly_b3 = 0;
    top->csr_crc_config = 0;
    top->csr_crc_seed_b0 = 0; top->csr_crc_seed_b1 = 0; top->csr_crc_seed_b2 = 0; top->csr_crc_seed_b3 = 0;
    top->csr_crc_expect_b0 = 0; top->csr_crc_expect_b1 = 0; top->csr_crc_expect_b2 = 0; top->csr_crc_expect_b3 = 0;
    top->csr_tx_frame_len = 10;
    top->csr_rx_frame_len = 10;
    top->csr_tx_shifter_ctrl = 0;
    top->csr_rx_shifter_ctrl = 0;
    top->csr_shift_clk_pin = 0;
    top->csr_shift_clk_edge = 0;
    top->csr_deser_in_pin = 0;
    top->csr_error_clear = 0;
    top->csr_hft_hash_lo = 0;
    top->csr_hft_hash_hi = 0;
    top->csr_hft_cfg = 0;
    top->tx_fifo_head = 0;

    for (int i = 0; i < 5; i++) tick(top);
    top->rst_n = 1;
    tick(top);
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto top = std::make_unique<Vsbb01_shift>();

    std::cout << "=== Running SBB-01 Rigorous Verilator Testbench ===" << std::endl;
    reset(top.get());

    // ------------------------------------------------------------------------
    // Test 1: TX Serializer 10-Bit Frame (UART 8N1) & Post-Frame Idle High
    // ------------------------------------------------------------------------
    std::cout << "[Test 1] TX Serializer 10-bit frame (UART 8N1: start=0, data=0xA5, stop=1)..." << std::endl;
    // Frame: bit0=0 (start), bits 1..8 = 0xA5 (10100101), bit9=1 (stop)
    // In binary: 1 10100101 0 = 0x34A
    uint32_t uart_word = 0x0000034A;
    top->tx_fifo_head = uart_word;
    top->csr_tx_frame_len = 10;
    top->csr_tx_shifter_ctrl = 0x01; // Timer0 clock (01), LSB first (dir=0)
    top->shift_load = 1;
    tick(top.get());
    top->shift_load = 0;

    assert(top->tx_frame_busy == 1);
    assert(top->tx_serial_out == 0); // Start bit (bit 0)

    // Step 9 bits via timer0_strobe
    for (int bit = 1; bit <= 9; bit++) {
        top->timer0_strobe = 1;
        tick(top.get());
        top->timer0_strobe = 0;
        int expected_bit = (uart_word >> bit) & 1;
        assert(top->tx_serial_out == expected_bit);
    }

    // On the 10th strobe, frame should complete: stop bit period ends
    top->timer0_strobe = 1;
    tick(top.get());
    top->timer0_strobe = 0;

    assert(top->tx_frame_done == 1);
    assert(top->tx_frame_busy == 0);

    // CRITICAL CHECK: Line MUST remain HIGH (1'b1) when idle!
    assert(top->tx_serial_out == 1);
    for (int i = 0; i < 10; i++) {
        tick(top.get());
        assert(top->tx_serial_out == 1);
    }
    std::cout << "  -> TX Serialization passed and confirmed line idles HIGH!" << std::endl;

    // ------------------------------------------------------------------------
    // Test 2: RX Deserializer 10-Bit Frame (UART 8N1), Right Alignment & Framing
    // ------------------------------------------------------------------------
    std::cout << "[Test 2] RX Deserializer 8N1 frame: start-edge, mid-bit sample, right-alignment..." << std::endl;
    top->csr_rx_frame_len = 10; // 10-bit wire frame: start + 8 data + stop
    // CSR_RX_SHIFTER_CTRL:
    //   [1:0] = 2'b10 (Timer 1 per SBB-07 §4)
    //   [2]   = 1'b0 (dir = Right / LSB-first)
    //   [3]   = 1'b1 (auto_arm)
    //   [4]   = 1'b1 (auto_push)
    //   [5]   = 1'b1 (framing_check)
    top->csr_rx_shifter_ctrl = (1 << 5) | (1 << 4) | (1 << 3) | 0b10;
    top->csr_deser_in_pin = 1; // RX pin is sync_uio_in[1]
    top->sync_uio_in = 0xFF;   // Bus idle high
    tick(top.get());

    // Falling edge on pin 1 -> triggers half-bit delay arm
    top->sync_uio_in = 0xFD; // sync_uio_in[1] = 0 (Start bit)
    tick(top.get());
    assert(top->timer1_arm_half_bit == 1);

    // Mid-bit check of start bit (strobe arrives while line is still low)
    top->timer1_strobe = 1;
    tick(top.get());
    top->timer1_strobe = 0;
    assert(top->timer1_arm_full_bit == 1);
    std::cout << "  -> Start bit verified at mid-bit!" << std::endl;

    // Feed 8 data bits: 0xA5 = 10100101 (LSB first: 1, 0, 1, 0, 0, 1, 0, 1)
    uint8_t payload = 0xA5;
    for (int i = 0; i < 8; i++) {
        int b = (payload >> i) & 1;
        top->sync_uio_in = b ? 0xFF : 0xFD;
        top->timer1_strobe = 1;
        tick(top.get());
        top->timer1_strobe = 0;
    }

    // Now feed stop bit: 1'b1
    top->sync_uio_in = 0xFF; // Stop bit is high
    top->timer1_strobe = 1;
    tick(top.get());
    top->timer1_strobe = 0;

    // Verify completion
    assert(top->rx_frame_done == 1);
    assert(top->rx_framing_err == 0);
    assert(top->rx_overrun == 0);
    assert(top->timer1_abort_halt == 1); // Timer 1 halted after frame
    // CRITICAL: Verify right-alignment in holding register! Payload 0xA5 must be in [7:0]
    assert((top->rx_holding_data & 0xFF) == payload);
    assert(top->rx_holding_data == 0x000000A5);
    std::cout << "  -> RX 8N1 payload captured right-aligned: 0x" << std::hex
              << (top->rx_holding_data & 0xFF) << std::dec << std::endl;

    // ------------------------------------------------------------------------
    // Test 2B: Framing Error Detection on Invalid Stop Bit
    // ------------------------------------------------------------------------
    std::cout << "[Test 2B] RX Framing Error Detection on low stop bit..." << std::endl;
    // Clear previous frame
    top->rx_fifo_push_ucode = 1;
    tick(top.get());
    top->rx_fifo_push_ucode = 0;
    top->sync_uio_in = 0xFF; // idle
    tick(top.get());

    // Start bit
    top->sync_uio_in = 0xFD;
    tick(top.get());
    top->timer1_strobe = 1;
    tick(top.get());
    top->timer1_strobe = 0;

    // 8 data bits
    for (int i = 0; i < 8; i++) {
        top->sync_uio_in = 0xFF;
        top->timer1_strobe = 1;
        tick(top.get());
        top->timer1_strobe = 0;
    }

    // Invalid stop bit: line held LOW (0'b0)
    top->sync_uio_in = 0xFD; // low stop bit!
    top->timer1_strobe = 1;
    tick(top.get());
    top->timer1_strobe = 0;

    assert(top->rx_framing_err == 1);
    std::cout << "  -> Framing error correctly latched on low stop bit!" << std::endl;

    // Clear error via csr_error_clear
    top->csr_error_clear = 1;
    tick(top.get());
    top->csr_error_clear = 0;
    assert(top->rx_framing_err == 0);
    std::cout << "  -> Framing error flag cleared via csr_error_clear!" << std::endl;

    // ------------------------------------------------------------------------
    // Test 3: Autonomous CRC Auto-Stepping & Serializer Load Path
    // ------------------------------------------------------------------------
    std::cout << "[Test 3] CRC Autonomous Auto-Stepping & TX Serializer Load..." << std::endl;
    // Configure USB CRC-5: poly=0x05, seed=0x1F, width=5 (encoded as 4: 5-1)
    top->csr_crc_poly_b0 = 0x05;
    top->csr_crc_config = 4; // width minus 1 = 4 (exact width 5)
    top->csr_crc_seed_b0 = 0x1F;
    top->csr_crc_expect_b0 = 0x0C;
    top->crc_reset = 1;
    tick(top.get());
    top->crc_reset = 0;

    // Feed USB SETUP token bits: ADDR=0, ENDP=0 (11 zero bits)
    // With autonomous RX auto-stepping enabled (CSR_RX_SHIFTER_CTRL[6] = 1)
    top->csr_rx_shifter_ctrl = (1 << 6) | (1 << 3) | 0b10;
    top->sync_uio_in = 0xFF;
    tick(top.get());

    // Feed USB SETUP token bits: ADDR=0, ENDP=0 (11 zero bits) + CRC5 (01000b)
    const int token_bits[16] = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,  0, 1, 0, 0, 0};
    for (int i = 0; i < 16; i++) {
        top->crc_en = 1;
        top->tx_frame_busy = 0;
        top->csr_deser_in_pin = 1;
        top->sync_uio_in = token_bits[i] ? 0xFF : 0xFD; // bit 1 of sync_uio_in
        tick(top.get());
        top->crc_en = 0;
    }
    assert(top->crc_valid == 1);
    std::cout << "  -> CRC-5 residue verified (crc_valid = 1, residue = 0x0C)!" << std::endl;

    // Test parallel load of serializer from CRC output
    // CSR_TX_SHIFTER_CTRL[4] = 1 (load_src = CRC)
    top->csr_tx_shifter_ctrl = (1 << 4) | 0x01;
    top->shift_load = 1;
    tick(top.get());
    top->shift_load = 0;
    assert(top->tx_frame_busy == 1);
    std::cout << "  -> TX Serializer loaded directly from CRC output!" << std::endl;

    // ------------------------------------------------------------------------
    // Test 4: 16-Bit HFT Symbol Hash Match
    // ------------------------------------------------------------------------
    std::cout << "[Test 4] 16-Bit HFT Symbol Hash Match..." << std::endl;
    // Mismatch case
    top->csr_hft_hash_lo = 0xBE;
    top->csr_hft_hash_hi = 0xEF;
    top->csr_hft_cfg = 0x00; // inspect [15:0]
    top->eval();
    assert(top->hft_symbol_match == 0);

    // Match case: match against current rx_holding_data[15:0]
    top->csr_hft_hash_lo = top->rx_holding_data & 0xFF;
    top->csr_hft_hash_hi = (top->rx_holding_data >> 8) & 0xFF;
    top->eval();
    assert(top->hft_symbol_match == 1);
    // ------------------------------------------------------------------------
    // Test 5: Manual Shift Direction Independence & Idle Wire Hold
    // ------------------------------------------------------------------------
    std::cout << "[Test 5] Manual Shift Direction Independence & Idle Wire Hold..." << std::endl;
    // Step 5a: Reset and check manual shift without active frame
    reset(top.get());
    assert(top->tx_frame_busy == 0);
    assert(top->tx_serial_out == 1);
    top->csr_tx_shifter_ctrl = 0x00; // Microcode clock (00)
    top->shift_en = 1;
    top->shift_dir = 0; // Shift right
    top->shift_amt = 1;
    tick(top.get());
    top->shift_en = 0;
    // CRITICAL: Idle wire MUST NOT be pulled low when shifting without active frame!
    assert(top->tx_serial_out == 1);
    assert(top->tx_frame_busy == 0);

    // Step 5b: Load with shift_dir = 0 (LSB first / right)
    top->tx_fifo_head = 0x00000001;
    top->csr_tx_frame_len = 32;
    top->shift_dir = 0;
    top->shift_load = 1;
    tick(top.get());
    top->shift_load = 0;
    assert(top->tx_frame_busy == 1);
    assert(top->tx_serial_out == 1); // bit 0 is 1

    // Now execute a manual MSB-first shift (shift_dir = 1, left)
    // In buggy RTL, latched_dir was 0, so it shifted right instead of left!
    top->shift_en = 1;
    top->shift_dir = 1; // Left shift
    top->shift_amt = 0; // 1-bit shift
    tick(top.get());
    top->shift_en = 0;
    // tx_shift_val should be 0x00000002, NOT 0x00000000
    // With shift_dir = 1, tx_serial_out should be bit 31 of 0x00000002, which is 0
    assert(top->tx_serial_out == 0);

    // Shift left by 30 bits: 0x00000002 << 30 = 0x80000000
    top->shift_en = 1;
    top->shift_dir = 1;
    top->shift_amt = 30;
    tick(top.get());
    top->shift_en = 0;
    // Bit 31 is now 1, so tx_serial_out must be 1
    assert(top->tx_serial_out == 1);
    std::cout << "  -> Manual shift direction independence and idle wire hold verified!" << std::endl;

    std::cout << "[SUCCESS] SBB-01 Rigorous Verilator testbench passed 100%!" << std::endl;
    return 0;
}
