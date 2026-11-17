// ============================================================================
// File: compiler/proto-asm/examples/can.pasm
// Description: Unified Autonomous CAN 2.0A/2.0B (ISO 11898-1) Transceiver Node
//              Single microcode image (254 words <= 256) supporting reception
//              and transmission of variable-length Standard (11-bit ID, IDE=0)
//              and Extended (29-bit ID, IDE=1) Data and Remote (RTR=1) frames
//              for any DLC (0..8, with DLC > 8 clamped to 8 per ISO 11898-1).
//              Monitors bus idle for both incoming SOF (uio[5] low) and queued
//              host TX frames (!tx_fifo_empty), handles non-destructive bitwise
//              arbitration (switching seamlessly to receiver on ARB_LOST),
//              bit-error and ACK monitoring, active/passive error flags,
//              overload flags, and bus-off confinement.
// Architecture: SBB-08/09 Horizontal VLIW for proto_core (ISA 2.5)
// ============================================================================

.org 0

init:
    // CSR_STUFFER_CONFIG = 0x95 (Stream mode, enable stuffer/destuffer, N=5, CAN rule)
    csr_write 0x19, 0x95
    // CSR_DESER_IN_PIN = 5 (uio[5] RX bus monitor)
    csr_write 0x15, 0x05
    // CSR_RX_SHIFTER_CTRL = 0x52 (Timer 1 clocked, auto-push, LSB first, RX CRC step)
    csr_write 0x12, 0x52
    // CSR_RX_FRAME_LEN = 0 (32-bit words), CSR_TX_FRAME_LEN = 0 (32-bit words)
    csr_write 0x13, 0x00
    csr_write 0x11, 0x00
    // CSR_TX_SHIFTER_CTRL = 0xC1 (Timer 0 clocked, LSB first, chain mode, tx_auto_fifo_chain=1)
    csr_write 0x10, 0xC1
    // CSR_CRC_POLY_B0:B1 = 0x4599 (CAN CRC-15 polynomial), CSR_CRC_CONFIG = 0x4E (width 15, MSB-first reflected)
    csr_write 0x21, 0x99
    csr_write 0x22, 0x45
    csr_write 0x20, 0x4E
    // CSR_TIMER_RESYNC = 0x11 (falling-edge resync on uio[5], ignore own TX edges)
    csr_write 0x47, 0x11
    // CH0: line coder output (2), OE controlled by tx_frame_busy (2) on uio[0]
    csr_write 0x30, 0x02
    csr_write 0x31, 0x02
    // CH1: pin latch output (0), fixed output OE (4) mapped to uio[0] for ACK/error/overload flags
    csr_write 0x32, 0x00
    csr_write 0x33, 0x04
    csr_write 0x39, 0x00
    // CSR_TRAP_VECTOR = stuff_err_handler (PC 136)
    csr_write 0x06, 136

wait_idle:
    // Hold pad recessive via CH1 (OUT=1) when CH0 is not transmitting
    pin_oe 0x2, pin_out 0x2
    // Check host_flag1 (signal 12 = bus-off)
    csr_write 0x07, 0x0C
    branch_abs bus_off_loop if pin_high
    csr_write 0x07, 0x05

idle_poll:
    // Watch for incoming SOF (uio[5] dominant) or queued TX frame (!tx_fifo_empty)
    branch_abs sof_ready if pin_low
    loop_load 11
    branch_abs idle_poll if tx_fifo_empty
    nop

start_tx:
    // Re-verify bus-off state before starting transmission
    csr_write 0x07, 0x0C
    branch_abs wait_idle if pin_high
    nop
    // Configure 32-bit TX words, RX CRC step without auto-push (0x42), and Mode 0 arbitration (0x01)
    csr_write 0x11, 0x00
    csr_write 0x12, 0x42
    csr_write 0x3E, 0x01
    // Load first TX word, pop TX FIFO, reset CRC-15, start Timer 0, enable stuffing
    shift_load, tx_pop, crc_reset, timer0 start periodic, stuff_en
    branch_abs hdr_base always
    csr_write 0x07, 0x08

sof_ready:
    // Reset CRC LFSR at Start-of-Frame and select rx_sampled_bit (signal 8)
    crc_reset, csr_write 0x07, 0x08

