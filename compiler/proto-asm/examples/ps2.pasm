// ============================================================================
// File: compiler/proto-asm/examples/ps2.pasm
// Description: Bidirectional Open-Drain PS/2 Keyboard/Mouse Transceiver
//              - CH0 -> uio[0] PS2_CLK  (Open-drain Pin Latch, OE_SRC = 3)
//              - CH1 -> uio[1] PS2_DATA (Open-drain TX Serializer, OE_SRC = 3)
//              - CSR_SHIFT_CLK_PIN = 0x08 (uio[0] PS2_CLK falling-edge strobe)
//              - SBB-01 1-Bit Galois LFSR Parity Verifier (Start^Data^OddPar^Stop = 0)
// ============================================================================

.org 0

init:
    csr_write 0x07, 0x01 // CSR_COND_PIN_SEL = uio[1] (PS2_DATA)
    csr_write 0x10, 0x03 // CSR_TX_SHIFTER_CTRL = ExtPin (PS2_CLK falling), LSB-first
    csr_write 0x11, 0x0B // CSR_TX_FRAME_LEN = 11 bits
    csr_write 0x13, 0x0B // CSR_RX_FRAME_LEN = 11 bits
    csr_write 0x14, 0x08 // CSR_SHIFT_CLK_PIN = uio[0] (PS2_CLK), falling edge
    csr_write 0x15, 0x01 // CSR_DESER_IN_PIN = uio[1] (PS2_DATA)
    csr_write 0x20, 0x00 // CSR_CRC_CONFIG = 1-bit parity (width-1 = 0)
    csr_write 0x21, 0x01 // CSR_CRC_POLY_B0 = 0x01
    csr_write 0x25, 0x00 // CSR_CRC_SEED_B0 = 0x00
    csr_write 0x29, 0x00 // CSR_CRC_EXPECT_B0 = 0x00
    csr_write 0x30, 0x00 // CSR_CH0_OUT_SRC = 0 (pin_latch on uio[0] PS2_CLK)
    csr_write 0x31, 0x03 // CSR_CH0_OE_SRC = 3 (open-drain)
    csr_write 0x32, 0x01 // CSR_CH1_OUT_SRC = 1 (tx_serial_out on uio[1] PS2_DATA)
    csr_write 0x33, 0x03 // CSR_CH1_OE_SRC = 3 (open-drain)
    csr_write 0x38, 0x00 // CSR_IO_CROSSBAR_CH0 = 0 (uio[0] PS2_CLK)
    csr_write 0x39, 0x01 // CSR_IO_CROSSBAR_CH1 = 1 (uio[1] PS2_DATA)
    pin_out 0x3
    crc_reset
    csr_write 0x12, 0x43

idle_poll:
    branch_abs dev_rx if pin_low
    nop
    branch_abs idle_poll if tx_fifo_empty
    nop

host_tx:
    csr_write 0x12, 0x00
    timer0 start periodic
    loop_load 3
inhibit_clk:
    pace_wait timer0, pin_oe 0x1
    loop_decr_branch inhibit_clk
    nop
    shift_load, tx_pop
    pin_out 0x1
wait_host_tx:
    branch_abs wait_host_tx if tx_frame_busy
    nop
    wait until pin_low
    wait until pin_high
    crc_reset
    csr_write 0x12, 0x43
    branch_abs idle_poll always
    nop

dev_rx:
    wait until rx_frame_done
    rx_push
    csr_write 0x1F, 0x10
    irq_assert
    crc_reset
    branch_abs idle_poll always
    nop
