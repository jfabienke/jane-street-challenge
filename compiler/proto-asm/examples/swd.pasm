// ============================================================================
// File: compiler/proto-asm/examples/swd.pasm
// Description: ARM Serial Wire Debug (ADIv5.2) Packet Transceiver
//              - CH0 -> uio[0] SWDIO (Bidirectional: TX Serializer / RX Input)
//              - CH1 -> uio[1] SWCLK (SBB-04 Synchronous Clock Output, CPOL=0)
//              - SBB-01 1-Bit Galois LFSR Even-Parity Verifier (width=1, poly=1)
//              - 46-Clock Read Transaction: 8b Req (0xA5) + 1b Trn + 3b ACK
//                + 32b RDATA (0x0BC12477) + 1b Parity + 1b Trailing Trn
// ============================================================================

.org 0

init:
    csr_write 0x10, 0x01 // CSR_TX_SHIFTER_CTRL = Timer0, LSB-first
    csr_write 0x15, 0x00 // CSR_DESER_IN_PIN = uio[0] (SWDIO)
    csr_write 0x20, 0x00 // CSR_CRC_CONFIG = 1-bit parity (width-1 = 0)
    csr_write 0x21, 0x01 // CSR_CRC_POLY_B0 = 0x01 (x + 1)
    csr_write 0x25, 0x00 // CSR_CRC_SEED_B0 = 0x00
    csr_write 0x29, 0x00 // CSR_CRC_EXPECT_B0 = 0x00 (even parity)
    csr_write 0x30, 0x01 // CSR_CH0_OUT_SRC = 1 (tx_serial_out on uio[0] SWDIO)
    csr_write 0x31, 0x02 // CSR_CH0_OE_SRC = 2 (tx_frame_busy)
    csr_write 0x32, 0x05 // CSR_CH1_OUT_SRC = 5 (spi_sck on uio[1] SWCLK)
    csr_write 0x33, 0x04 // CSR_CH1_OE_SRC = 4 (fixed output)
    csr_write 0x38, 0x00 // CSR_IO_CROSSBAR_CH0 = 0 (uio[0] SWDIO)
    csr_write 0x39, 0x01 // CSR_IO_CROSSBAR_CH1 = 1 (uio[1] SWCLK)

poll_req:
    branch_abs poll_req if tx_fifo_empty
    nop

    // Phase 1: 8-bit SWD Request Packet (0xA5 LSB-first, 8 SWCLK cycles)
    csr_write 0x31, 0x02
    csr_write 0x12, 0x00
    csr_write 0x11, 0x08
    shift_load, tx_pop, timer0 start periodic
wait_req:
    branch_abs wait_req if tx_frame_busy
    nop

    // Phase 2: 1-cycle Turnaround (Trn) + 3-cycle Target ACK (4 SWCLK cycles, OE=0)
    csr_write 0x31, 0x01
    csr_write 0x11, 0x04
    shift_load, timer0 start periodic
wait_ack:
    branch_abs wait_ack if tx_frame_busy
    nop

    // Phase 3: 32-bit RDATA (IDCODE 0x0BC12477 LSB-first -> auto-pushed + CRC-1 stepped)
    csr_write 0x11, 0x00
    csr_write 0x13, 0x00
    csr_write 0x12, 0x51
    crc_reset, shift_load, timer0 start periodic
wait_rdata:
    branch_abs wait_rdata if tx_frame_busy
    nop

    // Phase 4: Sample 33rd Parity Bit into 1-bit Galois CRC + 2 SWCLK cycles (Parity + Trn)
    csr_write 0x12, 0x00
    nop
    nop
    crc_en
    csr_write 0x11, 0x02
    shift_load, timer0 start periodic
wait_tail:
    branch_abs wait_tail if tx_frame_busy
    nop
    csr_write 0x31, 0x02
    csr_write 0x1F, 0x01
    irq_assert
    branch_abs poll_req always
    nop
