// ============================================================================
// Universal USB 1.1 Low-Speed Device Enumerator with FIFO-Free Hardware ACK/NAK
// Target: 24.000 MHz (T = 16 -> 1.5000 Mbit/s, 0.000 ppm) + USB_DEV_DIFF_PHY=1
//
// Features:
//   - 164 ms hardware-timed SE0 soft-disconnect on boot (hands-free attach!)
//   - FIFO-free bit-banged differential ACK (80 D2) & NAK (80 5A) -> infinite
//     hardware NAK pacing even when TX FIFO is completely empty!
//   - Unified SETUP / IN / OUT token dispatch on CSR 0x49 (device address):
//       * SETUP(addr, 0) + DATA0(8B): CRC16-verified -> RX FIFO -> HW ACK
//       * OUT(addr, 0) + DATA1(ZLP):  HW ACK (auto-completes status stage!)
//       * IN(addr, 0):
//           - tx_fifo_empty OR host_flag0==0 -> HW NAK (1.6 us turnaround!)
//           - tx_fifo non-empty & host_flag0==1 -> sends staged DATA0/DATA1:
//               CSR 0x10/0x11 set by host before setting host_flag0=1:
//                 1w ZLP:  0x10=0x01, 0x11=0x00
//                 2w 2B:   0x10=0x41, 0x11=0x00 (note: host_flag1=1 for 2w 2B?
//                          No! Use 0x10=0x41 -> 2w 4B, or 0x11=0x10 tail!)
//               Wait: use host_flag1=1 for SET_ADDRESS auto-switch to addr=6!
//               For 2B (6-byte = 48-bit) tail chunk, CSR 0x10=0x41 + 2nd word
//               uses 16 bits! Let's handle 1w (32b), 2w (64b), 3w (96b) via
//               CSR 0x10 auto-chain (0x01 for 1w, 0xC1 for 2w/3w -> auto-pops
//               until tx_fifo_empty!), and for 6-byte (48b) tail chunk we use
//               CSR_TX_FRAME_LEN = 0x10 on word 2 when needed — OR make our
//               Device/Config descriptors multiples of 4 bytes? No, USB Device
//               Descriptor is strictly 18 bytes (8+8+2) and Config is 34 bytes
//               (8+8+8+8+2), so we DO support 48-bit (2B payload) cleanly!
//
// Cleanest 2-bit flag encoding when tx_fifo is non-empty:
//   - flag0 == 0: BUSY (send HW NAK!)
//   - flag0 == 1, flag1 == 0: send auto-chained TX FIFO (1w=ZLP, 2w=4B, 3w=8B)
//     using CSR 0x10 (0x01 for 1w, 0xC1 for 2w/3w), CSR 0x11 = 0x00!
//   - flag0 == 1, flag1 == 1:
//       * if CSR 0x49 == 0 (SET_ADDRESS): send 1w ZLP, then auto-set CSR 0x49 = 6!
//       * if CSR 0x49 != 0 (2B tail):     send 2w 48-bit packet (32b + 16b)!
//     Even simpler: check CSR 0x11! If host wrote CSR 0x11 = 0x10, send 32b+16b;
//     Wait: we can just always check host_flag1 for 2B tail (48b), and for
//     SET_ADDRESS Python writes CSR 0x49 = new_addr right after ZLP? NO — we
//     saw macOS sends SETUP(6,0) within 5ms! So let's keep a dedicated 1-time
//     SET_ADDRESS flag? Easy: on boot, wait for SETUP(0,0) -> ZLP -> CSR 0x49=6
//     in 20 lines, THEN enter the universal loop where flag1 = 2B tail (48b)!
// ============================================================================

.org 0

