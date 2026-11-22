// ============================================================================
// File: compiler/proto-asm/examples/dshot600.pasm
// Description: DShot600 (600 kbps) ESC Frame Transmitter
//              Post-Freeze Wave 1 Protocol (#20) — Zero RTL Edits (Gate G1)
//              Target Core Clock: 50 MHz (T_slot = 10 clocks = 200 ns)
//              - Each DShot600 bit is 8 hardware-timed sub-slots (1.60 us):
//                  Bit 0 = 8'b1110_0000 -> T0H = 600 ns (37.5%), T0L = 1000 ns
//                  Bit 1 = 8'b1111_1100 -> T1H = 1200 ns (75.0%), T1L = 400 ns
//              - SBB-04 Dual-Channel Priority Mux on uio[0] (zero-glitch push-pull):
//                  CH0 -> uio[0]: TX serializer, OE = tx_frame_busy (active during frame)
//                  CH1 -> uio[0]: pin_latch = 0, OE = fixed output (idle LOW fallback)
//              - 16-bit DShot frame (11b throttle + 1b telemetry + 4b XOR CRC)
//                packs into 4 auto-chained 32-bit words (4 bits/word, MSB-first)
//                with zero inter-bit gaps and glitchless LOW dead time >= 20 us.
// ============================================================================

.org 0

init:
    pin_oe 0x2           // Pre-set CH1 pin_latch = 0 BEFORE enabling OE
    csr_write 0x10, 0xC5 // CSR_TX_SHIFTER_CTRL = auto-chain, chain, Timer0, MSB-first
    csr_write 0x11, 0x00 // CSR_TX_FRAME_LEN = 0 (32 sub-slots = 4 DShot bits/word)
    csr_write 0x38, 0x00 // CSR_IO_CROSSBAR_CH0 = 0 (uio[0] ESC signal)
    csr_write 0x39, 0x00 // CSR_IO_CROSSBAR_CH1 = 0 (uio[0] idle-LOW fallback)
    csr_write 0x30, 0x01 // CSR_CH0_OUT_SRC = 1 (tx_serial_out)
    csr_write 0x31, 0x01 // CSR_CH0_OE_SRC = 1 (fixed input while idle -> CH1 wins)
    csr_write 0x32, 0x00 // CSR_CH1_OUT_SRC = 0 (pin_latch = 0)
    csr_write 0x33, 0x04 // CSR_CH1_OE_SRC = 4 (fixed output -> push-pull LOW idle)

idle_poll:
    branch_abs idle_poll if tx_fifo_empty
    nop

    // Launch first 32-subslot word; enable CH0 OE=tx_frame_busy 1 cycle later
    // so sub-slot 0 lasts exact T_slot clocks (0 ns bias)!
    shift_load, tx_pop, timer0 start periodic
    csr_write 0x31, 0x02
wait_frame:
    branch_abs wait_frame if tx_frame_busy
    nop

    // CH1 is already driving push-pull LOW (0 V) with zero end-of-frame glitch!
    csr_write 0x31, 0x01
    loop_load 104        // 105 * 200 ns = 21.0 us (>= 20 us DShot dead time)
inter_frame:
    pace_wait timer0
    loop_decr_branch inter_frame
    nop

    irq_assert
    branch_abs idle_poll always
    nop
