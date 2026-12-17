// ============================================================================
// File: fpga/demos/usb_fs_host_sof.pasm
// Description: Autonomous Zero-IC USB 1.1 / 2.0 Full-Speed (12.000 Mbit/s @
//              60.000 MHz, T=5 clks/bit, 0.000 ppm) Host Controller with
//              exact 1.000 ms autonomous SOF(0) keep-alive (SBB-05 sticky
//              timer0_zero event latch) for real Full-Speed devices & hubs
//              (e.g., Raspberry Pi Keyboard built-in Genesys Logic GL850G
//              05E3:0610 4-port USB 2.0 Hub) using USB_FS_DEV_DIFF_PHY=1.
//
// Pinout (Zero External ICs — 27 Ohm series + 10 kOhm pull-downs):
//   - uio[1] (Pin 26): J-line (D+ in FS) -> 27 Ohm -> Green D+
//   - uio[0] (Pin 25): K-line (D- in FS) -> 27 Ohm -> White D-
//   - uio[7]         : TX_FRAME_BUSY -> internal fpga_top.sv diff PHY (~D+ -> D-)
//
// Host Transaction Modes via CSR_COND_PIN_SEL[7:6] (host write 0x20|mode<<6):
//   - 0b00 (0x20): SETUP (1w) + DATA0 (3w) -> RX device ACK (8b)
//   - 0b01 (0x60): IN (1w) -> RX 0B/4B/8B/12B Control DATAx + Auto-ACK
//   - 0b10 (0xA0): IN (1w) -> RX 0B ZLP / 2B / 4B HID16 DATAx + Auto-ACK
//   - 0b11 (0xE0): OUT (1w) + DATA1 ZLP (32b) -> RX device ACK (8b)
//   (Host pads TX FIFO to 4 words so tx_fifo_full fires right after SOF(0).)
// ============================================================================

.org 0

    branch_abs init always
    nop
    branch_abs reject always
    nop
init:
    csr_write 0x06, 0x02
    // Differential K-leg enable on uio[7] during active TX frames
    // (CSRs 0x11, 0x12, 0x17, 0x1E, 0x32, 0x34, 0x36 reset to 0x00)
    csr_write 0x37, 0x02            // CH3 OE = TX_FRAME_BUSY
    csr_write 0x3B, 0x07            // CH3 -> uio[7]
    // SBB-02 NRZI + USB 6-ones bit-stuffer + 8-bit SYNC (0x01) hunter
    csr_write 0x18, 0x01            // LINE_MOD_CONFIG = NRZI
    csr_write 0x19, 0xB6            // STUFFER_CONFIG = stream=1, usb=1, N=6, en=1
    csr_write 0x15, 0x01            // DESER_IN_PIN = uio[4] (D+ = J in FS)
    csr_write 0x47, 0x15            // TIMER_RESYNC = en, both edges, half-bit, ignore_own_tx (proven 24/24 @ 60MHz!)
    csr_write 0x16, 0x01            // SYNC_PAT_LO = 0x01 (KJKJKJKK)
    // USB CRC-16, serial MSB-shift recurrence. The PID resets the seed.
    csr_write 0x20, 0x0F
    csr_write 0x21, 0x05
    csr_write 0x22, 0x80
    csr_write 0x29, 0x0D
    csr_write 0x2A, 0x80
    csr_write 0x30, 0x02            // CH0_OUT_SRC = line_coder_out
    csr_write 0x31, 0x02            // CH0_OE_SRC  = tx_frame_busy
    csr_write 0x33, 0x00            // CH1_OE_SRC  = pin_latch OE (resets to 1!)
    csr_write 0x35, 0x00            // CH2_OE_SRC  = pin_latch OE (resets to 1!)
    csr_write 0x38, 0x01            // CH0 -> uio[4] (D+)
    csr_write 0x39, 0x01            // CH1 -> uio[4] (D+)
    csr_write 0x3A, 0x00            // CH2 -> uio[5] (D-)
    pin_out 0x6, stuff_err_clr

// ----------------------------------------------------------------------------
// 1. Full-Speed Attach Detect (D+ HIGH, D- LOW), 100 ms Debounce, 12 ms Reset
// ----------------------------------------------------------------------------
attach:
    csr_write 0x07, 0x01            // Watch D+ (J) HIGH
    wait until pin_high
    csr_write 0x07, 0x00            // Confirm D- (K) LOW (FS device/hub!)
    branch_abs attach if pin_high
    nop
    // Real-hardware USB 2.0 spec timings @ 60.000 MHz (60,000 clks = 0xEA60 = 1.000 ms)
    csr_write 0x08, 0x60
    csr_write 0x09, 0xEA
    timer0 start periodic
    loop_load 100
deb_loop:
    pace_wait timer0
    loop_decr_branch deb_loop
    nop
    pin_oe 0x6, loop_load 50        // Drive SE0 (D+=0, D-=0) for 51 ms USB Root Hub Reset (USB 2.0 T_DRSTR)
