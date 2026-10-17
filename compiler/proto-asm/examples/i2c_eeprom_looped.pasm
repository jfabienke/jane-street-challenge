// ============================================================================
// File: compiler/proto-asm/examples/i2c_eeprom_looped.pasm
// Description: Autonomous Open-Drain I2C Master Engine using Hardware Loops
//              and Serializer Shifting (ISA 2.5 Compaction Test for F5)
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

    // Transmit 7 bytes: each byte uses shift_load + loop_load 8 bit loop
    // Byte 1: Device Address 0xA0
    shift_load, tx_pop
    loop_load 8
bit_loop1:
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2, shift left 1, loop_decr bit_loop1
    nop
    // ACK
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2

    // Byte 2: Word Address MSB 0x00
    shift_load, tx_pop
    loop_load 8
bit_loop2:
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2, shift left 1, loop_decr bit_loop2
    nop
    // ACK
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2

    // Byte 3: Word Address LSB 0x10
    shift_load, tx_pop
    loop_load 8
bit_loop3:
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2, shift left 1, loop_decr bit_loop3
    nop
    // ACK
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2

    // Byte 4: Data Byte 0 (0xDE)
    shift_load, tx_pop
    loop_load 8
bit_loop4:
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2, shift left 1, loop_decr bit_loop4
    nop
    // ACK
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2

    // Byte 5: Data Byte 1 (0xAD)
    shift_load, tx_pop
    loop_load 8
bit_loop5:
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2, shift left 1, loop_decr bit_loop5
    nop
    // ACK
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2

    // Byte 6: Data Byte 2 (0xBE)
    shift_load, tx_pop
    loop_load 8
bit_loop6:
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2, shift left 1, loop_decr bit_loop6
    nop
    // ACK
    pace_wait timer0, pin_out 0x4
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2

    // Byte 7: Data Byte 3 (0xEF)
    shift_load, tx_pop
    loop_load 8
bit_loop7:
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2, shift left 1, loop_decr bit_loop7
    nop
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

poll_done:
    branch_abs poll_done always
    nop
