// ============================================================================
// File: compiler/proto-asm/examples/i2c_target.pasm
// Description: 7-Bit I2C Target (Responder) with Hardware Address Match
//              Post-Freeze Wave 3A Protocol (#30) — Zero RTL Edits (Gate G1)
//              - uio[0] (CH0): Open-Drain SDA (OE_SRC=3: drives LOW only!)
//              - uio[1]:       SCL (external master clock, SHIFT_CLK_PIN=1)
//              - Hardware 7-bit address comparator via SBB-01 sbb01_hft_filter:
//                  * Host programs CSR_HFT_HASH_LO = 7-bit I2C target address
//                  * Captures 7 address bits on rising SCL -> checks event_latch
//                    (CSR_EVENT_LATCH_CTRL=0xF0 -> hft_symbol_match!)
//                  * Captures 8th bit (R/W) on rising SCL -> rx_sampled_bit!
//              - Non-matching 7-bit address -> NACK (SDA kept Hi-Z) + status 0x02
//              - Matching 7-bit address:
//                  * Open-drain SDA=0 ACK during 9th SCL clock
//                  * R/W = 0 (Master Write): receives 8b data into RX FIFO ->
//                    open-drain Data ACK -> waits for STOP -> status 0x10
//                  * R/W = 1 (Master Read):  drives 8b response byte from TX FIFO
//                    open-drain on SDA -> waits for Master NACK/STOP -> status 0x11
// ============================================================================

.org 0

init:
    pin_out 0x1          // Pre-release CH0 pin_latch = 1 (Hi-Z in open-drain)
    csr_write 0x31, 0x01 // Immediately Hi-Z uio[0] SDA (open-drain safe)
    csr_write 0x10, 0x07 // CSR_TX_SHIFTER_CTRL = ExtPin (SCL), MSB-first
    csr_write 0x11, 0x08 // CSR_TX_FRAME_LEN = 8 bits (for Master Read)
    csr_write 0x14, 0x01 // CSR_SHIFT_CLK_PIN = uio[1] (SCL rising edge)
    csr_write 0x15, 0x00 // CSR_DESER_IN_PIN = uio[0] (SDA)
    csr_write 0x38, 0x00 // CH0 -> uio[0] SDA
    csr_write 0x30, 0x00 // CH0 = pin_latch
    csr_write 0x31, 0x03 // CH0 OE = 3 (Open-Drain: 1->Hi-Z, 0->drive LOW)
    csr_write 0x12, 0x00

wait_idle:
    // Ensure bus is idle (SDA=1) before hunting START
    pin_out 0x1
    csr_write 0x30, 0x00
    csr_write 0x12, 0x00
    csr_write 0x07, 0x00 // SDA
    nop
    branch_abs wait_idle if pin_low
    nop

wait_start:
    // START condition: SDA falls LOW while SCL is HIGH
    branch_abs wait_start if pin_high
    nop
    csr_write 0x07, 0x01 // Verify SCL == 1 (true START)
    nop
    branch_abs wait_idle if pin_low
    nop

    // Wait for SCL to fall (start of Address bit 6), then capture 7-bit Addr
wait_scl_lo0:
    branch_abs wait_scl_lo0 if pin_high
    nop
    csr_write 0x13, 0x07 // 7-bit I2C address
    csr_write 0x12, 0x07 // ExtPin (rising SCL), MSB-first

wait_addr7:
    branch_abs got_addr7 if rx_frame_done
    nop
    branch_abs wait_addr7 always
    nop

got_addr7:
    // Evaluate hardware 7-bit address match (CSR_HFT_HASH_LO == rx_holding_reg[6:0])!
    // Clear & arm event_latch on hft_match (src_sel=11, mode1=1 -> 0xF0)
    csr_write 0x4B, 0xF0
    csr_write 0x13, 0x01 // Next 1 bit = R/W bit on 8th rising SCL
    rx_push              // Clear rx_frame_done (pushes 7-bit addr to RX FIFO for audit)
    csr_write 0x07, 0x0A // CSR_COND_PIN_SEL = 10 (event_latch = hft_symbol_match!)
    nop
    branch_abs addr_matched if pin_high
    nop

    // Address mismatch -> keep SDA Hi-Z (NACK) and wait for STOP!
    csr_write 0x12, 0x00
    csr_write 0x1F, 0x02 // Layer-1 status: 0x02 = I2C_ADDR_MISS (NACK)
    irq_assert
    branch_abs wait_stop always
    nop

