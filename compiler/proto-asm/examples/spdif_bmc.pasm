// ============================================================================
// File: compiler/proto-asm/examples/spdif_bmc.pasm
// Description: IEC 60958 / S/PDIF Bi-Phase Mark Code (BMC) Audio Subframe TX
//              Post-Freeze Wave 3B Protocol (#36) — Zero RTL Edits (Gate G1)
//              - Each 32-bit S/PDIF subframe = 64 BMC UI half-bit cells:
//                  * 8-cell invalid-BMC Preamble (B=11101000, M=11100010,
//                    W=11100100 — 3-cell run breaks BMC rule for frame sync!)
//                  * 56-cell BMC payload ({Aux[3:0], Audio[19:0], V, U, C, P})
//                packed into 2 seamless auto-chained 32-bit MSB-first words!
//              - SBB-04 Dual-Channel Priority Mux on uio[0] (zero-glitch idle LOW):
//                  CH0 -> uio[0]: TX serializer, OE = tx_frame_busy
//                  CH1 -> uio[0]: pin_latch = 0, OE = fixed output (idle LOW)
//              - Streams continuous B + W stereo subframes (4x32b = 128 cells)
//                with exact 0-jitter UI cell timing + Layer-1 status 0x10!
// ============================================================================

.org 0

init:
    pin_oe 0x2           // Pre-set CH1 pin_latch = 0 (idle LOW)
    csr_write 0x10, 0xC5 // CSR_TX_SHIFTER_CTRL = auto-chain, chain, Timer0, MSB-first
    csr_write 0x11, 0x00 // CSR_TX_FRAME_LEN = 32 UI cells/word
    csr_write 0x38, 0x00 // CH0 -> uio[0] S/PDIF OUT
    csr_write 0x39, 0x00 // CH1 -> uio[0] idle-LOW fallback
    csr_write 0x30, 0x01 // CH0 = tx_serial_out
    csr_write 0x31, 0x01 // CH0 OE = fixed input while idle (CH1 wins)
    csr_write 0x32, 0x00 // CH1 = pin_latch (0)
    csr_write 0x33, 0x04 // CH1 OE = fixed output (push-pull LOW idle)

poll_audio:
    branch_abs poll_audio if tx_fifo_empty
    nop

    // Launch auto-chained S/PDIF BMC stream; switch CH0 OE 1 cycle later for 0-bias UI 0!
    shift_load, tx_pop, timer0 start periodic
    csr_write 0x31, 0x02
wait_stream:
    branch_abs wait_stream if tx_frame_busy
    nop

    csr_write 0x31, 0x01 // Park CH0 as input (CH1 holds push-pull LOW)
    csr_write 0x1F, 0x10 // Layer-1 status: 0x10 = SPDIF_FRAME_DONE
    irq_assert
    branch_abs poll_audio always
    nop
