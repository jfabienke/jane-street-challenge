// ============================================================================
// File: compiler/proto-asm/examples/dht22.pasm
// Description: AOSONG DHT22 / AM2302 Single-Wire Open-Drain Sensor Reader
//              Post-Freeze Wave 3B Protocol (#35) — Zero RTL Edits (Gate G1)
//              - CH0 -> uio[0] Open-Drain single-wire bus (OE_SRC=3, pull-up HIGH)
//              - Base tick T = 16 clocks (10 us scaled):
//                  * Host Start: pulls bus LOW for 20T, releases Hi-Z
//                  * Sensor Handshake: 8T LOW -> 8T HIGH -> bit 0 5T LOW
//                  * 40-bit Pulse-Width Hardware Deserialization:
//                      Each bit: 5T LOW -> 2.7T HIGH (0) or 7T HIGH (1)
//                      Timer1 one-shot = 4.5T (72 clks) samples uio[0] mid-window:
//                        0 -> already fell LOW (0), 1 -> still HIGH (1)!
//                      SBB-01 RX auto-pushes Word 0 (32b {RH[15:0], Temp[15:0]})
//                      and Word 1 (8b Checksum) + Layer-1 status 0x10!
//              - Triggered by host pushing any trigger word to TX FIFO.
// ============================================================================

.org 0

init:
    pin_out 0x1          // Pre-release CH0 pin_latch = 1 (Hi-Z open-drain)
    csr_write 0x31, 0x01 // Immediately Hi-Z uio[0] (open-drain safe)
    csr_write 0x15, 0x00 // CSR_DESER_IN_PIN = uio[0]
    csr_write 0x07, 0x00 // CSR_COND_PIN_SEL = 0 (uio[0])
    csr_write 0x38, 0x00 // CH0 -> uio[0]
    csr_write 0x30, 0x00 // CH0 = pin_latch
    csr_write 0x31, 0x03 // CH0 OE = 3 (Open-Drain: 1->Hi-Z, 0->drive LOW)
    csr_write 0x12, 0x00

poll_trig:
    branch_abs poll_trig if tx_fifo_empty
    nop
    tx_pop               // Consume host read-trigger word

    // Phase 1: Host Start Pulse (20T LOW, then release Hi-Z)
    pin_oe 0x1, timer0 start periodic
    loop_load 19
start_lo:
    pace_wait timer0
    loop_decr_branch start_lo
    nop
    pin_out 0x1          // Release bus Hi-Z (pull-up pulls HIGH)

    // Phase 2: Sensor Presence Handshake (wait HIGH -> sensor LOW -> sensor HIGH -> bit 0 LOW)
wait_rel_hi:
    branch_abs wait_rel_hi if pin_low
    nop
wait_resp_lo:
    branch_abs wait_resp_lo if pin_high
    nop
wait_resp_hi:
    branch_abs wait_resp_hi if pin_low
    nop
wait_bit0_lo:
    branch_abs wait_bit0_lo if pin_high
    nop

    // Phase 3: Capture 32-bit {RH[15:0], Temp[15:0]} MSB-first via Timer1 one-shot (4.5T)
    csr_write 0x13, 0x00 // 32 bits
    csr_write 0x12, 0x06 // Timer1, MSB-first (manual rx_push clears rx_frame_done cleanly!)
    loop_load 31         // 32 bits

rx_32_loop:
wait_hi32:
    branch_abs wait_hi32 if pin_low
    nop
    timer1 start oneshot // Sample uio[0] at 4.5T into HIGH pulse (0 vs 1!)
    pace_wait timer1
wait_lo32:
    branch_abs wait_lo32 if pin_high // If bit was 1 (still HIGH), wait for next 5T LOW
    nop
    loop_decr_branch rx_32_loop
    nop
    rx_push              // Push 32b {RH[15:0], Temp[15:0]} & clear rx_frame_done

    // Phase 4: Capture 8-bit Checksum MSB-first into RX FIFO
    csr_write 0x13, 0x08 // 8 bits
    loop_load 7          // 8 bits

rx_8_loop:
wait_hi8:
    branch_abs wait_hi8 if pin_low
    nop
    timer1 start oneshot
    pace_wait timer1
wait_lo8:
    branch_abs wait_lo8 if pin_high
    nop
    loop_decr_branch rx_8_loop
    nop
    rx_push              // Push 8b Checksum & clear rx_frame_done

    // Wait for sensor final LOW release before returning to idle
wait_end_hi:
    branch_abs wait_end_hi if pin_low
    nop
    csr_write 0x12, 0x00
    csr_write 0x1F, 0x10 // Layer-1 status: 0x10 = DHT22_READ_OK
    irq_assert
    branch_abs poll_trig always
    nop
