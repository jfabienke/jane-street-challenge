// ============================================================================
// File: compiler/proto-asm/examples/usb_fs.pasm
// Description: Autonomous USB 1.1 / 2.0 Full-Speed (12 Mbit/s) Packet Transceiver
//              Target Core Clock: 48 MHz (T = 4 clocks/bit = 83.33 ns)
//              - SBB-02 NRZI Line Coding (CSR_LINE_MOD_CONFIG = 0x01)
//              - SBB-02 USB 6-Ones Bit Stuffing/Destuffing (CSR_STUFFER_CONFIG = 0xB6)
//              - SBB-02 8-bit SYNC (KJKJKJKK -> 0x01) Pattern Hunter (CSR_SYNC_CTRL = 0x2F)
//              - SBB-05 Edge-Resynchronized Bit Timer (CSR_TIMER_RESYNC = 0x15, half-bit = 2)
//              - SBB-01 Auto-Chained 32-bit Word Streaming (Token = 1 word, DATA0 = 3 words)
//              - SBB-04 Differential D+/D- (uio[1]/uio[0], Full-Speed J: D+=1, D-=0)
//              - SBB-07 Layer-1 Tagged Status Demarcation (CSR_PUSH_RX_STATUS = 0x1F)
// ============================================================================

.org 0

init:
    csr_write 0x18, 0x01 // CSR_LINE_MOD_CONFIG = 0x01 (NRZI)
    csr_write 0x19, 0xB6 // CSR_STUFFER_CONFIG = 0xB6 (stream=1, USB 6-ones rule, N=6, en=1)
    csr_write 0x10, 0xC1 // CSR_TX_SHIFTER_CTRL = 0xC1 (auto-chain, chain, Timer0, LSB-first)
    csr_write 0x11, 0x00 // CSR_TX_FRAME_LEN = 0 (32 bits per word)
    csr_write 0x12, 0x02 // CSR_RX_SHIFTER_CTRL = 0x02 (Timer1, LSB-first)
    csr_write 0x13, 0x08 // CSR_RX_FRAME_LEN = 8 (8-bit PID / byte)
    csr_write 0x15, 0x01 // CSR_DESER_IN_PIN = 1 (uio[1] D+)
    csr_write 0x07, 0x01 // CSR_COND_PIN_SEL = 1 (uio[1] D+)
    csr_write 0x47, 0x15 // CSR_TIMER_RESYNC = 0x15 (en=1, both edges, half-bit, ignore_own_tx)
    csr_write 0x16, 0x01 // CSR_SYNC_PAT_LO = 0x01 (USB SYNC = 7 zeros + 1 one)
    csr_write 0x17, 0x00 // CSR_SYNC_PAT_HI = 0x00
    csr_write 0x1E, 0x2F // CSR_SYNC_CTRL = 0x2F (hunt=1, len=8 bits, crc_reset=1)
    csr_write 0x30, 0x02 // CSR_CH0_OUT_SRC = 2 (line_coder_out on uio[1] D+)
    csr_write 0x31, 0x02 // CSR_CH0_OE_SRC = 2 (tx_frame_busy)
    csr_write 0x32, 0x00 // CSR_CH1_OUT_SRC = 0 (pin_latch on uio[0] D- for EOP)
    csr_write 0x33, 0x00 // CSR_CH1_OE_SRC = 0 (pin_latch OE)
    csr_write 0x34, 0x00 // CSR_CH2_OUT_SRC = 0 (pin_latch on uio[1] D+ for EOP)
    csr_write 0x35, 0x00 // CSR_CH2_OE_SRC = 0 (pin_latch OE)
    csr_write 0x38, 0x01 // CSR_IO_CROSSBAR_CH0 = 1 (uio[1] D+)
    csr_write 0x39, 0x00 // CSR_IO_CROSSBAR_CH1 = 0 (uio[0] D-)
    csr_write 0x3A, 0x01 // CSR_IO_CROSSBAR_CH2 = 1 (uio[1] D+)
    pin_out 0x6, stuff_err_clr

idle_poll:
    branch_abs rx_packet if pin_low
    nop
    branch_abs idle_poll if tx_fifo_empty
    nop

tx_packet:
    // Gate RX deserializer & SYNC hunter during our own TX + EOP
    csr_write 0x12, 0x00
    csr_write 0x1E, 0x00
    shift_load, tx_pop, crc_reset, timer0 start periodic, line_mod_en, stuff_en
    // Pre-arm Ch1 (D-) and Ch2 (D+) to drive 0 (SE0) the instant tx_frame_busy drops
    pin_oe 0x6
wait_tx_done:
    branch_abs wait_tx_done if tx_frame_busy
    nop
    // Hold SE0 (D- = 0, D+ = 0) for exact 2 bit times (2*T = 8 clocks @ 48 MHz), then switch to J (D+=1, D-=0)
    pace_wait timer0
    nop
    nop
    pin_oe 0x6, pin_out 0x4
    // Hold J for exact 1 bit time (T = 4 clocks), then release bus and re-arm RX
    nop
    nop
    nop
    pin_out 0x6, stuff_err_clr
    csr_write 0x12, 0x02
    csr_write 0x1E, 0x2F
    branch_abs idle_poll always
    nop

rx_packet:
    wait until rx_frame_done
    wait until pin_low
    wait until pin_high
    rx_push, stuff_err_clr
    csr_write 0x1F, 0x10 // Push Layer-1 tagged RX status word
    irq_assert
    branch_abs idle_poll always
    nop