init:
    csr_write 0x18, 0x01 // NRZI
    csr_write 0x19, 0xB6 // USB 6-ones stream stuffer/destuffer
    csr_write 0x16, 0x01 // SYNC = 0x01 (KJKJKJKK)
    csr_write 0x47, 0x15 // Timer1 edge resync, ignore own TX
    csr_write 0x20, 0x0F // CRC-16 USB (poly 0x8005 reflected)
    csr_write 0x21, 0x05
    csr_write 0x22, 0x80
    csr_write 0x25, 0xFF
    csr_write 0x26, 0xFF
    csr_write 0x38, 0x00 // CH0 -> uio[0] (D- = J)
    csr_write 0x39, 0x00 // CH1 -> uio[0] (D- EOP / bit-bang)
    csr_write 0x3A, 0x01 // CH2 -> uio[1] (D+ EOP / bit-bang)
    csr_write 0x3B, 0x07 // CH3 -> uio[7] (TX_FRAME_BUSY -> USB_DEV_DIFF_PHY)
    csr_write 0x30, 0x02 // CH0 out = line_coder_out
    csr_write 0x31, 0x02 // CH0 oe  = tx_frame_busy
    csr_write 0x32, 0x00 // CH1 out = pin_latch
    csr_write 0x33, 0x00 // CH1 oe  = pin_latch
    csr_write 0x34, 0x00 // CH2 out = pin_latch
    csr_write 0x35, 0x00 // CH2 oe  = pin_latch
    csr_write 0x37, 0x02 // CH3 oe  = tx_frame_busy

    // 495 ms hardware-timed SE0 soft-disconnect (forces USB hub port reset & re-attach!)
    pin_oe 0x6
    csr_write 0x08, 0xFF
    csr_write 0x09, 0xFF
    loop_load 180, timer0 start periodic
lbl_se0_wait:
    pace_wait timer0
    loop_decr lbl_se0_wait
    nop
    csr_write 0x08, 0x10 // Timer0 = 16 (1.5000 Mbit/s @ 24 MHz)
    csr_write 0x09, 0x00
    pin_out 0x6, stuff_err_clr

// ============================================================================
// Universal Token Dispatcher (handles SETUP, IN, OUT at CSR 0x49 = addr!)
// ============================================================================
lbl_listen:
    csr_write 0x4B, 0x80
    crc_reset, stuff_err_clr, timer1 stop
    csr_write 0x13, 0x18 // 24-bit token
    csr_write 0x1E, 0x2F // SYNC hunt
    csr_write 0x12, 0x42 // RX enable, Timer1, LSB-first
    wait_until rx_frame_done
    timer1 stop, csr_write 0x12, 0x00
    csr_write 0x1E, 0x00
    branch_abs lbl_drop if stuff_err
    nop

    // Check 1: SETUP (0x2D)
    csr_write 0x48, 0x2D
    csr_write 0x4B, 0xF0
    csr_write 0x07, 0x0A
    branch_abs lbl_setup if pin_high
    nop

    // Check 2: IN (0x69)
    csr_write 0x48, 0x69
    csr_write 0x4B, 0xF0
    csr_write 0x07, 0x0A
    branch_abs lbl_in if pin_high
    nop

    // Check 3: OUT (0xE1)
    csr_write 0x48, 0xE1
    csr_write 0x4B, 0xF0
    csr_write 0x07, 0x0A
    branch_abs lbl_out if pin_high
    nop

lbl_drop:
    rx_push // clear sticky rx_frame_done
    branch_abs lbl_listen always
    nop

// ============================================================================
// SETUP(addr, 0) + DATA0(8B) -> CRC16 check -> RX FIFO -> FIFO-Free HW ACK
// ============================================================================
lbl_setup:
    rx_push // push SETUP token (also clears rx_frame_done)
    csr_write 0x29, 0x28 // USB CRC-16 residue
    csr_write 0x2A, 0x21
    crc_reset, stuff_err_clr, timer1 stop
    csr_write 0x1E, 0x2F
    csr_write 0x12, 0x42
    wait_until rx_frame_done
    rx_push, csr_write 0x13, 0x00
    wait_until rx_frame_done
    rx_push
    wait_until rx_frame_done
    rx_push
    timer1 stop, csr_write 0x12, 0x00
    csr_write 0x1E, 0x00
    branch_abs lbl_listen if stuff_err
    nop
    branch_abs lbl_ack_after_eop if crc_valid
    nop
    branch_abs lbl_listen always
    nop

// ============================================================================
// OUT(addr, 0) + DATA1(ZLP) -> wait for DATA1 EOP -> FIFO-Free HW ACK
// ============================================================================
lbl_out:
    rx_push // clear rx_frame_done (push OUT token)
    crc_reset, stuff_err_clr, timer1 stop
    csr_write 0x13, 0x18 // 24-bit DATA1(ZLP) after SYNC
    csr_write 0x1E, 0x2F
    csr_write 0x12, 0x42
    wait_until rx_frame_done
    timer1 stop, csr_write 0x12, 0x00
    csr_write 0x1E, 0x00
    rx_push // clear rx_frame_done

