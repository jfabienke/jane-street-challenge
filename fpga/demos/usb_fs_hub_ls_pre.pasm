// ============================================================================
// File: fpga/demos/usb_fs_hub_ls_pre.pasm
// Description: USB 1.1/2.0 Full-Speed Host with PID_PRE (0x3C) Low-Speed
//              Transactions behind an already-configured Full-Speed Hub
//              (Genesys Logic GL850G 05E3:0610 -> Holtek Keyboard 04D9:0006).
//              Runs at 60.000 MHz (FS T=5 = 12.000 Mbit/s, LS T=40 = 1.500 Mbit/s,
//              exact 0.000 ppm) on Pin 26 (uio[1] = D+) / Pin 25 (uio[0] = D-).
//
// Host Transaction Modes via CSR_COND_PIN_SEL[7:6] (host write 0x20|mode<<6):
//   - 0b00 (0x20): PRE + LS SETUP (1w) + PRE + LS DATA0 (3w) -> RX LS ACK (8b)
//   - 0b01 (0x60): PRE + LS IN (1w) -> RX LS DATAx (0B ZLP / 8B) + PRE + LS Auto-ACK
//   - 0b10 (0xA0): PRE + LS OUT (1w) + PRE + LS DATA1 1-byte (32b + 8b = 2w) -> RX LS ACK
//   - 0b11 (0xE0): PRE + LS OUT (1w) + PRE + LS DATA1 ZLP (32b = 1w) -> RX LS ACK
// ============================================================================

.org 0

    branch_abs init always
    nop
    branch_abs reject always
    nop

init:
    csr_write 0x06, 0x02
    csr_write 0x37, 0x02            // CH3 OE = TX_FRAME_BUSY -> USB_FS_DEV_DIFF_PHY
    csr_write 0x3B, 0x07            // CH3 -> uio[7]
    csr_write 0x18, 0x01            // LINE_MOD = NRZI
    csr_write 0x19, 0xB6            // STUFFER = stream=1, usb=1, N=6, en=1
    csr_write 0x15, 0x01            // DESER_IN_PIN = uio[1] (D+ = J on FS hub upstream!)
    csr_write 0x47, 0x15            // TIMER_RESYNC = en, both edges, half-bit, ignore_own_tx
    csr_write 0x16, 0x01            // SYNC_PAT_LO = 0x01 (KJKJKJKK)
    // USB CRC-16
    csr_write 0x20, 0x0F
    csr_write 0x21, 0x05
    csr_write 0x22, 0x80
    csr_write 0x29, 0x0D
    csr_write 0x2A, 0x80
    csr_write 0x30, 0x02            // CH0_OUT_SRC = line_coder_out
    csr_write 0x31, 0x02            // CH0_OE_SRC  = tx_frame_busy
    csr_write 0x38, 0x01            // CH0 -> uio[1] (D+)
    csr_write 0x39, 0x01            // CH1 -> uio[1] (D+)
    csr_write 0x3A, 0x00            // CH2 -> uio[0] (D-)
    pin_out 0x6, stuff_err_clr

    // 20 ms USB Resume K (D+=0, D-=1 -> pin_out 0x4) + 2T(LS) SE0 + 1T(LS) J
    csr_write 0x08, 0x60            // 60,000 clks = 1.000 ms @ 60 MHz
    csr_write 0x09, 0xEA
    timer0 start periodic
    pin_oe 0x6, pin_out 0x4, loop_load 20
res_loop:
    pace_wait timer0
    loop_decr_branch res_loop
    nop
    // Low-Speed EOP (2T LS SE0 = 80 clks + 1T LS J = 40 clks) to end Resume
    csr_write 0x08, 40
    csr_write 0x09, 0
    timer0 start periodic
    pace_wait timer0, pin_oe 0x6              // SE0 bit 1
    pace_wait timer0                          // SE0 bit 2
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // 1T LS J
    pace_wait timer0, pin_out 0x6             // Hi-Z

    csr_write 0x1F, 0x22            // Status 0x22 = Hub resumed, LS PRE engine ready!
    irq_assert

// ----------------------------------------------------------------------------
// 1. Clean RX Reset + Exact 1.000 ms Full-Speed SOF(0) Keep-Alive Loop
// ----------------------------------------------------------------------------
idle_reset_rx:
    csr_write 0x0B, 5
    csr_write 0x19, 0x00
    csr_write 0x18, 0x02
    csr_write 0x15, 0x00
    nop
    nop
    nop
    nop
    nop
    csr_write 0x15, 0x01
    csr_write 0x18, 0x01
    csr_write 0x19, 0xB6
    csr_write 0x0B, 40              // Restore LS RX T=40 (1.500 Mbit/s)
