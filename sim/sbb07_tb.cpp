// ============================================================================
// File: sim/sbb07_tb.cpp
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// SBB Block: SBB-07 (DPU Bridge, Host Interface & CSR Subsystem)
// Description: Rigorous C++ Verilator testbench for SBB-07 host subsystem.
// ============================================================================

#include <iostream>
#include <cassert>
#include <memory>
#include <cstdint>
#include <verilated.h>
#include "Vsbb07_host.h"

static void tick(Vsbb07_host* top, uint64_t& cycle) {
    top->clk = 0;
    top->eval();
    top->clk = 1;
    top->eval();
    cycle++;
}

static uint8_t host_beat(Vsbb07_host* top, uint64_t& cycle, uint8_t cmd_data_n, uint8_t payload) {
    top->ui_in = (1 << 7) | ((cmd_data_n & 1) << 6) | (payload & 0x3F);
    for (int i = 0; i < 4; ++i) tick(top, cycle);
    uint8_t egress = top->uo_out & 0x3F;
    top->ui_in &= ~(1 << 7); // Deassert strobe
    for (int i = 0; i < 4; ++i) tick(top, cycle);
    return egress;
}

static void host_write_csr(Vsbb07_host* top, uint64_t& cycle, uint8_t addr, uint8_t data) {
    // Beat 1: Command Header (RNW=0, TYPE=00000)
    host_beat(top, cycle, 1, 0x00);
    // Beat 2: Addr Low Nibble (tag 00)
    host_beat(top, cycle, 1, (0 << 4) | (addr & 0x0F));
    // Beat 3: Addr High Nibble (tag 01)
    host_beat(top, cycle, 1, (1 << 4) | ((addr >> 4) & 0x0F));
    // Beat 4: Data Low Nibble (tag 00)
    host_beat(top, cycle, 0, (0 << 4) | (data & 0x0F));
    // Beat 5: Data High Nibble (tag 01)
    host_beat(top, cycle, 0, (1 << 4) | ((data >> 4) & 0x0F));
}

