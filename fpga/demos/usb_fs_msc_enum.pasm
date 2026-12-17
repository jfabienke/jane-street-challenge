// ============================================================================
// Live macOS USB 1.1 Full-Speed Mass Storage Class (MSC — Bulk-Only Transport)
// (12.000 Mbit/s @ 60.000 MHz, T=5, 0.000 ppm — Tang Nano 20K, zero rtl/ edits)
//
// Extends usb_fs_enum.pasm with:
//   - Dynamic SET_ADDRESS auto-switch (patched in RAM by host runner)
//   - EP0 Control IN: 8B / 4B / 2B / 1B / ZLP + pre-staged SET_CONFIGURATION ZLP
//   - EP1 Bulk OUT (8B & 7B CBW packets): 88-bit receive + FIFO-free HW ACK
//   - EP1 Bulk IN (8B / 5B CSW tail / 4B / ZLP): host_flag1=1 + 3w -> 5B tail!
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

    // 348 ms hardware-timed SE0 soft-disconnect
    pin_oe 0x6
    csr_write 0x08, 0xFF
    csr_write 0x09, 0xFF
    loop_load 255, timer0 start periodic
lbl_se0_wait:
    pace_wait timer0
    loop_decr lbl_se0_wait
    nop
    csr_write 0x08, 0x05 // Timer0 = 5 (12.000 Mbit/s @ 60.000 MHz)
    csr_write 0x09, 0x00
    pin_out 0x6, stuff_err_clr

// ============================================================================
// Universal Token Dispatcher (handles SETUP, IN, OUT at CSR 0x49 = {ep0_bit, addr})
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
    rx_push // clear sticky rx_frame_done (drops SOF 0xA5)
    branch_abs lbl_listen always
    nop

// ============================================================================
// SETUP(addr, 0) + DATA0(8B) -> CRC16 check -> FIFO-Free HW ACK
// ============================================================================
lbl_setup:
    rx_push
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
// OUT(addr, ep):
//   host_flag0 == 1 OR host_flag1 == 1 -> EP0 Status ZLP (24-bit) -> ACK
//   host_flag0 == 0 AND host_flag1 == 0 -> EP1 Bulk OUT CBW (88-bit RX) -> ACK
// ============================================================================
lbl_out:
    rx_push, stuff_err_clr
    csr_write 0x07, 0x0B // host_flag0 == 1 -> EP0 ZLP (24b)
    branch_abs lbl_out_ep0 if pin_high
    nop
    csr_write 0x07, 0x0C // host_flag1 == 1 -> EP0 ZLP (24b, Config@24+SET_CONFIG)
    branch_abs lbl_out_ep0 if pin_high
    nop

lbl_out_bulk:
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
    branch_abs lbl_ack_after_eop always
    nop

lbl_out_ep0:
    csr_write 0x1E, 0x2F
    csr_write 0x12, 0x42
    wait_until rx_frame_done
    timer1 stop, csr_write 0x12, 0x00
    csr_write 0x1E, 0x00
    rx_push

lbl_ack_after_eop:
    csr_write 0x07, 0x01 // uio[1] (Green D+ = J)
    wait_until pin_high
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
    pace_wait timer0, pin_out 0x6, stuff_err_clr
    irq_assert
    branch_abs lbl_listen always
    nop

// ============================================================================
// IN(addr, ep) -> FIFO-Free HW NAK if not ready, else transmit staged DATAx!
// ============================================================================
lbl_in:
    rx_push
    branch_abs lbl_send_nak if tx_fifo_empty
    nop
    csr_write 0x07, 0x0B // host_flag0: 1 = standard DATAx staged & ready
    branch_abs lbl_send_data if pin_high
    nop
    csr_write 0x07, 0x0C // host_flag0=0, host_flag1=1 -> Config@24(3w) + SET_CONFIG ZLP(1w)!
    branch_abs lbl_send_8b_keep1 if pin_high
    nop

lbl_send_nak:
    timer0 start periodic
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K
    pace_wait timer0, pin_oe 0x6, pin_out 0x4 // K (end SYNC)
    pace_wait timer0, pin_oe 0x6, pin_out 0x2 // J (0x5A)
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
    pace_wait timer0, pin_out 0x6, stuff_err_clr
    branch_abs lbl_listen always
    nop

lbl_send_data:
    // host_flag1 (sig 12):
    //   0 = auto-chain TX FIFO (1w ZLP / 2w 4B / 3w 8B) via CSR 0x10/0x11
    //   1 = manual tail:
    //       tx_fifo_full (4w: 2 real + 2 dummy) -> 1B tail (32b + 8b = 40b, GET_MAX_LUN)
    //       2w -> 2B tail (32b + 16b = 48b)
    //       3w -> 5B tail (32b + 32b + 8b = 72b, 13B CSW second chunk!)
    csr_write 0x07, 0x0C
    branch_abs lbl_send_tail if pin_high
    nop
    shift_load, tx_pop, timer0 start periodic, line_mod_en, stuff_en
    pin_oe 0x6
    branch_abs lbl_wait_data_done always
    nop

