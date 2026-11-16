// ============================================================================
// File: compiler/proto-asm/examples/jtag.pasm
// Description: IEEE 1149.1 JTAG Test Access Port (TAP) Controller & IDCODE Scan
//              - CH0 -> uio[0] TCK (SBB-04 Synchronous Clock Output, CPOL=0)
//              - CH1 -> uio[1] TMS (TX Serializer, LSB-first)
//              - CH2 -> uio[2] TDI (Pin Latch, held low during IDCODE DR scan)
//              - uio[3]        TDO (RX Deserializer input, DESER_IN_PIN = 3)
//              - 43-Clock Scan: 9b TAP Reset/Select-DR/Capture-DR/Shift-DR (0x05F)
//                + 32b Shift-DR/Exit1-DR (0x80000000) + 2b Update-DR/Idle (0x01)
// ============================================================================

.org 0

init:
    csr_write 0x10, 0x01 // CSR_TX_SHIFTER_CTRL = Timer0, LSB-first
    csr_write 0x15, 0x03 // CSR_DESER_IN_PIN = uio[3] (TDO)
    csr_write 0x30, 0x05 // CSR_CH0_OUT_SRC = 5 (spi_sck on uio[0] TCK)
    csr_write 0x31, 0x04 // CSR_CH0_OE_SRC = 4 (fixed output)
    csr_write 0x32, 0x01 // CSR_CH1_OUT_SRC = 1 (tx_serial_out on uio[1] TMS)
    csr_write 0x33, 0x04 // CSR_CH1_OE_SRC = 4 (fixed output)
    csr_write 0x34, 0x00 // CSR_CH2_OUT_SRC = 0 (pin_latch on uio[2] TDI)
    csr_write 0x35, 0x04 // CSR_CH2_OE_SRC = 4 (fixed output)
    csr_write 0x38, 0x00 // CSR_IO_CROSSBAR_CH0 = 0 (uio[0] TCK)
    csr_write 0x39, 0x01 // CSR_IO_CROSSBAR_CH1 = 1 (uio[1] TMS)
    csr_write 0x3A, 0x02 // CSR_IO_CROSSBAR_CH2 = 2 (uio[2] TDI)
    pin_oe 0x4           // Drive TDI = 0

poll_scan:
    branch_abs poll_scan if tx_fifo_empty
    nop

    // Phase 1: 9-clock TAP Reset (5x TMS=1) -> Idle (0) -> Select-DR (1) -> Capture-DR (0) -> Shift-DR (0)
    csr_write 0x12, 0x00
    csr_write 0x11, 0x09
    shift_load, tx_pop, timer0 start periodic
wait_tap_hdr:
    branch_abs wait_tap_hdr if tx_frame_busy
    nop

    // Phase 2: 32-clock Shift-DR (31x TMS=0, 32nd bit TMS=1 Exit1-DR) + 32-bit TDO capture
wait_dr_word:
    branch_abs wait_dr_word if tx_fifo_empty
    nop
    csr_write 0x11, 0x00
    csr_write 0x13, 0x00
    csr_write 0x12, 0x11
    shift_load, tx_pop, timer0 start periodic
wait_shift_dr:
    branch_abs wait_shift_dr if tx_frame_busy
    nop

    // Phase 3: 2-clock Update-DR (TMS=1) -> Run-Test/Idle (TMS=0)
wait_tail_word:
    branch_abs wait_tail_word if tx_fifo_empty
    nop
    csr_write 0x12, 0x00
    csr_write 0x11, 0x02
    shift_load, tx_pop, timer0 start periodic
wait_tap_tail:
    branch_abs wait_tap_tail if tx_frame_busy
    nop
    csr_write 0x1F, 0x10
    irq_assert
    branch_abs poll_scan always
    nop
