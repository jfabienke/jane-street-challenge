// ============================================================================
// File: compiler/proto-asm/examples/hdlc.pasm
// Description: ISO/IEC 13239 HDLC / SDLC Frame Transceiver (Half-Duplex)
//              Post-Freeze Wave 1 Protocol (#18) — Zero RTL Edits (Gate G1)
//              - SBB-02 5-Ones Bit Stuffing & Destuffing (CSR_STUFFER_CONFIG = 0xB5)
//              - SBB-02 0x7E Opening Flag SYNC Pattern Hunter (CSR_SYNC_CTRL = 0x2F)
//              - SBB-05 Edge-Resynchronized RX Bit Timer (CSR_TIMER_RESYNC = 0x15)
//              - SBB-01 Autonomous Chained Frame TX:
//                  Word 0: 8-bit Opening Flag 0x7E (UNSTUFFED: stuff_en=0, no CRC)
//                  Word 1: 32-bit Payload (STUFFED: stuff_en=1, stepped into CRC-16)
//                  Word 2: 16-bit Hardware CRC-16-CCITT (STUFFED: stuff_en=1, from CRC)
//                  Word 3: 8-bit Closing Flag 0x7E (UNSTUFFED: stuff_en=0, no CRC)
//              - SBB-01 RX Deserializer + 5-Ones Destuffer + Hardware CRC-16 residue
//                -> RX FIFO Word 0 (32-bit payload) + Word 1 (16-bit FCS) +
//                   Layer-1 Tagged Status (0x10 HDLC_FRAME_OK / 0x02 HDLC_CRC_ERR)
// ============================================================================

.org 0

init:
    csr_write 0x18, 0x00 // CSR_LINE_MOD_CONFIG = 0x00 (NRZ)
    csr_write 0x19, 0xB5 // CSR_STUFFER_CONFIG = 0xB5 (stream=1, rule=1 ones-only, en=1, N=5)
    csr_write 0x10, 0x41 // CSR_TX_SHIFTER_CTRL = 0x41 (chain=1, Timer0, LSB-first)
    csr_write 0x12, 0x42 // CSR_RX_SHIFTER_CTRL = 0x42 (RX CRC auto-step, Timer1, LSB-first)
    csr_write 0x13, 0x00 // CSR_RX_FRAME_LEN = 32 bits (payload word)
    csr_write 0x15, 0x05 // CSR_DESER_IN_PIN = uio[5] (RX)
    csr_write 0x47, 0x15 // CSR_TIMER_RESYNC = 0x15 (en=1, both edges, half-bit, ignore_own_tx)
    csr_write 0x16, 0x7E // CSR_SYNC_PAT_LO = 0x7E (HDLC Flag 01111110)
    csr_write 0x17, 0x00 // CSR_SYNC_PAT_HI = 0x00
    csr_write 0x1E, 0x2F // CSR_SYNC_CTRL = 0x2F (hunt=1, len=8 bits, crc_reset=1)
    csr_write 0x07, 0x0F // CSR_COND_PIN_SEL = 15 (sync_locked)
    csr_write 0x30, 0x02 // CSR_CH0_OUT_SRC = 2 (SBB-02 line coder on uio[0])
    csr_write 0x31, 0x04 // CSR_CH0_OE_SRC = 4 (fixed output)
    csr_write 0x38, 0x00 // CSR_IO_CROSSBAR_CH0 = 0 (uio[0] TX)
    stuff_err_clr

idle_poll:
    // Priority 1: Incoming HDLC frame locked on 0x7E opening flag
    branch_abs rx_frame if pin_high
    nop
    // Priority 2: Host queued TX frame (Opening 0x7E, Payload, Closing 0x7E)
    branch_abs idle_poll if tx_fifo_empty
    nop

tx_frame:
    // Gate RX path while using the shared hardware CRC-16 LFSR for TX
    csr_write 0x12, 0x00
    csr_write 0x1E, 0x00

    // Word 0: 8-bit Opening Flag 0x7E (UNSTUFFED: stuff_en=0, tx_crc_step=0)
    csr_write 0x10, 0x41
    csr_write 0x11, 0x08
    shift_load, tx_pop, crc_reset, timer0 start periodic

    // Chain Word 1: 32-bit Payload (STUFFED: stuff_en=1)
wait_pay:
    branch_abs wait_pay if tx_fifo_empty
    nop
    csr_write 0x11, 0x00
    shift_load, tx_pop, stuff_en
wait_hold1:
    branch_abs wait_hold1 if tx_frame_done // Wait until Word 1 transfers onto wire
    nop

    // Word 1 just started bit 0 on the wire: reset CRC and enable TX CRC auto-step
    // (well before bit 0 ends at T=16 clocks!) so ONLY payload is stepped into CRC-16.
    crc_reset
    csr_write 0x11, 0x10
    csr_write 0x10, 0x71 // Source = CRC register, tx_crc_step=1, chain=1
    shift_load, stuff_en
wait_hold2:
    branch_abs wait_hold2 if tx_frame_done // Wait until Word 2 (CRC-16) transfers onto wire
    nop

    // Chain Word 3: 8-bit Closing Flag 0x7E (UNSTUFFED: stuff_en=0)
    csr_write 0x10, 0x41 // Restore FIFO source, tx_crc_step=0
    csr_write 0x11, 0x08
wait_close:
    branch_abs wait_close if tx_fifo_empty
    nop
    shift_load, tx_pop
wait_hold3:
    branch_abs wait_hold3 if tx_frame_done
    nop

wait_tx_end:
    branch_abs wait_tx_end if tx_frame_busy
    nop

    // TX complete: re-arm RX 0x7E SYNC hunter + 5-ones destuffer + RX CRC-16
    stuff_err_clr
    csr_write 0x13, 0x00
    csr_write 0x12, 0x42
    csr_write 0x1E, 0x2F
    branch_abs idle_poll always
    nop

rx_frame:
    // Opening 0x7E flag matched & reset CRC-16! Capture 32-bit destuffed payload
    wait until rx_frame_done
    csr_write 0x13, 0x10 // Next word: 16-bit CRC-16-CCITT FCS
    rx_push              // Push 32-bit payload to RX FIFO and clear rx_frame_done

    // Capture 16-bit destuffed FCS (automatically stepped into hardware CRC-16!)
    wait until rx_frame_done
    rx_push              // Push 16-bit FCS to RX FIFO and clear rx_frame_done

    // Check hardware CRC-16 zero-residue + zero stuff violations
    branch_abs rx_crc_err if stuff_err
    nop
    branch_abs rx_ok if crc_valid
    nop
rx_crc_err:
    csr_write 0x1F, 0x02 // Layer-1 status: 0x02 = HDLC_CRC_ERR
    branch_abs rx_done always
    nop
rx_ok:
    csr_write 0x1F, 0x10 // Layer-1 status: 0x10 = HDLC_FRAME_OK
rx_done:
    irq_assert
    // Let the 8-bit closing 0x7E flag finish passing before re-arming 0x7E SYNC hunter
    timer0 start periodic
    loop_load 8
wait_close_flag:
    pace_wait timer0
    loop_decr_branch wait_close_flag
    nop
    csr_write 0x13, 0x00 // Restore 32-bit payload length
    stuff_err_clr        // Re-arm 0x7E SYNC hunter + clear run counter
    branch_abs idle_poll always
    nop
