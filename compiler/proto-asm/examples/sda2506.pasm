// ============================================================================
// File: compiler/proto-asm/examples/sda2506.pasm
// Description: Siemens SDA 2506-5 Serial 1-Kbit EEPROM Master
//              Held-Out Sealed Draw Protocol #2 (drand 6692565) — Zero RTL Edits
//              - CH0 -> uio[0] DATA (TX serializer, LSB-first, 16-bit cmd word)
//              - CH3 -> uio[0] idle-LOW fallback (DATA=0 during CE# write strobe)
//              - CH1 -> uio[1] CLK  (SBB-04 spi_sck, CPOL=0, CPHA=0)
//              - CH2 -> uio[2] CE#  (pin_latch: HIGH for command shift, LOW strobe
//                                    with DATA=0 commits EEPROM Write)
//              - Host queues 16-bit LSB-first word:
//                  {16'h0, CB(1), Addr[6:0], Data[7:0]}
//              - Decoded by independent sigrok-cli decoder: sda2506
// ============================================================================

.org 0

init:
    pin_oe 0xC, pin_out 0x4 // CH2 (CE#) = 1 (command mode), CH3 (DATA fallback) = 0
    csr_write 0x10, 0x01    // CSR_TX_SHIFTER_CTRL = Timer0, LSB-first
    csr_write 0x11, 0x10    // CSR_TX_FRAME_LEN = 16 bits (8b data + 7b addr + 1b CB)
    csr_write 0x38, 0x00    // CH0 -> uio[0] DATA
    csr_write 0x39, 0x01    // CH1 -> uio[1] CLK
    csr_write 0x3A, 0x02    // CH2 -> uio[2] CE#
    csr_write 0x3B, 0x00    // CH3 -> uio[0] idle-LOW fallback
    csr_write 0x30, 0x01    // CH0 = tx_serial_out
    csr_write 0x31, 0x01    // CH0 OE = Hi-Z while idle (CH3 holds DATA=0)
    csr_write 0x32, 0x05    // CH1 = spi_sck (CPOL=0, CPHA=0)
    csr_write 0x33, 0x04    // CH1 OE = fixed output
    csr_write 0x34, 0x00    // CH2 = pin_latch (CE#)
    csr_write 0x35, 0x04    // CH2 OE = fixed output
    csr_write 0x36, 0x00    // CH3 = pin_latch (0)
    csr_write 0x37, 0x04    // CH3 OE = fixed output (push-pull LOW when CH0 idle)

poll_cmd:
    branch_abs poll_cmd if tx_fifo_empty
    nop

    // Shift 16 command bits LSB-first while CE# = 1
    csr_write 0x31, 0x02    // CH0 OE = tx_frame_busy
    shift_load, tx_pop, timer0 start periodic
wait_cmd:
    branch_abs wait_cmd if tx_frame_busy
    nop
    csr_write 0x31, 0x01    // Park CH0 (CH3 holds DATA = 0 -> selects Write)

    // Assert CE# LOW write strobe for 4 bit periods, then release CE# HIGH
    pace_wait timer0
    pin_oe 0xC              // CE# = 0, DATA = 0
    loop_load 3
ce_strobe:
    pace_wait timer0
    loop_decr_branch ce_strobe
    nop
    pin_oe 0xC, pin_out 0x4 // CE# = 1 (commit write)
    pace_wait timer0

    csr_write 0x1F, 0x10    // Layer-1 status: 0x10 = SDA2506_WRITE_DONE
    irq_assert
    branch_abs poll_cmd always
    nop
