// ============================================================================
// File: compiler/proto-asm/examples/rc5_ir.pasm
// Description: Philips RC-5 Infrared Transceiver (14-Bit Manchester Biphase)
//              Post-Freeze Wave 2B Protocol (#25) — Zero RTL Edits (Gate G1)
//              - Frame: 14 bits MSB-first in [31:18]:
//                  {S1=1, S2=1, Toggle[1], Addr[4:0], Cmd[5:0]}
//              - SBB-02 IEEE 802.3 Manchester (CSR_LINE_MOD_CONFIG = 0x02):
//                  Bit 1 = L->H (active-low mark then space)
//                  Bit 0 = H->L (space then active-low mark)
//              - TX Path (uio[0]): SBB-02 line coder (idle HIGH = LED off)
//              - RX Path (uio[5]): SBB-02 self-clocked Manchester decoder
//                  (locks on bit-start falling edge of S1=1, decodes all 14 bits
//                  MSB-first into RX FIFO + Layer-1 status 0x10!)
// ============================================================================

.org 0

init:
    csr_write 0x18, 0x02 // CSR_LINE_MOD_CONFIG = 0x02 (Manchester: 1=L->H, 0=H->L)
    csr_write 0x10, 0x05 // CSR_TX_SHIFTER_CTRL = Timer0, MSB-first
    csr_write 0x11, 0x0E // CSR_TX_FRAME_LEN = 14 bits
    csr_write 0x13, 0x0E // CSR_RX_FRAME_LEN = 14 bits
    csr_write 0x15, 0x05 // CSR_DESER_IN_PIN = uio[5] (active-low IR receiver)
    csr_write 0x30, 0x02 // CSR_CH0_OUT_SRC = 2 (SBB-02 line coder on uio[0])
    csr_write 0x31, 0x04 // CSR_CH0_OE_SRC = 4 (fixed output, idle HIGH)
    csr_write 0x38, 0x00 // CSR_IO_CROSSBAR_CH0 = 0 (uio[0] RC-5 TX)
    csr_write 0x12, 0x06 // CSR_RX_SHIFTER_CTRL = Timer1, MSB-first (manchester self-clocked)

idle_poll:
    // Priority 1: Incoming 14-bit Manchester RC-5 frame decoded by SBB-02
    branch_abs rx_done if rx_frame_done
    nop
    // Priority 2: Host queued 14-bit RC-5 word in TX FIFO
    branch_abs idle_poll if tx_fifo_empty
    nop

tx_rc5:
    csr_write 0x12, 0x00 // Gate RX during TX
    shift_load, tx_pop, timer0 start periodic, line_mod_en
wait_tx:
    branch_abs wait_tx if tx_frame_busy
    nop
    csr_write 0x1F, 0x11 // Layer-1 status: 0x11 = RC5_TX_DONE
    irq_assert
    csr_write 0x12, 0x06 // Re-arm self-clocked Manchester RX
    branch_abs idle_poll always
    nop

rx_done:
    rx_push              // Push right-aligned 14-bit RC-5 word & clear rx_frame_done
    csr_write 0x1F, 0x10 // Layer-1 status: 0x10 = RC5_RX_OK
    irq_assert
    branch_abs idle_poll always
    nop
