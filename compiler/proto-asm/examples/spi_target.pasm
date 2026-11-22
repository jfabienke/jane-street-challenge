// ============================================================================
// File: compiler/proto-asm/examples/spi_target.pasm
// Description: Autonomous SPI Mode 0 Target (Responder) Transceiver
//              Post-Freeze Wave 3A Protocol (#29) — Zero RTL Edits (Gate G1)
//              - uio[0] (CH0): MISO (TX serializer, MSB-first, OE=tx_frame_busy
//                              -> automatically tri-stated Hi-Z when CS#=1!)
//              - uio[1]:       SCLK (external master clock, SHIFT_CLK_PIN=1)
//              - uio[2]:       CS#  (active-low chip select, COND_PIN_SEL=2)
//              - uio[3]:       MOSI (RX deserializer, DESER_IN_PIN=3)
//              - Host preloads response bytes in TX FIFO (left-aligned [31:24]);
//                Target shifts MISO out & captures MOSI into RX FIFO across
//                multi-byte CS# bursts, then pushes Layer-1 status 0x10 on CS#↑!
// ============================================================================

.org 0

init:
    csr_write 0x31, 0x01 // Park MISO Hi-Z until selected by CS#=0
    csr_write 0x10, 0x07 // CSR_TX_SHIFTER_CTRL = ExtPin (SCLK), MSB-first
    csr_write 0x11, 0x08 // CSR_TX_FRAME_LEN = 8 bits
    csr_write 0x13, 0x08 // CSR_RX_FRAME_LEN = 8 bits
    csr_write 0x14, 0x01 // CSR_SHIFT_CLK_PIN = uio[1] (external SCLK, rising edge)
    csr_write 0x15, 0x03 // CSR_DESER_IN_PIN = uio[3] (MOSI)
    csr_write 0x07, 0x02 // CSR_COND_PIN_SEL = 2 (uio[2] active-low CS#)
    csr_write 0x38, 0x00 // CH0 -> uio[0] MISO
    csr_write 0x30, 0x01 // CH0 = tx_serial_out
    csr_write 0x12, 0x00 // RX gated while CS#=1

wait_cs_low:
    branch_abs wait_cs_low if pin_high // Wait for master to assert CS# LOW
    nop

    // CS# asserted! Enable MISO OE=tx_frame_busy and external-SCLK RX
    csr_write 0x31, 0x02
    csr_write 0x12, 0x07 // ExtPin (rising SCLK), MSB-first

xfer_byte:
    // Load next MISO response byte (presents MSB onto MISO before 1st SCLK↑!)
    shift_load, tx_pop
wait_byte:
    branch_abs byte_done if rx_frame_done
    nop
    branch_abs cs_deassert if pin_high // Master released CS# early
    nop
    branch_abs wait_byte always
    nop

byte_done:
    rx_push              // Push received MOSI byte to RX FIFO & clear rx_frame_done
    branch_abs cs_deassert if pin_high
    nop
    branch_abs wait_cs_high if tx_fifo_empty
    nop
    branch_abs xfer_byte always
    nop

wait_cs_high:
    branch_abs wait_cs_high if pin_low
    nop

cs_deassert:
    csr_write 0x31, 0x01 // Return MISO immediately to Hi-Z
    csr_write 0x12, 0x00
    csr_write 0x1F, 0x10 // Layer-1 status: 0x10 = SPI_TARGET_XFER_OK
    irq_assert
    branch_abs wait_cs_low always
    nop
