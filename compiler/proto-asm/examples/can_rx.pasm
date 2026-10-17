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
    csr_write 0x13, 0x52
    // CSR_RX_FRAME_LEN = 0 (32-bit words)
    csr_write 0x14, 0x00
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
    // Float pad (recessive): OE=0, OUT=1
    pin_oe 0x0, pin_out 0x1
    // CSR_COND_PIN_SEL = 5 (uio[5] RX line)
    csr_write 0x07, 0x05
    nop

wait_sof:
    // Check bus-off state (signal 12)
    csr_write 0x07, 0x0C
    branch_abs bus_off_loop if pin_high
    nop
    csr_write 0x07, 0x05

    // Wait for dominant edge (SOF: pin_low on uio[5])
    wait until pin_low
    // Reset CRC LFSR at Start-of-Frame, start Timer 1
    crc_reset, timer1 start periodic
    nop

frame_rx:
    // Destuffing and deserializing active autonomously in hardware.
    // Wait for end of frame (rx_frame_done from SBB-01 or EOF detection)
    wait until rx_frame_done
    nop

    // Check stuff violation
    branch_abs stuff_err_handler if stuff_err
    nop

    // Check CRC residue match: if valid, branch to good_frame
    branch_abs good_frame if crc_valid
    nop

crc_err_handler:
    // Flag CRC error in status (0x02)
    csr_write 0x1B, 0x02
    branch_abs emit_error_flag always
    nop

good_frame:
    // Drive dominant ACK slot for 1 bit time
    pace_wait timer1, pin_oe 0x1, pin_out 0x0
    // Release pad to recessive for ACK delimiter
    pace_wait timer1, pin_oe 0x0, pin_out 0x1

    // Update status: FRAME_OK (0x10)
    csr_write 0x1B, 0x10
    // Push tagged status word to Layer 1 RX FIFO
    csr_write 0x1F, 0x00
    // Assert interrupt to notify host firmware
    irq_assert
    branch_abs wait_sof always
    nop

stuff_err_handler:
    // Flag stuff error in status (0x01)
    csr_write 0x1B, 0x01
    branch_abs emit_error_flag always
    nop

emit_error_flag:
    // Check error-passive condition (signal 11)
    csr_write 0x07, 0x0B
    branch_abs passive_flag if pin_high
    nop

active_flag:
    // Error active: drive 6 dominant bits
    pin_oe 0x1, pin_out 0x0
    loop_load 6
err_loop:
    pace_wait timer1, loop_decr err_loop
    nop
    // Release pad
    pin_oe 0x0, pin_out 0x1
    branch_abs wait_recovery always
    nop

passive_flag:
    // Error passive: wait 6 recessive bit times without driving
    loop_load 6
pass_loop:
    pace_wait timer1, loop_decr pass_loop
    nop

wait_recovery:
    // Wait for 11 recessive bits (error delimiter + intermission)
    loop_load 11
recov_loop:
    pace_wait timer1, loop_decr recov_loop
    nop
    // Push error status word
    csr_write 0x1F, 0x80
    irq_assert
    branch_abs wait_sof always
    nop

bus_off_loop:
    // While bus-off is active, keep pad released and loop
    pin_oe 0x0, pin_out 0x1
    branch_abs wait_sof always
    nop