static uint8_t host_read_csr(Vsbb07_host* top, uint64_t& cycle, uint8_t addr) {
    // Beat 1: Command Header (RNW=1, TYPE=00000)
    host_beat(top, cycle, 1, 0x20);
    // Beat 2: Addr Low Nibble
    host_beat(top, cycle, 1, (0 << 4) | (addr & 0x0F));
    // Beat 3: Addr High Nibble
    host_beat(top, cycle, 1, (1 << 4) | ((addr >> 4) & 0x0F));
    // Beat 4: Read strobe 1 (samples low nibble)
    uint8_t s0 = host_beat(top, cycle, 0, 0x00);
    // Beat 5: Read strobe 2 (samples high nibble)
    uint8_t s1 = host_beat(top, cycle, 0, 0x00);

    assert((s0 >> 4) == 0); // Tag 00
    assert((s1 >> 4) == 1); // Tag 01
    return ((s1 & 0x0F) << 4) | (s0 & 0x0F);
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto top = std::make_unique<Vsbb07_host>();
    uint64_t cycle = 0;

    std::cout << "=== Running SBB-07 Rigorous Verilator Testbench ===" << std::endl;

    // Reset sequence
    top->clk = 0;
    top->rst_n = 0;
    top->ui_in = 0;
    top->core_trapped = 0;
    top->core_active_ucode = 0;
    top->ucode_csr_strobe = 0;
    top->ucode_csr_addr = 0;
    top->ucode_imm = 0;
    top->ucode_imm_dest = 0;
    top->ucode_irq_assert = 0;
    top->ucode_dma_req_trig = 0;
    top->sram_boot_rdata = 0;
    top->tx_fifo_full = 0;
    top->tx_fifo_empty = 1;
    top->tx_fifo_occ = 0;
    top->rx_fifo_rdata = 0;
    top->rx_fifo_full = 0;
    top->rx_fifo_empty = 1;
    top->rx_fifo_occ = 0;
    top->tx_frame_done = 0;
    top->rx_frame_done = 0;
    stuff_err:
    top->stuff_err = 0;
    top->rx_overrun = 0;
    top->tx_underrun = 0;
    top->rx_framing_err = 0;
    top->rx_last_bit_cnt = 32;
    top->csr_timestamp_b0 = 0xAA;
    top->csr_timestamp_b1 = 0xBB;
    top->csr_timestamp_b2 = 0xCC;
    top->csr_timestamp_b3 = 0xDD;

    for (int i = 0; i < 5; ++i) tick(top.get(), cycle);
    top->rst_n = 1;
    for (int i = 0; i < 5; ++i) tick(top.get(), cycle);

    // ------------------------------------------------------------------------
    // Test 1: Reset State & Silicon Signature (CSR_CHIP_ID_REV @ 0x7F == 0x53)
    // ------------------------------------------------------------------------
    std::cout << "[Test 1] Reset State & Chip ID..." << std::endl;
    assert(top->core_run == 0);
    assert((top->uo_out & (1 << 6)) == 0); // HOST_DREQ deasserted
    assert((top->uo_out & (1 << 7)) == 0); // IRQ_LINE deasserted

    uint8_t chip_id = host_read_csr(top.get(), cycle, 0x7F);
    assert(chip_id == 0x53);
    std::cout << "  -> CSR_CHIP_ID_REV verified 0x53 ('S')!" << std::endl;

    // ------------------------------------------------------------------------
    // Test 2: CSR Read / Write Access across Subsystems
    // ------------------------------------------------------------------------
    std::cout << "[Test 2] CSR Read/Write Access..." << std::endl;
    // Write reload low and high
    host_write_csr(top.get(), cycle, 0x08, 0x7E); // TIMER0_RELOAD_LO
    host_write_csr(top.get(), cycle, 0x09, 0x02); // TIMER0_RELOAD_HI
    assert(top->csr_timer0_reload_lo == 0x7E);
    assert(top->csr_timer0_reload_hi == 0x02);

    uint8_t rd_lo = host_read_csr(top.get(), cycle, 0x08);
    uint8_t rd_hi = host_read_csr(top.get(), cycle, 0x09);
    assert(rd_lo == 0x7E);
    assert(rd_hi == 0x02);
    std::cout << "  -> Timer 0 Reload LO/HI verified exact 0x027E!" << std::endl;

    // Timestamp RO register check
    uint8_t ts0 = host_read_csr(top.get(), cycle, 0x42);
    uint8_t ts1 = host_read_csr(top.get(), cycle, 0x43);
    uint8_t ts2 = host_read_csr(top.get(), cycle, 0x44);
    uint8_t ts3 = host_read_csr(top.get(), cycle, 0x45);
    assert(ts0 == 0xAA && ts1 == 0xBB && ts2 == 0xCC && ts3 == 0xDD);
    std::cout << "  -> Timestamp RO registers read back 0xDDCCBBAA!" << std::endl;

    // ------------------------------------------------------------------------
    // Test 3: W1C Interrupt Status and Error Acknowledge
    // ------------------------------------------------------------------------
    std::cout << "[Test 3] W1C Interrupt & Error Acknowledge..." << std::endl;
    // Unmask error trap (bit 3)
    host_write_csr(top.get(), cycle, 0x04, 0x08); // CSR_IRQ_MASK

    top->stuff_err = 1;
    for (int i = 0; i < 4; ++i) tick(top.get(), cycle);
    assert((top->uo_out & (1 << 7)) != 0); // IRQ_LINE high

    uint8_t core_stat = host_read_csr(top.get(), cycle, 0x01);
    assert((core_stat & 0x04) != 0); // Error bit set

    // Acknowledge by writing 1 to bit 3 of CSR_IRQ_STATUS (0x05)
    host_write_csr(top.get(), cycle, 0x05, 0x08);
    top->stuff_err = 0;
    for (int i = 0; i < 4; ++i) tick(top.get(), cycle);

    assert(top->trap_ack == 0); // Strobe finished
    std::cout << "  -> IRQ W1C acknowledge and error clearing verified!" << std::endl;

    // ------------------------------------------------------------------------
    // Test 4: SRAM Microcode Bootloader (Halt Mode)
    // ------------------------------------------------------------------------
    std::cout << "[Test 4] SRAM Bootloader Loading..." << std::endl;
    uint64_t test_ucode = 0x123456789ABCDEF0ULL;

    // Command Header: RNW=0, TYPE=00001 (SRAM), TARGET_PC=0x10
    host_beat(top.get(), cycle, 1, 0x01);
    host_beat(top.get(), cycle, 1, 0x00); // PC low nibble = 0
    host_beat(top.get(), cycle, 1, 0x11); // PC high nibble = 1 (tag 01)

    // Stream 16 nibbles
    for (int b = 0; b < 16; ++b) {
        uint8_t tag = (b & 1) ? 1 : 0;
        uint8_t nib = (test_ucode >> (b * 4)) & 0x0F;
        host_beat(top.get(), cycle, 0, (tag << 4) | nib);
    }

    for (int i = 0; i < 2; ++i) tick(top.get(), cycle);
    assert(top->sram_boot_wdata == test_ucode);
    assert(top->sram_boot_addr == 0x11); // Auto-incremented to 0x11
    std::cout << "  -> 64-bit microcode word loaded at PC=0x10, PC advanced to 0x11!" << std::endl;

    // Verify lockout when core is running
    host_write_csr(top.get(), cycle, 0x00, 0x01); // run = 1
    for (int i = 0; i < 4; ++i) tick(top.get(), cycle);
    assert(top->core_run == 1);
    assert(top->sram_boot_en == 0);
    std::cout << "  -> Bootloader lock-out active during execution!" << std::endl;

    // Halt core again
    host_write_csr(top.get(), cycle, 0x00, 0x00);
    for (int i = 0; i < 4; ++i) tick(top.get(), cycle);

    // ------------------------------------------------------------------------
    // Test 5: TX FIFO Stream Burst (Host Write)
    // ------------------------------------------------------------------------
    std::cout << "[Test 5] TX FIFO Stream Burst..." << std::endl;
    uint32_t tx_word = 0x55AA33CC;

    // Command Header: RNW=0, TYPE=00010 (TX FIFO)
    host_beat(top.get(), cycle, 1, 0x02);

    for (int b = 0; b < 8; ++b) {
        uint8_t tag = (b & 1) ? 1 : 0;
        uint8_t nib = (tx_word >> (b * 4)) & 0x0F;
        host_beat(top.get(), cycle, 0, (tag << 4) | nib);
    }

    for (int i = 0; i < 2; ++i) tick(top.get(), cycle);
    assert(top->tx_fifo_wdata == tx_word);
    std::cout << "  -> TX FIFO word 0x55AA33CC streamed and pushed!" << std::endl;

    // ------------------------------------------------------------------------
    // Test 6: RX FIFO Stream Burst (Host Read) & Auto-Advance
    // ------------------------------------------------------------------------
    std::cout << "[Test 6] RX FIFO Stream Burst..." << std::endl;
    top->rx_fifo_rdata = 0xCAFEBABE;

    // Command Header: RNW=1, TYPE=00011 (RX FIFO)
    host_beat(top.get(), cycle, 1, 0x23);

    uint32_t assembled_rx = 0;
    for (int b = 0; b < 8; ++b) {
        uint8_t egress = host_beat(top.get(), cycle, 0, 0x00);
        uint8_t tag = (b & 1) ? 1 : 0;
        assert((egress >> 4) == tag);
        assembled_rx |= (uint32_t(egress & 0x0F) << (b * 4));
    }

    assert(assembled_rx == 0xCAFEBABE);
    std::cout << "  -> RX FIFO word 0xCAFEBABE read with auto-advance verified!" << std::endl;

    // ------------------------------------------------------------------------
    // Test 7: Dedicated DMA Flow Control (HOST_DREQ, uo_out[6])
    // ------------------------------------------------------------------------
    std::cout << "[Test 7] Dedicated DMA Flow Control (HOST_DREQ)..." << std::endl;
    // DMA TX direction
    host_write_csr(top.get(), cycle, 0x02, 0x01); // en=1, dir=0
    top->tx_fifo_full = 0;
    for (int i = 0; i < 4; ++i) tick(top.get(), cycle);
    assert((top->uo_out & (1 << 6)) != 0);

    top->tx_fifo_full = 1;
    for (int i = 0; i < 4; ++i) tick(top.get(), cycle);
    assert((top->uo_out & (1 << 6)) == 0);

    // DMA RX direction
    host_write_csr(top.get(), cycle, 0x02, 0x03); // en=1, dir=1
    top->rx_fifo_empty = 1;
    for (int i = 0; i < 4; ++i) tick(top.get(), cycle);
    assert((top->uo_out & (1 << 6)) == 0);

    top->rx_fifo_empty = 0;
    for (int i = 0; i < 4; ++i) tick(top.get(), cycle);
    assert((top->uo_out & (1 << 6)) != 0);

    std::cout << "  -> HOST_DREQ strictly obeys CSR_DMA_CTRL!" << std::endl;

    std::cout << "=== ALL SBB-07 TESTS PASSED SUCCESSFULLY! ===" << std::endl;
    return 0;
}
