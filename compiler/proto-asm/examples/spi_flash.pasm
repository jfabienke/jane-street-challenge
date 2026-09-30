// ============================================================================
// File: compiler/proto-asm/examples/spi_flash.pasm
// Description: Autonomous 4-Wire SPI Flash Master Transaction Engine (SBB-08 VLIW)
// Hardware Target: IHP SG13CMOS5L Tiny Tapeout / Tang Nano 20K FPGA
//
// SBB-04 Crossbar & Engine Configuration (set up by Host Driver):
//   CH0 -> uio[0] : MOSI (TX Serializer, MSB first, 8-bit frame)
//   CH1 -> uio[4] : SCK  (OUT_SRC 5 = SPI Clock, OE_SRC 4 = Fixed Output)
//   CH2 -> uio[6] : CS#  (OUT_SRC 0 = Pin Latch, OE_SRC 0 = Pin Latch)
//   uio[5]        : MISO (RX Deserializer, DESER_IN_PIN = 5, SHIFT_CLK_PIN = 4)
//   CSR_IO_SPI_MODE = 0 (Mode 0: CPOL=0, CPHA=0)
//   CSR_TX_FRAME_LEN = 8, CSR_RX_FRAME_LEN = 8
//   CSR_DMA_CTRL = 0x03 (DMA Enable, dir = RX)
// ============================================================================

.org 0

poll_burst:
    // PC 0: Wait until host has queued at least one byte in the TX FIFO
    branch_abs poll_burst if tx_fifo_empty

    // PC 1: Delay slot for PC 0
    nop

    // PC 2: Assert CS# active low (Channel 2 drive 0: pin_oe 0x4)
    pin_oe 0x4

xfer_byte:
    // PC 3: Parallel-load TX serializer from TX FIFO head, pop TX FIFO, start Timer 0
    shift_load, tx_pop, timer0 start periodic

wait_byte:
    // PC 4: Wait until the 8-bit frame serialization and 8 SCK cycles complete
    branch_abs wait_byte if tx_frame_busy

    // PC 5: Delay slot for PC 4
    nop

    // PC 6: Check if more bytes are queued in TX FIFO for this SPI transaction
    branch_abs end_burst if tx_fifo_empty

    // PC 7: Delay slot for PC 6
    nop

    // PC 8: More bytes present: loop back and transfer next byte without deasserting CS#
    branch_abs xfer_byte always

    // PC 9: Delay slot for PC 8
    nop

end_burst:
    // PC 10: Transaction complete: release CS# high (Channel 2 release: pin_out 0x4)
    pin_out 0x4

    // PC 11: Return to poll for subsequent transaction requests
    branch_abs poll_burst always

    // PC 12: Delay slot for PC 11
    nop