hdr_base:
    // Walk SOF + 11-bit Base Identifier (12 bits: bits 0..11; loop_load 11 set in idle_poll / good_frame)
    pace_wait timer1, loop_decr hdr_base
    nop

    // Bit 12: RTR (standard frame) or SRR (extended frame, recessive)
    pace_wait timer1
    branch_abs hdr_rtr1 if pin_high
    nop

    // Bit 13: IDE (0 = Standard 11-bit ID, 1 = Extended 29-bit ID)
    pace_wait timer1
    branch_abs ext_hdr if pin_high
    nop

std_hdr:
    // Standard data frame: Bit 14 = r0; switch SBB-04 to Mode 1 bit-error monitor after arbitration
    pace_wait timer1
    branch_abs read_dlc always
    csr_write 0x3E, 0x09

ext_hdr:
    // Extended frame: 18-bit Extended Identifier (bits 14..31)
    loop_load 17
ext_id_loop:
    pace_wait timer1, loop_decr ext_id_loop
    nop

    // Bit 32: RTR (extended frame); switch SBB-04 to Mode 1 bit-error monitor after arbitration
    pace_wait timer1
    branch_abs ext_rtr if pin_high
    csr_write 0x3E, 0x09
    // Bits 33..34: r1, r0; fall through to DLC[3:0]
    pace_wait timer1
    pace_wait timer1

read_dlc:
    // DLC[3] (MSB of 4-bit Data Length Code)
    pace_wait timer1
    branch_abs dlc_ge8 if pin_high
    nop

    // DLC[3] == 0 (DLC in 0..7): sample DLC[2]
    pace_wait timer1
    branch_abs dlc_4_7 if pin_high
    nop

    // DLC in 0..3: sample DLC[1]
    pace_wait timer1
    branch_abs dlc_2_3 if pin_high
    nop

    // DLC in 0..1: sample DLC[0]
    // If DLC[0] == 1 (DLC = 1): jump to wait_data with loop_load 6 (7 + 1 = 8 bits)
    // If DLC[0] == 0 (DLC = 0): chain 15-bit CRC (0x8F) and jump to crc_after_8f
    pace_wait timer1
    branch_abs wait_data if pin_high
    loop_load 6
    csr_write 0x11, 0x8F, stuff_en
    branch_abs crc_after_8f always
    nop

dlc_2_3:
    // DLC in 2..3: sample DLC[0]
    pace_wait timer1
    branch_abs wait_data if pin_high
    loop_load 22
    branch_abs wait_data always
    loop_load 14

dlc_4_7:
    // DLC in 4..7: sample DLC[1]
    pace_wait timer1
    branch_abs dlc_6_7 if pin_high
    nop
    // DLC in 4..5: sample DLC[0]
    pace_wait timer1
    branch_abs wait_data if pin_high
    loop_load 38
    branch_abs wait_data always
    loop_load 30

dlc_6_7:
    // DLC in 6..7: sample DLC[0]
    pace_wait timer1
    branch_abs wait_data if pin_high
    loop_load 54
    branch_abs wait_data always
    loop_load 46

dlc_ge8:
    // DLC >= 8 (clamped to 8 data bytes per ISO 11898-1): consume DLC[2:0] (3 bits)
    pace_wait timer1
    pace_wait timer1
    pace_wait timer1
    // 64 data bits (63 in wait_data + 1 in crc_phase)
    loop_load 62

wait_data:
    pace_wait timer1, loop_decr wait_data
    nop

crc_phase:
    // Sample last data bit, then chain 15-bit hardware CRC word (0x8F) into TX serializer
    pace_wait timer1
    csr_write 0x11, 0x8F, stuff_en

crc_after_8f:
    // Sample CRC bit 0, then chain 10-bit recessive tail (0xCA: CRC delim + ACK + EOF, unstuffed)
    pace_wait timer1
    csr_write 0x11, 0xCA
    // Walk remaining 14 CRC bits (CRC bits 1..14)
    loop_load 13
wait_crc:
    pace_wait timer1, loop_decr wait_crc
    csr_write 0x07, 0x05

    // If transmitting (won arbitration), jump to TX tail / ACK check
    branch_abs tx_tail_check if tx_frame_busy
    nop
    // Receiver path: check CRC residue at end of 15-bit CRC field
    branch_abs good_frame if crc_valid
    nop
    branch_abs emit_crc_error always
    nop

