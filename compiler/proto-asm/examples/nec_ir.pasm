// ============================================================================
// File: compiler/proto-asm/examples/nec_ir.pasm
// Description: NEC Infrared Remote Control Transceiver (Pulse-Distance TX & RX)
//              Post-Freeze Wave 2A Protocol (#24) — Zero RTL Edits (Gate G1)
//              - Base tick T = 562.5 us (scaled in sim to T = 8 clocks):
//                  * Leader: 16T Mark (9.0 ms) + 8T Space (4.5 ms)
//                  * Bit 0:  1T Mark (562.5 us) + 1T Space (562.5 us)
//                  * Bit 1:  1T Mark (562.5 us) + 3T Space (1687.5 us)
//                  * Stop:   1T Mark (562.5 us) -> total 121T = 4x32b words!
//              - TX Path (uio[0], active-HIGH IR emitter envelope):
//                  * SBB-04 CH0+CH1 dual-channel priority mux (zero-glitch idle LOW)
//                  * Auto-chains 4x32-bit sub-slot words (128 ticks) with 0 jitter
//              - RX Path (uio[1], active-LOW VS1838B/TSOP38238 IR demodulator):
//                  * Detects leader mark (LOW) -> leader space (HIGH) -> bit 0 mark
//                  * On every mark rising edge, arms Timer1 one-shot = 1.5T:
//                    at 1.5T, Bit 0 is in next mark (LOW=0), Bit 1 is in space (HIGH=1)
//                  * SBB-01 RX deserializer hardware-captures all 32 LSB-first bits
//                    straight into RX FIFO + Layer-1 status 0x10 (NEC_RX_OK)!
// ============================================================================

.org 0

init:
    pin_oe 0x2           // Pre-set CH1 pin_latch = 0 (idle LOW emitter off)
    csr_write 0x10, 0xC1 // CSR_TX_SHIFTER_CTRL = auto-chain, chain, Timer0, LSB-first
    csr_write 0x11, 0x00 // CSR_TX_FRAME_LEN = 32 sub-slots/word
    csr_write 0x15, 0x01 // CSR_DESER_IN_PIN = uio[1] (active-low IR receiver)
    csr_write 0x07, 0x01 // CSR_COND_PIN_SEL = 1 (uio[1] IR receiver)
    csr_write 0x38, 0x00 // CH0 -> uio[0] IR TX
    csr_write 0x39, 0x00 // CH1 -> uio[0] idle-LOW fallback
    csr_write 0x30, 0x01 // CH0 = tx_serial_out
    csr_write 0x31, 0x01 // CH0 OE = fixed input (CH1 wins while idle)
    csr_write 0x32, 0x00 // CH1 = pin_latch (0)
    csr_write 0x33, 0x04 // CH1 OE = fixed output (push-pull LOW idle)

idle_poll:
    // Priority 1: Incoming NEC IR leader mark on active-low uio[1]
    branch_abs rx_nec if pin_low
    nop
    // Priority 2: Host queued 4x32b expanded NEC frame in TX FIFO
    branch_abs idle_poll if tx_fifo_empty
    nop

tx_nec:
    csr_write 0x12, 0x00 // Gate RX during TX
    shift_load, tx_pop, timer0 start periodic
    csr_write 0x31, 0x02 // CH0 OE = tx_frame_busy (exact T alignment, 0-glitch end!)
wait_tx:
    branch_abs wait_tx if tx_frame_busy
    nop
    csr_write 0x31, 0x01 // Park CH0 as input
    csr_write 0x1F, 0x11 // Layer-1 status: 0x11 = NEC_TX_DONE
    irq_assert
    branch_abs idle_poll always
    nop

rx_nec:
    // Wait for 16T leader mark (LOW) to finish -> rising edge into 8T space
wait_ldr_mark:
    branch_abs wait_ldr_mark if pin_low
    nop
    // Wait for 8T leader space (HIGH) to finish -> falling edge into bit 0 mark
wait_ldr_space:
    branch_abs wait_ldr_space if pin_high
    nop

    // Arm SBB-01 RX deserializer: Timer1 one-shot @ 1.5T, 32-bit LSB-first, auto-push
    csr_write 0x13, 0x00 // 32 bits ({ ~Cmd, Cmd, ~Addr, Addr })
    csr_write 0x12, 0x12 // Timer1, LSB-first, auto-push to RX FIFO
    loop_load 31         // 32 iterations (bits 0..31)

rx_bit_loop:
    // Wait for 1T mark (LOW) to end
wait_mark_end:
    branch_abs wait_mark_end if pin_low
    nop
    // Sample uio[1] at 1.5T into space via Timer1 one-shot (auto-shifts into SBB-01!)
    timer1 start oneshot
    pace_wait timer1
    // If Bit 1 (pin still HIGH in 3T space), wait for next bit's falling mark edge
wait_next_mark:
    branch_abs wait_next_mark if pin_high
    nop
    loop_decr_branch rx_bit_loop
    nop

    // Wait for trailing 1T stop mark to end before re-arming idle_poll
wait_stop_mark:
    branch_abs wait_stop_mark if pin_low
    nop
    csr_write 0x12, 0x00
    csr_write 0x1F, 0x10 // Layer-1 status: 0x10 = NEC_RX_OK
    irq_assert
    branch_abs idle_poll always
    nop
