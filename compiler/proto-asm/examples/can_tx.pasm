// ============================================================================
// File: compiler/proto-asm/examples/can_tx.pasm
// Description: Autonomous CAN 2.0B / ISO 11898-1 Transmitter Microcode Engine
// Architecture: SBB-08/09 Horizontal VLIW for proto_core (ISA 2.5)
// ============================================================================

.org 0

init:
    // Setup generic primitives for CAN TX:
    // CSR_TX_FRAME_LEN = 0 (32-bit words)
    csr_write 0x11, 0x00
    // CSR_TX_SHIFTER_CTRL = 0x41 (Timer 0 clocked, LSB first, chain mode)
    csr_write 0x10, 0x41
    // CSR_STUFFER_CONFIG = 0x95 (Stream mode, enable stuffer, N=5, CAN rule)
    csr_write 0x19, 0x95
    // CSR_CRC_POLY_B0:B1 = 0x4599 (CAN CRC-15 polynomial)
    csr_write 0x21, 0x99
    csr_write 0x22, 0x45
    // CSR_CRC_CONFIG = 0x4E (width 15, output reflected for MSB first)
    csr_write 0x20, 0x4E
    // CSR_CH0_OUT_SRC = 1 (TX serializer)
    csr_write 0x30, 0x01
    // CSR_CH0_OE_SRC = 3 (Open-drain: OE = !data, OUT = 0)
    csr_write 0x31, 0x03
    // CSR_IO_ARB_CTRL = 0x01 (Enable arbitration monitoring on channel 0)
    csr_write 0x3E, 0x01
    // CSR_COND_PIN_SEL = 5 (uio[5] RX monitor line)
    csr_write 0x07, 0x05
    nop

wait_tx_fifo:
    // Check bus-off state (signal 12)
    csr_write 0x07, 0x0C
    branch_abs bus_off_stay if pin_high
    nop
    csr_write 0x07, 0x05

    // Wait until host queues a frame in the TX FIFO
    branch_abs wait_tx_fifo if tx_fifo_empty
    nop

start_tx:
    // Word 0: Load first word, pop TX FIFO, reset CRC LFSR, start Timer 0, enable bit stuffing
    shift_load, tx_pop, crc_reset, timer0 start periodic, stuff_en
    nop

stream_words:
    // Wait until serializer is ready for chained word
    branch_abs stream_words if tx_frame_busy
    nop

    // Check if arbitration was lost during identifier field
    branch_abs arb_lost_handler if arb_lost
    nop

    // Switch bit monitor to bit error mode (mode 1 on channel 0: 0x09)
    csr_write 0x3E, 0x09

    // Check bit monitor error
    csr_write 0x07, 0x09
    branch_abs bit_err_handler if pin_high
    nop
    csr_write 0x07, 0x05

    // Check if next TX data word is present in FIFO
    branch_abs send_crc if tx_fifo_empty
    nop

    // Load next chained word
    shift_load, tx_pop, stuff_en
    branch_abs stream_words always
    nop

send_crc:
    // Set CSR_TX_FRAME_LEN = 15 (CRC-15)
    csr_write 0x11, 0x0F
    // Set CSR_TX_SHIFTER_CTRL = 0x51 (load source = CRC)
    csr_write 0x10, 0x51
    // Chained load of CRC word without FIFO pop
    shift_load, stuff_en
    nop

send_tail:
    // Wait for CRC word to be serialized
    branch_abs send_tail if tx_frame_busy
    nop

    // Restore CSR_TX_SHIFTER_CTRL = 0x41 (load source = FIFO)
    csr_write 0x10, 0x41
    // Set CSR_TX_FRAME_LEN = 10 (tail: CRC delimiter, ACK slot, ACK delimiter, 7 EOF bits)
    csr_write 0x11, 0x0A
    // Load tail word (recessive 1s) with stuffing disabled
    shift_load
    nop

wait_ack:
    // Wait for frame to finish
    branch_abs wait_ack if tx_frame_busy
    nop

    // Check ACK error (if bus was not pulled low during ACK slot)
    csr_write 0x07, 0x05
    branch_abs ack_err_handler if pin_high
    nop

tx_success:
    irq_assert
    branch_abs wait_tx_fifo always
    nop

arb_lost_handler:
    // Lost arbitration: core yields transmission and becomes receiver
    csr_write 0x3E, 0x00
    irq_assert
    branch_abs wait_tx_fifo always
    nop

bit_err_handler:
    csr_write 0x3E, 0x00
    branch_abs emit_tx_error always
    nop

ack_err_handler:
    branch_abs emit_tx_error always
    nop

emit_tx_error:
    // Check error-passive condition (signal 11)
    csr_write 0x07, 0x0B
    branch_abs tx_passive_flag if pin_high
    nop
    csr_write 0x07, 0x05

    // Error active: switch CH0 to pin latch and drive 6 dominant bits
    csr_write 0x30, 0x00
    csr_write 0x31, 0x00
    pin_oe 0x1, pin_out 0x0
    loop_load 5
tx_err_loop:
    pace_wait timer0, loop_decr tx_err_loop
    nop
    pin_oe 0x0, pin_out 0x1
    // Restore CH0 to TX serializer / open-drain
    csr_write 0x30, 0x01
    csr_write 0x31, 0x03
    irq_assert
    branch_abs wait_tx_fifo always
    nop

tx_passive_flag:
    csr_write 0x07, 0x05
    loop_load 5
tx_pass_loop:
    pace_wait timer0, loop_decr tx_pass_loop
    nop
    irq_assert
    branch_abs wait_tx_fifo always
    nop

bus_off_stay:
    branch_abs wait_tx_fifo always
    nop
