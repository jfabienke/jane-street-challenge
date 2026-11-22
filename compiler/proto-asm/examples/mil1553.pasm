// ============================================================================
// File: compiler/proto-asm/examples/mil1553.pasm
// Description: MIL-STD-1553B Avionics Command/Status & Data Word Transceiver
//              Post-Freeze Wave 2A Protocol (#22) — Zero RTL Edits (Gate G1)
//              - Exact 20-bit-time MIL-STD-1553B word:
//                  * 3-bit invalid-Manchester Sync Pulse (1.5T + 1.5T via Timer1):
//                      host_flag0 = 0 -> Command/Status Sync: +1.5T then -1.5T
//                      host_flag0 = 1 -> Data Sync:           -1.5T then +1.5T
//                  * 17-bit Manchester II Biphase payload (16b data + 1b odd parity,
//                    MSB-first in [31:15], SBB-02 CSR_LINE_MOD_CONFIG = 0x06:
//                    bit 1 = H->L, bit 0 = L->H)
//              - CH0 -> uio[0] BUS_P (TX bus active, OE=0 idle bus silence)
//              - Host queues 1 word per 1553B word: {data[15:0], odd_par, 15'h0}
// ============================================================================

.org 0

init:
    csr_write 0x31, 0x01 // Park CH0 OE as input (transformer bus silent)
    csr_write 0x18, 0x06 // CSR_LINE_MOD_CONFIG = 0x06 (Manchester II: 1=H->L, 0=L->H)
    csr_write 0x10, 0x05 // CSR_TX_SHIFTER_CTRL = Timer0, MSB-first
    csr_write 0x11, 0x11 // CSR_TX_FRAME_LEN = 17 bits (16b word + 1b odd parity)
    csr_write 0x38, 0x00 // CSR_IO_CROSSBAR_CH0 = 0 (uio[0] MIL-STD-1553B bus)
    csr_write 0x30, 0x00 // CSR_CH0_OUT_SRC = 0 (pin_latch for 1.5T+1.5T sync)
    csr_write 0x07, 0x0B // CSR_COND_PIN_SEL = 11 (host_flag0: 0=Cmd/St, 1=Data)

poll_tx:
    branch_abs poll_tx if tx_fifo_empty
    nop

    // Select Command/Status Sync (+1.5T / -1.5T) vs Data Sync (-1.5T / +1.5T)
    branch_abs data_sync if pin_high
    nop

cmd_sync:
    // +1.5T HIGH followed by -1.5T LOW (invalid Manchester Command/Status Sync)
    pin_oe 0x1, pin_out 0x1
    csr_write 0x30, 0x00
    csr_write 0x31, 0x04 // Enable bus transmitter
    timer1 start oneshot // 1.5T HIGH
    pace_wait timer1
    pin_oe 0x1           // -1.5T LOW
    timer1 start oneshot
    pace_wait timer1
    branch_abs send_manch always
    nop

data_sync:
    // -1.5T LOW followed by +1.5T HIGH (invalid Manchester Data Sync)
    pin_oe 0x1
    csr_write 0x30, 0x00
    csr_write 0x31, 0x04 // Enable bus transmitter
    timer1 start oneshot // 1.5T LOW
    pace_wait timer1
    pin_oe 0x1, pin_out 0x1 // +1.5T HIGH
    timer1 start oneshot
    pace_wait timer1

send_manch:
    // Launch 17-bit Manchester II payload + odd parity immediately after 3.0T sync
    shift_load, tx_pop, timer0 start periodic, line_mod_en
    csr_write 0x30, 0x02 // Switch CH0 to SBB-02 line_coder_out
    csr_write 0x31, 0x02 // OE = tx_frame_busy (instant release at end of bit 16!)
wait_word:
    branch_abs wait_word if tx_frame_busy
    nop

    csr_write 0x31, 0x01 // Return to bus silence (Hi-Z)
    csr_write 0x1F, 0x10 // Layer-1 status: 0x10 = MIL1553_TX_DONE
    irq_assert
    branch_abs poll_tx always
    nop
