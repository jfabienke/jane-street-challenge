// ============================================================================
// File: compiler/proto-asm/examples/swd_rw.pasm
// Description: ARM Serial Wire Debug (ADIv5.2/ADIv6) Full Bidirectional
//              Read + Write + AP Access Engine
//              Post-Freeze Wave 3A Protocol (#31) — Zero RTL Edits (Gate G1)
//              - CH0 -> uio[0] SWDIO (Bidirectional: TX Serializer / RX Input)
//              - CH1 -> uio[1] SWCLK (SBB-04 Synchronous Clock Output, CPOL=0)
//              - SBB-01 1-Bit Galois LFSR Even-Parity Engine (width=1, poly=1):
//                  * RX Read:  verifies 32b RDATA + 33rd parity bit in hardware!
//                  * TX Write: autonomously computes & chains 33rd parity bit!
//              - host_flag0 = 0 (SWD Read, DP or AP):
//                  8b req + TRN + 3b ACK + 32b RDATA + 1b par + 2b TRN/Idle
//                  -> RX FIFO RDATA + Layer-1 status 0x01 (OK) / 0x02 (WAIT) / 0x04 (FAULT)
//              - host_flag0 = 1 (SWD Write, DP or AP):
//                  8b req + TRN + 3b ACK + TRN + 32b WDATA + 1b HW parity + 8b Idle (54 clks)
//                  -> Layer-1 status 0x11 (WRITE_OK) / 0x02 (WAIT) / 0x04 (FAULT)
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

    // Phase 1: 8-bit SWD Request Packet (DP or AP, Read or Write, 8 SWCLK cycles)
    csr_write 0x07, 0x00 // CSR_COND_PIN_SEL = 0 (uio[0] SWDIO)
    csr_write 0x10, 0x01 // Plain LSB-first TX
    csr_write 0x31, 0x02
    csr_write 0x12, 0x00
    csr_write 0x11, 0x08
    shift_load, tx_pop, timer0 start periodic
wait_req:
    branch_abs wait_req if tx_frame_busy
    nop

    // Phase 2: Turnaround + 3-bit Target ACK[2:0] (Cycles 8..10, OE=0)
    csr_write 0x31, 0x01
    csr_write 0x11, 0x01
    shift_load, timer0 start periodic // ACK[0]
wait_ack0:
    branch_abs wait_ack0 if tx_frame_busy
    nop
    branch_abs ack0_zero if pin_low
    nop

    shift_load, timer0 start periodic // ACK[1]
wait_ack1_ok:
    branch_abs wait_ack1_ok if tx_frame_busy
    nop
    branch_abs ack1_err if pin_high
    nop

    shift_load, timer0 start periodic // ACK[2]
wait_ack2_ok:
    branch_abs wait_ack2_ok if tx_frame_busy
    nop
    branch_abs ack_err_tail if pin_high
    nop

    // ACK == 3'b001 (ACK_OK)! Branch on host_flag0 (0=SWD Read, 1=SWD Write)
    csr_write 0x07, 0x0B // CSR_COND_PIN_SEL = 11 (host_flag0)
    nop
    branch_abs swd_write_data if pin_high
    nop

    // ------------------------------------------------------------------------
    // Phase 3A (SWD Read — DP or AP): 32b RDATA + 1b HW Parity + 2b TRN/Idle
    // ------------------------------------------------------------------------
    csr_write 0x11, 0x00
    csr_write 0x13, 0x00
    csr_write 0x12, 0x51 // Timer0, LSB-first, auto-push, RX 1-bit parity step
    crc_reset, shift_load, timer0 start periodic
wait_rdata:
    branch_abs wait_rdata if tx_frame_busy
    nop

    csr_write 0x12, 0x00
    csr_write 0x11, 0x01
    shift_load, timer0 start periodic // Cycle 43: 33rd Parity bit
wait_par:
    branch_abs wait_par if tx_frame_busy
    nop
    crc_en               // Step 33rd parity bit into 1-bit LFSR -> crc_valid=1!
    csr_write 0x11, 0x02
    shift_load, timer0 start periodic // Cycles 44..45: TRN + Idle (46 total)
wait_tail:
    branch_abs wait_tail if tx_frame_busy
    nop
    csr_write 0x31, 0x02
    csr_write 0x1F, 0x01 // Layer-1 status: 0x01 = SWD_READ_OK (crc_valid in bit 14!)
    irq_assert
    branch_abs poll_req always
    nop

    // ------------------------------------------------------------------------
    // Phase 3B (SWD Write — DP or AP): ACK[2] clk + 1b TRN + 32b WDATA + 1b HW Parity + 8b Idle
    // ------------------------------------------------------------------------
