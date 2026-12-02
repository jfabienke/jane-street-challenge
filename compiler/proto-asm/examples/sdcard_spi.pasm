// ============================================================================
// File: compiler/proto-asm/examples/sdcard_spi.pasm
// Description: SD Card SPI Mode Master with Live Hardware SBB-01 CRC-7
//              Held-Out Sealed Draw Protocol #7 (drand 6692565) — Zero RTL Edits
//              - CH0 -> uio[0] MOSI (tx_serial_out, MSB-first, HW CRC-7 step+append)
//              - CH1 -> uio[1] SCK  (SBB-04 spi_sck, Mode 0: CPOL=0, CPHA=0)
//              - CH2 -> uio[2] CS#  (pin_latch, active-low)
//              - uio[3]        MISO (RX deserializer capturing R1 response bytes)
//              - Hardware CRC-7: x^7 + x^3 + 1 (poly=0x09, width=7, seed=0x00)
//                computed across all 40 command+argument bits and seamlessly
//                appended + 1-bit End(1) stop bit on MOSI!
//              - Host queues 3 TX words per SD SPI command:
//                  Word 0: {CMD_BYTE[7:0], ARG[31:8]} (32b MSB-first)
//                  Word 1: {ARG[7:0], 24'h0}          (8b MSB-first)
//                  Word 2: 32'hFFFF_FFFF              (16b dummy poll for R1)
//              - Decoded by independent sigrok-cli stack: spi + sdcard_spi
// ============================================================================

.org 0

init:
    pin_oe 0x4, pin_out 0x4 // CH2 (CS#) = 1 (deselected)
    csr_write 0x21, 0x09    // CSR_CRC_POLY_B0 = 0x09 (SD CRC-7: x^7 + x^3 + 1)
    csr_write 0x22, 0x00    // CSR_CRC_POLY_B1 = 0x00
    csr_write 0x25, 0x00    // CSR_CRC_SEED_B0 = 0x00
    csr_write 0x20, 0x06    // CSR_CRC_CONFIG  = width-1=6 (7-bit), MSB-first
    csr_write 0x14, 0x01    // CSR_SHIFT_CLK_PIN = uio[1] (rising SCK)
    csr_write 0x15, 0x03    // CSR_DESER_IN_PIN  = uio[3] (MISO)
    csr_write 0x38, 0x00    // CH0 -> uio[0] MOSI
    csr_write 0x39, 0x01    // CH1 -> uio[1] SCK
    csr_write 0x3A, 0x02    // CH2 -> uio[2] CS#
    csr_write 0x30, 0x01    // CH0 = tx_serial_out
    csr_write 0x31, 0x04    // CH0 OE = fixed output
    csr_write 0x32, 0x05    // CH1 = spi_sck (Mode 0)
    csr_write 0x33, 0x04    // CH1 OE = fixed output
    csr_write 0x34, 0x00    // CH2 = pin_latch (CS#)
    csr_write 0x35, 0x04    // CH2 OE = fixed output

poll_cmd:
    branch_abs poll_cmd if tx_fifo_empty
    nop

    // Assert CS# active-low
    pin_oe 0x4

    // Phase 1: Send Bytes 0..3 ({CMD_BYTE, ARG[31:8]}) = 32 bits, stepping HW CRC-7
    csr_write 0x12, 0x00    // Gate RX during command TX
    csr_write 0x10, 0x25    // tx_crc_step=1, Timer0, MSB-first
    csr_write 0x11, 0x00    // 32 bits
    shift_load, tx_pop, crc_reset, timer0 start periodic
wait_w0:
    branch_abs wait_w0 if tx_frame_busy
    nop

    // Phase 2: Send Byte 4 (ARG[7:0], 8 bits) + chain live 7-bit HW CRC-7 + 1-bit End(1)
wait_w1_fifo:
    branch_abs wait_w1_fifo if tx_fifo_empty
    nop
    csr_write 0x10, 0x65    // tx_chain=1, tx_crc_step=1, Timer0, MSB-first
    csr_write 0x11, 0x08    // 8 bits (ARG[7:0])
    shift_load, tx_pop, timer0 start periodic

    // Queue 7-bit hardware CRC-7 into hold register (chains seamlessly at bit 39!)
    csr_write 0x10, 0x75    // load_src=1 (CRC), tx_chain=1, tx_crc_step=1
    csr_write 0x11, 0x07    // 7 bits (CRC-7)
    shift_load

    // Wait 8 bit times for Byte 4 to complete and CRC-7 to enter shift register
    loop_load 7
wait_crc_start:
    pace_wait timer0
    loop_decr_branch wait_crc_start
    nop

    // Chain 1-bit recessive End(1) stop bit after the 7-bit CRC-7 (completes Byte 5!)
    csr_write 0x11, 0xC1    // [7:6]=11 recessive tail, 1 bit of '1'
wait_cmd_done:
    branch_abs wait_cmd_done if tx_frame_busy
    nop

    // Phase 3: Clock 16 dummy '1' bits (2 bytes) while capturing R1 reply on MISO
wait_w2_fifo:
    branch_abs wait_w2_fifo if tx_fifo_empty
    nop
    csr_write 0x10, 0x05    // Timer0, MSB-first, no CRC step
    csr_write 0x11, 0x10    // 16 bits (NCR + R1 byte)
    csr_write 0x13, 0x08    // 8-bit RX words -> auto-push 2 bytes into RX FIFO
    csr_write 0x12, 0x17    // ExtPin (rising SCK), MSB-first, auto-push
    shift_load, tx_pop, timer0 start periodic
wait_r1:
    branch_abs wait_r1 if tx_frame_busy
    nop

    csr_write 0x12, 0x00
    pin_oe 0x4, pin_out 0x4 // Deassert CS# HIGH
    csr_write 0x1F, 0x10    // Layer-1 status: 0x10 = SDCARD_CMD_DONE
    irq_assert
    branch_abs poll_cmd always
    nop
