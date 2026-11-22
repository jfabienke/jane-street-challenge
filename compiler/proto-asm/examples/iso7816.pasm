// ============================================================================
// File: compiler/proto-asm/examples/iso7816.pasm
// Description: ISO/IEC 7816-3 Contact Smartcard T=0 Single-Wire Transceiver
//              Post-Freeze Wave 2B Protocol (#26) — Zero RTL Edits (Gate G1)
//              - CH0 -> uio[0] Open-Drain Bidirectional I/O (pull-up HIGH):
//                  * TX: 10-bit LSB-first frame {EvenParity, Data[7:0], Start=0}
//                    driven open-drain (OE = !data), followed by 2-ETU Guard Time
//                  * Error Signaling: samples uio[0] at 10.5 ETU (1st guard ETU):
//                      I/O == 1 -> ACK -> Layer-1 status 0x10 (ISO7816_TX_ACK)
//                      I/O == 0 -> Smartcard Parity NACK -> waits for release +
//                                  reports Layer-1 status 0x02 (ISO7816_TX_NACK)
//                  * RX: Auto-arms on card falling start bit on uio[0], captures
//                    10 bits (Start + 8b Data + Even Parity -> 9b {P, Data[7:0]}
//                    when framing_check=0, len=10 -> {P, Data[7:0], Start=0}?
//                    No: with auto_arm=1, start bit is stripped in RX_START_CHECK,
//                    and eff_frame_len=10 with framing_check=0 captures 9 bits:
//                    {EvenParity, Data[7:0]} right-aligned in [8:0]!)
//                    -> pushes {P, Data[7:0]} + Layer-1 status 0x11 (ISO7816_RX_OK)
// ============================================================================

.org 0

init:
    csr_write 0x31, 0x01 // Immediately release uio[0] to Hi-Z input (open-drain safe)
    csr_write 0x10, 0x01 // CSR_TX_SHIFTER_CTRL = Timer0, LSB-first
    csr_write 0x11, 0x0A // CSR_TX_FRAME_LEN = 10 bits ({P, Data[7:0], Start=0})
    csr_write 0x13, 0x0B // CSR_RX_FRAME_LEN = 11 bits (Start + 8b Data + EvenP + Guard=1)
    csr_write 0x15, 0x00 // CSR_DESER_IN_PIN = uio[0] (single-wire I/O)
    csr_write 0x07, 0x00 // CSR_COND_PIN_SEL = 0 (uio[0] for guard-time NACK check)
    csr_write 0x38, 0x00 // CSR_IO_CROSSBAR_CH0 = 0 (uio[0] Smartcard I/O)
    csr_write 0x30, 0x01 // CSR_CH0_OUT_SRC = 1 (tx_serial_out)
    csr_write 0x12, 0x2A // CSR_RX_SHIFTER_CTRL = framing(5)=1, auto_arm(3)=1, Timer1, LSB-first

idle_poll:
    // Priority 1: Smartcard ATR / response byte received on uio[0]
    branch_abs rx_byte if rx_frame_done
    nop
    // Priority 2: Host queued T=0 byte ({22'h0, EvenPar, Data[7:0], 1'b0})
    branch_abs idle_poll if tx_fifo_empty
    nop

tx_byte:
    csr_write 0x12, 0x00 // Gate RX during our own single-wire TX
    csr_write 0x31, 0x03 // CSR_CH0_OE_SRC = 3 (Open-Drain: drive LOW only!)
    shift_load, tx_pop, timer0 start periodic
wait_tx:
    branch_abs wait_tx if tx_frame_busy
    nop

    // Release I/O to open-drain input (HIGH via pull-up) for 2-ETU Guard Time
    csr_write 0x31, 0x01
    // Sample I/O at ~10.5 ETU (Timer1 one-shot = T/2) to detect Smartcard NACK!
    timer1 start oneshot
    pace_wait timer1
    branch_abs tx_nack if pin_low
    nop

    // Guard Time clean (I/O == 1): complete 2nd guard ETU and signal ACK
    pace_wait timer0
    pace_wait timer0
    csr_write 0x1F, 0x10 // Layer-1 status: 0x10 = ISO7816_TX_ACK
    irq_assert
    csr_write 0x12, 0x2A // Re-arm auto-arm RX on uio[0]
    branch_abs idle_poll always
    nop

tx_nack:
    // Smartcard pulled I/O LOW during guard time (T=0 parity error NACK!)
wait_nack_rel:
    branch_abs wait_nack_rel if pin_low
    nop
    pace_wait timer0     // Minimum 1-ETU recovery before retry
    csr_write 0x1F, 0x02 // Layer-1 status: 0x02 = ISO7816_TX_NACK
    irq_assert
    csr_write 0x12, 0x2A // Re-arm RX
    branch_abs idle_poll always
    nop

rx_byte:
    // Smartcard byte captured: [8] = Even Parity bit, [7:0] = Data byte
    rx_push
    csr_write 0x1F, 0x11 // Layer-1 status: 0x11 = ISO7816_RX_OK
    irq_assert
    branch_abs idle_poll always
    nop