idle_poll:
    csr_write 0x08, 0xA0            // 59,808 clks + 192 clks SOF = exact 1.000 ms @ 60 MHz
    csr_write 0x09, 0xE9
    csr_write 0x4B, 0xC8            // Sticky event_latch on timer0_zero
    csr_write 0x07, 0x0A, timer0 start oneshot
    wait_until pin_high
send_sof:
    // Full-Speed 12.000 Mbit/s SOF(0) (80 A5 00 10, exact 35 bits incl. EOP)
    csr_write 0x08, 5
    csr_write 0x09, 0
    loop_load 2, timer0 start periodic
sof_sync:
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    loop_decr_branch sof_sync
    nop
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K (PID 0xA5)
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    loop_load 4
sof_frame:
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J (FRAME=0)
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    loop_decr_branch sof_frame
    nop
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K (CRC5=0x02)
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6              // SE0 bit 1
    pace_wait timer0                          // SE0 bit 2
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // 1T FS J
    pace_wait timer0, pin_out 0x6             // Hi-Z
    pace_wait timer0                          // Inter-packet J gap
    branch_abs tx_start if tx_fifo_full
    nop
    branch_abs idle_poll always
    nop

// ----------------------------------------------------------------------------
// 2. Hardware PID_PRE (16b from CRC seed 0x80, 0x3C @ T=5) + LS Token/Data (T=40)
// ----------------------------------------------------------------------------
tx_start:
    // --- FS PRE #1 (80 3C @ 12 Mbit/s, NO EOP -> hold J for 6 FS bits!) ---
    csr_write 0x25, 0x80
    csr_write 0x26, 0x3C
    csr_write 0x10, 0x11, crc_reset
    csr_write 0x11, 0x10
    shift_load, timer0 start periodic, line_mod_en, stuff_en
    pin_oe 0x6, pin_out 0x2         // Seamless J hold when tx_frame_busy drops!
w_pre1:
    branch_abs w_pre1 if tx_frame_busy
    nop
    csr_write 0x08, 30              // Hold J for 30 clks (500 ns = 6 FS bit times)
    timer0 start oneshot
    pace_wait timer0
    // Switch to 1.500 Mbit/s Low-Speed (T=40) and send 32-bit Token!
    csr_write 0x08, 40
    csr_write 0x10, 0x01
    csr_write 0x11, 0x00
    shift_load, tx_pop, timer0 start periodic, line_mod_en, stuff_en
    pin_oe 0x6
wait_tok:
    branch_abs wait_tok if tx_frame_busy
    nop
    // Exact 2T(LS) SE0 + 1T(LS) J EOP -> closes hub LS gate
    pace_wait timer0
    pace_wait timer0, pin_oe 0x6, pin_out 0x2
    pace_wait timer0, pin_out 0x6, stuff_err_clr

    // Mode 01 (host_flag0==1 && host_flag1==0) is IN -> go straight to rx_enter!
    csr_write 0x07, 0x0B            // host_flag0
    branch_abs f0_hi if pin_high
    csr_write 0x07, 0x0C            // delay slot: host_flag1
    branch_abs send_pre2 always
    nop
f0_hi:
    branch_abs rx_enter if pin_low  // 01 = IN
    nop
send_pre2:
    // 2T(LS) J gap, then FS PRE #2 (80 3C @ T=5) + 6T(FS) J!
    pace_wait timer0
    pace_wait timer0
    csr_write 0x08, 5
    csr_write 0x26, 0x3C
    csr_write 0x10, 0x11, crc_reset
    csr_write 0x11, 0x10
    shift_load, timer0 start periodic, line_mod_en, stuff_en
    pin_oe 0x6, pin_out 0x2
w_pre2:
    branch_abs w_pre2 if tx_frame_busy
    nop
    csr_write 0x08, 30              // Hold J for 30 clks (500 ns = 6 FS bit times)
    timer0 start oneshot
    pace_wait timer0
    // Re-dispatch DATA TX config at T=40
    csr_write 0x08, 40
    csr_write 0x11, 0x00
    csr_write 0x07, 0x0B
    branch_abs d_zlp if pin_high
    csr_write 0x07, 0x0C
    branch_abs d_1b if pin_high
    nop
    // Mode 00: 3-word 96-bit DATA0
    csr_write 0x10, 0xC1
    branch_abs d_go always
    nop
d_zlp:
    csr_write 0x10, 0x01
d_go:
    shift_load, tx_pop, timer0 start periodic, line_mod_en, stuff_en
    pin_oe 0x6
