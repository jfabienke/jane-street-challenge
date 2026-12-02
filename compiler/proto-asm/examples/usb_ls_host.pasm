// ============================================================================
// File: compiler/proto-asm/examples/usb_ls_host.pasm
// Description: Autonomous USB 1.1 Low-Speed (1.500 Mbit/s @ 24.000 MHz, T=16)
//              Host Controller for real HID peripherals (Raspberry Pi Mouse)
//              on ProtoSeq Wing Rev B or 2-IC (74HC04+74HC125) breadboard cable.
//
// Pinout (Wing Rev B & Breadboard Cable — clean Tang Nano 20K pins):
//   - uio[4] (Pin 29): J-line (D- in LS) -> 27 Ohm -> White D- (15k PD)
//   - uio[5] (Pin 30): K-line (D+ in LS) -> 27 Ohm -> Green D+ (15k PD)
//   - uio[7] (Pin 71): TX_FRAME_BUSY -> enables 74HC125 driving ~D- onto D+
//
// Host Transaction Modes via CSR_COND_PIN_SEL[7:6] (host write 0x20|mode<<6):
//   - 0b00 (0x20): SETUP (1w) + 2T J gap + DATA0 (3w) -> RX device ACK (8b)
//   - 0b01 (0x60): IN (1w) -> RX 8B/2B Control DATAx (PID+32b+[32b+16b]) + Auto-ACK
//   - 0b10 (0xA0): IN (1w) -> RX 4B HID Mouse / 0B ZLP (PID+16b*N) + Auto-ACK
//   - 0b11 (0xE0): OUT (1w) + 2T J gap + DATA1 ZLP (32b) -> RX device ACK (8b)
//   (Tip: Setting host_flag1=1 (0xA0) BEFORE core_run=1 selects short 16-clk
//    ms-ticks for fast RTL/GL simulation; default 0 uses real 24,000-clk 1 ms.)
//
// Autonomous hardware features (zero RTL edits):
//   - Spec 100 ms attach debounce + 12 ms SE0 USB Reset + 12 ms recovery
//   - Autonomous 1.000 ms Low-Speed Keep-Alive (2T SE0 + 1T J) while idle
//   - Autonomous hardware ACK (SYNC 0x80 + PID 0xD2) via SBB-01 CRC seed load
//     (CSR_TX_SHIFTER_CTRL[4]=1) within ~3 bit times of device DATAx EOP!
// ============================================================================

.org 0

init:
    // Differential K-leg enable on uio[7] during active TX frames
    // (CSRs 0x11, 0x12, 0x17, 0x1E, 0x32..0x36 default to 0x00 out of reset)
    csr_write 0x37, 0x02            // CH3 OE = TX_FRAME_BUSY
    csr_write 0x3B, 0x07            // CH3 -> uio[7]
    csr_write 0x18, 0x01            // LINE_MOD_CONFIG = NRZI
    csr_write 0x19, 0xB6            // STUFFER_CONFIG = stream=1, usb=1, N=6, en=1
    csr_write 0x10, 0x01            // TX_SHIFTER_CTRL = Timer0, LSB-first
    csr_write 0x15, 0x04            // DESER_IN_PIN = uio[4] (D-)
    csr_write 0x47, 0x15            // TIMER_RESYNC = en, both edges, half-bit, ignore_own_tx
    csr_write 0x16, 0x01            // SYNC_PAT_LO = 0x01 (KJKJKJKK)
    // Preload SBB-01 CRC seed with 16-bit USB ACK packet (SYNC=0x80, PID=0xD2)
    csr_write 0x20, 0x0F            // CRC_CONFIG = 16-bit, no reflect, no xor
    csr_write 0x25, 0x80            // CRC_SEED_B0 = 0x80 (USB SYNC)
    csr_write 0x26, 0xD2            // CRC_SEED_B1 = 0xD2 (USB ACK PID)
    // Crossbar: CH0=line_coder on uio[4], CH1=latch on uio[4], CH2=latch on uio[5]
    csr_write 0x30, 0x02            // CH0_OUT_SRC = line_coder_out
    csr_write 0x31, 0x02            // CH0_OE_SRC  = tx_frame_busy
    csr_write 0x33, 0x00            // CH1_OE_SRC  = pin_latch OE (resets to 1!)
    csr_write 0x35, 0x00            // CH2_OE_SRC  = pin_latch OE (resets to 1!)
    csr_write 0x38, 0x04            // CH0 -> uio[4] (D-)
    csr_write 0x39, 0x04            // CH1 -> uio[4] (D-)
    csr_write 0x3A, 0x05            // CH2 -> uio[5] (D+)
    pin_out 0x6, stuff_err_clr      // Release both lines (Hi-Z)

