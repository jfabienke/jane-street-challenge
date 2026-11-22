// ============================================================================
// File: compiler/proto-asm/examples/ws2812b.pasm
// Description: WS2812B / SK6812 800 kHz Asymmetric PWM RGB LED Driver
//              Post-Freeze Wave 1 Protocol (#19) — Zero RTL Edits (Gate G1)
//              Target Core Clock: 50 MHz (T_slot = 21 clocks = 420 ns)
//              - Each WS2812B bit is 3 hardware-timed sub-slots (1.26 us total):
//                  Bit 0 = 3'b100 -> T0H = 420 ns (spec 220-480), T0L = 840 ns
//                  Bit 1 = 3'b110 -> T1H = 840 ns (spec 580-1000), T1L = 420 ns
//              - SBB-04 Dual-Channel Priority Mux on uio[0] (zero-glitch push-pull):
//                  CH0 -> uio[0]: TX serializer, OE = tx_frame_busy (active during frame)
//                  CH1 -> uio[0]: pin_latch = 0, OE = fixed output (idle LOW fallback)
//                When tx_frame_busy drops on the final sub-slot, CH1 takes over
//                uio[0] on the exact same clock cycle with zero idle-HIGH glitch!
//              - Host queues 24-bit expanded words (8 LED bits = 1 RGB channel
//                per word, MSB-first in bits [31:8]), chained seamlessly across
//                arbitrary LED strip lengths, followed by >= 50 us LOW latch + IRQ.
// ============================================================================

.org 0

init:
    pin_oe 0x2           // Pre-set CH1 pin_latch = 0 BEFORE enabling OE
    csr_write 0x10, 0x45 // CSR_TX_SHIFTER_CTRL = chain=1, Timer0, MSB-first
    csr_write 0x11, 0x18 // CSR_TX_FRAME_LEN = 24 sub-slots (8 LED bits per word)
    csr_write 0x38, 0x00 // CSR_IO_CROSSBAR_CH0 = 0 (uio[0] DIN)
    csr_write 0x39, 0x00 // CSR_IO_CROSSBAR_CH1 = 0 (uio[0] DIN idle-LOW fallback)
    csr_write 0x30, 0x01 // CSR_CH0_OUT_SRC = 1 (tx_serial_out)
    csr_write 0x31, 0x01 // CSR_CH0_OE_SRC = 1 (fixed input while idle -> CH1 wins)
    csr_write 0x32, 0x00 // CSR_CH1_OUT_SRC = 0 (pin_latch = 0)
    csr_write 0x33, 0x04 // CSR_CH1_OE_SRC = 4 (fixed output -> push-pull LOW idle)

idle_poll:
    branch_abs idle_poll if tx_fifo_empty
    nop

    // Launch first 24-subslot word; enable CH0 OE=tx_frame_busy 1 cycle later
    // so sub-slot 0 lasts exact T_slot clocks (0 ns bias)!
    shift_load, tx_pop, timer0 start periodic
    csr_write 0x31, 0x02

    // Seamlessly chain all remaining 24-subslot channel words as they arrive
    // in TX FIFO while the active word shifts (supports live host streaming!)
chain_poll:
    branch_abs check_busy if tx_fifo_empty
    nop
wait_hold:
    branch_abs wait_hold if tx_frame_done // In chain mode, tx_frame_done == tx_hold_full
    nop
    shift_load, tx_pop
    branch_abs chain_poll always
    nop

check_busy:
    branch_abs chain_poll if tx_frame_busy
    nop

    // CH1 is already driving push-pull LOW (0 V) since tx_frame_busy dropped!
    csr_write 0x31, 0x01 // Park CH0 as input for next frame's exact start alignment
    loop_load 120        // 121 * 420 ns = 50.82 us (> 50 us WS2812B RES spec)
reset_latch:
    pace_wait timer0
    loop_decr_branch reset_latch
    nop

    irq_assert
    branch_abs idle_poll always
    nop
