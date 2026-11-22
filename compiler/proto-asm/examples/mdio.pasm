// ============================================================================
// File: compiler/proto-asm/examples/mdio.pasm
// Description: IEEE 802.3 Clause 22 Ethernet PHY Management (MDIO / MDC)
//              Post-Freeze Wave 1 Protocol (#17) — Zero RTL Edits (Gate G1)
//              - CH0 -> uio[0] MDIO (Bidirectional: TX Serializer / RX Input)
//              - CH1 -> uio[1] MDC  (SBB-04 Synchronous Clock Output, CPOL=0)
//              - RX Deserializer clocks on rising edge of MDC via SHIFT_CLK_PIN=1
//                (exact IEEE 802.3 Clause 22 STA sampling at MDC rising edge!)
//              - Host queues 2 words per Read transaction:
//                  Word 0: 32'hFFFF_FFFF (32-bit Clause 22 Preamble)
//                  Word 1: {ST(2)=01, OP(2)=10, PHYAD(5), REGAD(5), 18'h0}
//              - Sequence (exact 64 MDC clocks):
//                  32b Preamble (OE=1) -> 14b Header (OE=1) ->
//                  2b TA=Z0 Turnaround (OE=0, checks PHY drives TA[0]=0) ->
//                  16b RDATA MSB-first RX into RX FIFO -> Layer-1 status 0x10
//                  (or 0x02 if PHY failed to drive TA[0]=0)
// ============================================================================

.org 0

init:
    csr_write 0x10, 0x05 // CSR_TX_SHIFTER_CTRL = Timer0, MSB-first
    csr_write 0x14, 0x01 // CSR_SHIFT_CLK_PIN = uio[1] (MDC rising edge for RX)
    csr_write 0x15, 0x00 // CSR_DESER_IN_PIN = uio[0] (MDIO)
    csr_write 0x30, 0x01 // CSR_CH0_OUT_SRC = 1 (tx_serial_out on uio[0] MDIO)
    csr_write 0x31, 0x02 // CSR_CH0_OE_SRC = 2 (tx_frame_busy)
    csr_write 0x32, 0x05 // CSR_CH1_OUT_SRC = 5 (spi_sck on uio[1] MDC)
    csr_write 0x33, 0x04 // CSR_CH1_OE_SRC = 4 (fixed output)
    csr_write 0x38, 0x00 // CSR_IO_CROSSBAR_CH0 = 0 (uio[0] MDIO)
    csr_write 0x39, 0x01 // CSR_IO_CROSSBAR_CH1 = 1 (uio[1] MDC)
    csr_write 0x07, 0x00 // CSR_COND_PIN_SEL = 0 (synchronized uio[0] MDIO)

poll_req:
    branch_abs poll_req if tx_fifo_empty
    nop

    // Phase 1: 32-bit Preamble (0xFFFF_FFFF, 32 MDC clocks, OE=1)
    csr_write 0x31, 0x02
    csr_write 0x12, 0x00
    csr_write 0x11, 0x00 // 32 bits
    shift_load, tx_pop, timer0 start periodic
wait_pre:
    branch_abs wait_pre if tx_frame_busy
    nop

    // Phase 2: 14-bit Clause 22 Header ({ST=01, OP=10, PHYAD[4:0], REGAD[4:0]}, OE=1)
wait_hdr_word:
    branch_abs wait_hdr_word if tx_fifo_empty
    nop
    csr_write 0x11, 0x0E // 14 bits (MSB-first from bits [31:18])
    shift_load, tx_pop, timer0 start periodic
wait_hdr:
    branch_abs wait_hdr if tx_frame_busy
    nop

    // Phase 3: 2-bit Turnaround TA = Z0 (OE=0 fixed input, MDC clocks 46..47)
    csr_write 0x31, 0x01 // Release MDIO to Hi-Z input
    csr_write 0x11, 0x01 // Clock 46: TA[1] = Z (both host & PHY Hi-Z)
    shift_load, timer0 start periodic
wait_ta1:
    branch_abs wait_ta1 if tx_frame_busy
    nop

    // Clock 47: TA[0] = 0 driven by PHY; sample MDIO after clock 47
    shift_load, timer0 start periodic
wait_ta0:
    branch_abs wait_ta0 if tx_frame_busy
    nop
    branch_abs no_phy_ack if pin_high
    nop

    // Phase 4: PHY ACK OK (TA[0]=0) -> Capture 16-bit RDATA MSB-first (Clocks 48..63)
    csr_write 0x11, 0x10 // 16 MDC clocks
    csr_write 0x13, 0x10 // 16-bit RX frame
    csr_write 0x12, 0x17 // ExtPin (MDC rising edge), MSB-first, auto-push to RX FIFO
    shift_load, timer0 start periodic
wait_rdata:
    branch_abs wait_rdata if tx_frame_busy
    nop

    csr_write 0x12, 0x00
    csr_write 0x1F, 0x10 // Layer-1 status: 0x10 = MDIO_READ_OK
    irq_assert
    branch_abs poll_req always
    nop

no_phy_ack:
    // PHY did not pull TA[0] low: still clock 16 idle cycles to finish 64-clock frame
    csr_write 0x11, 0x10
    shift_load, timer0 start periodic
wait_noack:
    branch_abs wait_noack if tx_frame_busy
    nop
    csr_write 0x1F, 0x02 // Layer-1 status: 0x02 = MDIO_NO_ACK
    irq_assert
    branch_abs poll_req always
    nop