// ----------------------------------------------------------------------------
// 1. Attach Detect, 100 ms Debounce, 12 ms SE0 USB Port Reset & 12 ms Recovery
// ----------------------------------------------------------------------------
attach:
    csr_write 0x07, 0x04            // Watch D- (J) HIGH
    wait until pin_high
    csr_write 0x07, 0x05            // Confirm D+ (K) LOW (LS device!)
    branch_abs attach if pin_high
    nop
    // Fast-sim check: if host_flag1==1 at attach, use 16-clk ticks instead of 1 ms
    csr_write 0x07, 0x0C            // signal 12 = host_flag1
    branch_abs reset_fast if pin_high
    nop
    // Real-hardware USB 2.0 spec timings @ 24.000 MHz (24,000 clks = 1.000 ms)
    csr_write 0x08, 0xC0
    csr_write 0x09, 0x5D
    timer0 start periodic
    loop_load 100
deb_loop:
    pace_wait timer0
    loop_decr_branch deb_loop
    nop
    pin_oe 0x6                      // Drive SE0 (D-=0, D+=0) for 12 ms USB Reset
    loop_load 12
rst_loop:
    pace_wait timer0
    loop_decr_branch rst_loop
    nop
    pin_out 0x6                     // Release to Hi-Z for 12 ms recovery
    loop_load 12
rec_loop:
    pace_wait timer0
    loop_decr_branch rec_loop
    nop
    branch_abs port_ready always
    nop

reset_fast:
    // Simulation-friendly short reset (32 clks SE0 + 32 clks recovery)
    csr_write 0x08, 16
    csr_write 0x09, 0
    pin_oe 0x6, timer0 start periodic
    pace_wait timer0
    pace_wait timer0, pin_out 0x6
    pace_wait timer0
    pace_wait timer0

port_ready:
    csr_write 0x07, 0x04
    branch_abs attach if pin_low
    nop
    // Notify host that Low-Speed device attached & reset completed (status 0x20)
    csr_write 0x1F, 0x20
    irq_assert

// ----------------------------------------------------------------------------
// 2. Idle Loop with Autonomous 1.000 ms Low-Speed Keep-Alive (2T SE0 + 1T J)
// ----------------------------------------------------------------------------
idle_arm_ka:
    // Reset SBB-01 RX deserializer to RX_IDLE (drops any partial SE0 bit)
    // via a 6-cycle Manchester rx_abort using idle J=1 (uio[4]) -> K=0 (uio[5])
    csr_write 0x19, 0x00            // rx_stream=0 -> rx_abort drops silently
    csr_write 0x0B, 0x04            // Timer1_lo = 4 -> Manchester hi = 3 clks
    csr_write 0x18, 0x02            // LINE_MOD = Manchester (pin_d = uio[4] = 1)
    csr_write 0x15, 0x05            // DESER_IN_PIN = uio[5] (0) -> m_fall -> m_sync=1
    csr_write 0x08, 0xC0            // Arm Timer0 for 1.000 ms Keep-Alive (24,000 clks)
    csr_write 0x09, 0x5D            // (ph=2 -> 3)
    timer0 start oneshot            // (ph=3 == hi -> m_viol -> m_abort <= 1)
    csr_write 0x07, 0x0D            // (m_abort=1 -> RX_IDLE!) signal 13 = timer0_running
    csr_write 0x15, 0x04            // Restore DESER_IN_PIN = uio[4] (D-)
    csr_write 0x18, 0x01            // Restore LINE_MOD = NRZI
    csr_write 0x19, 0xB6            // Restore STUFFER = stream=1, USB 6-ones
    csr_write 0x0B, 16              // Restore Timer1_lo = 16 (1.500 Mbit/s @ 24 MHz)
