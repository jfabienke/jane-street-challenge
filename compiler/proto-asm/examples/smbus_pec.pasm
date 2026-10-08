// ============================================================================
// File: compiler/proto-asm/examples/smbus_pec.pasm
// Description: SMBus / PMBus Write Byte Transaction with Packet Error Checking (PEC)
// Target: PMBus Power Controller / Smart Battery (Slave Address 0x5A)
// Command: 0x21 (VOUT_MARGIN_HIGH), Data: 0x5A, PEC: 0x7B (CRC-8 x8+x2+x+1)
// Features: Hardware CRC-8 in-flight zero-residue verification on SDA, ACK verification with NACK trap.
// ============================================================================

.org 0

// Note on CRC seed: SMBus specifies initial seed 0x00. Microcode asserts crc_reset
// on entry (bundled with the first pace_wait) to reset the SBB-01 CRC engine to seed 0x00.
start_bus:
    timer0 start periodic
    pace_wait timer0, pin_out 0x6, crc_reset

    // START Condition: SDA pulled Low while SCL is High
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_oe 0x2

    // Byte 1: Slave Address 0x5A + Write (0xB4) (0xB4 = 10110100b)
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    // ACK: Release SDA, pulse SCL, branch to nack_trap if SDA is high
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    branch_abs nack_trap if pin_high
    nop
    pace_wait timer0, pin_oe 0x2

    // Byte 2: Command Code 0x21 (VOUT_MARGIN_HIGH) (0x21 = 00100001b)
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    // ACK: Release SDA, pulse SCL, branch to nack_trap if SDA is high
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    branch_abs nack_trap if pin_high
    nop
    pace_wait timer0, pin_oe 0x2

    // Byte 3: Data Byte 0x5A (Margin +5%) (0x5A = 01011010b)
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    // ACK: Release SDA, pulse SCL, branch to nack_trap if SDA is high
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    branch_abs nack_trap if pin_high
    nop
    pace_wait timer0, pin_oe 0x2

    // Byte 4: SMBus PEC Byte 0x7B (verified via SBB-01 CRC-8 zero-residue check) (0x7B = 01111011b)
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2, crc_en
    pace_wait timer0, pin_oe 0x2
    // ACK: Release SDA, pulse SCL, branch to nack_trap if SDA is high
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    branch_abs nack_trap if pin_high
    nop
    pace_wait timer0, pin_oe 0x2

    // Verify CRC-8 PEC residue is 0x00
    branch_abs stop_bus if crc_valid
    nop
    trap always // Trap if PEC residue is not 0x00!
    nop

stop_bus:
    // STOP Condition: SDA rises while SCL is High
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_out 0x4

poll_done:
    branch_abs poll_done always
    nop

nack_trap:
    trap always
    nop
