// ============================================================================
// File: compiler/proto-asm/examples/usb_fs_host.pasm
// Description: Autonomous USB 1.1 / 2.0 Full-Speed (12.000 Mbit/s @ 48.000 MHz,
//              T=4 clks/bit, 0.000 ppm) Host Controller for real Full-Speed
//              devices & hubs (e.g., Raspberry Pi Keyboard built-in 4-port USB
//              2.0 Hub) using the 2-IC (74HC04+74HC125) breadboard cable.
//
// Pinout (identical breadboard cable — simply swap Green D+ & White D-!):
//   - uio[4] (Pin 29): J-line (D+ in FS) -> 27 Ohm -> Green D+ (15k PD)
//   - uio[5] (Pin 30): K-line (D- in FS) -> 27 Ohm -> White D- (15k PD)
//   - uio[7] (Pin 71): TX_FRAME_BUSY -> enables 74HC125 driving ~D+ onto D-
//
// Host Transaction Modes via CSR_COND_PIN_SEL[7:6] (host write 0x20|mode<<6):
//   - 0b00 (0x20): SETUP (1w) + 2T J gap + DATA0 (3w) -> RX device ACK (8b)
//   - 0b01 (0x60): IN (1w) -> RX 2B/8B/12B Control DATAx (PID+1..3x32b) + Auto-ACK
//                  (wLength=12 captures bytes 0..11 including VID:PID in 1 packet!)
//   - 0b10 (0xA0): IN (1w) -> RX 0B ZLP / 4B HID DATAx (PID+16b*N) + Auto-ACK
//   - 0b11 (0xE0): OUT (1w) + 2T J gap + DATA1 ZLP (32b) -> RX device ACK (8b)
//   (Setting host_flag1=1 (0xA0) BEFORE core_run=1 selects short sim reset;
//    default 0 uses spec 100 ms debounce + 12 ms SE0 Reset + 12 ms recovery.)
// ============================================================================

.org 0

init:
    // Differential K-leg enable on uio[7] during active TX frames
    // (CSRs 0x11, 0x12, 0x17, 0x1E, 0x32, 0x34, 0x36 reset to 0x00)
    csr_write 0x37, 0x02            // CH3 OE = TX_FRAME_BUSY
    csr_write 0x3B, 0x07            // CH3 -> uio[7]
    // SBB-02 NRZI + USB 6-ones bit-stuffer + 8-bit SYNC (0x01) hunter
    csr_write 0x18, 0x01            // LINE_MOD_CONFIG = NRZI
    csr_write 0x19, 0xB6            // STUFFER_CONFIG = stream=1, usb=1, N=6, en=1
    csr_write 0x15, 0x04            // DESER_IN_PIN = uio[4] (D+ = J in FS)
    csr_write 0x47, 0x15            // TIMER_RESYNC = en, both edges, half-bit, ignore_own_tx
    csr_write 0x16, 0x01            // SYNC_PAT_LO = 0x01 (KJKJKJKK)
    // Preload SBB-01 CRC seed with 16-bit USB ACK packet (SYNC=0x80, PID=0xD2)
    csr_write 0x20, 0x0F            // CRC_CONFIG = 16-bit, no reflect, no xor
    csr_write 0x25, 0x80            // CRC_SEED_B0 = 0x80 (USB SYNC)
    csr_write 0x26, 0xD2            // CRC_SEED_B1 = 0xD2 (USB ACK PID)
    // Crossbar: CH0=line_coder on uio[4] (D+), CH1=latch on uio[4], CH2=latch on uio[5] (D-)
    csr_write 0x30, 0x02            // CH0_OUT_SRC = line_coder_out
    csr_write 0x31, 0x02            // CH0_OE_SRC  = tx_frame_busy
    csr_write 0x33, 0x00            // CH1_OE_SRC  = pin_latch OE (resets to 1!)
    csr_write 0x35, 0x00            // CH2_OE_SRC  = pin_latch OE (resets to 1!)
    csr_write 0x38, 0x04            // CH0 -> uio[4] (D+)
    csr_write 0x39, 0x04            // CH1 -> uio[4] (D+)
    csr_write 0x3A, 0x05            // CH2 -> uio[5] (D-)
    pin_out 0x6, stuff_err_clr

// ----------------------------------------------------------------------------
// 1. Full-Speed Attach Detect (D+ HIGH, D- LOW), 100 ms Debounce, 12 ms Reset
// ----------------------------------------------------------------------------
attach:
    csr_write 0x07, 0x04            // Watch D+ (J) HIGH
    wait until pin_high
    csr_write 0x07, 0x05            // Confirm D- (K) LOW (FS device/hub!)
    branch_abs attach if pin_high
    nop
    csr_write 0x07, 0x0C            // fast-sim check: host_flag1==1?
    branch_abs reset_fast if pin_high
    nop
    // Real-hardware USB 2.0 spec timings @ 48.000 MHz (48,000 clks = 0xBB80 = 1.000 ms)
    csr_write 0x08, 0x80
    csr_write 0x09, 0xBB
    timer0 start periodic
    loop_load 100
