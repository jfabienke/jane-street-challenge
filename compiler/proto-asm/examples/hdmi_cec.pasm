// ============================================================================
// File: compiler/proto-asm/examples/hdmi_cec.pasm
// Description: HDMI-CEC Single-Wire Open-Drain Arbitrated Control Bus
//              Post-Freeze Wave 3A Protocol (#32) — Zero RTL Edits (Gate G1)
//              - Base unit T_tick = 0.1 ms (scaled in sim to T = 16 clocks):
//                  * Start Bit: 37T LOW (3.7 ms) + 8T HIGH (0.8 ms) = 45T
//                  * Logic 0:   15T LOW (1.5 ms) + 9T HIGH (0.9 ms) = 24T (2.4 ms)
//                  * Logic 1:    6T LOW (0.6 ms) + 18T HIGH (1.8 ms) = 24T
//                  * Sample Point: 10T (1.0 ms) after falling edge!
//              - CH0 -> uio[0] Open-Drain CEC bus (OE_SRC=3: drives LOW only!)
//              - Hardware Open-Drain Arbitration (SBB-04 CSR_IO_ARB_CTRL=0x01):
//                  If another initiator pulls CEC LOW while we send Logic 1,
//                  SBB-04 hardware arb_lost fires -> immediate abort & release
//                  with Layer-1 status 0x04 (CEC_ARB_LOST)!
//              - 10th Bit (Follower ACK): Initiator sends passive HIGH (6T LOW
//                + Hi-Z), samples at 10T -> LOW = 0x10 (CEC_BLOCK_ACK),
//                HIGH = 0x02 (CEC_NO_ACK)!
// ============================================================================

.org 0

init:
    pin_out 0x1          // Pre-release CH0 pin_latch = 1 (Hi-Z open-drain)
    csr_write 0x31, 0x01 // Immediately Hi-Z uio[0] CEC bus
    csr_write 0x10, 0x04 // CSR_TX_SHIFTER_CTRL = Microcode clock, MSB-first
    csr_write 0x15, 0x00 // CSR_DESER_IN_PIN = uio[0] (CEC bus monitor for SBB-04 arb)
    csr_write 0x38, 0x00 // CH0 -> uio[0] CEC bus
    csr_write 0x30, 0x00 // CH0 = pin_latch
    csr_write 0x31, 0x03 // CH0 OE = 3 (Open-Drain: 1->Hi-Z, 0->drive LOW)
    csr_write 0x3E, 0x00 // Arb off during Start/ACK; enabled during 9b data+EOM!
    csr_write 0x07, 0x00 // CSR_COND_PIN_SEL = 0 (uio[0] CEC bus)

poll_tx:
    branch_abs poll_tx if tx_fifo_empty
    nop

    // Phase 1: HDMI-CEC Start Bit (37T = 3.7 ms LOW, 8T = 0.8 ms HIGH)
    csr_write 0x3E, 0x00
    csr_write 0x30, 0x00
    pin_oe 0x1, timer0 start periodic // Pull CEC LOW for 37T
    loop_load 36
start_lo:
    pace_wait timer0
    loop_decr_branch start_lo
    nop

    pin_out 0x1          // Release CEC HIGH for 8T
    loop_load 7
start_hi:
    pace_wait timer0
    loop_decr_branch start_hi
    nop

    // Load 9 data+EOM bits ({Data[7:0], EOM, 23'h0}) into SBB-01 MSB-first
    // and enable SBB-04 hardware open-drain arbitration for data+EOM phase!
    csr_write 0x3E, 0x01
    shift_load left, tx_pop
    loop_load 8          // 9 bits (8 data + 1 EOM)

bit_loop:
    // 0..6T (0.6 ms): Unconditional falling edge + LOW pulse for both 0 and 1
    csr_write 0x30, 0x00
    pin_oe 0x1
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0

    // 6T..15T (0.9 ms): Switch CH0 to tx_serial_out (open-drain: 0=LOW, 1=Hi-Z!)
    // SBB-04 hardware arbitration monitors tx_serial_out==1 vs uio_in[0]==0!
    csr_write 0x30, 0x01
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0     // 10T (1.0 ms): check SBB-04 hardware arb_lost!
    branch_abs cec_arb_lost if arb_lost
    nop
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0

    // 15T..24T (0.9 ms): Release CEC HIGH (Hi-Z) & advance MSB-first by 1 bit
    pin_out 0x1
    csr_write 0x30, 0x00
    shift_left 0
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0

    loop_decr_branch bit_loop
    nop

    // 10th Bit: Follower ACK Slot (disable arb so Follower pulling LOW is ACK, not arb_lost!)
    csr_write 0x3E, 0x00
    pin_oe 0x1
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0
    pin_out 0x1
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0
    pace_wait timer0     // Sample at 10T (1.0 ms)
    branch_abs cec_no_ack if pin_high
    nop

    loop_load 13
ack_tail:
    pace_wait timer0
    loop_decr_branch ack_tail
    nop
    csr_write 0x1F, 0x10 // Layer-1 status: 0x10 = CEC_BLOCK_ACK
    irq_assert
    branch_abs poll_tx always
    nop

cec_no_ack:
    loop_load 13
nack_tail:
    pace_wait timer0
    loop_decr_branch nack_tail
    nop
    csr_write 0x1F, 0x02 // Layer-1 status: 0x02 = CEC_NO_ACK
    irq_assert
    branch_abs poll_tx always
    nop

cec_arb_lost:
    // Multi-master arbitration lost! Clear arb_lost, release CEC & report 0x04
    csr_write 0x3E, 0x00
    pin_out 0x1
    csr_write 0x30, 0x00
    csr_write 0x1F, 0x04 // Layer-1 status: 0x04 = CEC_ARB_LOST
    irq_assert
    branch_abs poll_tx always
    nop
