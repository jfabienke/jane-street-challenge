// ============================================================================
// File: compiler/proto-asm/examples/swd.pasm
// Description: ARM Serial Wire Debug (ADIv5.2) Packet Transceiver
//              - CH0 -> uio[0] SWDIO (Bidirectional: TX Serializer / RX Input)
//              - CH1 -> uio[1] SWCLK (SBB-04 Synchronous Clock Output, CPOL=0)
//              - SBB-01 1-Bit Galois LFSR Even-Parity Verifier (width=1, poly=1)
//              - Captures and branches on 3-bit Target ACK[2:0] via uio[0] (SWDIO):
//                * 3'b001 (ACK_OK)   -> reads 32b RDATA + 1b Parity + Trn, pushes status 0x01
//                * 3'b010 (ACK_WAIT) -> skips data phase, clocks Trn, pushes status 0x02
//                * 3'b100 (ACK_FAULT)-> skips data phase, clocks Trn, pushes status 0x04
//                * other             -> skips data phase, clocks Trn, pushes status 0x07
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
    csr_write 0x07, 0x00 // CSR_COND_PIN_SEL = 0 (synchronized uio[0] SWDIO)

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

    // Phase 2: Turnaround + 3-bit Target ACK[2:0] (Cycles 8..10, OE=0, sampled while SWCLK held low)
    csr_write 0x31, 0x01
    csr_write 0x11, 0x01
    shift_load, timer0 start periodic // ACK[0] launched by target on posedge 8
wait_ack0:
    branch_abs wait_ack0 if tx_frame_busy
    nop
    branch_abs ack0_zero if pin_low
    nop

    // ACK[0] == 1 -> clock Cycle 9 (ACK[1] launched by target on posedge 9)
    shift_load, timer0 start periodic
wait_ack1_ok:
    branch_abs wait_ack1_ok if tx_frame_busy
    nop
    branch_abs ack1_err if pin_high
    nop

    // ACK[1:0] == 2'b01 -> clock Cycle 10 (ACK[2] launched by target on posedge 10)
    shift_load, timer0 start periodic
wait_ack2_ok:
    branch_abs wait_ack2_ok if tx_frame_busy
    nop
    branch_abs ack_err_tail if pin_high
    nop

    // Phase 3: ACK == 3'b001 (ACK_OK) -> 32-bit RDATA (Cycles 11..42, auto-pushed + CRC-1 stepped)
    csr_write 0x11, 0x00
    csr_write 0x13, 0x00
    csr_write 0x12, 0x51
    crc_reset, shift_load, timer0 start periodic
wait_rdata:
    branch_abs wait_rdata if tx_frame_busy
    nop

    // Phase 4: Clock 33rd Parity Bit (Cycle 43), sample into 1-bit Galois CRC, then 2 trailing Trn/Idle cycles (46 total)
    csr_write 0x12, 0x00
    csr_write 0x11, 0x01
    shift_load, timer0 start periodic
wait_par:
    branch_abs wait_par if tx_frame_busy
    nop
    crc_en
    csr_write 0x11, 0x02
    shift_load, timer0 start periodic
wait_tail:
    branch_abs wait_tail if tx_frame_busy
    nop
    csr_write 0x31, 0x02
    csr_write 0x1F, 0x01 // ACK_OK
    irq_assert
    branch_abs poll_req always
    nop

ack0_zero:
    // ACK[0] == 0 -> sample ACK[1] (Cycle 9)
    shift_load, timer0 start periodic
wait_ack1_z:
    branch_abs wait_ack1_z if tx_frame_busy
    nop
    branch_abs ack1_hi if pin_high
    nop

    // ACK[1:0] == 2'b00 -> sample ACK[2] (Cycle 10: 1 -> FAULT, 0 -> invalid)
    shift_load, timer0 start periodic
wait_ack2_f:
    branch_abs wait_ack2_f if tx_frame_busy
    nop
    branch_abs ack2_fault if pin_high
    nop
ack_err_tail:
    csr_write 0x11, 0x02
    shift_load, timer0 start periodic // Trailing Trn + Idle (13 total cycles)
wait_trn_err:
    branch_abs wait_trn_err if tx_frame_busy
    nop
    csr_write 0x31, 0x02
    csr_write 0x1F, 0x07 // Invalid / Faulted ACK line
    irq_assert
    branch_abs poll_req always
    nop

ack1_err:
    shift_load, timer0 start periodic // Clock remaining ACK[2] (Cycle 10)
wait_ack2_e:
    branch_abs wait_ack2_e if tx_frame_busy
    nop
    branch_abs ack_err_tail always
    nop

ack1_hi:
    // ACK[1:0] == 2'b10 -> sample ACK[2] (Cycle 10: 0 -> WAIT, 1 -> invalid)
    shift_load, timer0 start periodic
wait_ack2_w:
    branch_abs wait_ack2_w if tx_frame_busy
    nop
    branch_abs ack_err_tail if pin_high
    nop
    csr_write 0x11, 0x02
    shift_load, timer0 start periodic // Trailing Trn + Idle (13 total cycles)
wait_trn_wait:
    branch_abs wait_trn_wait if tx_frame_busy
    nop
    csr_write 0x31, 0x02
    csr_write 0x1F, 0x02 // ACK_WAIT
    irq_assert
    branch_abs poll_req always
    nop

ack2_fault:
    csr_write 0x11, 0x02
    shift_load, timer0 start periodic // Trailing Trn + Idle (13 total cycles)
wait_trn_fault:
    branch_abs wait_trn_fault if tx_frame_busy
    nop
    csr_write 0x31, 0x02
    csr_write 0x1F, 0x04 // ACK_FAULT
    irq_assert
    branch_abs poll_req always
    nop