good_frame:
    // Wait for CRC delimiter (1 bit)
    pace_wait timer1
    // Drive dominant ACK slot for 1 bit time via CH1
    pin_oe 0x2, pin_out 0x0
    pace_wait timer1
    // Release pad to recessive for ACK delimiter
    pin_oe 0x2, pin_out 0x2
    pace_wait timer1

    // Wait 6 bit times for EOF bits 1..6 (partial word flush completes by EOF bit 6)
    loop_load 5
wait_eof:
    pace_wait timer1, loop_decr wait_eof
    nop

    // Check EOF bit 7 for overload condition
    pace_wait timer1
    branch_abs emit_overload_flag if pin_low
    nop

    // If this node started as transmitter and lost arbitration, drain TX FIFO
    branch_abs arb_drain if arb_lost
    nop

    // Check Intermission bit 1 for overload condition
    pace_wait timer1
    branch_abs emit_overload_flag if pin_low
    nop

    // Check Intermission bit 2 for overload condition
    pace_wait timer1
    branch_abs emit_overload_flag if pin_low
    nop

    // Assert interrupt, clear run state, and check bus-off in Intermission bit 2
    irq_assert, stuff_err_clr
    csr_write 0x07, 0x0C
    branch_abs bus_off_loop if pin_high
    csr_write 0x07, 0x05
    nop
    nop
    nop
    csr_write 0x1F, 0x10
    // If SOF arrived in Intermission bit 3 (pin_low), start next frame immediately
    branch_abs sof_ready if pin_low
    loop_load 11
    branch_abs idle_poll always
    nop

stuff_err_handler:
    // Push Layer 1 status word 0x01 (STUFF_ERR)
    csr_write 0x1F, 0x01
    branch_abs emit_error_flag always
    nop

emit_crc_error:
    // CRC error: wait for CRC delimiter (recessive), then push 0x02 (CRC_ERR)
    pace_wait timer1
    csr_write 0x1F, 0x02

emit_error_flag:
    // Check host_flag0 (signal 11 = error-passive)
    csr_write 0x07, 0x0B
    branch_abs passive_flag if pin_high
    csr_write 0x07, 0x05

active_flag:
    // Point trap vector to trap_in_err (PC 152) so 6th bit trap releases pad
    csr_write 0x06, 152
    // Error active: drive 6 dominant bits
    pin_oe 0x2, pin_out 0x0
    loop_load 5
err_loop:
    pace_wait timer1, loop_decr err_loop
    nop
    // Release pad
    pin_oe 0x2, pin_out 0x2
    branch_abs wait_recovery always
    nop

trap_in_err:
    branch_abs wait_recovery always
    pin_oe 0x2, pin_out 0x2

passive_flag:
    // Error passive: wait 6 recessive bit times without driving
    pin_oe 0x2, pin_out 0x2, loop_load 5
pass_loop:
    pace_wait timer1, loop_decr pass_loop
    nop

wait_recovery:
    // Re-arm trap vector for normal reception (PC 136)
    csr_write 0x06, 136
recov_delim:
    // Wait for 8 consecutive recessive bits (ISO 11898-1 Error Delimiter)
    pin_oe 0x2, pin_out 0x2, loop_load 7
recov_loop:
    pace_wait timer1
    branch_abs recov_delim if pin_low
    nop
    loop_decr recov_loop
    nop
    irq_assert
    branch_abs wait_idle always
    nop

emit_overload_flag:
    pin_oe 0x2, pin_out 0x0, loop_load 5
ovl_loop:
    pace_wait timer1, loop_decr ovl_loop
    nop
    pin_oe 0x2, pin_out 0x2
    csr_write 0x1F, 0x10, irq_assert
    branch_abs wait_idle always
    nop

bus_off_loop:
    // Silence RX auto-push while bus-off; release pad, start periodic Timer 0 once, clear stuff_err
    csr_write 0x12, 0x00
    pin_oe 0x2, pin_out 0x2, timer0 start periodic, stuff_err_clr
bus_off_next:
    loop_load 10
bus_off_bit:
    // Monitor 11 consecutive recessive bits on uio[5] (CSR_COND_PIN_SEL = 5)
    pace_wait timer0
    branch_abs bus_off_exit if pin_low
    nop
    loop_decr bus_off_bit
    nop
    // Emit verified Layer-1 11-recessive-bit observation (0x04) if RX FIFO has space and still bus-off
    branch_abs bus_off_exit if rx_fifo_full
    csr_write 0x07, 0x0C
    branch_abs bus_off_exit if pin_low
    nop
    csr_write 0x1F, 0x04, irq_assert
    branch_abs bus_off_next always
    csr_write 0x07, 0x05