idle_poll:
    branch_abs do_keepalive if pin_low
    nop
    branch_abs idle_poll if tx_fifo_empty
    nop
    branch_abs tx_start always
    nop

do_keepalive:
    csr_write 0x08, 16
    csr_write 0x09, 0
    pin_oe 0x6, timer0 start periodic
    pace_wait timer0
    pace_wait timer0, pin_oe 0x6, pin_out 0x2
    pace_wait timer0, pin_out 0x6
    branch_abs idle_arm_ka always
    nop

// ----------------------------------------------------------------------------
// 3. Transaction Dispatcher:
//    Every host transaction starts by sending 1 single 32-bit Token (SETUP/IN/OUT)
//    + 2T SE0 + 1T J EOP. Then {host_flag1, host_flag0} selects the phase:
//      00 (0x20): SETUP -> 2T J gap -> DATA0 (3w auto-chained) -> RX ACK
//      01 (0x60): IN    -> RX Control DATAx (PID + 32b + [32b + 16b]) + Auto-ACK
//      10 (0xA0): IN    -> RX HID/ZLP DATAx (PID + 16b*N) + Auto-ACK
//      11 (0xE0): OUT   -> 2T J gap -> DATA1 ZLP (24b) -> RX ACK
// ----------------------------------------------------------------------------
tx_start:
    csr_write 0x08, 16              // Bit clock T = 16 (1.500 Mbit/s @ 24 MHz)
    csr_write 0x09, 0
    csr_write 0x12, 0x00            // Gate RX during our own TX
    csr_write 0x1E, 0x00
    csr_write 0x10, 0x01            // Single-word TX (no auto-chain on Token!)
    csr_write 0x11, 0x00            // 32 bits (SYNC + PID + ADDR/EP/CRC5)
    shift_load, tx_pop, timer0 start periodic, line_mod_en, stuff_en
    pin_oe 0x6                      // Pre-arm SE0 on CH1/CH2 when tx_frame_busy drops
wait_tok:
    branch_abs wait_tok if tx_frame_busy
    nop
    // Exact 2T SE0 + 1T J EOP
    pace_wait timer0
    pace_wait timer0, pin_oe 0x6, pin_out 0x2
    pace_wait timer0, pin_out 0x6, stuff_err_clr

    // Inspect {host_flag1, host_flag0}
    csr_write 0x07, 0x0B            // signal 11 = host_flag0
    branch_abs flag0_hi if pin_high
    csr_write 0x07, 0x0C            // delay slot: signal 12 = host_flag1 for both paths
    // host_flag0 == 0: check host_flag1 (0 -> SETUP+DATA0, 1 -> IN 16b HID/ZLP)
    branch_abs rx_enter if pin_high
    nop
    // Mode 00: SETUP -> 2T J inter-packet gap -> 3-word auto-chained DATA0 -> RX ACK
    pace_wait timer0
    pace_wait timer0
    csr_write 0x10, 0xC1            // auto-chain + chain + Timer0 + LSB-first
    csr_write 0x11, 0x00            // 32 bits/word (drains all 3 DATA0 words!)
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
    // host_flag0 == 1: host_flag1 already selected (0 -> IN 8B Control, 1 -> OUT + 32b ZLP)
    branch_abs tx_out_zlp if pin_high
    nop
    branch_abs rx_enter always
    nop

