// ============================================================================
// File: compiler/proto-asm/examples/swim.pasm
// Description: STM8 SWIM (Single Wire Interface Module) Open-Drain Master
//              Held-Out Sealed Draw Protocol #3 (drand 6692565) — Zero RTL Edits
//              - CH0 -> uio[0] SWIM data (tx_serial_out, OE_SRC=3 Open-Drain)
//              - CH1 -> uio[0] Sync-frame pulldown (pin_latch, OE_SRC=3 Open-Drain)
//              - Unit tick = 2 SWIM clocks (0.5 us at 4 MHz SWIM clock):
//                  * Synchronization frame: 64 units (128 SWIM clocks) LOW -> 11u HIGH
//                  * Low-speed bit (22 SWIM clocks = 11 units):
//                      Bit 1 = 1u LOW + 10u HIGH (11'b0_1111111111)
//                      Bit 0 = 10u LOW + 1u HIGH (11'b0000000000_1)
//                  * Auto-chained 32-bit MSB-first TX streams arbitrary SWIM
//                    frames (SRST, ROTF, WOTF) while leaving Hi-Z windows (all-1s)
//                    for open-drain target ACK / read-byte responses!
//              - Decoded by independent sigrok-cli decoder: swim
// ============================================================================

.org 0

init:
    pin_out 0x2          // CH1 pin_latch = 1 (Open-Drain Hi-Z idle HIGH)
    csr_write 0x10, 0xC5 // auto-chain, chain, Timer0, MSB-first
    csr_write 0x11, 0x00 // 32 unit slots/word
    csr_write 0x38, 0x00 // CH0 -> uio[0] SWIM
    csr_write 0x39, 0x00 // CH1 -> uio[0] SWIM Sync fallback
    csr_write 0x30, 0x01 // CH0 = tx_serial_out
    csr_write 0x31, 0x01 // CH0 OE = Hi-Z while idle
    csr_write 0x32, 0x00 // CH1 = pin_latch
    csr_write 0x33, 0x03 // CH1 OE = Open-Drain (1->Hi-Z, 0->pull LOW)

poll_swim:
    branch_abs poll_swim if tx_fifo_empty
    nop

    // Phase 1: SWIM Synchronization Frame (64 units = 128 SWIM clocks LOW)
    pin_oe 0x2, timer0 start periodic
    loop_load 63
sync_lo:
    pace_wait timer0
    loop_decr_branch sync_lo
    nop

    // Release bus HIGH (Hi-Z) for 11 units (1 low-speed bit idle gap)
    pin_out 0x2
    loop_load 10
sync_hi:
    pace_wait timer0
    loop_decr_branch sync_hi
    nop

    // Phase 2: Stream auto-chained open-drain SWIM bit stream from TX FIFO
    shift_load, tx_pop, timer0 start periodic
    csr_write 0x31, 0x03 // CH0 OE = Open-Drain (0->drive LOW, 1->Hi-Z)
wait_swim:
    branch_abs wait_swim if tx_frame_busy
    nop

    csr_write 0x31, 0x01 // Park CH0 Hi-Z (pull-up holds SWIM HIGH)
    csr_write 0x1F, 0x10 // Layer-1 status: 0x10 = SWIM_XFER_DONE
    irq_assert
    branch_abs poll_swim always
    nop
