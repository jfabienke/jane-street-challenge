// ============================================================================
// File: compiler/proto-asm/examples/dsi.pasm
// Description: Tridonic DSI (Digital Serial Interface) Lighting Controller
//              Held-Out Sealed Draw Protocol #5 (drand 6692565) — Zero RTL Edits
//              - CH0 -> uio[0] DSI_OUT (SBB-02 hardware Manchester, pol=1:
//                                       Bit 1 = H->L, Bit 0 = L->H, 600 bps)
//              - CH1 -> uio[0] idle-HIGH / Stop-bit LOW fallback (pin_latch)
//              - Frame: 9 bits MSB-first in [31:23] = {Start(1), Level[7:0]}
//                followed by 4 half-bits (2 full bit times) of LOW Stop condition,
//                then returning cleanly to idle HIGH.
//              - Decoded by independent sigrok-cli decoder: dsi
// ============================================================================

.org 0

init:
    pin_oe 0x2, pin_out 0x2 // CH1 pin_latch = 1 (idle HIGH)
    csr_write 0x18, 0x06    // CSR_LINE_MOD_CONFIG = Manchester (10) + pol=1 (1=H->L, 0=L->H)
    csr_write 0x10, 0x05    // CSR_TX_SHIFTER_CTRL = Timer0, MSB-first
    csr_write 0x11, 0x09    // CSR_TX_FRAME_LEN = 9 bits (1 Start + 8 Dimmer Level)
    csr_write 0x38, 0x00    // CH0 -> uio[0] DSI
    csr_write 0x39, 0x00    // CH1 -> uio[0] DSI idle/stop driver
    csr_write 0x30, 0x02    // CH0 = SBB-02 line coder (Manchester)
    csr_write 0x31, 0x01    // CH0 OE = Hi-Z while idle
    csr_write 0x32, 0x00    // CH1 = pin_latch
    csr_write 0x33, 0x04    // CH1 OE = fixed output

poll_dsi:
    branch_abs poll_dsi if tx_fifo_empty
    nop

    // Launch 9-bit hardware Manchester frame; arm CH1=0 for seamless Stop bits!
    csr_write 0x31, 0x02    // CH0 OE = tx_frame_busy
    shift_load, tx_pop, timer0 start periodic, line_mod_en
    pin_oe 0x2              // Pre-stage CH1 = 0 (takes over as Stop bit at frame end!)
wait_dsi:
    branch_abs wait_dsi if tx_frame_busy
    nop

    // Hold LOW Stop condition for 2 full bit periods (4 half-bits TE), then idle HIGH
    csr_write 0x31, 0x01    // Park CH0 (CH1 drives LOW stop bits)
    loop_load 1
stop_bits:
    pace_wait timer0
    loop_decr_branch stop_bits
    nop
    pin_oe 0x2, pin_out 0x2 // Return cleanly to idle HIGH

    csr_write 0x1F, 0x10    // Layer-1 status: 0x10 = DSI_FRAME_DONE
    irq_assert
    branch_abs poll_dsi always
    nop