tx_out_zlp:
    // Mode 11: OUT -> 2T J gap -> 32-bit ZLP DATA1 (SYNC 0x80 + PID 0x4B + CRC16 0x0000) -> RX ACK
    pace_wait timer0
    pace_wait timer0
    csr_write 0x10, 0x01
    csr_write 0x11, 0x00            // 32 bits (SYNC + PID + CRC16)
    shift_load, tx_pop, timer0 start periodic, line_mod_en, stuff_en
    pin_oe 0x6
wait_zlp:
    branch_abs wait_zlp if tx_frame_busy
    nop
    pace_wait timer0
    pace_wait timer0, pin_oe 0x6, pin_out 0x2
    pace_wait timer0, pin_out 0x6, stuff_err_clr

// ----------------------------------------------------------------------------
// 4. Unified Device RX Handler (Handshake ACK/NAK/STALL, Control 8B/2B, HID 4B, ZLP)
// ----------------------------------------------------------------------------
rx_enter:
    csr_write 0x13, 0x08, timer1 stop  // RX_FRAME_LEN = 8b; halt any EOP-rearmed Timer1!
    csr_write 0x12, 0x02            // RX on: Timer1, LSB-first
    csr_write 0x1E, 0x2F            // Arm 8-bit SYNC hunter (0x01)
    csr_write 0x07, 0x0F            // signal 15 = sync_locked
    loop_load 120                   // ~480 clks (~30 bit times) USB response timeout
wait_sync:
    branch_abs sync_ok if pin_high
    nop
    loop_decr_branch wait_sync
    nop
    // RX timeout (no response from device) -> status 0x12
    csr_write 0x12, 0x00
    csr_write 0x1E, 0x00
    csr_write 0x1F, 0x12
    irq_assert
    branch_abs idle_arm_ka always
    nop

sync_ok:
    // Device sent valid SYNC; select next chunk width by {host_flag1, host_flag0}:
    //   01 -> 32b (Control 8B/2B DATAx); 10 -> 16b (HID 4B / ZLP); 00/11 -> 8b (ACK)
    csr_write 0x07, 0x0B            // host_flag0
    branch_abs rx_mode_ctrl_or_out if pin_high
    csr_write 0x07, 0x0C            // delay slot: host_flag1 for both paths
    branch_abs rx_mode_hid16 if pin_high
    nop
    // Mode 00 (SETUP): expecting 1-byte ACK/NAK/STALL handshake
    branch_abs rx_mode_hsk always
    nop

rx_mode_ctrl_or_out:
    branch_abs rx_mode_hsk if pin_high
    nop

// ---- Mode 01: Control IN (8B -> PID + 32b + 32b + 16b; 2B -> PID + 32b; NAK -> PID) ----
rx_mode_ctrl32:
    wait_until rx_frame_done, csr_write 0x13, 0x00   // T0+1: set RX_FRAME_LEN = 32b
    rx_push                                          // T0+2: push Word 0 (PID)
ctrl_w1:
    branch_abs ctrl_got_w1 if rx_frame_done
    csr_write 0x07, 0x04                             // delay slot: check J
    branch_abs ctrl_w1 if pin_high
    csr_write 0x07, 0x05                             // delay slot: check K
    branch_abs ctrl_w1 if pin_high
    csr_write 0x07, 0x04                             // re-check J (rejects K->J edge!)
    branch_abs ctrl_w1 if pin_high
    nop
    // Confirmed SE0 right after PID -> 1-byte NAK/STALL handshake (no ACK!)
    branch_abs rx_hsk_finish always
    csr_write 0x12, 0x00
ctrl_got_w1:
    rx_push                                          // push Word 1 ([D0..D3] or [D16,D17,CRC16])
ctrl_w2:
    branch_abs ctrl_got_w2 if rx_frame_done
    csr_write 0x07, 0x04
    branch_abs ctrl_w2 if pin_high
    csr_write 0x07, 0x05
    branch_abs ctrl_w2 if pin_high
    csr_write 0x07, 0x04
    branch_abs ctrl_w2 if pin_high
    nop
    // Confirmed SE0 after Word 1 -> short 2-byte final descriptor packet -> send Auto-ACK!
    branch_abs rx_data_finish always
    csr_write 0x12, 0x00