wait_data:
    branch_abs wait_data if tx_frame_busy
    nop
    pace_wait timer0
    pace_wait timer0, pin_oe 0x6, pin_out 0x2
    pace_wait timer0, pin_out 0x6, stuff_err_clr
    branch_abs rx_enter always
    nop
d_1b:
    // Mode 10: 40-bit DATA1 (32b word 0 + immediate chain_load 8b word 1!)
    csr_write 0x10, 0x41
    shift_load, tx_pop, timer0 start periodic, line_mod_en, stuff_en
    csr_write 0x11, 0x08, pin_oe 0x6
    shift_load, tx_pop, line_mod_en, stuff_en
    branch_abs wait_data always
    nop

// ----------------------------------------------------------------------------
// 3. Low-Speed (1.500 Mbit/s, T=40) Device RX + Hardware FS-PRE + LS Auto-ACK
// ----------------------------------------------------------------------------
rx_enter:
    csr_write 0x13, 0x08, timer1 stop
    csr_write 0x1E, 0x2F
    csr_write 0x12, 0x42
    csr_write 0x07, 0x0F
    loop_load 200
wait_sync:
    branch_abs sync_ok if pin_high
    nop
    loop_decr_branch wait_sync
    nop
    csr_write 0x1F, 0x12
    branch_abs cleanup always
    nop
sync_ok:
    csr_write 0x25, 0xFF
    csr_write 0x26, 0xFF
    csr_write 0x07, 0x0B
    branch_abs chk_in if pin_high
    csr_write 0x07, 0x0C
    branch_abs hsk always
    nop
chk_in:
    branch_abs hsk if pin_high
    nop
    wait_until rx_frame_done, crc_reset, csr_write 0x13, 0x00
    rx_push, csr_write 0x48, 0xC3
    csr_write 0x4B, 0xF0
    csr_write 0x48, 0x4B
    csr_write 0x07, 0x0A
    csr_write 0x25, 0x80
    branch_abs data if pin_high
    csr_write 0x26, 0xD2
    csr_write 0x48, 0x5A
    csr_write 0x48, 0x1E
    nop
    branch_abs hsk_end if pin_high
    nop
    branch_abs reject always
    nop
hsk:
    wait_until rx_frame_done
    rx_push
hsk_end:
    csr_write 0x1F, 0x10
    branch_abs cleanup always
    nop
data:
    csr_write 0x4B, 0x80
    csr_write 0x12, 0x52
    csr_write 0x08, 20              // 20 clks = 0.5 LS bit time!
    loop_load 240, timer0 start periodic // 240 * 20 = 4,800 clks = 120 LS bits!
    csr_write 0x07, 0x01
poll_crc:
    pace_wait timer0
    branch_abs candidate if crc_valid
    csr_write 0x4B, 0xA8
    loop_decr_branch poll_crc
    nop
reject:
    csr_write 0x1F, 0x13
cleanup:
    csr_write 0x12, 0x00, timer1 stop, tx_pop
    csr_write 0x1E, 0x00, tx_pop
    stuff_err_clr, irq_assert, tx_pop
    branch_abs idle_reset_rx always
    nop
candidate:
    branch_abs resume if pin_high
    csr_write 0x07, 0x0A
    branch_abs poll_crc if pin_high
    csr_write 0x07, 0x01
    branch_abs reject if stuff_err
    csr_write 0x12, 0x00, timer1 stop
    csr_write 0x1E, 0x00
    wait_until pin_high
    // Hardware FS PRE (80 3C @ T=5) + 6T(FS) J + LS ACK (80 D2 @ T=40) + LS EOP!
    csr_write 0x08, 5
    csr_write 0x26, 0x3C
    csr_write 0x10, 0x11, crc_reset
    csr_write 0x11, 0x10
    shift_load, timer0 start periodic, line_mod_en, stuff_en
    pin_oe 0x6, pin_out 0x2
w_pre3:
    branch_abs w_pre3 if tx_frame_busy
    nop
    csr_write 0x08, 30
    timer0 start oneshot
    pace_wait timer0
    csr_write 0x26, 0xD2
    csr_write 0x08, 40, crc_reset
    shift_load, timer0 start periodic, line_mod_en, stuff_en
    pin_oe 0x6
wait_ack_tx:
    branch_abs wait_ack_tx if tx_frame_busy
    nop
    pace_wait timer0
    pace_wait timer0, pin_oe 0x6, pin_out 0x2
    pace_wait timer0, pin_out 0x6, stuff_err_clr
    csr_write 0x1F, 0x11, tx_pop
    irq_assert, tx_pop
    branch_abs idle_reset_rx always
    tx_pop
resume:
    branch_abs poll_crc always
    csr_write 0x07, 0x01
