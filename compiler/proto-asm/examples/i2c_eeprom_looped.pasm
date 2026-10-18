// ============================================================================
// File: compiler/proto-asm/examples/i2c_eeprom_looped.pasm
// Description: Autonomous Open-Drain I2C Master Engine using Hardware Loops
//              and Serializer Shifting (ISA 2.5 Compaction Test for F5)
// Target: 24LC64 / 24C02 I2C EEPROM (Address 0x50)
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

    // Route Channel 2 (SDA) to TX Serializer (CSR_CH2_OUT_SRC = 0x01)
    csr_write 0x34, 0x01

    // ========================================================================
    // Transmit 7 bytes: Device Addr (0xA0), Addr MSB (0x00), Addr LSB (0x10),
    // and 4 data bytes (0xDE, 0xAD, 0xBE, 0xEF).
    // Each word in TX FIFO is {byte, 24'hFFFFFF}.
    // ========================================================================

    // Byte 1: Device Address (0xA0)
wait_tx1:
    branch_abs wait_tx1 if tx_fifo_empty
    nop
    shift_load left, tx_pop
    loop_load 7
bit_loop1:
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, shift left 1, loop_decr bit_loop1
    nop
    // 9th Clock: Slave ACK
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2

    // Byte 2: Word Address MSB (0x00)
wait_tx2:
    branch_abs wait_tx2 if tx_fifo_empty
    nop
    shift_load left, tx_pop
    loop_load 7
bit_loop2:
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, shift left 1, loop_decr bit_loop2
    nop
    // 9th Clock: Slave ACK
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2

    // Byte 3: Word Address LSB (0x10)
wait_tx3:
    branch_abs wait_tx3 if tx_fifo_empty
    nop
    shift_load left, tx_pop
    loop_load 7
bit_loop3:
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, shift left 1, loop_decr bit_loop3
    nop
    // 9th Clock: Slave ACK
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2

    // Byte 4: Data Byte 0 (0xDE)
wait_tx4:
    branch_abs wait_tx4 if tx_fifo_empty
    nop
    shift_load left, tx_pop
    loop_load 7
bit_loop4:
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, shift left 1, loop_decr bit_loop4
    nop
    // 9th Clock: Slave ACK
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2

    // Byte 5: Data Byte 1 (0xAD)
wait_tx5:
    branch_abs wait_tx5 if tx_fifo_empty
    nop
    shift_load left, tx_pop
    loop_load 7
bit_loop5:
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, shift left 1, loop_decr bit_loop5
    nop
    // 9th Clock: Slave ACK
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2

    // Byte 6: Data Byte 2 (0xBE)
wait_tx6:
    branch_abs wait_tx6 if tx_fifo_empty
    nop
    shift_load left, tx_pop
    loop_load 7
bit_loop6:
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, shift left 1, loop_decr bit_loop6
    nop
    // 9th Clock: Slave ACK
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2

    // Byte 7: Data Byte 3 (0xEF)
wait_tx7:
    branch_abs wait_tx7 if tx_fifo_empty
    nop
    shift_load left, tx_pop
    loop_load 7
bit_loop7:
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2
    pace_wait timer0, shift left 1, loop_decr bit_loop7
    nop
    // 9th Clock: Slave ACK
    pace_wait timer0, pin_out 0x2
    pace_wait timer0, pin_oe 0x2

    // ========================================================================
    // STOP Condition: SDA rises while SCL is High
    // ========================================================================
    // Route Channel 2 (SDA) back to Pin Latch (CSR_CH2_OUT_SRC = 0x00)
    csr_write 0x34, 0x00
    pace_wait timer0, pin_oe 0x4      // Ensure SDA is pulled Low while SCL is Low
    pace_wait timer0, pin_out 0x2      // SCL rises to High (SDA is Low)
    pace_wait timer0, pin_out 0x4      // SDA rises to High while SCL is High (STOP!)

poll_done:
    branch_abs poll_done always
    nop
