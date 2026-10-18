// ============================================================================
// File: rtl/sbb01_shift/sbb01_rx_deserializer.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Release: 2.4 — Frozen Baseline
// Description: SBB-01 32-bit RX Deserializer with start-edge phase detector,
//              mid-bit sampling, general right-alignment (any 1..32-bit payload),
//              shift-register clear at frame start, sticky completion flag,
//              hardware auto-push, Timer 1 halt, framing error detection on the
//              stop bit, and a registered sampled-bit output for CRC auto-step.
// ============================================================================

`include "proto_defs.svh"

import proto_pkg::*;

module sbb01_rx_deserializer (
    input  wire        clk,
    input  wire        rst_n,

    // Serial Data & Clock Inputs (4-way clock selection)
    input  wire        rx_serial_in,     // Synchronized RX pin input
    input  wire        timer0_strobe,    // Baud rate pulse from SBB-05 (Timer 0)
    input  wire        timer1_strobe,    // Mid-bit sampling pulse from SBB-05 (Timer 1)
    input  wire        ext_clk_pulse,    // Synchronized pulse from external clock pin

    // Microcode Control
    input  wire        rx_fifo_push,     // Microcode manual push to RX FIFO (clears sticky flag)

    // CSR Configuration
    input  wire [4:0]  csr_rx_frame_len, // Frame bit count (0 encodes 32 bits, 1..31 encode 1..31)
    input  wire [1:0]  csr_rx_clk_sel,   // 00=Microcode, 01=Timer0, 10=Timer1, 11=ExtPin
    input  wire        csr_rx_auto_arm,  // Enable start-edge detection & auto re-arm
    input  wire        csr_rx_auto_push, // Push holding reg to RX FIFO automatically on completion
    input  wire        csr_rx_framing_check,// Validate final stop bit is high (1'b1)
    input  wire        csr_rx_shifter_dir,// 0 = Shift Right (LSB first), 1 = Shift Left (MSB first)
    input  wire        csr_error_clear,  // Clear latched rx_overrun and rx_framing_err flags

    // Timer 1 Control Strobes (to SBB-05)
    output reg         timer1_arm_half_bit,// Trigger Timer 1 initial half-bit delay
    output reg         timer1_arm_full_bit,// Trigger Timer 1 full-bit reload
    output reg         timer1_abort_halt,  // Abort Timer 1 on false-start glitch or frame complete

    // Holding Register, Status Flags & CRC Strobe
    output reg  [31:0] rx_holding_reg,   // Right-aligned holding register for FIFO ingress
    output reg  [31:0] rx_shift_reg,     // Active deserializer shift register
    output reg         rx_frame_done,    // Sticky frame completion flag (cleared on push)
    output reg         rx_auto_push_req, // Strobe to push holding reg into RX FIFO
    output reg         rx_overrun,       // Latch: new completion while holding reg unread
    output reg         rx_framing_err,   // Latch: stop bit was low
    output reg  [5:0]  rx_last_bit_cnt,  // Count of bits in the last received/flushed word (1..32)
    output wire        rx_sample_pulse,  // 1-cycle pulse on each sampled data bit (for CRC auto-step)
    output wire        rx_sampled_bit,   // The bit captured with rx_sample_pulse (valid together with it)

    // SBB-02 Line Decoding / Destuffing Interface
    //   rx_data_in / rx_strobe_in replace the raw pin and the raw clock strobe for
    //   all bit sampling. With SBB-02 disabled they are the raw pin and strobe.
    input  wire        rx_data_in,       // Decoded (NRZI / Manchester / destuffed) bit
    input  wire        rx_strobe_in,     // Sample strobe after SBB-02 (stuff bits removed)
    input  wire        rx_manch_mode,    // Manchester decoder supplies its own bit strobes
    input  wire        rx_stream,        // CSR_STUFFER_CONFIG[7]: words of one frame follow each other (keep Timer 1 running)
    input  wire        rx_abort,         // SBB-02 lost line-code sync: drop the partial frame
    output wire        rx_strobe_raw,    // Selected raw strobe (to SBB-02)
    output wire        rx_idle           // Deserializer is idle (between frames)
);

  // Effective frame length: 0 encodes 32 bits, 1..31 encode 1..31 bits
  wire [5:0] eff_frame_len = (csr_rx_frame_len == 5'd0) ? 6'd32 : {1'b0, csr_rx_frame_len};

  // --------------------------------------------------------------------------
  // RX FSM State Encoding
  // --------------------------------------------------------------------------
  typedef enum logic [1:0] {
    RX_IDLE        = 2'b00,
    RX_START_CHECK = 2'b01,
    RX_RECEIVING   = 2'b10
  } rx_state_t;

  rx_state_t state;
  reg [5:0]  rx_bit_cnt;
  reg        rx_in_d;
  reg        sample_pulse_reg;
  reg        sampled_bit_reg;

  // Edge detection on rx_serial_in
  wire rx_falling_edge = (rx_in_d == 1'b1) && (rx_serial_in == 1'b0);

  // Clock strobe selection: 00=Microcode, 01=Timer0, 10=Timer1, 11=ExtPin
  wire rx_strobe_sel = (csr_rx_clk_sel == SHIFT_CLK_TIMER0)  ? timer0_strobe :
                       (csr_rx_clk_sel == SHIFT_CLK_TIMER1)  ? timer1_strobe :
                       (csr_rx_clk_sel == SHIFT_CLK_EXT_PIN) ? ext_clk_pulse : 1'b0;
  assign rx_strobe_raw = rx_strobe_sel;
  assign rx_idle       = (state == RX_IDLE);

  // Bit sampling uses SBB-02's strobe and decoded bit. Manchester frames are
  // self-clocked by the decoder, so they always run in streaming (non auto-arm) mode.
  wire rx_sample_strobe = rx_strobe_in;
  wire eff_auto_arm     = csr_rx_auto_arm && !rx_manch_mode;
  wire eff_clocked      = (csr_rx_clk_sel != SHIFT_CLK_UCODE) || rx_manch_mode;

  assign rx_sample_pulse = sample_pulse_reg;
  assign rx_sampled_bit  = sampled_bit_reg;

  // --------------------------------------------------------------------------
  // Payload Alignment Helper: right-aligns the received payload to [data_len-1:0]
  // --------------------------------------------------------------------------
  // The shift register is cleared when a frame starts, so:
  //   MSB-first (shift left, insert at bit 0): payload already sits in [data_len-1:0].
  //   LSB-first (shift right, insert at bit 31): payload sits in [31:32-data_len]
  //   and is moved down by (32 - data_len). Works for any data_len in 1..32.
  function automatic [31:0] align_payload(
      input [31:0] sreg,
      input [5:0]  data_len,
      input        msb_first
  );
    reg [5:0] sh;
    begin
      if (msb_first) begin
        align_payload = sreg;
      end else begin
        sh = 6'd32 - data_len;
        align_payload = sreg >> sh[4:0];
      end
    end
  endfunction

  // --------------------------------------------------------------------------
  // Sequential RX Engine State Machine
  // --------------------------------------------------------------------------
  always @(posedge clk) begin
    if (!rst_n) begin
      state               <= RX_IDLE;
      rx_shift_reg        <= 32'h0;
      rx_holding_reg      <= 32'h0;
      rx_bit_cnt          <= 6'd0;
      rx_last_bit_cnt     <= 6'd32;
      rx_in_d             <= 1'b1;
      rx_frame_done       <= 1'b0;
      rx_auto_push_req    <= 1'b0;
      rx_overrun          <= 1'b0;
      rx_framing_err      <= 1'b0;
      timer1_arm_half_bit <= 1'b0;
      timer1_arm_full_bit <= 1'b0;
      timer1_abort_halt   <= 1'b0;
      sample_pulse_reg    <= 1'b0;
      sampled_bit_reg     <= 1'b0;
    end else begin
      rx_in_d             <= rx_serial_in;
      rx_auto_push_req    <= 1'b0; // Default single-cycle strobe
      timer1_arm_half_bit <= 1'b0;
      timer1_arm_full_bit <= 1'b0;
      timer1_abort_halt   <= 1'b0;
      sample_pulse_reg    <= 1'b0;
      if (rx_sample_strobe) sampled_bit_reg <= rx_data_in; // bit captured with this sample

      // Clear sticky rx_frame_done upon FIFO push
      if (rx_fifo_push || rx_auto_push_req) begin
        rx_frame_done <= 1'b0;
      end

      // Error flag clear mechanism
      if (csr_error_clear) begin
        rx_overrun     <= 1'b0;
        rx_framing_err <= 1'b0;
      end

      // SBB-02 lost line-code sync (Manchester carrier loss): drop or flush partial frame
      if (rx_abort) begin
        if (rx_stream && (state == RX_RECEIVING)) begin
          if (eff_frame_len > rx_bit_cnt) begin
            rx_holding_reg   <= align_payload(rx_shift_reg, eff_frame_len - rx_bit_cnt, csr_rx_shifter_dir);
            rx_frame_done    <= 1'b1;
            if (csr_rx_auto_push) rx_auto_push_req <= 1'b1;
            rx_last_bit_cnt  <= eff_frame_len - rx_bit_cnt;
          end
        end
        state <= RX_IDLE;
      end else
      case (state)
        // --------------------------------------------------------------------
        // IDLE: Wait for start edge or clock strobe
        // --------------------------------------------------------------------
        RX_IDLE: begin
          if (eff_auto_arm) begin
            // Asynchronous UART mode with start-edge detector
            if (rx_falling_edge) begin
              timer1_arm_half_bit <= 1'b1;
              state               <= RX_START_CHECK;
            end
          end else if (eff_clocked) begin
            // Synchronous SPI-slave or streaming mode: sample on active strobe
            if (rx_sample_strobe) begin
              sample_pulse_reg <= 1'b1;
              // First bit of a frame: start from a cleared register (no stale bits)
              if (csr_rx_shifter_dir) begin
                rx_shift_reg <= {31'b0, rx_data_in};
              end else begin
                rx_shift_reg <= {rx_data_in, 31'b0};
              end

              if (eff_frame_len <= 6'd1) begin
                // Single-bit frame complete
                rx_holding_reg  <= align_payload(
                    csr_rx_shifter_dir ? {31'b0, rx_data_in} :
                                         {rx_data_in, 31'b0},
                    6'd1, csr_rx_shifter_dir);
                rx_frame_done   <= 1'b1;
                rx_last_bit_cnt <= 6'd1;
                if (csr_rx_auto_push) rx_auto_push_req <= 1'b1;
                state <= RX_IDLE;
              end else begin
                rx_bit_cnt <= eff_frame_len - 6'd1;
                state      <= RX_RECEIVING;
              end
            end
          end
        end

        // --------------------------------------------------------------------
        // START CHECK: Mid-bit verification of start bit
        // --------------------------------------------------------------------
        RX_START_CHECK: begin
          if (rx_sample_strobe) begin
            if (rx_data_in == 1'b0) begin
              // Start bit confirmed! Arm Timer 1 with full-bit period.
              // Start bit has been verified; remaining bits to sample = eff_frame_len - 1.
              timer1_arm_full_bit <= 1'b1;
              rx_bit_cnt          <= eff_frame_len - 6'd1;
              rx_shift_reg        <= 32'h0;   // start bit is not stored; clear stale bits
              state               <= RX_RECEIVING;
            end else begin
              // False start / glitch abort: halt Timer 1 and return to IDLE
              timer1_abort_halt <= 1'b1;
              state             <= RX_IDLE;
            end
          end
        end

        // --------------------------------------------------------------------
        // RECEIVING: Shift data bits at sample points
        // --------------------------------------------------------------------
        RX_RECEIVING: begin
          if (rx_sample_strobe) begin
            if (csr_rx_framing_check) begin
              // Asynchronous UART frame with framing (stop bit) verification:
              // For a frame length of L (e.g. 10), bits (L-2)..0 are data bits.
              // The final bit (rx_bit_cnt == 1) is the stop bit.
              if (rx_bit_cnt > 6'd1) begin
                // Data bit: shift into accumulator and step CRC
                sample_pulse_reg <= 1'b1;
                if (csr_rx_shifter_dir) begin
                  rx_shift_reg <= {rx_shift_reg[30:0], rx_data_in};
                end else begin
                  rx_shift_reg <= {rx_data_in, rx_shift_reg[31:1]};
                end
                rx_bit_cnt <= rx_bit_cnt - 6'd1;
              end else begin
                // Terminal bit (rx_bit_cnt == 1) IS the stop bit!
                // Validate stop bit level: must be high (1'b1)
                if (rx_data_in == 1'b0) begin
                  rx_framing_err <= 1'b1;
                end

                // Frame complete! Halt Timer 1 so it does not keep firing periodically
                timer1_abort_halt <= 1'b1;

                // Overrun check: if unread frame still pending in holding reg
                if (rx_frame_done) begin
                  rx_overrun <= 1'b1;
                end else begin
                  // Right-align data payload (eff_frame_len - 2 bits, e.g. 8 bits for 8N1)
                  rx_holding_reg  <= align_payload(rx_shift_reg, eff_frame_len - 6'd2, csr_rx_shifter_dir);
                  rx_frame_done   <= 1'b1;
                  rx_last_bit_cnt <= eff_frame_len - 6'd2;
                end

                // Hardware auto-push if configured
                if (csr_rx_auto_push) begin
                  rx_auto_push_req <= 1'b1;
                end

                // Return to IDLE (auto-arms for next start edge)
                state <= RX_IDLE;
              end
            end else begin
              // Non-framing check mode (streaming / SPI slave):
              // All eff_frame_len bits are payload bits.
              sample_pulse_reg <= 1'b1;
              if (csr_rx_shifter_dir) begin
                rx_shift_reg <= {rx_shift_reg[30:0], rx_data_in};
              end else begin
                rx_shift_reg <= {rx_data_in, rx_shift_reg[31:1]};
              end

              if (rx_bit_cnt <= 6'd1) begin
                // Final bit of the word. In stream mode the next word follows on
                // the next strobe, so Timer 1 keeps running.
                timer1_abort_halt <= !rx_stream;

                if (rx_frame_done) begin
                  rx_overrun <= 1'b1;
                end else begin
                  rx_holding_reg  <= align_payload(
                      csr_rx_shifter_dir ? {rx_shift_reg[30:0], rx_data_in} :
                                           {rx_data_in, rx_shift_reg[31:1]},
                      eff_frame_len, csr_rx_shifter_dir);
                  rx_frame_done   <= 1'b1;
                  rx_last_bit_cnt <= eff_frame_len;
                end

                if (csr_rx_auto_push) begin
                  rx_auto_push_req <= 1'b1;
                end

                state <= RX_IDLE;
              end else begin
                rx_bit_cnt <= rx_bit_cnt - 6'd1;
              end
            end
          end
        end

        default: state <= RX_IDLE;
      endcase
    end
  end

endmodule
