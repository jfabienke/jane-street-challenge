// ============================================================================
// File: compiler/proto-asm/examples/can_rx.pasm
// Description: Autonomous CAN 2.0B / ISO 11898-1 Receiver Microcode Engine
// Architecture: SBB-08/09 Horizontal VLIW for proto_core (ISA 2.5)
// ============================================================================

.org 0

init:
    // CSR_STUFFER_CONFIG = 0x95 (Stream mode, enable stuffer/destuffer, N=5, CAN rule)
    csr_write 0x19, 0x95
    // CSR_DESER_IN_PIN = 5 (uio[5] RX)
    csr_write 0x15, 0x05
    // CSR_RX_SHIFTER_CTRL = 0x52 (Timer 1 clocked, auto-push, LSB first, RX CRC step)
    csr_write 0x12, 0x52
    // CSR_RX_FRAME_LEN = 0 (32-bit words)
    csr_write 0x13, 0x00
    // CSR_CRC_POLY_B0:B1 = 0x4599 (CAN CRC-15 polynomial)
    csr_write 0x21, 0x99
    csr_write 0x22, 0x45
    // CSR_CRC_CONFIG = 0x4E (width 15, output reflected for MSB first)
    csr_write 0x20, 0x4E
    // CSR_TIMER_RESYNC = 0x01 (falling edge resync on RX pin uio[5])
    csr_write 0x47, 0x01
    // CSR_CH0_OUT_SRC = 0 (pin latch)
    csr_write 0x30, 0x00
    // CSR_CH0_OE_SRC = 0 (pin latch)
    csr_write 0x31, 0x00
    // CSR_TRAP_VECTOR = stuff_err_handler (PC 51)
    csr_write 0x06, 51
    // Float pad (recessive): OE=0, OUT=1
    pin_oe 0x0, pin_out 0x1
    // CSR_COND_PIN_SEL = 5 (uio[5] RX line)
    csr_write 0x07, 0x05
    nop

wait_sof:
    // Float pad (recessive): OE=0, OUT=1
    pin_oe 0x0, pin_out 0x1
    // Check bus-off state (signal 12)
    csr_write 0x07, 0x0C
    branch_abs bus_off_loop if pin_high
    nop
    csr_write 0x07, 0x05

    // Wait for dominant edge (SOF: pin_low on uio[5])
    wait until pin_low
    // Reset CRC LFSR at Start-of-Frame (Timer 1 is auto-armed by hardware SOF sync)
    crc_reset
    nop

frame_rx:
    // Wait for first 32 bits (Word 0) to be deserialized into FIFO
    wait until rx_frame_done
    nop

    // Wait for remaining 18 bits of payload and CRC (bits 32..49)
    loop_load 17
wait_data:
    pace_wait timer1, loop_decr wait_data
    nop

    // Check CRC valid immediately at the end of CRC field (after bit 49)
    branch_abs good_frame if crc_valid
    nop
    branch_abs emit_crc_error always
    nop

good_frame:
    // Bit 50: Wait for CRC delimiter
    pace_wait timer1
    // Bit 51: Drive dominant ACK slot for 1 bit time
    pin_oe 0x1, pin_out 0x0
    pace_wait timer1
    // Bit 52: Release pad to recessive for ACK delimiter
    pin_oe 0x0, pin_out 0x1
    pace_wait timer1

    // Wait 6 bit times for EOF bits 1..6
    loop_load 5
wait_eof:
    pace_wait timer1, loop_decr wait_eof
    nop

    // Check EOF bit 7 for overload condition
    pace_wait timer1
    branch_abs emit_overload_flag if pin_low
    nop

    // Check Intermission bit 1 for overload condition
    pace_wait timer1
    branch_abs emit_overload_flag if pin_low
    nop

    // Check Intermission bit 2 for overload condition
    pace_wait timer1
    branch_abs emit_overload_flag if pin_low
    nop

    // Assert interrupt to notify host firmware
    irq_assert
    branch_abs wait_sof always
    nop

stuff_err_handler:
    branch_abs emit_error_flag always
    nop

emit_crc_error:
    // CRC error: wait for CRC delimiter (recessive), then emit error flag
    pace_wait timer1

emit_error_flag:
    // Check error-passive condition (signal 11)
    csr_write 0x07, 0x0B
    branch_abs passive_flag if pin_high
    nop
    csr_write 0x07, 0x05

active_flag:
    // Point trap vector to trap_in_err so 6th bit trap releases pad
    csr_write 0x06, 66
    // Error active: drive 6 dominant bits
    pin_oe 0x1, pin_out 0x0
    loop_load 5
err_loop:
    pace_wait timer1, loop_decr err_loop
    nop
    // Release pad
    pin_oe 0x0, pin_out 0x1
    branch_abs wait_recovery always
    nop

trap_in_err:
    pin_oe 0x0, pin_out 0x1
    branch_abs wait_recovery always
    nop

passive_flag:
    // Error passive: wait 6 recessive bit times without driving
    csr_write 0x07, 0x05
    pin_oe 0x0, pin_out 0x1
    loop_load 5
pass_loop:
    pace_wait timer1, loop_decr pass_loop
    nop

wait_recovery:
    // Re-arm trap vector for normal reception
    csr_write 0x06, 51
    pin_oe 0x0, pin_out 0x1
    // Wait for 11 recessive bits (error delimiter + intermission)
    loop_load 10
recov_loop:
    pace_wait timer1, loop_decr recov_loop
    nop
    irq_assert
    branch_abs wait_sof always
    nop

emit_overload_flag:
    pin_oe 0x1, pin_out 0x0
    loop_load 5
ovl_loop:
    pace_wait timer1, loop_decr ovl_loop
    nop
    pin_oe 0x0, pin_out 0x1
    branch_abs wait_sof always
    nop

bus_off_loop:
    // While bus-off is active, keep pad released and loop
    pin_oe 0x0, pin_out 0x1
    branch_abs wait_sof always
    nop
