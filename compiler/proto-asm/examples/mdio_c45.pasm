// ============================================================================
// File: compiler/proto-asm/examples/mdio_c45.pasm
// Description: IEEE 802.3 Clause 45 Extended PHY Management (10G/25G/100G MMD)
//              Post-Freeze Wave 2A Protocol (#21) — Zero RTL Edits (Gate G1)
//              - Supports ALL 4 Clause 45 operations (ST = 00):
//                  host_flag0 = 0: Address (OP=00) or Write (OP=01) frame
//                    32b Preamble + 32b {ST=00, OP, PRTAD, DEVAD, TA=10, DATA}
//                    -> Layer-1 status 0x11 (C45_ADDR_WRITE_OK)
//                  host_flag0 = 1: Read (OP=11) or Post-Read-Inc (OP=10) frame
//                    32b Preamble + 14b {ST=00, OP, PRTAD, DEVAD} + 2b TA=Z0
//                    (Hi-Z turnaround, PHY TA[0]=0 ACK) + 16b rising-MDC RX
//                    -> RX FIFO RDATA + Layer-1 status 0x10 (OK) / 0x02 (NO_ACK)
//              - CH0 -> uio[0] MDIO (bidirectional), CH1 -> uio[1] MDC (spi_sck)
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

poll_req:
    branch_abs poll_req if tx_fifo_empty
    nop

    // Phase 1: 32-bit Clause 45 Preamble (0xFFFF_FFFF, 32 MDC clocks, OE=1)
    csr_write 0x31, 0x02
    csr_write 0x12, 0x00
    csr_write 0x11, 0x00 // 32 bits
    shift_load, tx_pop, timer0 start periodic
wait_pre:
    branch_abs wait_pre if tx_frame_busy
    nop

    // Wait for Word 1 (Clause 45 frame body) and inspect host_flag0 (signal 11)
wait_body:
    branch_abs wait_body if tx_fifo_empty
    nop
    csr_write 0x07, 0x0B // CSR_COND_PIN_SEL = 11 (host_flag0: 0=Addr/Wr, 1=Read)
    nop
    branch_abs c45_read if pin_high
    nop

    // ------------------------------------------------------------------------
    // Clause 45 Address (OP=00) / Write (OP=01): 32b driven by host (TA=10)
    // ------------------------------------------------------------------------
    csr_write 0x11, 0x00 // Full 32 bits: {ST=00, OP, PRTAD, DEVAD, TA=10, DATA}
    shift_load, tx_pop, timer0 start periodic
wait_wr:
    branch_abs wait_wr if tx_frame_busy
    nop
    csr_write 0x1F, 0x11 // Layer-1 status: 0x11 = C45_ADDR_WRITE_OK
    irq_assert
    branch_abs poll_req always
    nop

    // ------------------------------------------------------------------------
    // Clause 45 Read (OP=11) / Post-Read-Inc (OP=10): 14b hdr + TA=Z0 + 16b RX
    // ------------------------------------------------------------------------
c45_read:
    csr_write 0x07, 0x00 // CSR_COND_PIN_SEL = 0 (uio[0] MDIO for TA[0] check)
    csr_write 0x11, 0x0E // 14-bit header ({ST=00, OP, PRTAD, DEVAD} in [31:18])
    shift_load, tx_pop, timer0 start periodic
wait_rhdr:
    branch_abs wait_rhdr if tx_frame_busy
    nop

    // 2-bit Turnaround TA = Z0 (OE=0 fixed input, MDC clocks 46..47)
    csr_write 0x31, 0x01 // Release MDIO to Hi-Z
    csr_write 0x11, 0x01 // Clock 46: TA[1] = Z
    shift_load, timer0 start periodic
wait_ta1:
    branch_abs wait_ta1 if tx_frame_busy
    nop

    // Clock 47: TA[0] = 0 driven by MMD PHY. Arm 17-bit rising-MDC RX so bit 0
    // captures TA[0] at the EXACT rising edge of Clock 47 (immune to RDATA[15]=1),
    // and clocks 48..63 capture RDATA[15:0] -> {1'b0, RDATA[15:0]} in RX FIFO!
    csr_write 0x13, 0x11 // 17-bit RX frame: {TA[0]=0, RDATA[15:0]}
    csr_write 0x12, 0x17 // ExtPin (MDC rising edge), MSB-first, auto-push
    shift_load, timer0 start periodic
wait_ta0:
    branch_abs wait_ta0 if tx_frame_busy
    nop
    csr_write 0x07, 0x08 // CSR_COND_PIN_SEL = 8 (rx_sampled_bit = TA[0] at MDC↑)
    nop
    branch_abs c45_noack if pin_high
    nop

    // Clocks 48..63: Finish capturing 16-bit RDATA MSB-first on rising MDC
    csr_write 0x11, 0x10
    shift_load, timer0 start periodic
wait_rdata:
    branch_abs wait_rdata if tx_frame_busy
    nop

    csr_write 0x12, 0x00
    csr_write 0x1F, 0x10 // Layer-1 status: 0x10 = C45_READ_OK
    irq_assert
    branch_abs poll_req always
    nop

c45_noack:
    csr_write 0x12, 0x00 // Abort RX so partial TA[0]=1 is never pushed
    csr_write 0x11, 0x10
    shift_load, timer0 start periodic
wait_noack:
    branch_abs wait_noack if tx_frame_busy
    nop
    csr_write 0x1F, 0x02 // Layer-1 status: 0x02 = C45_NO_ACK
    irq_assert
    branch_abs poll_req always
    nop
