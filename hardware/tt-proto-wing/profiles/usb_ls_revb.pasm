// ============================================================================
// File: hardware/tt-proto-wing/profiles/usb_ls_revb.pasm
// Description: Autonomous USB 1.1 Low-Speed (1.5 Mbit/s) Packet Transceiver
//              - SBB-02 NRZI Line Coding (CSR_LINE_MOD_CONFIG = 0x01)
//              - SBB-02 USB 6-Ones Bit Stuffing/Destuffing (CSR_STUFFER_CONFIG = 0xB6)
//              - SBB-02 8-bit SYNC (KJKJKJKK -> 0x01) Pattern Hunter (CSR_SYNC_CTRL = 0x2F)
//              - SBB-05 Edge-Resynchronized Bit Timer (CSR_TIMER_RESYNC = 0x15)
//              - SBB-01 Auto-Chained 32-bit Word Streaming (Token = 1 word, DATA0 = 3 words)
//              - SBB-04 Differential D-/D+ (uio[4]/uio[5]) with 2-bit SE0 + 1-bit J EOP
//              - SBB-07 Layer-1 Tagged Status Demarcation (CSR_PUSH_RX_STATUS = 0x1F)
// ============================================================================

.org 0

init:
    // Rev B: UIO7 is high during serializer data and pulled low at rest.
    csr_write 0x36, 0x00 // CH3 data = reset-high pin latch
    csr_write 0x37, 0x02 // CH3 output enable = TX_FRAME_BUSY
    csr_write 0x3B, 0x07 // route CH3 to UIO7
    csr_write 0x18, 0x01 // CSR_LINE_MOD_CONFIG = 0x01 (NRZI)
    csr_write 0x19, 0xB6 // CSR_STUFFER_CONFIG = 0xB6 (stream=1, USB 6-ones rule, N=6, en=1)
    csr_write 0x10, 0xC1 // CSR_TX_SHIFTER_CTRL = 0xC1 (auto-chain, chain, Timer0, LSB-first)
    csr_write 0x11, 0x00 // CSR_TX_FRAME_LEN = 0 (32 bits per word)
    csr_write 0x12, 0x00 // Leave RX off during attach/reset
    csr_write 0x13, 0x08 // CSR_RX_FRAME_LEN = 8 (8-bit PID / byte)
    csr_write 0x15, 0x04 // CSR_DESER_IN_PIN = 4 (uio[4] D-)
    csr_write 0x07, 0x04 // CSR_COND_PIN_SEL = 4 (uio[4] D-)
    csr_write 0x47, 0x15 // CSR_TIMER_RESYNC = 0x15 (en=1, both edges, half-bit, ignore_own_tx)
    csr_write 0x16, 0x01 // CSR_SYNC_PAT_LO = 0x01 (USB SYNC = 7 zeros + 1 one)
    csr_write 0x17, 0x00 // CSR_SYNC_PAT_HI = 0x00
    csr_write 0x1E, 0x00 // Arm the SYNC hunter after reset recovery
    csr_write 0x30, 0x02 // CSR_CH0_OUT_SRC = 2 (line_coder_out on uio[4] D-)
    csr_write 0x31, 0x02 // CSR_CH0_OE_SRC = 2 (tx_frame_busy)
    csr_write 0x32, 0x00 // CSR_CH1_OUT_SRC = 0 (pin_latch on uio[4] D- for EOP)
    csr_write 0x33, 0x00 // CSR_CH1_OE_SRC = 0 (pin_latch OE)
    csr_write 0x34, 0x00 // CSR_CH2_OUT_SRC = 0 (pin_latch on uio[5] D+ for EOP)
    csr_write 0x35, 0x00 // CSR_CH2_OE_SRC = 0 (pin_latch OE)
    csr_write 0x38, 0x04 // CSR_IO_CROSSBAR_CH0 = 4 (uio[4] D-)
    csr_write 0x39, 0x04 // CSR_IO_CROSSBAR_CH1 = 4 (uio[4] D-)
    csr_write 0x3A, 0x05 // CSR_IO_CROSSBAR_CH2 = 5 (uio[5] D+)
    pin_out 0x6, stuff_err_clr

