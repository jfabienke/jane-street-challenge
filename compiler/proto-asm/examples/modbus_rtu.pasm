// ============================================================================
// File: compiler/proto-asm/examples/modbus_rtu.pasm
// Description: Modbus RTU RS-485 Transceiver with Hardware CRC-16-IBM (0x8005)
//              Post-Freeze Wave 2B Protocol (#27) — Zero RTL Edits (Gate G1)
//              - CH0 -> uio[0] RS-485 TXD (8N1 UART, 10-bit LSB-first)
//              - CH1 -> uio[1] RS-485 DE  (Driver Enable: HIGH during TX frame,
//                                          dropped LOW before 3.5-char silence)
//              - uio[5] RS-485 RXD (8N1 auto-arm + framing check + hardware
//                CRC-16-IBM auto-step on data bits ONLY, poly=0x8005/0xA001!)
//              - RX Frame Delimiting:
//                  * Collects consecutive 8N1 bytes (each pushed to RX FIFO &
//                    stepped into hardware CRC-16-IBM LFSR)
//                  * Detects >= 3.5-character silent inter-frame delimiter
//                    (35 bit times without new start bit)
//                  * Checks hardware crc_valid (zero-residue == 0x0000):
//                      0x10 = MODBUS_RX_OK (crc_valid=1)
//                      0x02 = MODBUS_CRC_ERR (crc_valid=0)
// ============================================================================

.org 0

init:
    pin_oe 0x2           // Pre-set CH1 (RS-485 DE) = 0 (receive mode)
    csr_write 0x10, 0x01 // CSR_TX_SHIFTER_CTRL = Timer0, LSB-first
    csr_write 0x11, 0x0A // CSR_TX_FRAME_LEN = 10 bits (8N1: {1'b1, data, 1'b0})
    csr_write 0x13, 0x0A // CSR_RX_FRAME_LEN = 10 bits (8N1 with stop check)
    csr_write 0x15, 0x05 // CSR_DESER_IN_PIN = uio[5] (RS-485 RXD)
    csr_write 0x07, 0x05 // CSR_COND_PIN_SEL = 5 (uio[5] RXD start-bit detect)
    csr_write 0x38, 0x00 // CH0 -> uio[0] TXD
    csr_write 0x39, 0x01 // CH1 -> uio[1] RS-485 DE
    csr_write 0x30, 0x01 // CH0 = tx_serial_out (idle HIGH)
    csr_write 0x31, 0x04 // CH0 OE = fixed output
    csr_write 0x32, 0x00 // CH1 = pin_latch (DE)
    csr_write 0x33, 0x04 // CH1 OE = fixed output (DE starts LOW)
    csr_write 0x12, 0x6A // CSR_RX_SHIFTER_CTRL = rx_crc_step(6)=1, framing(5)=1, auto_arm(3)=1, Timer1(10)
    crc_reset

idle_poll:
    // Priority 1: First byte of incoming Modbus RTU response received
    branch_abs rx_frame if rx_frame_done
    nop
    // Priority 2: Host queued Modbus RTU request frame in TX FIFO
    branch_abs idle_poll if tx_fifo_empty
    nop

tx_frame:
    // Assert RS-485 Driver Enable (DE = 1) and transmit all queued RTU bytes
    csr_write 0x12, 0x00
    pin_oe 0x2, pin_out 0x2 // DE = 1
tx_next_byte:
    shift_load, tx_pop, timer0 start periodic
wait_tx_byte:
    branch_abs wait_tx_byte if tx_frame_busy
    nop
    branch_abs tx_end if tx_fifo_empty
    nop
    branch_abs tx_next_byte always
    nop

tx_end:
    // Drop RS-485 DE = 0 immediately for bus turnaround + enforce 3.5-char silence
    pin_oe 0x2           // DE = 0
    loop_load 34         // 35 bit times = 3.5 characters (Modbus RTU T3.5)
tx_t35:
    pace_wait timer0
    loop_decr_branch tx_t35
    nop
    csr_write 0x1F, 0x11 // Layer-1 status: 0x11 = MODBUS_TX_DONE
    irq_assert
    crc_reset            // Fresh CRC-16-IBM seed 0xFFFF for slave response
    csr_write 0x12, 0x6A // Re-arm 8N1 RX + hardware CRC-16 auto-step
    branch_abs idle_poll always
    nop

rx_frame:
    // Push newly arrived byte & monitor for next byte OR 3.5-char silence (T3.5)
    rx_push
    timer0 start periodic
    loop_load 34         // Wait up to 35 bit times (T3.5) for next byte
rx_t35_wait:
    pace_wait timer0     // Check once per bit time (never misses a tick!)
    branch_abs rx_frame if rx_frame_done
    nop
    loop_decr_branch rx_t35_wait
    nop

    // 3.5-char silent delimiter elapsed -> validate hardware CRC-16-IBM residue!
    branch_abs rx_ok if crc_valid
    nop
    csr_write 0x1F, 0x02 // Layer-1 status: 0x02 = MODBUS_CRC_ERR
    branch_abs rx_done always
    nop
rx_ok:
    csr_write 0x1F, 0x10 // Layer-1 status: 0x10 = MODBUS_RX_OK
rx_done:
    irq_assert
    crc_reset            // Re-seed 0xFFFF for next Modbus RTU frame
    branch_abs idle_poll always
    nop
