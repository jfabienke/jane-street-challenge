// ============================================================================
// File: compiler/proto-asm/examples/midi.pasm
// Description: MIDI 1.0 (31.25 kbps Current Loop) Full-Duplex Transceiver
//              Post-Freeze Wave 2B Protocol (#28) — Zero RTL Edits (Gate G1)
//              - Exact 31.25 kbps @ 50 MHz: prescaler /16 + Timer reload = 100
//                (50,000,000 / 1600 = 31,250.000 bps -> 0.000 ppm error!)
//              - CH0 -> uio[0] MIDI OUT (10-bit 8N1 LSB-first: {1'b1, byte, 1'b0})
//              - uio[5] MIDI IN (10-bit 8N1 auto-arm + framing check + auto-push)
//              - Supports multi-byte MIDI messages (Note-On 0x90, Note, Velocity)
//                and Running-Status continuation (Data bytes without re-sending
//                Status), plus full-duplex simultaneous MIDI IN capture!
// ============================================================================

.org 0

init:
    csr_write 0x10, 0x01 // CSR_TX_SHIFTER_CTRL = Timer0, LSB-first
    csr_write 0x11, 0x0A // CSR_TX_FRAME_LEN = 10 bits (8N1)
    csr_write 0x13, 0x0A // CSR_RX_FRAME_LEN = 10 bits (8N1)
    csr_write 0x15, 0x05 // CSR_DESER_IN_PIN = uio[5] (MIDI IN)
    csr_write 0x38, 0x00 // CH0 -> uio[0] MIDI OUT
    csr_write 0x30, 0x01 // CH0 = tx_serial_out (idle HIGH = current loop off)
    csr_write 0x31, 0x04 // CH0 OE = fixed output
    csr_write 0x12, 0x2A // CSR_RX_SHIFTER_CTRL = framing_check(5)=1, auto_arm(3)=1, Timer1

idle_poll:
    // Full-duplex poll: service incoming MIDI IN bytes AND outgoing MIDI OUT queue
    branch_abs rx_midi if rx_frame_done
    nop
    branch_abs idle_poll if tx_fifo_empty
    nop

tx_midi:
    shift_load, tx_pop, timer0 start periodic
wait_tx:
    // Continue servicing MIDI IN even while MIDI OUT is shifting (true full-duplex!)
    branch_abs rx_during_tx if rx_frame_done
    nop
    branch_abs wait_tx if tx_frame_busy
    nop
    branch_abs tx_midi_more if tx_fifo_empty
    nop
    branch_abs tx_midi always
    nop

tx_midi_more:
    csr_write 0x1F, 0x11 // Layer-1 status: 0x11 = MIDI_TX_BURST_DONE
    irq_assert
    branch_abs idle_poll always
    nop

rx_during_tx:
    rx_push
    branch_abs wait_tx always
    nop

rx_midi:
    rx_push              // Push received MIDI byte & clear rx_frame_done
    csr_write 0x1F, 0x10 // Layer-1 status: 0x10 = MIDI_RX_BYTE
    irq_assert
    branch_abs idle_poll always
    nop