ctrl_got_w2:
    csr_write 0x13, 0x10                             // 16 bits for trailing CRC16
    rx_push                                          // push Word 2 ([D4..D7])
    wait_until rx_frame_done
    rx_push                                          // push Word 3 ([CRC16])
    branch_abs rx_wait_se0_data always
    csr_write 0x12, 0x00

// ---- Mode 10: HID Mouse / ZLP IN (PID + 16b * N; NAK -> PID) ----
rx_mode_hid16:
    wait_until rx_frame_done, csr_write 0x13, 0x10   // T0+1: set RX_FRAME_LEN = 16b
    rx_push                                          // T0+2: push Word 0 (PID)
hid_w1:
    branch_abs hid_got_w1 if rx_frame_done
    csr_write 0x07, 0x04
    branch_abs hid_w1 if pin_high
    csr_write 0x07, 0x05
    branch_abs hid_w1 if pin_high
    csr_write 0x07, 0x04
    branch_abs hid_w1 if pin_high
    nop
    // Confirmed SE0 right after PID -> 1-byte NAK/STALL (no ACK!)
    branch_abs rx_hsk_finish always
    csr_write 0x12, 0x00
hid_got_w1:
    rx_push                                          // push Word 1 (ZLP CRC16 or [B0,B1])
hid_more:
    branch_abs hid_got_w1 if rx_frame_done
    csr_write 0x07, 0x04
    branch_abs hid_more if pin_high
    csr_write 0x07, 0x05
    branch_abs hid_more if pin_high
    csr_write 0x07, 0x04
    branch_abs hid_more if pin_high
    nop
    // Confirmed SE0 after >=1 data chunk -> send Auto-ACK!
    branch_abs rx_data_finish always
    csr_write 0x12, 0x00

// ---- Modes 00 / 11: Handshake-only RX (ACK/NAK/STALL after SETUP or OUT) ----
rx_mode_hsk:
    wait_until rx_frame_done
    rx_push
    csr_write 0x12, 0x00
hsk_wait_se0:
    csr_write 0x07, 0x04
    branch_abs hsk_wait_se0 if pin_high
    csr_write 0x07, 0x05
    branch_abs hsk_wait_se0 if pin_high
    csr_write 0x07, 0x04
    branch_abs hsk_wait_se0 if pin_high
    nop
rx_hsk_finish:
    csr_write 0x1E, 0x00
    csr_write 0x07, 0x04
    wait until pin_high                              // Wait for EOP J recovery
    stuff_err_clr
    csr_write 0x1F, 0x10                             // Status 0x10 = Handshake RX complete
    irq_assert
    branch_abs idle_arm_ka always
    nop

// ---- DATAx received: wait EOP SE0 -> J, then autonomously transmit USB ACK! ----
rx_wait_se0_data:
data_wait_se0:
    csr_write 0x07, 0x04
    branch_abs data_wait_se0 if pin_high
    csr_write 0x07, 0x05
    branch_abs data_wait_se0 if pin_high
    csr_write 0x07, 0x04
    branch_abs data_wait_se0 if pin_high
    nop
rx_data_finish:
    csr_write 0x1E, 0x00
    csr_write 0x07, 0x04
    wait until pin_high                              // EOP J seen!
    // Autonomous hardware USB ACK (SYNC=0x80 + PID=0xD2 from SBB-01 CRC seed!)
    crc_reset                                        // crc_out <= 16'hD280
    csr_write 0x10, 0x11                             // TX_SHIFTER_CTRL: load_src=CRC(1), Timer0, LSB
    csr_write 0x11, 0x10                             // 16 bits (SYNC + ACK)
    timer0 start oneshot
    pace_wait timer0                                 // >= 1T clean J turnaround gap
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
    branch_abs idle_arm_ka always
    nop
