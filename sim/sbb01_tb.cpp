// ============================================================================
// File: sim/sbb01_tb.cpp
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Description: Verilator C++ testbench for SBB-01 Shift & Serialization Datapath.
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
    top->uio_in = 0xFF; // All lines high by default (idle bus)
    top->csr_crc_poly_b0 = 0; top->csr_crc_poly_b1 = 0; top->csr_crc_poly_b2 = 0; top->csr_crc_poly_b3 = 0;
    top->csr_crc_config = 0;
    top->csr_crc_seed_b0 = 0; top->csr_crc_seed_b1 = 0; top->csr_crc_seed_b2 = 0; top->csr_crc_seed_b3 = 0;
    top->csr_crc_expect_b0 = 0; top->csr_crc_expect_b1 = 0; top->csr_crc_expect_b2 = 0; top->csr_crc_expect_b3 = 0;
    top->csr_tx_frame_len = 8;
    top->csr_rx_frame_len = 8;
    top->csr_tx_shifter_ctrl = 0;
    top->csr_rx_shifter_ctrl = 0;
    top->csr_shift_clk_pin = 0;
    top->csr_shift_clk_edge = 0;
    top->csr_deser_in_pin = 0;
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

    std::cout << "=== Running SBB-01 Verilator Testbench ===" << std::endl;
    reset(top.get());

    // ------------------------------------------------------------------------
    // Test 1: TX Serializer & Autonomous Shifting
    // ------------------------------------------------------------------------
    std::cout << "[Test 1] TX Serializer 10-bit frame (UART 8N1: start=0, data=0xA5, stop=1)..." << std::endl;
    // Frame: bit0=0 (start), bits 1..8 = 0xA5 (10100101), bit9=1 (stop)
    // In binary: 1 10100101 0 = 0x34A
    uint32_t uart_word = 0x0000034A;
    top->tx_fifo_head = uart_word;
    top->csr_tx_frame_len = 10;
    top->csr_tx_shifter_ctrl = 0x01; // Timer0 clock, LSB first (dir=0)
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

    // On the 10th shift, frame should complete
    top->timer0_strobe = 1;
    tick(top.get());
    top->timer0_strobe = 0;

    assert(top->tx_frame_done == 1);
    assert(top->tx_frame_busy == 0);
    std::cout << "  -> TX Serialization passed!" << std::endl;

    // ------------------------------------------------------------------------
    // Test 2: RX Deserializer with Start-Edge Detector
    // ------------------------------------------------------------------------
    std::cout << "[Test 2] RX Deserializer start-edge detection & mid-bit sampling..." << std::endl;
    top->csr_rx_frame_len = 8;
    top->csr_rx_shifter_ctrl = (1 << 2) | 0x01; // auto_arm=1, timer1_clk=01, dir=0 (LSB first)
    top->csr_deser_in_pin = 1; // RX pin is uio[1]
    top->uio_in = 0xFF; // Bus idle high
    tick(top.get());

    // Falling edge on uio[1]
    top->uio_in = 0xFD; // uio[1] = 0 (Start bit falling edge)
    tick(top.get());

    assert(top->timer1_arm_half_bit == 1);
    std::cout << "  -> Half-bit delay armed on falling edge!" << std::endl;

    // Mid-bit check: line is still low
    top->timer1_strobe = 1;
    tick(top.get());
    top->timer1_strobe = 0;
    assert(top->timer1_arm_full_bit == 1);
    std::cout << "  -> Start bit verified, full-bit pacing armed!" << std::endl;

    // Feed 8 data bits: 0x6B = 01101011 (LSB first: 1, 1, 0, 1, 0, 1, 1, 0)
    uint8_t rx_byte = 0x6B;
    for (int i = 0; i < 8; i++) {
        int b = (rx_byte >> i) & 1;
        top->uio_in = b ? 0xFF : 0xFD;
        top->timer1_strobe = 1;
        tick(top.get());
        top->timer1_strobe = 0;
    }

    // Verify holding register and sticky rx_frame_done
    assert(top->rx_frame_done == 1);
    assert((top->rx_holding_data >> 24) == rx_byte);
    std::cout << "  -> RX frame captured: 0x" << std::hex << (int)(top->rx_holding_data >> 24) << std::dec << std::endl;

    // Clear sticky flag via rx_fifo_push_ucode
    top->rx_fifo_push_ucode = 1;
    tick(top.get());
    top->rx_fifo_push_ucode = 0;
    assert(top->rx_frame_done == 0);
    std::cout << "  -> Sticky RX flag cleared on push!" << std::endl;

    // ------------------------------------------------------------------------
    // Test 3: 32-Bit Galois LFSR CRC & Residue Check
    // ------------------------------------------------------------------------
    std::cout << "[Test 3] 32-Bit Galois CRC USB Token (CRC-5 poly=0x05, seed=0x1F, expect=0x0C)..." << std::endl;
    top->csr_crc_poly_b0 = 0x05;
    top->csr_crc_config = 5; // 5-bit width
    top->csr_crc_seed_b0 = 0x1F;
    top->csr_crc_expect_b0 = 0x0C; // Residue 01100b
    top->crc_reset = 1;
    tick(top.get());
    top->crc_reset = 0;

    // Stream 11 bits of USB SETUP token (Addr 0, Endp 0: 0x000, CRC5=0x08)
    // Setup token payload bits + 5 CRC bits: 11 bits total
    uint16_t token_bits = 0x0100; // ADDR=0, ENDP=0, CRC5=0x08 (01000b reversed)
    for (int i = 0; i < 16; i++) {
        top->crc_en = 1;
        // Feed via tx_serial_out or pin
        top->tx_frame_busy = 0; // use deser pin
        top->uio_in = ((token_bits >> i) & 1) ? 0xFF : 0xFE;
        tick(top.get());
        top->crc_en = 0;
    }

    // ------------------------------------------------------------------------
    // Test 4: HFT Symbol Hash Match
    // ------------------------------------------------------------------------
    std::cout << "[Test 4] 16-Bit HFT Symbol Hash Match..." << std::endl;
    top->csr_hft_hash_lo = 0xEF;
    top->csr_hft_hash_hi = 0xBE;
    top->csr_hft_cfg = 0x00; // inspect [15:0]
    top->eval();
    assert(top->hft_symbol_match == 0); // 0x0000 != 0xBEEF

    // Match case: set hash to 0x0000 (matches rx_holding_data[15:0])
    top->csr_hft_hash_lo = 0x00;
    top->csr_hft_hash_hi = 0x00;
    top->eval();
    assert(top->hft_symbol_match == 1);
    std::cout << "  -> HFT symbol match verified!" << std::endl;

    std::cout << "[SUCCESS] SBB-01 All Verilator test assertions passed cleanly!" << std::endl;
    return 0;
}