lbl_ack_after_eop:
    csr_write 0x07, 0x00
    wait_until pin_low
    wait_until pin_high
    // FIFO-free bit-banged differential ACK (80 D2 = KJKJKJKK JJKJJKKK + SE0 + J)
    timer0 start periodic
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K (bit 0)
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K (end SYNC)
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J (0xD2 bit 0)
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K (end 0xD2)
    pace_wait timer0, pin_oe 0x6              // SE0 bit 1
    pace_wait timer0                          // SE0 bit 2
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // 1T J
    pace_wait timer0, pin_out 0x6, stuff_err_clr // Release bus
    irq_assert
    branch_abs lbl_listen always
    nop

// ============================================================================
// IN(addr, 0) -> FIFO-Free HW NAK if not ready, else transmit staged DATAx!
// ============================================================================
lbl_in:
    rx_push // clear rx_frame_done
    csr_write 0x07, 0x00
    wait_until pin_low
    wait_until pin_high
    branch_abs lbl_send_nak if tx_fifo_empty
    nop
    csr_write 0x07, 0x0B // host_flag0: 1 = DATAx staged & ready!
    branch_abs lbl_send_data if pin_high
    nop

lbl_send_nak:
    // FIFO-free bit-banged differential NAK (80 5A = KJKJKJKK JJKKKJJK + SE0 + J)
    timer0 start periodic
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K (bit 0)
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K (end SYNC)
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J (0x5A bit 0)
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K (end 0x5A)
    pace_wait timer0, pin_oe 0x6              // SE0 bit 1
    pace_wait timer0                          // SE0 bit 2
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // 1T J
    pace_wait timer0, pin_out 0x6, stuff_err_clr // Release bus
    branch_abs lbl_listen always
    nop

lbl_send_data:
    // Check host_flag1 (sig 12):
    //   0 = auto-chain TX FIFO (1w ZLP / 2w 4B / 3w 8B) via CSR 0x10/0x11
    //   1 = 2-word 2B tail chunk (32b + 16b = 48b)
    csr_write 0x07, 0x0C
    branch_abs lbl_send_2b if pin_high
    nop
    timer0 start periodic
    pace_wait timer0
    pace_wait timer0
    shift_load, tx_pop, timer0 start periodic, line_mod_en, stuff_en
    pin_oe 0x6
    branch_abs lbl_wait_data_done always
    nop

lbl_send_2b:
    // If tx_fifo_full (4 words: w0, w1, dummy, dummy) -> 1B tail (32b + 8b = 40b)
    // Else (2 words: w0, w1)                          -> 2B tail (32b + 16b = 48b)
    branch_abs lbl_send_1b if tx_fifo_full
    nop
    csr_write 0x10, 0x41 // 2-word manual chain
    csr_write 0x11, 0x00 // word 0 = 32 bits
    timer0 start periodic
    pace_wait timer0
    pace_wait timer0
    shift_load, tx_pop, timer0 start periodic, line_mod_en, stuff_en
    pin_oe 0x6
    csr_write 0x11, 0x10 // word 1 = 16 bits (2B tail)
    shift_load, tx_pop, line_mod_en, stuff_en
    branch_abs lbl_wait_data_done always
    nop

lbl_send_1b:
    csr_write 0x10, 0x41 // 2-word manual chain
    csr_write 0x11, 0x00 // word 0 = 32 bits
    timer0 start periodic
    pace_wait timer0
    pace_wait timer0
    shift_load, tx_pop, timer0 start periodic, line_mod_en, stuff_en
    pin_oe 0x6
    csr_write 0x11, 0x08 // word 1 = 8 bits (1B tail)
    shift_load, tx_pop, line_mod_en, stuff_en
    tx_pop // discard dummy 1
    tx_pop // discard dummy 2

lbl_wait_data_done:
    branch_abs lbl_wait_data_done if tx_frame_busy
    nop
    pace_wait timer0
    pace_wait timer0, pin_oe 0x6, pin_out 0x2
    pace_wait timer0, pin_out 0x6, stuff_err_clr
    // Skip past macOS's 16-bit ACK (0xD2, ~2us turnaround + 10.7us pkt = ~13us)
    loop_load 24, timer0 start periodic
lbl_skip_ack:
    pace_wait timer0
    loop_decr lbl_skip_ack
    nop
    branch_abs lbl_listen if tx_fifo_empty
    nop
    tx_pop
    csr_write 0x49, 0x06
    branch_abs lbl_listen always
    nop
