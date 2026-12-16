// ============================================================================
// Universal USB 1.1 Full-Speed Device Enumerator with FIFO-Free Hardware ACK/NAK
// Target: 48.000 MHz (T = 4 -> 12.000 Mbit/s, 0.000 ppm) + USB_FS_DEV_DIFF_PHY=1
//
// Features:
//   - 348 ms hardware-timed SE0 soft-disconnect on boot (hands-free attach!)
//   - FIFO-free bit-banged differential ACK (80 D2) & NAK (80 5A) -> infinite
//     hardware NAK pacing even when TX FIFO is completely empty!
//   - Unified SETUP / IN / OUT token dispatch on CSR 0x49 (device address):
//       * SOF(0xA5):                  dropped in hardware (rx_push clears sticky flag)
//       * SETUP(addr, 0) + DATA0(8B): CRC16-verified -> RX FIFO -> HW ACK
//       * OUT(addr, 0) + DATA1(ZLP):  HW ACK (auto-completes status stage!)
//       * IN(addr, 0):
//           - tx_fifo_empty OR host_flag0==0 -> HW NAK
//           - tx_fifo non-empty & host_flag0==1 -> sends staged DATA0/DATA1:
//               * flag1 == 0: auto-chain TX FIFO (1w ZLP / 2w 4B / 3w 8B)
//               * flag1 == 1, !tx_fifo_full: 2-word 2B tail (32b + 16b = 48b)
//               * flag1 == 1, tx_fifo_full:  2-word 1B tail (32b + 8b = 40b)
//               * extra sentinel word in TX FIFO: auto-switches CSR 0x49 = 0x06
//                 (zero-latency SET_ADDRESS hardware switch!)
// ============================================================================

.org 0

init:
    csr_write 0x18, 0x01 // NRZI
    csr_write 0x19, 0xB6 // USB 6-ones stream stuffer/destuffer
    csr_write 0x16, 0x01 // SYNC = 0x01 (KJKJKJKK)
    csr_write 0x15, 0x01 // DESER_IN_PIN = uio[1] (Green D+ = J in FS)
    csr_write 0x47, 0x15 // Timer1 edge resync, both edges, half-bit, ignore own TX
    csr_write 0x20, 0x0F // CRC-16 USB (poly 0x8005 reflected)
    csr_write 0x21, 0x05
    csr_write 0x22, 0x80
    csr_write 0x25, 0xFF
    csr_write 0x26, 0xFF
    csr_write 0x29, 0x28 // USB CRC-16 residue (constant)
    csr_write 0x2A, 0x21
    csr_write 0x38, 0x01 // CH0 -> uio[1] (Green D+ = J)
    csr_write 0x39, 0x01 // CH1 -> uio[1] (Green D+ EOP / bit-bang)
    csr_write 0x3A, 0x00 // CH2 -> uio[0] (White D- EOP / bit-bang)
    csr_write 0x3B, 0x07 // CH3 -> uio[7] (TX_FRAME_BUSY -> USB_FS_DEV_DIFF_PHY)
    csr_write 0x30, 0x02 // CH0 out = line_coder_out
    csr_write 0x31, 0x02 // CH0 oe  = tx_frame_busy
    csr_write 0x32, 0x00 // CH1 out = pin_latch
    csr_write 0x33, 0x00 // CH1 oe  = pin_latch
    csr_write 0x34, 0x00 // CH2 out = pin_latch
    csr_write 0x35, 0x00 // CH2 oe  = pin_latch
    csr_write 0x37, 0x02 // CH3 oe  = tx_frame_busy

    // 348 ms hardware-timed SE0 soft-disconnect (forces USB hub port reset & re-attach!)
    pin_oe 0x6
    csr_write 0x08, 0xFF
    csr_write 0x09, 0xFF
    loop_load 255, timer0 start periodic
lbl_se0_wait:
    pace_wait timer0
    loop_decr lbl_se0_wait
    nop
    csr_write 0x08, 0x05 // Timer0 = 5 (12.000 Mbit/s @ 60.000 MHz, 0.000 ppm)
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
    rx_push // clear sticky rx_frame_done (drops SOF 0xA5 & other devices)
    branch_abs lbl_listen always
    nop

// ============================================================================
// SETUP(addr, 0) + DATA0(8B) -> CRC16 check -> RX FIFO -> FIFO-Free HW ACK
// ============================================================================
lbl_setup:
    rx_push // push SETUP token (also clears rx_frame_done)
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
// (CSR 0x13 is already 0x18 = 24-bit DATA1 ZLP; armed in 17 clks < 20 clks 2T gap!)
// ============================================================================
lbl_out:
    rx_push, stuff_err_clr // clear rx_frame_done
    csr_write 0x1E, 0x2F
    csr_write 0x12, 0x42
    wait_until rx_frame_done
    timer1 stop, csr_write 0x12, 0x00
    csr_write 0x1E, 0x00
    rx_push // clear rx_frame_done

