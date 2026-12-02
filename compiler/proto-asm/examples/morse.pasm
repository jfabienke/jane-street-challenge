// ============================================================================
// File: compiler/proto-asm/examples/morse.pasm
// Description: ITU-R M.1677-1 International Morse Code (CW/OOK) Transmitter
//              Held-Out Sealed Draw Protocol #4 (drand 6692565) — Zero RTL Edits
//              - CH0 -> uio[0] CW_OUT (tx_serial_out, auto-chained 32b MSB-first)
//              - CH1 -> uio[0] idle-LOW fallback (pin_latch=0, zero-glitch idle)
//              - 1T-quantized OOK stream paced by SBB-05 Timer0:
//                  * Dit = 1T HIGH, Dah = 3T HIGH
//                  * Intra-char = 1T LOW, Inter-char = 3T LOW, Word = 7T LOW
//              - Decoded by independent sigrok-cli decoder: morse
// ============================================================================

.org 0

init:
    pin_oe 0x2           // Pre-set CH1 pin_latch = 0 (idle LOW)
    csr_write 0x10, 0xC5 // auto-chain, chain, Timer0, MSB-first
    csr_write 0x11, 0x00 // 32 unit slots/word
    csr_write 0x38, 0x00 // CH0 -> uio[0] CW_OUT
    csr_write 0x39, 0x00 // CH1 -> uio[0] idle-LOW fallback
    csr_write 0x30, 0x01 // CH0 = tx_serial_out
    csr_write 0x31, 0x01 // CH0 OE = Hi-Z while idle (CH1 holds LOW)
    csr_write 0x32, 0x00 // CH1 = pin_latch (0)
    csr_write 0x33, 0x04 // CH1 OE = fixed output (push-pull LOW idle)

poll_morse:
    branch_abs poll_morse if tx_fifo_empty
    nop

    // Launch auto-chained Morse OOK stream; enable CH0 OE 1 cycle later (0-bias T0)
    shift_load, tx_pop, timer0 start periodic
    csr_write 0x31, 0x02 // CH0 OE = tx_frame_busy
wait_morse:
    branch_abs wait_morse if tx_frame_busy
    nop

    csr_write 0x31, 0x01 // Park CH0 Hi-Z (CH1 holds push-pull LOW)
    csr_write 0x1F, 0x10 // Layer-1 status: 0x10 = MORSE_MSG_DONE
    irq_assert
    branch_abs poll_morse always
    nop