deb_loop:
    pace_wait timer0
    loop_decr_branch deb_loop
    nop
    pin_oe 0x6, loop_load 12        // Drive SE0 (D+=0, D-=0) for 12 ms USB Reset
rst_loop:
    pace_wait timer0
    loop_decr_branch rst_loop
    nop
    pin_out 0x6, loop_load 12       // Release to Hi-Z for 12 ms recovery
rec_loop:
    pace_wait timer0
    loop_decr_branch rec_loop
    nop
    branch_abs port_ready always
    nop

reset_fast:
    csr_write 0x08, 4
    csr_write 0x09, 0
    pin_oe 0x6, timer0 start periodic
    pace_wait timer0
    pace_wait timer0, pin_out 0x6
    pace_wait timer0

port_ready:
    csr_write 0x07, 0x04
    branch_abs attach if pin_low
    nop
    csr_write 0x08, 4               // Restore exact 12.000 Mbit/s bit clock (T = 4 @ 48 MHz)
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
    csr_write 0x15, 0x05            // DESER_IN_PIN = uio[5] (0) -> m_fall -> m_sync=1
    nop                             // m_fall latched -> ph=1
    nop                             // ph=1 -> 2
    nop                             // ph=2 -> 3
    nop                             // ph=3 == hi -> m_viol -> m_abort <= 1
    csr_write 0x15, 0x04            // (m_abort=1 -> RX_IDLE!) Restore DESER_IN_PIN = uio[4]
    csr_write 0x18, 0x01            // Restore LINE_MOD = NRZI
    csr_write 0x19, 0xB6            // Restore STUFFER = stream=1, USB 6-ones
idle_poll:
    branch_abs idle_poll if tx_fifo_empty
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
    branch_abs tx_out_zlp if pin_high
    nop
    branch_abs rx_enter always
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
rx_enter:
    csr_write 0x13, 0x08, timer1 stop  // RX_FRAME_LEN = 8b; halt any EOP-rearmed Timer1!
    csr_write 0x12, 0x02            // RX on: Timer1 (T=4), LSB-first
    csr_write 0x1E, 0x2F            // Arm 8-bit SYNC hunter (0x01)
    csr_write 0x07, 0x0F            // signal 15 = sync_locked
    loop_load 60                    // ~240 clks (~60 bit times) FS response timeout
wait_sync:
    branch_abs sync_ok if pin_high
    nop
    loop_decr_branch wait_sync
    nop
    csr_write 0x12, 0x00
    csr_write 0x1E, 0x00
    csr_write 0x1F, 0x12            // Status 0x12 = RX timeout
    irq_assert
    branch_abs idle_reset_rx always
    nop

sync_ok:
    csr_write 0x07, 0x0B            // host_flag0
    branch_abs rx_mode_ctrl_or_out if pin_high
    csr_write 0x07, 0x0C            // delay slot: host_flag1 for both paths
    branch_abs rx_mode_hid16 if pin_high
    nop
    branch_abs rx_mode_hsk always
    nop

rx_mode_ctrl_or_out:
    branch_abs rx_mode_hsk if pin_high
    nop

// ---- Mode 01: 12 Mbit/s Control IN (2B/8B/12B -> PID + 1..3 x 32b; NAK -> PID) ----
rx_mode_ctrl32:
    wait_until rx_frame_done, csr_write 0x13, 0x00   // T0+1: 32b chunks (3 clks early!)
    rx_push, csr_write 0x07, 0x04                    // T0+2: push PID + select J
    branch_abs ctrl_w1 if pin_high                   // T0+3: J==1 -> DATAx (>=32b)
    csr_write 0x07, 0x05                             // T0+4: select K
    branch_abs ctrl_w1 if pin_high                   // T0+5: K==1 -> DATAx (>=32b)
    nop
    branch_abs rx_hsk_finish always                  // SE0 right after PID -> NAK/STALL
    csr_write 0x12, 0x00, timer1 stop
ctrl_w1:
    wait_until rx_frame_done                         // DATAx guaranteed >= 32b (2B+CRC16)
    rx_push                                          // push Word 1 (D0..D3 or D16..17|CRC)
ctrl_w2:
    branch_abs ctrl_got_w2 if rx_frame_done
    csr_write 0x07, 0x04
    branch_abs ctrl_w2 if pin_high
    csr_write 0x07, 0x05
    branch_abs ctrl_w2 if pin_high
    csr_write 0x07, 0x04
    branch_abs ctrl_w2 if pin_high
    nop
    branch_abs rx_push_and_ack if rx_frame_done      // W2 completed right at SE0!
    nop
    branch_abs rx_data_finish always                 // SE0 after W1 -> 2B short packet
    csr_write 0x12, 0x00, timer1 stop