// Host port at 24 MHz. A disconnected port reads SE0 through the two
// 15k pulldowns. Only a low-speed J (D- high and D+ low) starts debounce.
attach:
    csr_write 0x12, 0x00
    csr_write 0x1E, 0x00
    csr_write 0x07, 0x04
    wait until pin_high
    csr_write 0x07, 0x05
    branch_abs attach if pin_high
    nop
    csr_write 0x4B, 0xB4 // clear sticky low-level detector on D-
    csr_write 0x07, 0x0A // read event latch
    csr_write 0x08, 0xC0 // 24,000 clocks = 1 ms
    csr_write 0x09, 0x5D
    timer0 start periodic
    loop_load 100
debounce:
    pace_wait timer0
    branch_abs attach if pin_high
    nop
    loop_decr_branch debounce
    nop
    csr_write 0x07, 0x05
    branch_abs attach if pin_high
    nop
    pin_oe 0x6           // drive both lines low for port reset
    loop_load 11
reset_ms:
    pace_wait timer0
    loop_decr_branch reset_ms
    nop
    pin_out 0x6          // release both lines for recovery
    loop_load 11
recovery_ms:
    pace_wait timer0
    loop_decr_branch recovery_ms
    nop
    csr_write 0x07, 0x04
    branch_abs attach if pin_low
    nop
    csr_write 0x08, 16
    csr_write 0x09, 0
    csr_write 0x12, 0x02
    csr_write 0x1E, 0x2F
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
    // Hold SE0 (D- = 0, D+ = 0) for exact 2 bit times (2*T = 32 clocks), then switch to J
    csr_write 0x08, 16 // Include the registered pad handoff in the wire EOP
    pace_wait timer0, csr_write 0x08, 16
    pace_wait timer0, pin_oe 0x6, pin_out 0x2
    // Hold J for exact 1 bit time (T = 16 clocks), then release bus and re-arm RX
    pace_wait timer0, pin_out 0x6, stuff_err_clr
    csr_write 0x12, 0x02
    csr_write 0x1E, 0x2F
    branch_abs idle_poll always
    nop

rx_packet:
    // Bound each receive phase. A cable removal can hold both lines low
    // indefinitely. At 16 clocks/bit this budget spans SYNC and the first byte.
    loop_load 255
await_byte:
    branch_abs byte_ready if rx_frame_done
    nop
    loop_decr_branch await_byte
    nop
    branch_abs attach always
    nop
byte_ready:
    // Stop the RX sample clock before SE0/idle can enter the next byte.
    csr_write 0x12, 0x00
    // Check both levels for SE0. A K symbol also drives D- low.
    loop_load 255
seek_se0:
    csr_write 0x07, 0x05
    branch_abs next_sample if pin_high
    nop
    csr_write 0x07, 0x04
    branch_abs next_sample if pin_high
    nop
    csr_write 0x07, 0x05
    branch_abs await_j_start if pin_low
    nop
next_sample:
    loop_decr_branch seek_se0
    nop
    branch_abs abort_byte always
    nop
await_j_start:
    csr_write 0x07, 0x04
    loop_load 255
await_j:
    branch_abs check_j if pin_high
    nop
    loop_decr_branch await_j
    nop
    branch_abs abort_byte always
    nop
check_j:
    csr_write 0x07, 0x05
    branch_abs abort_byte if pin_high
    nop
    csr_write 0x07, 0x04
    branch_abs completed always
    nop
abort_byte:
    // Drain the holding register and mark the interrupted transaction invalid.
    rx_push, stuff_err_clr
    csr_write 0x1F, 0x11
    irq_assert
    branch_abs attach always
    nop
completed:
    rx_push, stuff_err_clr
    csr_write 0x12, 0x02
    csr_write 0x1F, 0x10
    irq_assert
    branch_abs idle_poll always
    nop