swd_write_data:
    // Cycles 11..12: Clock ACK[2] completion + 1-clock Turnaround Target->Host (OE=0)
    csr_write 0x11, 0x02
    shift_load, timer0 start periodic
wait_wtrn:
    branch_abs wait_wtrn if tx_frame_busy
    nop

    // Wait for WDATA word in TX FIFO, then launch 32b WDATA + chained 1b HW parity!
wait_wdata_fifo:
    branch_abs wait_wdata_fifo if tx_fifo_empty
    nop
    csr_write 0x31, 0x02 // Re-enable Host drive on SWDIO (OE=tx_frame_busy)
    csr_write 0x10, 0x61 // chain=1, tx_crc_step=1, Timer0, LSB-first
    csr_write 0x11, 0x00 // 32 bits WDATA
    crc_reset, shift_load, tx_pop, timer0 start periodic

    // Chain 33rd bit directly from 1-bit hardware Galois parity LFSR!
    csr_write 0x11, 0x01 // 1 parity bit
    csr_write 0x10, 0x71 // Source=CRC register (1-bit even parity!), chain=1, tx_crc_step=1
    shift_load
wait_w_hold:
    branch_abs wait_w_hold if tx_frame_done // Wait until parity bit transfers onto wire
    nop
wait_w_end:
    branch_abs wait_w_end if tx_frame_busy
    nop

    // Trailing 8 idle clocks (Cycles 46..53 -> 54 SWCLK cycles per ADIv5.2/v6 §B4.2.4) with SWDIO=0
    csr_write 0x10, 0x01
    csr_write 0x30, 0x00 // pin_latch = 0 for clean trailing idle cycles
    pin_oe 0x1
    csr_write 0x11, 0x08
    shift_load, timer0 start periodic
wait_w_idle:
    branch_abs wait_w_idle if tx_frame_busy
    nop
    csr_write 0x30, 0x01 // Restore CH0 = tx_serial_out
    csr_write 0x1F, 0x11 // Layer-1 status: 0x11 = SWD_WRITE_OK
    irq_assert
    branch_abs poll_req always
    nop

    // ------------------------------------------------------------------------
    // Non-OK ACK handling (WAIT = 0x02, FAULT = 0x04, PROTOCOL_ERR = 0x07)
    // ------------------------------------------------------------------------
ack0_zero:
    shift_load, timer0 start periodic // ACK[1]
wait_ack1_z:
    branch_abs wait_ack1_z if tx_frame_busy
    nop
    branch_abs ack1_hi if pin_high
    nop

    shift_load, timer0 start periodic // ACK[2]
wait_ack2_f:
    branch_abs wait_ack2_f if tx_frame_busy
    nop
    branch_abs ack2_fault if pin_high
    nop
ack_err_tail:
    csr_write 0x11, 0x02
    shift_load, timer0 start periodic
wait_trn_err:
    branch_abs wait_trn_err if tx_frame_busy
    nop
    csr_write 0x31, 0x02
    csr_write 0x1F, 0x07 // Protocol error
    irq_assert
    branch_abs poll_req always
    nop

ack1_err:
    shift_load, timer0 start periodic
wait_a1e:
    branch_abs wait_a1e if tx_frame_busy
    nop
    branch_abs ack_err_tail always
    nop

ack1_hi:
    shift_load, timer0 start periodic // ACK[2] (for WAIT=010 must be 0)
wait_ack2_w:
    branch_abs wait_ack2_w if tx_frame_busy
    nop
    branch_abs ack_err_tail if pin_high
    nop
    csr_write 0x11, 0x02
    shift_load, timer0 start periodic // 2b TRN/Idle (13 total cycles)
wait_trn_w:
    branch_abs wait_trn_w if tx_frame_busy
    nop
    csr_write 0x31, 0x02
    csr_write 0x1F, 0x02 // Layer-1 status: 0x02 = SWD_ACK_WAIT
    irq_assert
    branch_abs poll_req always
    nop

ack2_fault:
    csr_write 0x11, 0x02
    shift_load, timer0 start periodic
wait_trn_f:
    branch_abs wait_trn_f if tx_frame_busy
    nop
    csr_write 0x31, 0x02
    csr_write 0x1F, 0x04 // Layer-1 status: 0x04 = SWD_ACK_FAULT
    irq_assert
    branch_abs poll_req always
    nop
