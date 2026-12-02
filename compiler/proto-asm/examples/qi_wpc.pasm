// ============================================================================
// File: compiler/proto-asm/examples/qi_wpc.pasm
// Description: WPC Qi Wireless Power 2 kbps Differential Biphase (BMC) TX
//              Held-Out Sealed Draw Protocol #6 (drand 6692565) — Zero RTL Edits
//              - CH0 -> uio[0] QI_MOD (auto-chained 32-bit half-bit BMC stream)
//              - CH1 -> uio[0] idle-LOW fallback (pin_latch=0, zero-glitch idle)
//              - 2.000 kbps Differential Biphase (4.000 kHz half-bit Timer0):
//                  * Preamble: >= 11 bits of '1' (transitions every 250 us)
//                  * Bytes: 11 bits each = Start(0) + 8b LSB-first + OddPar + Stop(1)
//                  * Trailing XOR checksum byte verified by WPC Qi receiver
//              - Decoded by independent sigrok-cli decoder: qi
// ============================================================================

.org 0

init:
    pin_oe 0x2           // Pre-set CH1 pin_latch = 0 (idle LOW)
    csr_write 0x10, 0xC5 // auto-chain, chain, Timer0, MSB-first
    csr_write 0x11, 0x00 // 32 half-bit BMC cells/word
    csr_write 0x38, 0x00 // CH0 -> uio[0] QI_MOD
    csr_write 0x39, 0x00 // CH1 -> uio[0] idle-LOW fallback
    csr_write 0x30, 0x01 // CH0 = tx_serial_out
    csr_write 0x31, 0x01 // CH0 OE = Hi-Z while idle (CH1 holds LOW)
    csr_write 0x32, 0x00 // CH1 = pin_latch (0)
    csr_write 0x33, 0x04 // CH1 OE = fixed output

poll_qi:
    branch_abs poll_qi if tx_fifo_empty
    nop

    // Launch auto-chained Qi 2 kbps BMC packet; enable CH0 OE 1 cycle later
    shift_load, tx_pop, timer0 start periodic
    csr_write 0x31, 0x02 // CH0 OE = tx_frame_busy
wait_qi:
    branch_abs wait_qi if tx_frame_busy
    nop

    csr_write 0x31, 0x01 // Park CH0 Hi-Z (CH1 holds push-pull LOW)
    csr_write 0x1F, 0x10 // Layer-1 status: 0x10 = QI_PKT_DONE
    irq_assert
    branch_abs poll_qi always
    nop