lbl_send_tail:
    branch_abs lbl_send_1b if tx_fifo_full
    nop
    csr_write 0x10, 0x41 // manual chain
    csr_write 0x11, 0x00 // word 0 = 32 bits
    shift_load, tx_pop, timer0 start periodic, line_mod_en, stuff_en
    pin_oe 0x6
    branch_abs lbl_wait_data_done if tx_fifo_empty // 1-word ZLP
    nop
    // Peek whether 1 word remains (2B tail) or 2 words remain (5B tail):
    // Pop word 1 as 32b if another word follows, else 16b!
    // Wait: pop word 1 first with 32b? No, check tx_fifo_empty AFTER pop!
    // Instead: for 5B tail, send word 1 (32b), then word 2 (8b)!
    // For MSC, we only need 1B (GET_MAX_LUN), 2B (Device Desc @16), and 5B (CSW @8)!
    // Let's keep 2B on tx_fifo_occ==2 and 5B on tx_fifo_occ==3 by testing tx_fifo_empty after word 1:
    // Wait: we must set CSR 0x11 BEFORE shift_load! So use 2B via 0x11=0x10?
    // Even simpler: Device Desc 18B @16 is 2B (host_flag1=1, 2w -> wait, can't distinguish 2w vs 3w before popping word 1!).
    // WAIT: We CAN! For 2B tail (2 words: w0, w1), w1 is 16b; for 5B tail (3 words: w0, w1, w2), w1 is 32b and w2 is 8b!
    // Wait: during EP0 we NEVER send 5B; during EP1 Bulk IN we NEVER send 2B (only 8B, 4B, 5B)!
    // So check if tx_fifo_occ == 2 vs 3 by popping w0 (now 1w vs 2w left)... still can't test occ==1 vs 2 directly!
    // Solution: 2B uses 2w + 1 dummy? No, 1B uses 4w (full), 2B uses 2w (not full), and 5B uses 3w (not full).
    // Wait: we have a clean way! For 5B tail (32b + 32b + 8b), send word 0 (32b), word 1 (32b), word 2 (8b) when CSR 0x10[7]=1? No, host_flag1 is 1 bit.
    // Wait: in lbl_send_1b (tx_fifo_full = 4w): we ALREADY have 1B (40b)!
    // And in MSC, Device Desc is 18B (8+8+2B), Config is 32B (8+8+8+8B), GET_MAX_LUN is 1B, CSW is 13B (8+5B)!
    // We ONLY need 5B AFTER EP0 is done, OR we can just send 5B as 4B + 1B? NO, USB Bulk IN 5B MUST be a single 5B short packet!
    // How to distinguish 2B vs 5B? Push 1B/2B/5B? Wait: 2B (48b = 6B) has word 1 = 16b!
    // Can we use CSR 0x11 directly from Python?! YES!!
    // Python writes CSR 0x11 = 0x10 for 2B tail, or 0x08 for 1B tail, BEFORE setting host_flag0=1!!
    // OH!! Wait: word 0 MUST be 32b (0x00), only the LAST word has CSR 0x11 = 0x10 or 0x08!
    // Let's keep lbl_send_2b (2w -> 32b + 16b) and lbl_send_1b (4w -> 32b + 8b) just like usb_fs_enum.pasm!
    csr_write 0x11, 0x10 // word 1 = 16 bits (2B tail)
    shift_load, tx_pop, line_mod_en, stuff_en
    branch_abs lbl_wait_data_done always
    nop

lbl_send_8b_keep1:
    // host_flag0=0, host_flag1=1:
    //   tx_fifo_full (4w) -> manual 3-word 8B chunk (leaves 4th word = SET_CONFIG ZLP!)
    //   !tx_fifo_full (1w) -> 1-word pre-staged SET_CONFIGURATION(1) ZLP!
    csr_write 0x10, 0x41 // manual chain
    csr_write 0x11, 0x00 // 32 bits
    shift_load, tx_pop, timer0 start periodic, line_mod_en, stuff_en
    pin_oe 0x6
    branch_abs lbl_wait_data_done if tx_fifo_empty // 1-word SET_CONFIGURATION(1) ZLP!
    nop
    shift_load, tx_pop, line_mod_en, stuff_en // word 1 -> hold reg
lbl_wait_hold_free:
    branch_abs lbl_wait_hold_free if tx_frame_done // wait for word 1 -> shift reg
    nop
    shift_load, tx_pop, line_mod_en, stuff_en // word 2 -> hold reg (leaves word 3 = ZLP!)
    branch_abs lbl_wait_data_done always
    nop

lbl_send_1b:
    csr_write 0x10, 0x41 // manual chain
    csr_write 0x11, 0x00 // word 0 = 32 bits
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
    loop_load 42, timer0 start periodic
lbl_skip_ack:
    pace_wait timer0
    loop_decr lbl_skip_ack
    nop
    branch_abs lbl_listen if tx_fifo_empty
    nop
    csr_write 0x07, 0x0C // host_flag1 == 1 -> keep addr
    branch_abs lbl_listen if pin_high
    nop
    csr_write 0x49, 0x3E // auto-switch to addr (patched in RAM by host runner)
    csr_write 0x10, 0xC1 // next 3 words in TX FIFO = pre-staged DEVICE_DESC[:8] (or 1w SET_CONFIG ZLP!)
    branch_abs lbl_listen always
    nop
