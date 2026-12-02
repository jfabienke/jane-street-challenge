// ============================================================================
// File: compiler/proto-asm/examples/microwire.pasm
// Description: National Microwire (93C46 EEPROM) 3-Wire Half-Duplex Master
//              Held-Out Sealed Draw Protocol #8 (drand 6692565) — Zero RTL Edits
//              - CH0 -> uio[0] SI (tx_serial_out, MSB-first 9-bit command)
//              - CH3 -> uio[0] SI idle-LOW fallback (SI=0 when idle & during RX)
//              - CH1 -> uio[1] SK (SBB-04 spi_sck, CPOL=0, CPHA=0)
//              - CH2 -> uio[2] CS (pin_latch, ACTIVE-HIGH!)
//              - uio[3]        SO (RX deserializer sampled on FALLING SK)
//              - Host queues 9-bit 93C46 READ command left-aligned in [31:23]:
//                  {Start(1), Opcode(2'b10), Addr[5:0], 23'h0}
//                Master shifts 9-bit command on SI, then clocks 16 SK cycles
//                to capture the 16-bit EEPROM word on SO into RX FIFO!
//              - Decoded by independent sigrok-cli decoder: microwire
// ============================================================================

.org 0

init:
    pin_oe 0xC           // CH2 (CS) = 0 (deselected), CH3 (SI fallback) = 0
    csr_write 0x10, 0x05 // CSR_TX_SHIFTER_CTRL = Timer0, MSB-first
    csr_write 0x14, 0x09 // CSR_SHIFT_CLK_PIN = uio[1] FALLING edge (bit3=1, pin=1)
    csr_write 0x15, 0x03 // CSR_DESER_IN_PIN  = uio[3] (SO)
    csr_write 0x38, 0x00 // CH0 -> uio[0] SI
    csr_write 0x39, 0x01 // CH1 -> uio[1] SK
    csr_write 0x3A, 0x02 // CH2 -> uio[2] CS (active-high)
    csr_write 0x3B, 0x00 // CH3 -> uio[0] SI idle-LOW fallback
    csr_write 0x30, 0x01 // CH0 = tx_serial_out
    csr_write 0x31, 0x01 // CH0 OE = Hi-Z while idle (CH3 holds SI=0)
    csr_write 0x32, 0x05 // CH1 = spi_sck (CPOL=0, CPHA=0)
    csr_write 0x33, 0x04 // CH1 OE = fixed output
    csr_write 0x34, 0x00 // CH2 = pin_latch (CS, active-high)
    csr_write 0x35, 0x04 // CH2 OE = fixed output
    csr_write 0x36, 0x00 // CH3 = pin_latch (0)
    csr_write 0x37, 0x04 // CH3 OE = fixed output (holds SI=0 when CH0 parked)

poll_mw:
    branch_abs poll_mw if tx_fifo_empty
    nop

    // Assert active-HIGH CS = 1
    pin_oe 0xC, pin_out 0x4
    csr_write 0x12, 0x00 // Gate RX during 9-bit command TX

    // Phase 1: Transmit 9-bit Microwire command ({SB=1, OP[1:0], ADDR[5:0]})
    csr_write 0x11, 0x09 // 9 bits MSB-first
    csr_write 0x31, 0x02 // CH0 OE = tx_frame_busy
    shift_load, tx_pop, timer0 start periodic
wait_cmd:
    branch_abs wait_cmd if tx_frame_busy
    nop
    csr_write 0x31, 0x01 // Park CH0 (CH3 holds SI = 0 during data read)

    // Phase 2: Clock 16 SK cycles while capturing 16-bit SO data on falling SK
    csr_write 0x11, 0x10 // 16 SK cycles
    csr_write 0x13, 0x10 // 16-bit RX word
    csr_write 0x12, 0x17 // ExtPin (falling SK), MSB-first, auto-push RX FIFO
    shift_load, timer0 start periodic
wait_rx:
    branch_abs wait_rx if tx_frame_busy
    nop
    nop
    nop

    // Disable RX, deassert active-HIGH CS = 0, notify host
    csr_write 0x12, 0x00
    pin_oe 0xC           // CS = 0, SI = 0
    csr_write 0x1F, 0x10 // Layer-1 status: 0x10 = MICROWIRE_READ_DONE
    irq_assert
    branch_abs poll_mw always
    nop
