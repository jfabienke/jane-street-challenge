// ============================================================================
// File: compiler/proto-asm/examples/tdm_audio.pasm
// Description: TDM Multi-Channel Audio Transceiver (4 x 16-bit PCM Slots)
//              Held-Out Sealed Draw Protocol #1 (drand 6692565) — Zero RTL Edits
//              - CH0 -> uio[0] SDATA (TX serializer, MSB-first, auto-chained 32b)
//              - CH1 -> uio[1] BCLK  (SBB-04 spi_sck, CPOL=0, CPHA=0)
//              - CH2 -> uio[2] FSYNC (1-BCLK frame sync lead pulse, active-high)
//              - uio[3]        SDIN  (full-duplex RX deserializer on rising BCLK)
//              - Host queues 2 x 32-bit words per 4-channel TDM frame:
//                  Word 0: {Ch1[15:0], Ch2[15:0]}
//                  Word 1: {Ch3[15:0], Ch4[15:0]}
//                Auto-chains all 64 bits seamlessly after the 1-BCLK FSYNC pulse.
//              - Decoded by independent sigrok-cli decoder: tdm_audio
// ============================================================================

.org 0

init:
    pin_oe 0x4           // Pre-set CH2 (FSYNC) = 0 (idle low)
    csr_write 0x14, 0x01 // CSR_SHIFT_CLK_PIN = uio[1] (rising BCLK)
    csr_write 0x15, 0x03 // CSR_DESER_IN_PIN = uio[3] (SDIN)
    csr_write 0x38, 0x00 // CH0 -> uio[0] SDATA
    csr_write 0x39, 0x01 // CH1 -> uio[1] BCLK
    csr_write 0x3A, 0x02 // CH2 -> uio[2] FSYNC
    csr_write 0x30, 0x01 // CH0 = tx_serial_out (SDATA)
    csr_write 0x31, 0x04 // CH0 OE = fixed output
    csr_write 0x32, 0x05 // CH1 = spi_sck (BCLK, CPOL=0, CPHA=0)
    csr_write 0x33, 0x04 // CH1 OE = fixed output
    csr_write 0x34, 0x00 // CH2 = pin_latch (FSYNC)
    csr_write 0x35, 0x04 // CH2 OE = fixed output

poll_tdm:
    branch_abs poll_tdm if tx_fifo_empty
    nop

    // 1-BCLK FSYNC lead pulse (matches TDM DSP Mode A / sigrok tdm_audio)
    pin_oe 0x4, pin_out 0x4
    csr_write 0x12, 0x00 // Gate RX during FSYNC lead cycle
    csr_write 0x10, 0x05 // Timer0, MSB-first, single-word
    csr_write 0x11, 0x01 // 1 BCLK FSYNC cycle
    shift_load, timer0 start periodic
wait_fsync:
    branch_abs wait_fsync if tx_frame_busy
    nop

    // Drop FSYNC low and auto-chain all queued 32-bit PCM slot pairs (64 BCLKs)
    pin_oe 0x4
    csr_write 0x10, 0xC5 // auto-chain, chain, Timer0, MSB-first
    csr_write 0x11, 0x00 // 32 bits/word (2 x 16-bit PCM channels per word)
    csr_write 0x13, 0x00 // 32-bit RX words
    csr_write 0x12, 0x17 // ExtPin (rising BCLK), MSB-first, auto-push RX FIFO
    shift_load, tx_pop, timer0 start periodic
wait_slots:
    branch_abs wait_slots if tx_frame_busy
    nop

    csr_write 0x12, 0x00
    csr_write 0x1F, 0x10 // Layer-1 status: 0x10 = TDM_FRAME_DONE
    irq_assert
    branch_abs poll_tdm always
    nop