lbl_ack_after_eop:
    csr_write 0x07, 0x01 // uio[1] (Green D+ = J)
    wait_until pin_high  // wait for SE0->J if still in SE0 (passes immediately if already J)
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
    branch_abs lbl_send_nak if tx_fifo_empty
    nop
    csr_write 0x07, 0x0B // host_flag0: 1 = DATAx staged (0B/1B/2B/4B/8B)
    branch_abs lbl_send_data if pin_high
    nop
    csr_write 0x07, 0x0C // host_flag1==1 & host_flag0==0 -> 3B tail (+ optional ZLP)!
    branch_abs lbl_send_3b if pin_high
    nop

lbl_send_nak:
    // FIFO-free bit-banged differential NAK (80 5A = KJKJKJKK JJKKKJJK + SE0 + J)
    // Exact 3.75T turnaround + exact 1.00T (4-clock) K bit, matching lbl_ack_after_eop!
    timer0 start periodic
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
    //   1 = 2-word 2B tail (32b + 16b = 48b) or 1B tail if tx_fifo_full (40b)
    csr_write 0x07, 0x0C
    branch_abs lbl_send_2b if pin_high
    nop
    shift_load, tx_pop, timer0 start periodic, line_mod_en, stuff_en
    pin_oe 0x6
    branch_abs lbl_wait_data_done always
    nop

lbl_send_2b:
    branch_abs lbl_send_1b if tx_fifo_full
    nop
    csr_write 0x10, 0x41 // manual chain (also cleanly sends 1w ZLP if no 2nd shift_load!)
    csr_write 0x11, 0x00 // word 0 = 32 bits
    shift_load, tx_pop, timer0 start periodic, line_mod_en, stuff_en
    pin_oe 0x6
    branch_abs lbl_wait_data_done if tx_fifo_empty // 1-word pre-staged SET_CONFIGURATION ZLP!
    nop
    csr_write 0x11, 0x10 // word 1 = 16 bits (2B tail)
    shift_load, tx_pop, line_mod_en, stuff_en
    branch_abs lbl_wait_data_done always
    nop

lbl_send_1b:
    csr_write 0x10, 0x41 // 2-word manual chain
    csr_write 0x11, 0x00 // word 0 = 32 bits
    shift_load, tx_pop, timer0 start periodic, line_mod_en, stuff_en
    pin_oe 0x6
    csr_write 0x11, 0x08 // word 1 = 8 bits (1B tail)
    shift_load, tx_pop, line_mod_en, stuff_en
    tx_pop // discard dummy 1
    tx_pop // discard dummy 2
    branch_abs lbl_wait_data_done always
    nop

lbl_send_3b:
    csr_write 0x10, 0x41 // manual chain (also cleanly sends 1w pre-staged ZLP!)
    csr_write 0x11, 0x00 // word 0 = 32 bits
    shift_load, tx_pop, timer0 start periodic, line_mod_en, stuff_en
    pin_oe 0x6
    branch_abs lbl_wait_data_done if tx_fifo_empty // 1-word pre-staged SET_CONFIGURATION ZLP!
    nop
    csr_write 0x11, 0x18 // word 1 = 24 bits (3B tail)
    shift_load, tx_pop, line_mod_en, stuff_en
    branch_abs lbl_wait_data_done always
    nop

lbl_wait_data_done:
    branch_abs lbl_wait_data_done if tx_frame_busy
    nop
    pace_wait timer0
    pace_wait timer0, pin_oe 0x6, pin_out 0x2
    pace_wait timer0, pin_out 0x6, stuff_err_clr
    // Skip past macOS / Hub TT 16-bit ACK (0xD2, up to ~18T TT turnaround + 19T pkt = ~37T)
    loop_load 42, timer0 start periodic
lbl_skip_ack:
    pace_wait timer0
    loop_decr lbl_skip_ack
    nop
    branch_abs lbl_listen if tx_fifo_empty
    nop
    csr_write 0x07, 0x0C // host_flag1 == 1 -> Config@32+ZLP pre-stage (keep addr!)
    branch_abs lbl_listen if pin_high
    nop
    csr_write 0x49, 0x32 // auto-switch to addr=50 (0x32) in 16.7ns!
    csr_write 0x10, 0xC1 // next 3 words in TX FIFO = pre-staged DEVICE_DESC[:8]!
    branch_abs lbl_listen always
    nop
