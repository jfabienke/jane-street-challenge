// ============================================================================
// File: compiler/proto-asm/examples/i2s_audio.pasm
// Description: Philips I2S Full-Duplex Stereo Audio Transceiver
//              Post-Freeze Wave 2A Protocol (#23) — Zero RTL Edits (Gate G1)
//              - CH0 -> uio[0] SDOUT (TX serializer, MSB-first, 16-bit PCM slots)
//              - CH1 -> uio[1] BCLK  (SBB-04 spi_sck, CPOL=0, CPHA=0:
//                                     data updates on falling BCLK, sampled on rising)
//              - CH2 -> uio[2] LRCK/WS (pin_latch: 0 = Left ch, 1 = Right ch;
//                                       toggles 1 BCLK ahead of MSB per Philips I2S!)
//              - uio[3] SDIN (RX deserializer clocked on rising BCLK via SHIFT_CLK_PIN=1)
//              - Host queues 1 32-bit stereo frame per sample:
//                  {Left[15:0], Right[15:0]}? Even cleaner: 2 words per stereo frame:
//                  Word 0: {Left[15:0],  16'h0} (MSB-first 16-bit PCM Left channel)
//                  Word 1: {Right[15:0], 16'h0} (MSB-first 16-bit PCM Right channel)
//                Full-duplex RX captures {Left_RX, Right_RX} into RX FIFO + status 0x10!
// ============================================================================

.org 0

init:
    pin_oe 0x4           // Pre-set CH2 (LRCK/WS) = 0 (Left channel)
    csr_write 0x10, 0x05 // CSR_TX_SHIFTER_CTRL = Timer0, MSB-first
    csr_write 0x14, 0x01 // CSR_SHIFT_CLK_PIN = uio[1] (rising BCLK)
    csr_write 0x15, 0x03 // CSR_DESER_IN_PIN = uio[3] (SDIN)
    csr_write 0x38, 0x00 // CSR_IO_CROSSBAR_CH0 = 0 (uio[0] SDOUT)
    csr_write 0x39, 0x01 // CSR_IO_CROSSBAR_CH1 = 1 (uio[1] BCLK)
    csr_write 0x3A, 0x02 // CSR_IO_CROSSBAR_CH2 = 2 (uio[2] LRCK / WS)
    csr_write 0x30, 0x01 // CH0 = tx_serial_out (SDOUT)
    csr_write 0x31, 0x04 // CH0 OE = fixed output
    csr_write 0x32, 0x05 // CH1 = spi_sck (BCLK, CPOL=0, CPHA=0)
    csr_write 0x33, 0x04 // CH1 OE = fixed output
    csr_write 0x34, 0x00 // CH2 = pin_latch (LRCK / WS)
    csr_write 0x35, 0x04 // CH2 OE = fixed output

poll_stereo:
    branch_abs poll_stereo if tx_fifo_empty
    nop

    // ------------------------------------------------------------------------
    // Left Channel (LRCK = 0): 1-BCLK Philips I2S WS lead + 16-bit PCM TX/RX
    // ------------------------------------------------------------------------
    pin_oe 0x4           // LRCK = 0 (Left) 1 BCLK BEFORE Left MSB!
    csr_write 0x12, 0x00 // Gate RX during the 1-BCLK Philips I2S dummy clock
    csr_write 0x11, 0x01 // 1 BCLK lead cycle
    shift_load, timer0 start periodic
wait_l_lead:
    branch_abs wait_l_lead if tx_frame_busy
    nop

    // Transmit 16-bit Left PCM word & capture 16-bit Left SDIN simultaneously
    csr_write 0x11, 0x10 // 16-bit Left slot
    csr_write 0x13, 0x10 // 16-bit RX slot
    csr_write 0x12, 0x17 // ExtPin (rising BCLK), MSB-first, auto-push RX FIFO
    shift_load, tx_pop, timer0 start periodic
wait_l_data:
    branch_abs wait_l_data if tx_frame_busy
    nop
    csr_write 0x12, 0x00

    // ------------------------------------------------------------------------
    // Right Channel (LRCK = 1): 1-BCLK Philips I2S WS lead + 16-bit PCM TX/RX
    // ------------------------------------------------------------------------
wait_r_fifo:
    branch_abs wait_r_fifo if tx_fifo_empty
    nop
    pin_oe 0x4, pin_out 0x4 // LRCK = 1 (Right) 1 BCLK BEFORE Right MSB!
    csr_write 0x11, 0x01 // 1 BCLK lead cycle
    shift_load, timer0 start periodic
wait_r_lead:
    branch_abs wait_r_lead if tx_frame_busy
    nop

    // Transmit 16-bit Right PCM word & capture 16-bit Right SDIN simultaneously
    csr_write 0x11, 0x10 // 16-bit Right slot
    csr_write 0x13, 0x10 // 16-bit RX slot
    csr_write 0x12, 0x17 // ExtPin (rising BCLK), MSB-first, auto-push RX FIFO
    shift_load, tx_pop, timer0 start periodic
wait_r_data:
    branch_abs wait_r_data if tx_frame_busy
    nop
    csr_write 0x12, 0x00

    // Stereo frame complete -> push Layer-1 status 0x10 & assert HOST_IRQ
    csr_write 0x1F, 0x10
    irq_assert
    branch_abs poll_stereo always
    nop