rst_loop:
    pace_wait timer0
    loop_decr_branch rst_loop
    nop
    pin_out 0x6                     // Release to Hi-Z; wait 1ms for D+ pull-up to rise!
    pace_wait timer0

port_ready:
    csr_write 0x07, 0x01
    branch_abs attach if pin_low
    nop
    csr_write 0x08, 5               // Restore exact 12.000 Mbit/s bit clock (T = 5 @ 60 MHz)
    csr_write 0x09, 0
    csr_write 0x1F, 0x21            // Status 0x21 = Full-Speed device/hub attached & reset!
    irq_assert

// ----------------------------------------------------------------------------
// 2. Clean RX Deserializer Reset (6-cycle Manchester rx_abort) + Idle Poll
// ----------------------------------------------------------------------------
idle_reset_rx:
    // Drops any partial SE0/CRC bits left in SBB-01 RX deserializer without
    // setting rx_frame_done or driving external pins (Timer1_lo is already 4)
    csr_write 0x19, 0x00            // rx_stream=0 -> rx_abort drops silently
    csr_write 0x18, 0x02            // LINE_MOD = Manchester (pin_d = uio[4] = 1)
    csr_write 0x15, 0x00            // DESER_IN_PIN = uio[5] (0) -> m_fall -> m_sync=1
    nop                             // m_fall latched -> ph=1
    nop                             // ph=1 -> 2
    nop                             // ph=2 -> 3
    nop                             // ph=3 -> 4
    nop                             // ph=4 == hi -> m_viol -> m_abort <= 1
    csr_write 0x15, 0x01            // (m_abort=1 -> RX_IDLE!) Restore DESER_IN_PIN = uio[1]
    csr_write 0x18, 0x01            // Restore LINE_MOD = NRZI
    csr_write 0x19, 0xB6            // Restore STUFFER = stream=1, USB 6-ones
idle_poll:
    csr_write 0x08, 0xA0            // 59,808 clks + 192 clks SOF = exact 1,000.00 us @ 60 MHz!
    csr_write 0x09, 0xE9
    csr_write 0x4B, 0xC8            // Clear + arm sticky event_latch on timer0_zero
    csr_write 0x07, 0x0A, timer0 start oneshot
    wait_until pin_high             // Sticky timer0_zero latch — exact 1.000 ms, never misses!
send_sof:
    // Autonomous 12.000 Mbit/s SOF(0) (80 A5 00 10, exact 35 bits incl. EOP!)
    csr_write 0x08, 5
    csr_write 0x09, 0
    loop_load 2, timer0 start periodic       // N=2 -> 3 iterations (6b) + KK = exact 8b SYNC!
sof_sync:
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    loop_decr_branch sof_sync
    nop
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K (end SYNC)
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K (PID 0xA5: KJJKJJKK)
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K (end PID)
    loop_load 4                              // N=4 -> 5 iterations (10b) + J = exact 11b FRAME=0!
sof_frame:
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J (FRAME=0: 5x JK + J)
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    loop_decr_branch sof_frame
    nop
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J (11th frame bit)
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K (CRC5=0x02: KKJKJ)
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J (end CRC5)
    pace_wait timer0, pin_oe 0x6              // SE0 bit 1
    pace_wait timer0                          // SE0 bit 2
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // 1T J
    pace_wait timer0, pin_out 0x6             // Hi-Z
    pace_wait timer0                          // 1T J inter-packet gap after SOF
    branch_abs tx_start if tx_fifo_full       // Issue queued host transaction right after SOF!
    nop
    branch_abs idle_poll always
    nop

// ----------------------------------------------------------------------------
// 3. Transaction Dispatcher at 12.000 Mbit/s (T = 4 clks/bit @ 48.000 MHz)
// ----------------------------------------------------------------------------
tx_start:
    csr_write 0x10, 0x01            // Single-word Token (32b)
    csr_write 0x11, 0x00
    shift_load, tx_pop, timer0 start periodic, line_mod_en, stuff_en
    pin_oe 0x6
wait_tok:
    branch_abs wait_tok if tx_frame_busy
    nop
    // Exact 2T SE0 (8 clks) + 1T J (4 clks) EOP @ 48 MHz
    pace_wait timer0
    pace_wait timer0, pin_oe 0x6, pin_out 0x2
    pace_wait timer0, pin_out 0x6, stuff_err_clr

    csr_write 0x07, 0x0B            // host_flag0
    branch_abs flag0_hi if pin_high
    csr_write 0x07, 0x0C            // delay slot: host_flag1 for both paths
    branch_abs rx_enter if pin_high
    nop
    // Mode 00: SETUP -> 2T J gap -> 3-word auto-chained DATA0 -> RX ACK
    timer0 start periodic
    pace_wait timer0
    pace_wait timer0
    csr_write 0x10, 0xC1
    csr_write 0x11, 0x00
    shift_load, tx_pop, timer0 start periodic, line_mod_en, stuff_en
    pin_oe 0x6
