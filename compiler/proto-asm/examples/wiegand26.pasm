// ============================================================================
// File: compiler/proto-asm/examples/wiegand26.pasm
// Description: SIA Wiegand 26-Bit Access Control / RFID Dual-Line Transmitter
//              Post-Freeze Wave 3B Protocol (#33) — Zero RTL Edits (Gate G1)
//              - CH0 -> uio[0] DATA0 (active-low 1T pulse for bit 0, idle HIGH)
//              - CH1 -> uio[1] DATA1 (active-low 1T pulse for bit 1, idle HIGH)
//              - Mutually exclusive: D0 and D1 are NEVER simultaneously LOW!
//              - Uses SBB-01 1-bit Galois LFSR (poly=1, seed=0, expect=1) to
//                internally read tx_serial_out via crc_valid (zero external pins!)
//              - Host queues 1 word: {EvenPar_hi12, Facility[7:0], CardID[15:0],
//                                     OddPar_lo12, 6'h0} (26 bits MSB-first)
// ============================================================================

.org 0

init:
    pin_oe 0x3, pin_out 0x3 // Drive D0=1 and D1=1 (idle HIGH, mutually exclusive)
    csr_write 0x10, 0x04    // CSR_TX_SHIFTER_CTRL = Microcode clock, MSB-first
    csr_write 0x20, 0x00    // 1-bit Galois LFSR used as internal tx_serial_out tap
    csr_write 0x21, 0x01    // poly = 1
    csr_write 0x25, 0x00    // seed = 0
    csr_write 0x29, 0x01    // expect = 1 -> crc_valid == tx_serial_out!
    csr_write 0x38, 0x00    // CH0 -> uio[0] DATA0
    csr_write 0x39, 0x01    // CH1 -> uio[1] DATA1
    csr_write 0x30, 0x00    // CH0 = pin_latch
    csr_write 0x31, 0x04    // CH0 OE = fixed output
    csr_write 0x32, 0x00    // CH1 = pin_latch
    csr_write 0x33, 0x04    // CH1 OE = fixed output

poll_tx:
    branch_abs poll_tx if tx_fifo_empty
    nop

    // Load 26-bit Wiegand word in [31:6] (sets tx_frame_busy=1, tx_serial_out=bit 25)
    shift_load left, tx_pop, timer0 start periodic
    loop_load 25            // 26 bits (0..25)

bit_loop:
    // Tap current MSB (tx_serial_out) cleanly into crc_valid via 1-bit LFSR
    crc_reset
    crc_en                  // crc_reg <= 0 ^ tx_serial_out
    nop
    branch_abs pulse_d1 if crc_valid
    nop

pulse_d0:
    // Bit 0: pull DATA0 (CH0) LOW for exact 1T, keep DATA1 (CH1) HIGH
    pin_oe 0x3, pin_out 0x2, timer0 start periodic
    pace_wait timer0
    branch_abs inter_bit always
    nop

pulse_d1:
    // Bit 1: pull DATA1 (CH1) LOW for exact 1T, keep DATA0 (CH0) HIGH
    pin_oe 0x3, pin_out 0x1, timer0 start periodic
    pace_wait timer0

inter_bit:
    // Release both lines HIGH for 7T inter-pulse interval & advance shift reg
    pin_oe 0x3, pin_out 0x3
    shift_left 0
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0

    loop_decr_branch bit_loop
    nop

    csr_write 0x1F, 0x10    // Layer-1 status: 0x10 = WIEGAND26_TX_DONE
    irq_assert
    branch_abs poll_tx always
    nop
