// ============================================================================
// File: compiler/proto-asm/examples/i2c_eeprom.pasm
// Description: Autonomous Open-Drain I2C Master Engine (SBB-08 VLIW)
// Target: 24LC64 / 24C02 I2C EEPROM (Address 0x50)
//
// SBB-04 Pinout & Configuration (Open Drain on SCL & SDA):
//   CH1 -> uio[2] : SCL (OUT_SRC 0 = Pin Latch, OE_SRC 3 = Open Drain)
//   CH2 -> uio[3] : SDA (OUT_SRC 0 = Pin Latch, OE_SRC 3 = Open Drain)
//   uio[3]        : RX Deserializer (DESER_IN_PIN = 3, SHIFT_CLK_PIN = 2)
//   CSR_TIMER0_RELOAD_LO = 135 (100 kHz @ 27 MHz; 8 cycles in fast sim)
//
// Pin Commands (pair {PIN_OE, PIN_OUT} in SBB-04):
//   SCL Drive 0: pin_oe 0x2
//   SCL Float 1: pin_out 0x2
//   SDA Drive 0: pin_oe 0x4
//   SDA Float 1: pin_out 0x4
//   Both Float 1: pin_out 0x6
//   Both Drive 0: pin_oe 0x6
// ============================================================================

.org 0

start_bus:
    // Ensure Timer 0 is running periodic for pace_wait
    timer0 start periodic

    // Bus Idle: SCL and SDA both float high (pulled up externally)
    pace_wait timer0, pin_out 0x6

    // ========================================================================
    // START Condition: SDA pulled Low while SCL is High
    // ========================================================================
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_oe 0x2

    // ========================================================================
    // Byte 1: Device Address 0x50 + Write (0xA0 = 1010_0000b)
    // ========================================================================
    // Bit 7 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 6 = 0
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 5 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 4 = 0
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 3 = 0
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 2 = 0
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 1 = 0
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 0 = 0 (Write)
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // ACK: Release SDA, pulse SCL
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2

    // ========================================================================
    // Byte 2: Word Address MSB (0x00 = 0000_0000b)
    // ========================================================================
    // Bit 7..0 = 0
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // ACK
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2

    // ========================================================================
    // Byte 3: Word Address LSB (0x10 = 0001_0000b)
    // ========================================================================
    // Bit 7..5 = 0
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 4 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 3..0 = 0
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // ACK
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2

    // ========================================================================
    // Byte 4: Data Byte 0 (0xDE = 1101_1110b)
    // ========================================================================
    // Bit 7 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 6 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 5 = 0
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 4 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 3 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 2 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 1 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 0 = 0
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // ACK
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2

    // ========================================================================
    // Byte 5: Data Byte 1 (0xAD = 1010_1101b)
    // ========================================================================
    // Bit 7 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 6 = 0
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 5 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 4 = 0
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 3 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 2 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 1 = 0
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 0 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // ACK
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2

    // ========================================================================
    // Byte 6: Data Byte 2 (0xBE = 1011_1110b)
    // ========================================================================
    // Bit 7 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 6 = 0
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 5 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 4 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 3 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 2 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 1 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 0 = 0
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // ACK
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2

    // ========================================================================
    // Byte 7: Data Byte 3 (0xEF = 1110_1111b)
    // ========================================================================
    // Bit 7 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 6 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 5 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 4 = 0
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 3 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 2 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 1 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // Bit 0 = 1
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    // ACK
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2

    // ========================================================================
    // STOP Condition: SDA rises while SCL is High
    // ========================================================================
    pace_wait timer0, pin_oe 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_out 0x4

    // Return to poll / hold bus idle
poll_done:
    branch_abs poll_done always
    nop