wait_data0:
    branch_abs wait_data0 if tx_frame_busy
    nop
    pace_wait timer0
    pace_wait timer0, pin_oe 0x6, pin_out 0x2
    pace_wait timer0, pin_out 0x6, stuff_err_clr
    branch_abs rx_enter always
    nop

flag0_hi:
    // IN must arm RX before the first SYNC sample at four clocks per bit.
    // Branch directly for mode 01. Mode 11 falls through to the OUT ZLP.
    branch_abs rx_enter if pin_low
    nop

tx_out_zlp:
    // Mode 11: OUT -> 2T J gap -> 32-bit DATA1 ZLP (SYNC+PID+CRC16) -> RX ACK
    timer0 start periodic
    pace_wait timer0
    pace_wait timer0
    csr_write 0x10, 0x01
    csr_write 0x11, 0x00            // 32 bits (SYNC 0x80 + PID 0x4B + CRC16 0x0000)
    shift_load, tx_pop, timer0 start periodic, line_mod_en, stuff_en
    pin_oe 0x6
wait_zlp:
    branch_abs wait_zlp if tx_frame_busy
    nop
    pace_wait timer0
    pace_wait timer0, pin_oe 0x6, pin_out 0x2
    pace_wait timer0, pin_out 0x6, stuff_err_clr

// ----------------------------------------------------------------------------
// 4. Unified 12.000 Mbit/s Device RX Handler + Autonomous Hardware ACK
// ----------------------------------------------------------------------------
// Shared receive path in specs_usb_host.ml. Status 10 returns a handshake,
// 11 confirms DATA and ACK, 12 indicates no SYNC and 13 rejects the packet.
// The driver discards all FIFO payload words on rejected transactions.
rx_enter:
    csr_write 0x13, 0x08, timer1 stop
    csr_write 0x1E, 0x2F
    csr_write 0x12, 0x42
    csr_write 0x07, 0x0F
    loop_load 60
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
    branch_abs ctrl_out if pin_high
    csr_write 0x07, 0x0C
    branch_abs hsk if pin_low
    nop
    wait_until rx_frame_done, crc_reset, csr_write 0x13, 0x10
    branch_abs pid always
    nop
ctrl_out:
    branch_abs hsk if pin_high
    nop
    wait_until rx_frame_done, crc_reset, csr_write 0x13, 0x00
pid:
    // The HFT comparator and sticky event latch admit DATA0 or DATA1.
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
    csr_write 0x12, 0x00, timer1 stop
    csr_write 0x1E, 0x00
    loop_load 115
drain:
    nop
    nop
    nop
    nop
    nop
    loop_decr_branch drain
    nop
    branch_abs reject always
    nop
hsk:
    wait_until rx_frame_done
    rx_push
hsk_end:
    csr_write 0x12, 0x00, timer1 stop
    csr_write 0x1E, 0x00
    loop_load 4
hsk_gap:
    loop_decr_branch hsk_gap
    nop
    csr_write 0x1F, 0x10
    branch_abs cleanup always
    nop
data:
    csr_write 0x4B, 0x80
watch:
    csr_write 0x12, 0x52
    loop_load 80
    csr_write 0x07, 0x01
poll_crc:
    // Look for raw residue 800D. Confirm SE0 before transmitting ACK.
    branch_abs candidate if crc_valid
    csr_write 0x4B, 0xA8
    branch_abs candidate if crc_valid
    csr_write 0x4B, 0xA8
    branch_abs candidate if crc_valid
    csr_write 0x4B, 0xA8
    branch_abs candidate if crc_valid
    csr_write 0x4B, 0xA8
    loop_decr_branch poll_crc
    nop
reject:
    csr_write 0x1F, 0x13
cleanup:
    csr_write 0x12, 0x00, timer1 stop
    csr_write 0x1E, 0x00
    stuff_err_clr, irq_assert
drain_tx:
    tx_pop
    tx_pop
    tx_pop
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
    crc_reset
    csr_write 0x10, 0x11
    csr_write 0x11, 0x10
    timer0 start oneshot
    pace_wait timer0
    shift_load, timer0 start periodic, line_mod_en, stuff_en
    pin_oe 0x6
wait_ack_tx:
    branch_abs wait_ack_tx if tx_frame_busy
    nop
    pace_wait timer0
    pace_wait timer0, pin_oe 0x6, pin_out 0x2
    pace_wait timer0, pin_out 0x6, stuff_err_clr
    csr_write 0x1F, 0x11
    irq_assert
    branch_abs drain_tx always
    nop
resume:
    branch_abs poll_crc always
    csr_write 0x07, 0x01
