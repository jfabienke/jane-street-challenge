; ============================================================================
; File: compiler/proto-asm/examples/hft_tick_trigger.pasm
; Description: Line-Rate HFT Symbol Hash Filter -> Single-Cycle 20 ns Hardware
;              Trigger / Glitcher ("Wire-to-Wire Tick-to-Trade") on frozen
;              Gate G1 RTL (SBB-01 sbb01_hft_filter + SBB-05 sbb05_glitch_gen
;              + SBB-05 sbb05_timestamp, zero RTL edits).
;
; Architecture & Timing (at 50.143 MHz FPGA / 60 MHz 4x4 ASIC):
;   - Pin 0 (CH0): 3.125 Mbit/s (Timer0/1 = 16 clks) 16-bit MSB-first framed
;     binary symbol feed (1 start bit '0' + 16 payload bits + 1 stop bit '1').
;     * External-wire mode (TX FIFO empty): Pin 0 stays an INPUT (OE_SRC=1)
;       listening to an external peer feed.
;     * Self-looped bench mode (TX FIFO preloaded): CH0 drives each 18-bit
;       framed symbol onto physical Pin 0 while SBB-01 RX independently reads
;       back the physical pad through SBB-04's 2-stage synchronizer.
;   - Pin 1 (CH1): Hardware glitch_pulse_out (OUT_SRC=4, OE_SRC=4).
;     On a 16-bit symbol match ({CSR_HFT_HASH_HI, CSR_HFT_HASH_LO}, default
;     0xCAFE), SBB-01 asserts hft_symbol_match combinationally on bit 15's
;     sample edge T0, SBB-05 latches glitch_pulse_out=1 and captures the 32-bit
;     hardware timestamp at T1, and the single 64-bit VLIW instruction
;       wait_until rx_frame_done, csr_write 0x41, 0x00
;     simultaneously disarms CSR_GLITCH_TRIGGER at T1 -> exact 1-clock pulse
;     (19.94 ns @ 50.143 MHz / 16.66 ns @ 60 MHz) appearing on physical Pin 1
;     just 2 core cycles (39.9 ns @ 50.143 MHz / 33.3 ns @ 60 MHz) after bit 15
;     is sampled — BEFORE the 16th bit even finishes on the wire!
;
; Host CSR setup prior to core_run=1:
;   CSR_TIMER0_RELOAD_LO = 16, HI = 0  (3.125 Mbit/s @ 50 MHz)
;   CSR_TIMER1_RELOAD_LO = 16, HI = 0  (3.125 Mbit/s @ 50 MHz)
;   CSR_HFT_HASH_LO      = 0xFE        (target symbol 0xCAFE low byte)
;   CSR_HFT_HASH_HI      = 0xCA        (target symbol 0xCAFE high byte)
;   CSR_GLITCH_WIDTH     = 0x01        (1 core clock = 20.0 ns @ 50 MHz)
; ============================================================================

init:
    csr_write 0x10, 0x05            ; TX_SHIFTER_CTRL: Timer0, MSB-first
    csr_write 0x11, 0x12            ; TX_FRAME_LEN = 18 (start + 16b + stop)
    csr_write 0x12, 0x0E            ; RX_SHIFTER_CTRL: Timer1, MSB-first, auto_arm=1, auto_push=0
    csr_write 0x13, 0x11            ; RX_FRAME_LEN = 17 (start + 16b data, fire inside bit 15)
    csr_write 0x15, 0x00            ; DESER_IN_PIN = uio[0]
    csr_write 0x46, 0x01            ; TIMESTAMP_CFG = 0x01 (capture 32b timestamp on hft_match)
    csr_write 0x4A, 0x00            ; HFT_CFG = 0x00 (compare rx_holding_reg[15:0])
    csr_write 0x38, 0x00            ; IO_CROSSBAR_CH0 -> uio[0]
    csr_write 0x39, 0x01            ; IO_CROSSBAR_CH1 -> uio[1]
    csr_write 0x30, 0x01            ; CH0_OUT_SRC = tx_serial_out (idles HIGH)
    csr_write 0x31, 0x01            ; CH0_OE_SRC  = 1 (fixed input for external wire feed)
    csr_write 0x32, 0x04            ; CH1_OUT_SRC = glitch_pulse_out
    csr_write 0x33, 0x04            ; CH1_OE_SRC  = 4 (fixed output on uio[1])
    csr_write 0x41, 0x86            ; GLITCH_TRIGGER = clear sticky flag + arm hft_match (6)

loop_top:
    branch_abs wait_rx if tx_fifo_empty
    nop

    ; Self-looped bench mode: drive Pin 0 with >= 1 idle-HIGH bit before start edge
    csr_write 0x31, 0x04            ; CH0_OE_SRC = 4 (push-pull output, idles HIGH)
    timer0 start oneshot
    pace_wait timer0
    shift_load, tx_pop, timer0 start periodic

wait_rx:
    ; Zero-delay-slot wait on rx_frame_done; on the exact cycle T1 when SBB-05
    ; latches glitch_pulse_out=1 (if hft_symbol_match=1), disarm trigger=0x00
    ; in the same 64-bit VLIW bundle -> exact 1-cycle (20 ns) hardware pulse!
    wait_until rx_frame_done, csr_write 0x41, 0x00

    branch_abs on_match if glitch_trig
    rx_fifo_push                    ; delay slot: push 16-bit symbol & clear rx_frame_done

no_match:
    branch_abs no_match if tx_frame_busy
    nop
    csr_write 0x41, 0x86            ; rx_holding_reg != target -> safe to re-arm immediately
    branch_abs loop_top always
    nop

on_match:
    branch_abs on_match if tx_frame_busy
    nop
    csr_write 0x1F, 0x51            ; PUSH_RX_STATUS = 0x51 (HFT symbol match tag)
    irq_assert                      ; Assert IRQ so host reads matched symbol + 32b timestamp
    csr_write 0x41, 0x80            ; Clear sticky glitch_trig; keep disarmed until next non-match
    branch_abs loop_top always
    nop