ctrl_got_w2:
    rx_push                                          // push Word 2 (D4..D7)
ctrl_w3:
    branch_abs ctrl_got_w3 if rx_frame_done
    csr_write 0x07, 0x04
    branch_abs ctrl_w3 if pin_high
    csr_write 0x07, 0x05
    branch_abs ctrl_w3 if pin_high
    csr_write 0x07, 0x04
    branch_abs ctrl_w3 if pin_high
    nop
    branch_abs rx_push_and_ack if rx_frame_done      // W3 completed right at SE0!
    nop
    branch_abs rx_data_finish always                 // SE0 after W2+CRC16 -> 8B packet!
    csr_write 0x12, 0x00, timer1 stop
ctrl_got_w3:
    rx_push                                          // push Word 3 (D8..D11 = VID:PID!)
    branch_abs rx_wait_se0_data always               // skip trailing CRC16 -> wait SE0 -> Auto-ACK!
    csr_write 0x12, 0x00, timer1 stop

// ---- Mode 10: 12 Mbit/s ZLP / 2B / 4B HID IN (PID + 16b * N; NAK -> PID) ----
rx_mode_hid16:
    wait_until rx_frame_done, csr_write 0x13, 0x10   // T0+1: 16b chunks
    rx_push, csr_write 0x07, 0x04                    // T0+2: push PID + select J
    branch_abs hid_w1 if pin_high                    // T0+3: J==1 -> DATAx (>=16b)
    csr_write 0x07, 0x05                             // T0+4: select K
    branch_abs hid_w1 if pin_high                    // T0+5: K==1 -> DATAx (>=16b)
    nop
    branch_abs rx_hsk_finish always                  // SE0 right after PID -> NAK/STALL
    csr_write 0x12, 0x00, timer1 stop
hid_w1:
    wait_until rx_frame_done                         // DATAx guaranteed >= 16b (ZLP CRC16)
hid_got_w1:
    rx_push, csr_write 0x07, 0x04                    // push 16b chunk + select J
    branch_abs hid_more if pin_high                  // T0+3: J==1 -> more chunks
    csr_write 0x07, 0x05                             // T0+4: select K
    branch_abs hid_more if pin_high                  // T0+5: K==1 -> more chunks
    nop
    branch_abs rx_data_finish always                 // SE0 right after 16b chunk -> Auto-ACK!
    csr_write 0x12, 0x00, timer1 stop
hid_more:
    branch_abs hid_got_w1 if rx_frame_done
    csr_write 0x07, 0x04
    branch_abs hid_more if pin_high
    csr_write 0x07, 0x05
    branch_abs hid_more if pin_high
    csr_write 0x07, 0x04
    branch_abs hid_more if pin_high
    nop
    branch_abs rx_push_and_ack if rx_frame_done      // Final 16b chunk finished right at SE0!
    nop
    branch_abs rx_data_finish always
    csr_write 0x12, 0x00, timer1 stop

rx_push_and_ack:
    rx_push
    branch_abs rx_data_finish always
    csr_write 0x12, 0x00, timer1 stop

// ---- Modes 00 / 11: Handshake-only RX (ACK/NAK/STALL) ----
rx_mode_hsk:
    wait_until rx_frame_done, csr_write 0x07, 0x05   // all USB handshakes end in K (D-=1)
    rx_push
    csr_write 0x12, 0x00, timer1 stop
    wait until pin_low                               // 1-clk SE0 detect (K: 1 -> 0)
rx_hsk_finish:
    csr_write 0x1E, 0x00
    csr_write 0x07, 0x04
    wait until pin_high
    stuff_err_clr
    csr_write 0x1F, 0x10                             // Status 0x10 = Handshake RX complete
    irq_assert
    branch_abs idle_reset_rx always
    nop

// ---- DATAx received: wait EOP SE0 -> J, then autonomously transmit 12 Mbit/s ACK! ----
rx_wait_se0_data:
data_wait_se0:
    csr_write 0x07, 0x04
data_wait_se0_chk:
    branch_abs data_wait_se0 if pin_high
    csr_write 0x07, 0x05
    branch_abs data_wait_se0_chk if pin_high
    csr_write 0x07, 0x04
    branch_abs data_wait_se0 if pin_high
    nop
rx_data_finish:
    csr_write 0x1E, 0x00
    csr_write 0x07, 0x04
    wait until pin_high                              // EOP J seen!
    // Autonomous 12.000 Mbit/s hardware USB ACK (SYNC=0x80 + PID=0xD2 from CRC seed!)
    crc_reset
    csr_write 0x10, 0x11                             // load_src=CRC(1), Timer0, LSB
    csr_write 0x11, 0x10                             // 16 bits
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
    csr_write 0x1F, 0x11                             // Status 0x11 = DATAx RX + Auto-ACK sent
    irq_assert
    branch_abs idle_reset_rx always
    nop
