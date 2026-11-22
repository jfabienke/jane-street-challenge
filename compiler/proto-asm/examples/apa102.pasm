// ============================================================================
// File: compiler/proto-asm/examples/apa102.pasm
// Description: APA102 / DotStar Synchronous RGB LED Strip Driver (up to 12.5 MHz)
//              Post-Freeze Wave 3B Protocol (#34) — Zero RTL Edits (Gate G1)
//              - CH0 -> uio[0] DATA (SBB-01 auto-chained 32-bit MSB-first TX)
//              - CH1 -> uio[1] CLK  (SBB-04 spi_sck, Mode 0: CPOL=0, CPHA=0)
//              - Seamless zero-gap 32-bit auto-chaining across arbitrary LED counts:
//                  Word 0:     32'h0000_0000 (Start Frame)
//                  Word 1..N:  {3'b111, Global[4:0], Blue[7:0], Green[7:0], Red[7:0]}
//                  Word N+1:   32'hFFFF_FFFF (End Frame)
//              - Asserts Layer-1 status 0x10 + HOST_IRQ after full strip update.
// ============================================================================

.org 0

init:
    csr_write 0x10, 0xC5 // CSR_TX_SHIFTER_CTRL = auto-chain, chain, Timer0, MSB-first
    csr_write 0x11, 0x00 // CSR_TX_FRAME_LEN = 32 bits/word
    csr_write 0x38, 0x00 // CH0 -> uio[0] DATA
    csr_write 0x39, 0x01 // CH1 -> uio[1] CLK
    csr_write 0x30, 0x01 // CH0 = tx_serial_out
    csr_write 0x31, 0x04 // CH0 OE = fixed output
    csr_write 0x32, 0x05 // CH1 = spi_sck (CPOL=0, CPHA=0)
    csr_write 0x33, 0x04 // CH1 OE = fixed output

poll_strip:
    branch_abs poll_strip if tx_fifo_empty
    nop

    shift_load, tx_pop, timer0 start periodic
wait_strip:
    branch_abs wait_strip if tx_frame_busy
    nop

    csr_write 0x1F, 0x10 // Layer-1 status: 0x10 = APA102_STRIP_DONE
    irq_assert
    branch_abs poll_strip always
    nop