bus_off_exit:
    branch_abs wait_idle always
    csr_write 0x12, 0x52

// ----------------------------------------------------------------------------
// Remote frames (RTR = 1): DLC is the requested length; there is no data field.
// ----------------------------------------------------------------------------
hdr_rtr1:
    // Bit 12 was recessive: standard remote frame, or SRR of an extended frame.
    // Bit 13: IDE
    pace_wait timer1
    branch_abs ext_hdr if pin_high
    nop
    // Standard remote frame: bit 14 = r0; switch SBB-04 to Mode 1 after arbitration
    pace_wait timer1
    branch_abs remote_dlc always
    csr_write 0x3E, 0x09

ext_rtr:
    // Extended remote frame: bits 33..34 = r1, r0
    pace_wait timer1
    pace_wait timer1

remote_dlc:
    // DLC[3:0] (4 bits, no data bytes), then chain 15-bit CRC (0x8F) into crc_after_8f
    loop_load 3
remote_dlc_loop:
    pace_wait timer1, loop_decr remote_dlc_loop
    nop
    csr_write 0x11, 0x8F, stuff_en
    branch_abs crc_after_8f always
    nop

// ----------------------------------------------------------------------------
// Transmitter Tail, Bit-Error & ACK-Slot Verification
// ----------------------------------------------------------------------------
tx_tail_check:
    // Disable RX destuffer strobes during TX tail/error flags and drain optional 5th FIFO word
    csr_write 0x12, 0x00
    branch_abs wait_crc_xfer if tx_fifo_empty
    nop
    tx_pop
wait_crc_xfer:
    branch_abs wait_crc_xfer if tx_frame_done
    nop

    // Check if any bit error was latched during data/CRC fields (signal 9)
    csr_write 0x07, 0x09
    branch_abs bit_err_handler if pin_high
    nop

    // Clear comparator before ACK slot, wait for end of CRC delimiter (Bit 0 of tail)
    csr_write 0x3E, 0x00
    pace_wait timer0

    // Start of ACK slot (Bit 1 of tail): enable Mode 1 comparator to detect dominant ACK
    csr_write 0x3E, 0x09
    pace_wait timer0

    // End of ACK slot: wait for remaining tail bits (ACK delim + 7 EOF) to complete
wait_tail:
    branch_abs wait_tail if tx_frame_busy
    nop

    // If dominant ACK was seen in ACK slot, bit_monitor_err (signal 9) is high
    csr_write 0x07, 0x09
    branch_abs tx_ack_ok if pin_high
    csr_write 0x3E, 0x00

ack_err_handler:
    // Check host_flag0 (signal 11 = error-passive)
    csr_write 0x07, 0x0B
    branch_abs ack_err_passive if pin_high
    loop_load 5
    // Error-active: drive 6 dominant bits via CH1
    pin_oe 0x2, pin_out 0x0
ack_err_passive:
    pace_wait timer0, loop_decr ack_err_passive
    nop
    pin_oe 0x2, pin_out 0x2
    branch_abs tx_cleanup always
    csr_write 0x1F, 0x08

bit_err_handler:
    csr_write 0x3E, 0x00
wait_bit_err_tail:
    branch_abs wait_bit_err_tail if tx_frame_busy
    nop
    // Check host_flag0 (signal 11 = error-passive)
    csr_write 0x07, 0x0B
    branch_abs bit_err_passive if pin_high
    loop_load 5
    // Error-active: drive 6 dominant bits via CH1
    pin_oe 0x2, pin_out 0x0
bit_err_passive:
    pace_wait timer0, loop_decr bit_err_passive
    nop
    pin_oe 0x2, pin_out 0x2
    branch_abs tx_cleanup always
    csr_write 0x1F, 0x20

arb_drain:
    branch_abs tx_ack_ok if tx_fifo_empty
    nop
    tx_pop
    branch_abs arb_drain always
    nop

tx_ack_ok:
    csr_write 0x1F, 0x10

tx_cleanup:
    csr_write 0x12, 0x52
    stuff_err_clr, irq_assert
    branch_abs wait_idle always
    nop