addr_matched:
    // Wait for 8th rising SCL (captures R/W bit into rx_sampled_bit!)
wait_rw_bit:
    branch_abs got_rw_bit if rx_frame_done
    nop
    branch_abs wait_rw_bit always
    nop

got_rw_bit:
    csr_write 0x12, 0x00 // Gate RX during ACK clock
    // Wait for 8th SCL falling edge, then pull SDA LOW open-drain for Address ACK!
    csr_write 0x07, 0x01 // SCL
    nop
wait_scl8_lo:
    branch_abs wait_scl8_lo if pin_high
    nop
    pin_oe 0x1           // Drive SDA = 0 (Open-Drain ACK!)

    // Wait for 9th SCL rising edge then falling edge (Master samples ACK)
wait_ack9_hi:
    branch_abs wait_ack9_hi if pin_low
    nop
wait_ack9_lo:
    branch_abs wait_ack9_lo if pin_high
    nop
    pin_out 0x1          // Release SDA Hi-Z after ACK!

    // Branch on R/W bit captured on 8th rising SCL (rx_sampled_bit = signal 8)
    csr_write 0x07, 0x08 // CSR_COND_PIN_SEL = 8 (rx_sampled_bit = R/W)
    nop
    branch_abs tgt_read if pin_high
    nop

    // ------------------------------------------------------------------------
    // Master Write (R/W = 0): Receive 8-bit Data byte + Open-Drain Data ACK
    // ------------------------------------------------------------------------
    rx_push              // Clear rx_frame_done from R/W bit
    csr_write 0x13, 0x08 // 8-bit data byte
    csr_write 0x12, 0x07 // ExtPin (rising SCL), MSB-first
wait_wr_data:
    branch_abs got_wr_data if rx_frame_done
    nop
    branch_abs wait_wr_data always
    nop

got_wr_data:
    rx_push              // Push received write byte to RX FIFO & clear rx_frame_done
    csr_write 0x12, 0x00
    csr_write 0x07, 0x01 // SCL
    nop
wait_w8_lo:
    branch_abs wait_w8_lo if pin_high
    nop
    pin_oe 0x1           // Open-Drain Data ACK = 0!
wait_wack_hi:
    branch_abs wait_wack_hi if pin_low
    nop
wait_wack_lo:
    branch_abs wait_wack_lo if pin_high
    nop
    pin_out 0x1          // Release SDA Hi-Z

    csr_write 0x1F, 0x10 // Layer-1 status: 0x10 = I2C_TGT_WR_OK
    irq_assert
    branch_abs wait_stop always
    nop

    // ------------------------------------------------------------------------
    // Master Read (R/W = 1): Transmit 8-bit Response byte open-drain on SDA
    // ------------------------------------------------------------------------
tgt_read:
    rx_push              // Clear rx_frame_done from R/W bit
    csr_write 0x14, 0x09 // Shift TX bits out on FALLING SCL (exact I2C spec!)
    csr_write 0x30, 0x01 // Switch CH0 to tx_serial_out (still Open-Drain OE=3!)
    shift_load, tx_pop   // Present MSB immediately on SDA before 1st read SCL↑!
wait_rd_tx:
    branch_abs wait_rd_tx if tx_frame_busy
    nop
    pin_out 0x1
    csr_write 0x30, 0x00 // Release SDA Hi-Z for Master NACK/ACK clock
    csr_write 0x14, 0x01 // Restore rising SCL for next START address capture

    csr_write 0x1F, 0x11 // Layer-1 status: 0x11 = I2C_TGT_RD_OK
    irq_assert

wait_stop:
    // Wait for STOP (SCL=1 and SDA=1) before re-arming for next START
    csr_write 0x07, 0x01 // SCL
    nop
wait_stop_scl:
    branch_abs wait_stop_scl if pin_low
    nop
    csr_write 0x07, 0x00 // SDA
    nop
wait_stop_sda:
    branch_abs wait_stop_sda if pin_low
    nop
    branch_abs wait_idle always
    nop
